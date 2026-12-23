-- Testing when we terminate a query involves entrydb, UnassignResGroup() would
-- be called on both QD and entrydb process. If that function finishes calling
-- on QD before entrydb calling, a bug could previously be triggered that leads
-- to data corruption. This test verifies this.

-- start_ignore
DROP ROLE IF EXISTS role_test;
DROP RESOURCE GROUP rg_test;
-- end_ignore

CREATE RESOURCE GROUP rg_test WITH (concurrency=2, cpu_max_percent=10);
CREATE ROLE role_test RESOURCE GROUP rg_test;

-- By pass this session, else this affects the testing session, i.e. 1:
SET gp_resource_group_bypass = true;

1: SET ROLE role_test;

SELECT gp_inject_fault('unassign_resgroup_end_qd', 'reset', 1);
SELECT gp_inject_fault('unassign_resgroup_start_entrydb', 'reset', 1);

SELECT gp_inject_fault('unassign_resgroup_end_qd', 'suspend', 1);
SELECT gp_inject_fault('unassign_resgroup_start_entrydb', 'suspend', 1);

-- A query invovles entrydb.
1&: SELECT * from gp_dist_random('gp_id'), pg_sleep(15);

SELECT pg_terminate_backend(pid)
  FROM pg_stat_activity WHERE query LIKE
  'SELECT * from gp_dist_random%'
  ORDER BY xact_start LIMIT 1;

-- Make sure entry db starts calling UnassignResGroup() after QD
-- finishes calling UnassignResGroup().
SELECT gp_wait_until_triggered_fault('unassign_resgroup_end_qd', 1, 1);
SELECT gp_inject_fault('unassign_resgroup_start_entrydb', 'resume', 1);

SELECT gp_inject_fault('unassign_resgroup_end_qd', 'reset', 1);
SELECT gp_inject_fault('unassign_resgroup_start_entrydb', 'reset', 1);

1<:

-- Verify the system is ok with entrydb.
2: SET ROLE role_test;
2: SELECT * from gp_dist_random('gp_id'), pg_sleep(0.1) LIMIT 1;
2q:

-- WHPG: the entrydb process frees the slot last while another session waits for
-- it, so entrydb gives the slot to that session. Only the planner uses entrydb
-- for this query.
ALTER RESOURCE GROUP rg_test SET concurrency 1;
3: SET ROLE role_test;
3: SET optimizer = off;
SELECT gp_inject_fault('unassign_resgroup_end_qd', 'suspend', 1);
-- entrydb also passes this point when the query starts. Wait for that first.
SELECT gp_inject_fault('unassign_resgroup_start_entrydb', 'skip', 1);
3&: SELECT * from gp_dist_random('gp_id'), pg_sleep(60);
SELECT gp_wait_until_triggered_fault('unassign_resgroup_start_entrydb', 1, 1);
SELECT gp_inject_fault('unassign_resgroup_start_entrydb', 'reset', 1);
SELECT gp_inject_fault('unassign_resgroup_start_entrydb', 'suspend', 1);
SELECT pg_terminate_backend(pid)
  FROM pg_stat_activity WHERE query LIKE
  'SELECT * from gp_dist_random%'
  ORDER BY xact_start LIMIT 1;
SELECT gp_wait_until_triggered_fault('unassign_resgroup_end_qd', 1, 1);
SELECT gp_wait_until_triggered_fault('unassign_resgroup_start_entrydb', 1, 1);
4: SET ROLE role_test;
4&: BEGIN;
SELECT num_running, num_queueing FROM gp_toolkit.gp_resgroup_status WHERE groupname='rg_test';
SELECT gp_inject_fault('unassign_resgroup_start_entrydb', 'reset', 1);
4<:
SELECT gp_inject_fault('unassign_resgroup_end_qd', 'reset', 1);
4: END;
4q:
3<:

-- Clean up
DROP ROLE role_test;
DROP RESOURCE GROUP rg_test;
