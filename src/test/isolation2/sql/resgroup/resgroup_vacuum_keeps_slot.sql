-- VACUUM and DROP INDEX CONCURRENTLY hold a session lock on their table
-- across transactions of their own.  Such a command must keep the
-- statement's resource group slot through them: if it queued for a slot
-- between them, a session that took the group's only slot
-- and waits for the table lock would deadlock with it, unseen by any
-- deadlock detector.  The queuing timeout turns such a deadlock into an
-- error instead of a hang.

DROP ROLE IF EXISTS role_vacuum_slot;
-- start_ignore
DROP RESOURCE GROUP rg_vacuum_slot;
DROP RESOURCE GROUP rg_vacuum_slot_move;
-- end_ignore
CREATE RESOURCE GROUP rg_vacuum_slot WITH (concurrency=1, cpu_max_percent=20);
CREATE RESOURCE GROUP rg_vacuum_slot_move WITH (concurrency=1, cpu_max_percent=20);
CREATE ROLE role_vacuum_slot RESOURCE GROUP rg_vacuum_slot;

CREATE OR REPLACE FUNCTION vacuum_slot_wait_until(query_like text, wtype text) RETURNS bool AS $$
DECLARE
  retries int := 600; /* in func */
BEGIN
  LOOP
    PERFORM pg_stat_clear_snapshot(); /* in func */
    IF EXISTS (SELECT 1 FROM pg_stat_activity
               WHERE rsgname = 'rg_vacuum_slot' AND query LIKE query_like
                 AND wait_event_type = wtype) THEN
      RETURN true; /* in func */
    END IF; /* in func */
    IF retries <= 0 THEN
      RETURN false; /* in func */
    END IF; /* in func */
    PERFORM pg_sleep(0.1); /* in func */
    retries := retries - 1; /* in func */
  END LOOP; /* in func */
END $$ LANGUAGE plpgsql;

CREATE TABLE vacuum_slot_heap (a int, b int) DISTRIBUTED BY (a);
CREATE TABLE vacuum_slot_ao (a int, b int) USING ao_row DISTRIBUTED BY (a);
INSERT INTO vacuum_slot_heap SELECT i, i FROM generate_series(1, 10000) i;
INSERT INTO vacuum_slot_ao SELECT i, i FROM generate_series(1, 10000) i;
UPDATE vacuum_slot_heap SET b = b + 1;
UPDATE vacuum_slot_ao SET b = b + 1;
CREATE INDEX vacuum_slot_heap_idx ON vacuum_slot_heap (b);
ALTER TABLE vacuum_slot_heap OWNER TO role_vacuum_slot;
ALTER TABLE vacuum_slot_ao OWNER TO role_vacuum_slot;

2: SET ROLE role_vacuum_slot;
2: SET gp_resource_group_queuing_timeout = 30000;
3: SET ROLE role_vacuum_slot;
3: SET gp_resource_group_queuing_timeout = 30000;

-- Session 1 holds the table lock.  VACUUM in session 2 takes the slot and
-- waits for the lock; ANALYZE in session 3 waits for the slot.  Once session
-- 1 commits, VACUUM finishes, and then ANALYZE runs.

-- VACUUM of a heap table
1: BEGIN;
1: LOCK TABLE vacuum_slot_heap IN SHARE UPDATE EXCLUSIVE MODE;
2&: VACUUM vacuum_slot_heap;
1: SELECT vacuum_slot_wait_until('VACUUM vacuum_slot_heap%', 'Lock');
3&: ANALYZE vacuum_slot_heap;
1: SELECT vacuum_slot_wait_until('ANALYZE vacuum_slot_heap%', 'ResourceGroup');
1: COMMIT;
2<:
3<:

-- VACUUM of an append-optimized table, which runs in several phases
1: BEGIN;
1: LOCK TABLE vacuum_slot_ao IN SHARE UPDATE EXCLUSIVE MODE;
2&: VACUUM vacuum_slot_ao;
1: SELECT vacuum_slot_wait_until('VACUUM vacuum_slot_ao%', 'Lock');
3&: ANALYZE vacuum_slot_ao;
1: SELECT vacuum_slot_wait_until('ANALYZE vacuum_slot_ao%', 'ResourceGroup');
1: COMMIT;
2<:
3<:

-- VACUUM FULL
1: BEGIN;
1: LOCK TABLE vacuum_slot_heap IN SHARE UPDATE EXCLUSIVE MODE;
2&: VACUUM FULL vacuum_slot_heap;
1: SELECT vacuum_slot_wait_until('VACUUM FULL vacuum_slot_heap%', 'Lock');
3&: ANALYZE vacuum_slot_heap;
1: SELECT vacuum_slot_wait_until('ANALYZE vacuum_slot_heap%', 'ResourceGroup');
1: COMMIT;
2<:
3<:

1: BEGIN;
1: LOCK TABLE vacuum_slot_ao IN SHARE UPDATE EXCLUSIVE MODE;
2&: VACUUM FULL vacuum_slot_ao;
1: SELECT vacuum_slot_wait_until('VACUUM FULL vacuum_slot_ao%', 'Lock');
3&: ANALYZE vacuum_slot_ao;
1: SELECT vacuum_slot_wait_until('ANALYZE vacuum_slot_ao%', 'ResourceGroup');
1: COMMIT;
2<:
3<:

-- DROP INDEX CONCURRENTLY cancelled in its second transaction, where it
-- waits for the transactions that may use the index, releases its slot:
-- ANALYZE in session 3 does not wait.  The index is left invalid.
1: BEGIN;
1: SELECT count(*) FROM vacuum_slot_heap;
2&: DROP INDEX CONCURRENTLY vacuum_slot_heap_idx;
1: SELECT vacuum_slot_wait_until('DROP INDEX CONCURRENTLY vacuum_slot_heap_idx%', 'Lock');
1: SELECT pg_cancel_backend(pid) FROM pg_stat_activity WHERE rsgname = 'rg_vacuum_slot' AND query LIKE 'DROP INDEX CONCURRENTLY vacuum_slot_heap_idx%';
2<:
1: COMMIT;
3: ANALYZE vacuum_slot_heap;
1: SELECT indisvalid FROM pg_index WHERE indexrelid = 'vacuum_slot_heap_idx'::regclass;

-- DROP INDEX CONCURRENTLY keeps the slot through its transactions, as
-- VACUUM does
1: BEGIN;
1: LOCK TABLE vacuum_slot_heap IN SHARE UPDATE EXCLUSIVE MODE;
2&: DROP INDEX CONCURRENTLY vacuum_slot_heap_idx;
1: SELECT vacuum_slot_wait_until('DROP INDEX CONCURRENTLY vacuum_slot_heap_idx%', 'Lock');
3&: ANALYZE vacuum_slot_heap;
1: SELECT vacuum_slot_wait_until('ANALYZE vacuum_slot_heap%', 'ResourceGroup');
1: COMMIT;
2<:
3<:
1: SELECT count(*) FROM pg_class WHERE relname = 'vacuum_slot_heap_idx';

-- A VACUUM moved to another group keeps the slot it gets there.  Session 3
-- then takes the slot VACUUM gave away, and waits for the table lock: if
-- VACUUM queued for a slot of its own group again, they would deadlock.
1: BEGIN;
1: LOCK TABLE vacuum_slot_heap IN SHARE UPDATE EXCLUSIVE MODE;
2&: VACUUM vacuum_slot_heap;
1: SELECT vacuum_slot_wait_until('VACUUM vacuum_slot_heap%', 'Lock');
1: SELECT pg_resgroup_move_query(pid, 'rg_vacuum_slot_move') FROM pg_stat_activity WHERE rsgname = 'rg_vacuum_slot' AND query LIKE 'VACUUM vacuum_slot_heap%';
1: SELECT r.rsgname, num_running FROM gp_toolkit.gp_resgroup_status s, pg_resgroup r WHERE s.groupid = r.oid AND r.rsgname IN ('rg_vacuum_slot', 'rg_vacuum_slot_move') ORDER BY r.rsgname;
3&: ANALYZE vacuum_slot_heap;
1: SELECT vacuum_slot_wait_until('ANALYZE vacuum_slot_heap%', 'Lock');
1: COMMIT;
2<:
3<:

-- An error between two of VACUUM's transactions, with no transaction to
-- abort, releases the slot too: ANALYZE in session 3 does not wait.
1: SELECT gp_inject_fault('vacuum_rel_finished_one_relation', 'error', dbid) FROM gp_segment_configuration WHERE content = -1 AND role = 'p';
2: VACUUM vacuum_slot_heap;
1: SELECT gp_inject_fault('vacuum_rel_finished_one_relation', 'reset', dbid) FROM gp_segment_configuration WHERE content = -1 AND role = 'p';
3: ANALYZE vacuum_slot_heap;

-- So does a session that ends between two of VACUUM's transactions.
4: SET ROLE role_vacuum_slot;
1: SELECT gp_inject_fault('vacuum_rel_finished_one_relation', 'fatal', dbid) FROM gp_segment_configuration WHERE content = -1 AND role = 'p';
4: VACUUM vacuum_slot_heap;
1: SELECT gp_inject_fault('vacuum_rel_finished_one_relation', 'reset', dbid) FROM gp_segment_configuration WHERE content = -1 AND role = 'p';
3: ANALYZE vacuum_slot_heap;

-- A VACUUM cancelled while it waits for the lock releases its slot, and
-- the next statement of its session does not keep one.
-- start_matchsubs
-- m/on relation \d+ of database \d+/
-- s/on relation \d+ of database \d+/on relation OID of database OID/
-- m/on virtual transaction \d+\/\d+/
-- s/on virtual transaction \d+\/\d+/on virtual transaction VXID/
-- end_matchsubs
1: BEGIN;
1: LOCK TABLE vacuum_slot_ao IN SHARE UPDATE EXCLUSIVE MODE;
2&: VACUUM vacuum_slot_ao;
1: SELECT vacuum_slot_wait_until('VACUUM vacuum_slot_ao%', 'Lock');
1: SELECT pg_cancel_backend(pid) FROM pg_stat_activity WHERE rsgname = 'rg_vacuum_slot' AND query LIKE 'VACUUM vacuum_slot_ao%';
2<:
1: COMMIT;
2: SELECT count(*) FROM vacuum_slot_ao;
3: SELECT count(*) FROM vacuum_slot_ao;

-- No slot is left in use.
SELECT r.rsgname, num_running, num_queueing FROM gp_toolkit.gp_resgroup_status s, pg_resgroup r
WHERE s.groupid = r.oid AND r.rsgname IN ('rg_vacuum_slot', 'rg_vacuum_slot_move')
ORDER BY r.rsgname;

2q:
3q:
DROP TABLE vacuum_slot_heap;
DROP TABLE vacuum_slot_ao;
DROP FUNCTION vacuum_slot_wait_until(text, text);
DROP ROLE role_vacuum_slot;
DROP RESOURCE GROUP rg_vacuum_slot;
DROP RESOURCE GROUP rg_vacuum_slot_move;
