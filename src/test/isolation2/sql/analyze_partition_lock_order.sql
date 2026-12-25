-- ANALYZE of a partitioned table in a transaction block keeps the lock of
-- every relation it analyzes until the transaction ends.  It must lock the
-- partitioned table before its partitions, as DML and DDL on the partitioned
-- table do, or the two deadlock.
--
-- In each case, session 1 holds a partition, so that ANALYZE in session 2
-- waits for it, and then a statement in session 3 on the partitioned table
-- waits for it too.  Once session 1 commits, ANALYZE finishes, and then the
-- statement in session 3 runs.

CREATE TABLE alo_part (a int, b int, c int) DISTRIBUTED BY (a)
PARTITION BY RANGE (b) (START (0) END (4) EVERY (1));
INSERT INTO alo_part SELECT i, i % 4, 0 FROM generate_series(1, 40) i;

CREATE OR REPLACE FUNCTION alo_wait_for_lock(query_like text) RETURNS bool AS $$
DECLARE
  retries int := 600; /* in func */
BEGIN
  LOOP
    PERFORM pg_stat_clear_snapshot(); /* in func */
    IF EXISTS (SELECT 1 FROM pg_stat_activity
               WHERE query LIKE query_like AND wait_event_type = 'Lock') THEN
      RETURN true; /* in func */
    END IF; /* in func */
    IF retries <= 0 THEN
      RETURN false; /* in func */
    END IF; /* in func */
    PERFORM pg_sleep(0.1); /* in func */
    retries := retries - 1; /* in func */
  END LOOP; /* in func */
END $$ LANGUAGE plpgsql;

-- ANALYZE of the partitioned table, against LOCK TABLE
1: BEGIN;
1: LOCK TABLE alo_part_1_prt_1 IN ACCESS EXCLUSIVE MODE;
2: BEGIN;
2&: ANALYZE alo_part;
1: SELECT alo_wait_for_lock('ANALYZE alo_part%');
3: BEGIN;
3&: LOCK TABLE alo_part IN ACCESS EXCLUSIVE MODE;
1: SELECT alo_wait_for_lock('LOCK TABLE alo_part IN%');
1: COMMIT;
2<:
2: COMMIT;
3<:
3: COMMIT;

-- against ALTER TABLE
1: BEGIN;
1: LOCK TABLE alo_part_1_prt_1 IN ACCESS EXCLUSIVE MODE;
2: BEGIN;
2&: ANALYZE alo_part;
1: SELECT alo_wait_for_lock('ANALYZE alo_part%');
3&: ALTER TABLE alo_part ALTER COLUMN c SET DEFAULT 0;
1: SELECT alo_wait_for_lock('ALTER TABLE alo_part%');
1: COMMIT;
2<:
2: COMMIT;
3<:

-- against UPDATE
1: BEGIN;
1: LOCK TABLE alo_part_1_prt_1 IN ACCESS EXCLUSIVE MODE;
2: BEGIN;
2&: ANALYZE alo_part;
1: SELECT alo_wait_for_lock('ANALYZE alo_part%');
3&: UPDATE alo_part SET c = c + 1;
1: SELECT alo_wait_for_lock('UPDATE alo_part%');
1: COMMIT;
2<:
2: COMMIT;
3<:

-- against DELETE
1: BEGIN;
1: LOCK TABLE alo_part_1_prt_1 IN ACCESS EXCLUSIVE MODE;
2: BEGIN;
2&: ANALYZE alo_part;
1: SELECT alo_wait_for_lock('ANALYZE alo_part%');
3&: DELETE FROM alo_part WHERE a < 0;
1: SELECT alo_wait_for_lock('DELETE FROM alo_part%');
1: COMMIT;
2<:
2: COMMIT;
3<:

-- against TRUNCATE
1: BEGIN;
1: LOCK TABLE alo_part_1_prt_1 IN ACCESS EXCLUSIVE MODE;
2: BEGIN;
2&: ANALYZE alo_part;
1: SELECT alo_wait_for_lock('ANALYZE alo_part%');
3: BEGIN;
3&: TRUNCATE alo_part;
1: SELECT alo_wait_for_lock('TRUNCATE alo_part%');
1: COMMIT;
2<:
2: COMMIT;
3<:
3: ROLLBACK;

-- ANALYZE of the partitioned table in a transaction block still updates its
-- statistics.
SELECT tablename, count(*) FROM pg_stats WHERE tablename LIKE 'alo_part%' GROUP BY 1 ORDER BY 1;

-- ANALYZE of a partition also analyzes the partitioned table, once all its
-- partitions have statistics.  Here session 1 holds the partition in SHARE
-- mode, which lets ANALYZE look the partition up and then wait for its lock.
1: BEGIN;
1: LOCK TABLE alo_part_1_prt_1 IN SHARE MODE;
2: BEGIN;
2&: ANALYZE alo_part_1_prt_1;
1: SELECT alo_wait_for_lock('ANALYZE alo_part_1_prt_1%');
3&: UPDATE alo_part SET c = c + 1;
1: SELECT alo_wait_for_lock('UPDATE alo_part%');
1: COMMIT;
2<:
2: COMMIT;
3<:

1: BEGIN;
1: LOCK TABLE alo_part_1_prt_1 IN SHARE MODE;
2: BEGIN;
2&: ANALYZE alo_part_1_prt_1;
1: SELECT alo_wait_for_lock('ANALYZE alo_part_1_prt_1%');
3&: DELETE FROM alo_part WHERE a < 0;
1: SELECT alo_wait_for_lock('DELETE FROM alo_part%');
1: COMMIT;
2<:
2: COMMIT;
3<:

-- ANALYZE of a partition does not lock the other partitions: the statistics
-- of the partitioned table are merged from those of its partitions.  Two
-- sessions that each hold their own partition and then analyze it do not
-- deadlock; the second one waits for the partitioned table.  The lock
-- timeout ends the test if ANALYZE waits for the other partition instead.
1: SET lock_timeout = 30000;
1: BEGIN;
1: TRUNCATE alo_part_1_prt_1;
1: INSERT INTO alo_part_1_prt_1 SELECT i, 0, 0 FROM generate_series(1, 10) i;
2: BEGIN;
2: TRUNCATE alo_part_1_prt_2;
2: INSERT INTO alo_part_1_prt_2 SELECT i, 1, 0 FROM generate_series(1, 10) i;
1: ANALYZE alo_part_1_prt_1;
2&: ANALYZE alo_part_1_prt_2;
1: SELECT alo_wait_for_lock('ANALYZE alo_part_1_prt_2%');
1: COMMIT;
2<:
2: COMMIT;
1: RESET lock_timeout;

-- ANALYZE of several relations locks each of them only when it gets to it,
-- in the order of the command.  While it waits for the first relation, a
-- transaction that holds that relation can still write to the partitioned
-- table that comes after it.
CREATE TABLE alo_t (a int, b int) DISTRIBUTED BY (a);
INSERT INTO alo_t SELECT i, i FROM generate_series(1, 10) i;
1: BEGIN;
1: UPDATE alo_t SET b = b + 1;
2: BEGIN;
2&: ANALYZE alo_t, alo_part;
1: SELECT alo_wait_for_lock('ANALYZE alo_t, alo_part%');
1: UPDATE alo_part SET c = c + 1;
1: COMMIT;
2<:
2: COMMIT;

-- ANALYZE of a partitioned table with several levels also locks the
-- partitioned tables between the root and the leaf partitions before the
-- leaf partitions, though it does not analyze them.  Here session 1 holds
-- the last leaf partition, so that ANALYZE waits with every other relation
-- of the hierarchy locked, and LOCK TABLE of a partitioned table in the
-- middle waits for ANALYZE.
CREATE TABLE alo_ml (a int, b int, c int) DISTRIBUTED BY (a) PARTITION BY RANGE (b);
CREATE TABLE alo_ml_1 PARTITION OF alo_ml FOR VALUES FROM (0) TO (2) PARTITION BY RANGE (c);
CREATE TABLE alo_ml_1_1 PARTITION OF alo_ml_1 FOR VALUES FROM (0) TO (10);
CREATE TABLE alo_ml_2 PARTITION OF alo_ml FOR VALUES FROM (2) TO (4) PARTITION BY RANGE (c);
CREATE TABLE alo_ml_2_1 PARTITION OF alo_ml_2 FOR VALUES FROM (0) TO (10);
INSERT INTO alo_ml SELECT i, i % 4, i % 10 FROM generate_series(1, 40) i;
1: BEGIN;
1: LOCK TABLE alo_ml_2_1 IN ACCESS EXCLUSIVE MODE;
2: BEGIN;
2&: ANALYZE alo_ml;
1: SELECT alo_wait_for_lock('ANALYZE alo_ml%');
3: BEGIN;
3&: LOCK TABLE alo_ml_1 IN ACCESS EXCLUSIVE MODE;
1: SELECT alo_wait_for_lock('LOCK TABLE alo_ml_1 IN%');
1: COMMIT;
2<:
2: COMMIT;
3<:
3: COMMIT;

-- ANALYZE takes one lock on a partition that it analyzes, not a weaker one
-- first.  While it waits for a partition, it holds no lock on it, so the
-- transaction that holds the partition can still take a stronger lock on it.
1: BEGIN;
1: UPDATE alo_part_1_prt_1 SET c = c + 1;
2: BEGIN;
2&: ANALYZE alo_part;
1: SELECT alo_wait_for_lock('ANALYZE alo_part%');
1: TRUNCATE alo_part_1_prt_1;
1: ROLLBACK;
2<:
2: COMMIT;

-- A partitioned table that is dropped while ANALYZE waits for its lock is
-- skipped, as a table outside a hierarchy is: ANALYZE does not fail.
CREATE TABLE alo_drop (a int, b int) DISTRIBUTED BY (a)
PARTITION BY RANGE (b) (START (0) END (2) EVERY (1));
1: BEGIN;
1: LOCK TABLE alo_drop IN SHARE MODE;
2: BEGIN;
2&: ANALYZE alo_drop;
1: SELECT alo_wait_for_lock('ANALYZE alo_drop%');
1: DROP TABLE alo_drop;
1: COMMIT;
2<:
2: COMMIT;

-- ANALYZE locks no relation that it would not keep locked: neither a
-- partition that the user may not analyze, nor a relation outside a
-- partition hierarchy that ANALYZE skips.
CREATE ROLE alo_role;
ALTER TABLE alo_part_1_prt_2 OWNER TO alo_role;
CREATE VIEW alo_view AS SELECT 1 AS x;
ALTER VIEW alo_view OWNER TO alo_role;
1: SET ROLE alo_role;
1: BEGIN;
1: ANALYZE alo_part, alo_view;
1: SELECT relation::regclass, mode FROM pg_locks WHERE pid = pg_backend_pid() AND gp_segment_id = -1 AND locktype = 'relation' AND relation::regclass::text LIKE 'alo_%' ORDER BY 1, 2;
1: ROLLBACK;
1: RESET ROLE;

1q:
2q:
3q:
DROP TABLE alo_part;
DROP TABLE alo_t;
DROP TABLE alo_ml;
DROP VIEW alo_view;
DROP ROLE alo_role;
DROP FUNCTION alo_wait_for_lock(text);
