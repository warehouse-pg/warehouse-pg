-- WHPG: a GPORCA split UPDATE (a partition-key UPDATE, run as
-- a DELETE and an INSERT per joined row) whose join matches a target row
-- more than once, while another transaction updates and then deletes that
-- row.  With GDD on, the UPDATE waits for the other transaction, then
-- follows the row's update chain and finds its latest version deleted.
-- Neither the DELETE half nor the INSERT half of any of its matches may
-- then change anything: the row stays deleted, as under the Postgres
-- planner.  ExecDelete returns without deleting, and without an error,
-- when it finds the latest version deleted; without the INSERT halves
-- dropped, each match would insert the deleted row again.  The DELETE
-- half notes the row under the ctid its INSERT half carries, not under
-- the ctid of the latest version, which ExecDelete moves to.
--
-- The tables are joined on the distribution key, so that no Motion lies
-- between the Split and the Update (EvalPlanQual would refuse one).

-- with GDD off, the UPDATE would wait on the table lock instead, and not
-- see the row's old version at all
0: show gp_enable_global_deadlock_detector;

0: create table sudm (k int, a int, c int, b int) distributed by (k)
  partition by range (a) (start (0) end (40) every (10));
0: create table sudm_s (k int, c int) distributed by (k);
0: insert into sudm_s values (1, 1), (1, 1), (2, 2), (2, 2), (2, 2);
0: analyze sudm_s;

1: set optimizer = on;
1: explain (costs off)
  update sudm t set a = t.a + 20 from sudm_s s
  where t.k = s.k and t.c = s.c;

-- GPORCA
0: insert into sudm values (1, 1, 1, 0), (2, 2, 2, 0);
0: analyze sudm;
2: begin;
2: update sudm set b = 1 where k = 1;
2: delete from sudm where k = 1;
1&: update sudm t set a = t.a + 20 from sudm_s s
  where t.k = s.k and t.c = s.c;
2: commit;
1<:
0: select tableoid::regclass, * from sudm order by k;
0: truncate sudm;

-- the Postgres planner
1: set optimizer = off;
0: insert into sudm values (1, 1, 1, 0), (2, 2, 2, 0);
0: analyze sudm;
2: begin;
2: update sudm set b = 1 where k = 1;
2: delete from sudm where k = 1;
1&: update sudm t set a = t.a + 20 from sudm_s s
  where t.k = s.k and t.c = s.c;
2: commit;
1<:
0: select tableoid::regclass, * from sudm order by k;
0: truncate sudm;

-- the other transaction only deletes the row: the UPDATE finds the version
-- it read deleted, not updated.  Under GPORCA, the DELETE half used to
-- fail with "could not split update tuple which has been deleted by other
-- transaction"; now no match changes anything, as under the planner.
1: set optimizer = on;
0: insert into sudm values (1, 1, 1, 0), (2, 2, 2, 0);
0: analyze sudm;
2: begin;
2: delete from sudm where k = 1;
1&: update sudm t set a = t.a + 20 from sudm_s s
  where t.k = s.k and t.c = s.c;
2: commit;
1<:
0: select tableoid::regclass, * from sudm order by k;
0: truncate sudm;

1: set optimizer = off;
0: insert into sudm values (1, 1, 1, 0), (2, 2, 2, 0);
0: analyze sudm;
2: begin;
2: delete from sudm where k = 1;
1&: update sudm t set a = t.a + 20 from sudm_s s
  where t.k = s.k and t.c = s.c;
2: commit;
1<:
0: select tableoid::regclass, * from sudm order by k;

0: drop table sudm, sudm_s;
1q:
2q:
0q:
