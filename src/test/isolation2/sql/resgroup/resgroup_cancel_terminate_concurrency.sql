-- test1: cancel a query that is waiting for a slot
DROP ROLE IF EXISTS role_concurrency_test;
-- start_ignore
DROP RESOURCE GROUP rg_concurrency_test;
-- end_ignore

CREATE OR REPLACE VIEW rg_concurrency_view AS
  SELECT wait_event_type IS NOT NULL as waiting, wait_event_type, state, query, rsgname
  FROM pg_stat_activity
  WHERE rsgname='rg_concurrency_test';

CREATE RESOURCE GROUP rg_concurrency_test WITH (concurrency=1, cpu_max_percent=20);
CREATE ROLE role_concurrency_test RESOURCE GROUP rg_concurrency_test;
1:SET ROLE role_concurrency_test;
1:BEGIN;
2:SET ROLE role_concurrency_test;
2&:BEGIN;
3:SET ROLE role_concurrency_test;
3&:BEGIN;
SELECT * FROM rg_concurrency_view;
SELECT pg_cancel_backend(pid) FROM pg_stat_activity WHERE wait_event_type='ResourceGroup' AND rsgname='rg_concurrency_test';
1:END;
2<:
3<:
SELECT * FROM rg_concurrency_view;
1q:
2q:
3q:
DROP ROLE role_concurrency_test;
DROP RESOURCE GROUP rg_concurrency_test;

-- test2: terminate a query that is waiting for a slot
DROP ROLE IF EXISTS role_concurrency_test;
-- start_ignore
DROP RESOURCE GROUP rg_concurrency_test;
-- end_ignore

CREATE RESOURCE GROUP rg_concurrency_test WITH (concurrency=1, cpu_max_percent=20);
CREATE ROLE role_concurrency_test RESOURCE GROUP rg_concurrency_test;
1:SET ROLE role_concurrency_test;
1:BEGIN;
2:SET ROLE role_concurrency_test;
2&:BEGIN;
3:SET ROLE role_concurrency_test;
3&:BEGIN;
SELECT * FROM rg_concurrency_view;
SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE wait_event_type='ResourceGroup' AND rsgname='rg_concurrency_test';
1:END;
2<:
3<:
SELECT * FROM rg_concurrency_view;
1q:
2q:
3q:
DROP ROLE role_concurrency_test;
DROP RESOURCE GROUP rg_concurrency_test;

-- test3: cancel a query that is running
DROP ROLE IF EXISTS role_concurrency_test;
-- start_ignore
DROP RESOURCE GROUP rg_concurrency_test;
-- end_ignore

CREATE RESOURCE GROUP rg_concurrency_test WITH (concurrency=2, cpu_max_percent=20);
CREATE ROLE role_concurrency_test RESOURCE GROUP rg_concurrency_test;
1:SET ROLE role_concurrency_test;
1&:SELECT pg_sleep(10000);
2:SET ROLE role_concurrency_test;
2&:SELECT pg_sleep(10000);
6:SET ROLE role_concurrency_test;
6&:BEGIN;
7:SET ROLE role_concurrency_test;
7&:BEGIN;
SELECT * FROM rg_concurrency_view;
SELECT pg_cancel_backend(pid) FROM pg_stat_activity WHERE wait_event_type = 'Timeout' AND rsgname='rg_concurrency_test';
1<:
2<:
6<:
7<:
SELECT * FROM rg_concurrency_view;
1q:
2q:
6q:
7q:
DROP ROLE role_concurrency_test;
DROP RESOURCE GROUP rg_concurrency_test;

-- test4: terminate a query that is running
DROP ROLE IF EXISTS role_concurrency_test;
-- start_ignore
DROP RESOURCE GROUP rg_concurrency_test;
-- end_ignore

CREATE RESOURCE GROUP rg_concurrency_test WITH (concurrency=2, cpu_max_percent=20);
CREATE ROLE role_concurrency_test RESOURCE GROUP rg_concurrency_test;
1:SET ROLE role_concurrency_test;
1&:SELECT pg_sleep(10000);
2:SET ROLE role_concurrency_test;
2&:SELECT pg_sleep(10000);
6:SET ROLE role_concurrency_test;
6&:BEGIN;
7:SET ROLE role_concurrency_test;
7&:BEGIN;
SELECT * FROM rg_concurrency_view;
SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE wait_event_type = 'Timeout' AND rsgname='rg_concurrency_test';
1<:
2<:
6<:
7<:
SELECT * FROM rg_concurrency_view;
1q:
2q:
6q:
7q:
DROP ROLE role_concurrency_test;
DROP RESOURCE GROUP rg_concurrency_test;

-- test5: terminate a query waiting for a slot, that opens a transaction on exit callback
DROP ROLE IF EXISTS role_concurrency_test;
-- start_ignore
DROP RESOURCE GROUP rg_concurrency_test;
-- end_ignore

CREATE RESOURCE GROUP rg_concurrency_test WITH (concurrency=1, cpu_max_percent=20);
CREATE ROLE role_concurrency_test RESOURCE GROUP rg_concurrency_test;
1:SET ROLE role_concurrency_test;
1:CREATE TEMP TABLE tmp(a INT);
2:SET ROLE role_concurrency_test;
2:BEGIN;
1&:SELECT 1;
SELECT * FROM rg_concurrency_view;
-- Upon receiving the terminate request, session 1 should start a new transaction to cleanup temp table.
-- Note, that session 1 has already been waiting for resource group slot, its new transaction will bypass
-- resource group since it's exiting.
SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE wait_event_type='ResourceGroup' AND rsgname='rg_concurrency_test';
1<:
2:COMMIT;
SELECT * FROM rg_concurrency_view;
1q:
2q:
DROP ROLE role_concurrency_test;
DROP RESOURCE GROUP rg_concurrency_test;

-- WHPG: test6 and test7 suspend the waker after it takes the waiter off the
-- queue and before it sets the slot. The waker holds ResGroupLock in that time
-- and no query can start without it, so one query in session 5 sets the fault,
-- checks that it was hit, and resets it. The fault is never set without its
-- reset. It calls the C function, the shorter forms are SQL functions that start
-- a query.
CREATE EXTENSION IF NOT EXISTS gp_inject_fault;
CREATE RESOURCE GROUP rg_concurrency_test WITH (concurrency=1, cpu_max_percent=20);
CREATE ROLE role_concurrency_test RESOURCE GROUP rg_concurrency_test;

-- test6: the waiter wakes up by its timeout, and must not miss its slot
1:SET ROLE role_concurrency_test;
1:BEGIN;
2:SET ROLE role_concurrency_test;
2:SET gp_resource_group_queuing_timeout = '8s';
5:SELECT 1 AS connected;
2&:BEGIN;
5&:SELECT gp_inject_fault('resgroup_wakeup_before_set_slot', 'suspend', '', '', '', 1, 1, 0, 1, -1), pg_sleep(10), gp_inject_fault('resgroup_wakeup_before_set_slot', 'status', '', '', '', 1, 1, 0, 1, -1) LIKE '%num times hit:''1''%' AS hit, gp_inject_fault('resgroup_wakeup_before_set_slot', 'reset', '', '', '', 1, 1, 0, 1, -1);
SELECT pg_sleep(1);
1:END;
5<:
2<:
2:END;
SELECT num_running, num_queueing FROM gp_toolkit.gp_resgroup_status WHERE groupname='rg_concurrency_test';

-- test7: cancel pg_resgroup_move_query() when it was just given a slot
1:BEGIN;
3:BEGIN;
3:SELECT 1 AS move_target;
4:BEGIN;
4&:SELECT pg_resgroup_move_query(pid, 'rg_concurrency_test') FROM pg_stat_activity WHERE query LIKE '%move_target%' AND state = 'idle in transaction';
SELECT pg_sleep(1);
5&:SELECT gp_inject_fault('resgroup_wakeup_before_set_slot', 'suspend', '', '', '', 1, 1, 0, 1, -1), pg_sleep(6), pg_cancel_backend(pid), pg_sleep(2), gp_inject_fault('resgroup_wakeup_before_set_slot', 'status', '', '', '', 1, 1, 0, 1, -1) LIKE '%num times hit:''1''%' AS hit, gp_inject_fault('resgroup_wakeup_before_set_slot', 'reset', '', '', '', 1, 1, 0, 1, -1) FROM pg_stat_activity WHERE wait_event_type='ResourceGroup' AND rsgname='rg_concurrency_test';
SELECT pg_sleep(1);
1:END;
5<:
4<:
4:ROLLBACK;
3:END;
SELECT num_running, num_queueing FROM gp_toolkit.gp_resgroup_status WHERE groupname='rg_concurrency_test';
1q:
2q:
3q:
4q:
5q:
DROP ROLE role_concurrency_test;
DROP RESOURCE GROUP rg_concurrency_test;

DROP VIEW rg_concurrency_view;
