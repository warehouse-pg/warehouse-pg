-- A coordinator backend that broadcasts Commit Prepared keeps a pending
-- interrupt pending until the broadcast is complete, also when a retry of
-- the broadcast fails with an error.  Acting on the interrupt there ends
-- the backend with FATAL, which at that point of the commit is raised to
-- PANIC and restarts the coordinator.

CREATE EXTENSION IF NOT EXISTS gp_inject_fault;

-- Keep the dtx recovery process from connecting to the segments: the fault
-- below that fails such a connection is meant for session 1.
SELECT gp_inject_fault_infinite('before_orphaned_check', 'skip', dbid)
  FROM gp_segment_configuration WHERE content = -1 AND role = 'p';

CREATE TABLE phase2_retry_interrupt (a int) DISTRIBUTED BY (a);

-- Stop session 1 right before it broadcasts Commit Prepared.
SELECT gp_inject_fault('dtm_broadcast_commit_prepared', 'suspend', dbid)
  FROM gp_segment_configuration WHERE content = -1 AND role = 'p';
1&: INSERT INTO phase2_retry_interrupt SELECT generate_series(1, 10);
SELECT gp_wait_until_triggered_fault('dtm_broadcast_commit_prepared', 1, dbid)
  FROM gp_segment_configuration WHERE content = -1 AND role = 'p';

-- The broadcast fails on one segment, so session 1 retries it; and the
-- retry fails with an error while it connects to the segments.
SELECT gp_inject_fault('finish_prepared_start_of_function', 'error', dbid)
  FROM gp_segment_configuration WHERE content = 0 AND role = 'p';
SELECT gp_inject_fault('create_gang_in_progress', 'error', dbid)
  FROM gp_segment_configuration WHERE content = -1 AND role = 'p';

-- The interrupt: terminate session 1.
SELECT pg_terminate_backend(pid) FROM pg_stat_activity
 WHERE query LIKE 'INSERT INTO phase2_retry_interrupt%';

SELECT gp_inject_fault('dtm_broadcast_commit_prepared', 'resume', dbid)
  FROM gp_segment_configuration WHERE content = -1 AND role = 'p';

-- Session 1 ends only after the commit is complete.
1<:
1q:

-- Both faults were hit.
SELECT gp_wait_until_triggered_fault('finish_prepared_start_of_function', 1, dbid)
  FROM gp_segment_configuration WHERE content = 0 AND role = 'p';
SELECT gp_wait_until_triggered_fault('create_gang_in_progress', 1, dbid)
  FROM gp_segment_configuration WHERE content = -1 AND role = 'p';

-- The coordinator did not restart (this session is still connected), and
-- the transaction is committed everywhere.
SELECT count(*) FROM phase2_retry_interrupt;
SELECT count(*) FROM gp_dist_random('pg_prepared_xacts');

-- The same for Abort Prepared.  Session 2 fails after its transaction is
-- prepared on the segments, so it broadcasts Abort Prepared.  Stop that on
-- one segment: it is the second command of the transaction there, after
-- Prepare.  Once it goes on, it fails there, so session 2 retries it; and
-- the retry fails with an error while it connects to the segments.
SELECT gp_inject_fault('all', 'reset', dbid) FROM gp_segment_configuration
 WHERE role = 'p' AND content IN (-1, 0);
SELECT gp_inject_fault_infinite('before_orphaned_check', 'skip', dbid)
  FROM gp_segment_configuration WHERE content = -1 AND role = 'p';
2: SET debug_abort_after_distributed_prepared = on;
SELECT gp_inject_fault('exec_dtx_protocol_start', 'suspend', '', '', '', 2, 2, 0, dbid)
  FROM gp_segment_configuration WHERE content = 0 AND role = 'p';
SELECT gp_inject_fault('finish_prepared_start_of_function', 'error', dbid)
  FROM gp_segment_configuration WHERE content = 0 AND role = 'p';
2&: INSERT INTO phase2_retry_interrupt SELECT generate_series(11, 20);
SELECT gp_wait_until_triggered_fault('exec_dtx_protocol_start', 2, dbid)
  FROM gp_segment_configuration WHERE content = 0 AND role = 'p';
SELECT gp_inject_fault('create_gang_in_progress', 'error', dbid)
  FROM gp_segment_configuration WHERE content = -1 AND role = 'p';

SELECT pg_terminate_backend(pid) FROM pg_stat_activity
 WHERE query LIKE 'INSERT INTO phase2_retry_interrupt%';

SELECT gp_inject_fault('exec_dtx_protocol_start', 'resume', dbid)
  FROM gp_segment_configuration WHERE content = 0 AND role = 'p';

-- Session 2 ends only after the abort is complete.
2<:
2q:

SELECT gp_wait_until_triggered_fault('finish_prepared_start_of_function', 1, dbid)
  FROM gp_segment_configuration WHERE content = 0 AND role = 'p';
SELECT gp_wait_until_triggered_fault('create_gang_in_progress', 1, dbid)
  FROM gp_segment_configuration WHERE content = -1 AND role = 'p';

-- The coordinator did not restart, and the transaction is rolled back
-- everywhere.
SELECT count(*) FROM phase2_retry_interrupt;
SELECT count(*) FROM gp_dist_random('pg_prepared_xacts');

SELECT gp_inject_fault('all', 'reset', dbid) FROM gp_segment_configuration
 WHERE role = 'p' AND content IN (-1, 0);
DROP TABLE phase2_retry_interrupt;
