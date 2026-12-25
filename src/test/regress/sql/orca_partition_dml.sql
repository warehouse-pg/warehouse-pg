--
-- ORCA UPDATE/DELETE on partitioned tables.
--
-- GPORCA lists only the partitioned root as the ModifyTable's result
-- relation; the executor routes each row to a leaf by its partition key.
-- GPORCA also projects a junk "tableoid" column from the target's scan,
-- naming the leaf each row came from.
--

-- WHPG: the target on the Hash (inner) side of a join, where a join's
-- slot metadata (tts_tableOid) would name the probe side's relation: a
-- self-join DELETE must remove the target rows, not the partner rows with
-- the same ctid in another leaf, and DELETE ... USING another table must
-- leave that table alone.  The target filter keeps the target small so
-- GPORCA hashes it; each EXPLAIN pins that shape.
create table opj (k int, a int, c int) distributed by (k)
  partition by range (a)
  (start (0) end (30) every (10));
insert into opj values (1, 5, -2), (2, 6, -1);
insert into opj select g % 2 + 1, 10 + g % 20, g from generate_series(1, 2000) g;
analyze opj;
create table opj_other (k int, a int, c int) distributed by (k);
insert into opj_other select g % 2 + 1, g, g from generate_series(1, 2000) g;
analyze opj_other;

set optimizer = on;
-- self-join DELETE: only the two target rows go
explain (costs off)
delete from opj t using opj t2 where t.k = t2.k and t.a < 10 and t2.a >= 10;
begin;
delete from opj t using opj t2 where t.k = t2.k and t.a < 10 and t2.a >= 10;
select 'self_join/delete' as scenario,
       (select count(*) from opj where c < 0) as targets_left,
       (select count(*) from opj) as rows_left;
rollback;

-- self-join in-place UPDATE: the two target rows change, nothing else
explain (costs off)
update opj t set c = -100 from opj t2
 where t.k = t2.k and t.a < 10 and t2.a >= 10;
begin;
update opj t set c = -100 from opj t2
 where t.k = t2.k and t.a < 10 and t2.a >= 10;
select 'self_join/update' as scenario,
       (select count(*) from opj where c = -100) as updated,
       (select count(*) from opj) as rows_left;
rollback;

-- self-join split UPDATE (moves the rows to another leaf); one partner per
-- target row, so no row is updated twice
explain (costs off)
update opj t set a = 25 from opj t2
 where t.k = t2.k and t.c = -t2.c and t.a < 10 and t2.a >= 10;
begin;
update opj t set a = 25 from opj t2
 where t.k = t2.k and t.c = -t2.c and t.a < 10 and t2.a >= 10;
select 'self_join/split_update' as scenario,
       (select string_agg(tableoid::regclass || ':' || a, ',' order by k)
          from opj where c < 0) as moved,
       (select count(*) from opj) as rows_left;
rollback;

-- DELETE ... USING another table: the other table must be untouched
explain (costs off)
delete from opj t using opj_other o where t.k = o.k and t.a < 10;
begin;
delete from opj t using opj_other o where t.k = o.k and t.a < 10;
select 'other_table/delete' as scenario,
       (select count(*) from opj where c < 0) as targets_left,
       (select count(*) from opj_other) as other_rows;
rollback;

-- WHPG: self-join split UPDATE of the distribution key: both halves pass
-- a Redistribute Motion.  The DELETE half must hit the source leaf; the
-- INSERT half is routed by partition key through the root.
explain (costs off)
update opj t set k = t.k + 2 from opj t2
 where t.k = t2.k and t.c = -t2.c and t.a < 10 and t2.a >= 10;
begin;
update opj t set k = t.k + 2 from opj t2
 where t.k = t2.k and t.c = -t2.c and t.a < 10 and t2.a >= 10;
select 'self_join/split_update_distkey' as scenario,
       (select string_agg(tableoid::regclass || ':' || k, ',' order by k)
          from opj where c < 0) as moved,
       (select count(*) from opj) as rows_left;
rollback;

-- WHPG: the junk tableoid column: taken from the scan of a partitioned
-- target and carried through the Split and any Motion to the ModifyTable,
-- for an UPDATE and a DELETE; none for a target that is not partitioned
explain (verbose, costs off)
update opj t set a = 25 from opj t2
 where t.k = t2.k and t.c = -t2.c and t.a < 10 and t2.a >= 10;
explain (verbose, costs off)
update opj t set k = t.k + 2 from opj t2
 where t.k = t2.k and t.c = -t2.c and t.a < 10 and t2.a >= 10;
explain (verbose, costs off)
delete from opj t using opj_other o where t.k = o.k and t.a < 10;
explain (verbose, costs off)
update opj_other set a = a + 1;

reset optimizer;
drop table opj, opj_other;

-- WHPG: the same on leaves whose column layout differs
-- from the root: an attached leaf and an attached DEFAULT partition, each
-- with its own column order and a dropped column, so the source leaf's
-- tuples need converting.  opl_heap is all heap; opl_ao has heap range
-- leaves, an AO column leaf and an AO row default.  The c < 0 rows are the
-- targets, one per leaf (default included); each pairs with the filler row
-- whose c is its negation.
create table opl_heap (k int, a int, c int) distributed by (k)
  partition by range (a) (start (0) end (20) every (10));
create table opl_heap_x (c int, junk int, a int, k int) distributed by (k);
alter table opl_heap_x drop column junk;
alter table opl_heap attach partition opl_heap_x for values from (20) to (30);
create table opl_heap_def (a int, junk text, k int, c int) distributed by (k);
alter table opl_heap_def drop column junk;
alter table opl_heap attach partition opl_heap_def default;

create table opl_ao (k int, a int, c int) distributed by (k)
  partition by range (a) (start (0) end (20) every (10));
create table opl_ao_x (c int, junk int, a int, k int)
  with (appendonly = true, orientation = column) distributed by (k);
alter table opl_ao_x drop column junk;
alter table opl_ao attach partition opl_ao_x for values from (20) to (30);
create table opl_ao_def (a int, junk text, k int, c int)
  with (appendonly = true) distributed by (k);
alter table opl_ao_def drop column junk;
alter table opl_ao attach partition opl_ao_def default;

insert into opl_heap values (2, 25, -1), (1, 26, -2), (2, 45, -3), (1, 46, -4);
insert into opl_heap select g % 2 + 1, g % 20, g from generate_series(1, 2000) g;
insert into opl_ao select * from opl_heap;
analyze opl_heap;
analyze opl_ao;
create table opl_other (k int, a int, c int) distributed by (k);
insert into opl_other select g % 2 + 1, g, g from generate_series(1, 2000) g;
analyze opl_other;

set optimizer = on;
-- self-join DELETE: only the targets go
explain (costs off)
delete from opl_heap t using opl_heap t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
begin;
delete from opl_heap t using opl_heap t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
select 'heap/self_join/delete' as scenario,
       (select count(*) from opl_heap where c < 0) as targets_left,
       (select count(*) from opl_heap) as rows_left;
rollback;

-- DELETE ... USING another table: the other table must be untouched
explain (costs off)
delete from opl_heap t using opl_other o where t.k = o.k and t.a >= 20;
begin;
delete from opl_heap t using opl_other o where t.k = o.k and t.a >= 20;
select 'heap/other_table/delete' as scenario,
       (select count(*) from opl_heap where c < 0) as targets_left,
       (select count(*) from opl_heap) as rows_left,
       (select count(*) from opl_other) as other_rows;
rollback;

-- self-join in-place UPDATE
explain (costs off)
update opl_heap t set c = t.c - 100 from opl_heap t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
begin;
update opl_heap t set c = t.c - 100 from opl_heap t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
select 'heap/self_join/update' as scenario,
       (select string_agg(tableoid::regclass || ':' || a || ':' || c, ','
                          order by c)
          from opl_heap where c < 0) as targets,
       (select count(*) from opl_heap) as rows_left;
rollback;

-- self-join split UPDATE: the attached leaf's targets move to the default
-- partition and the default's to the attached leaf
explain (costs off)
update opl_heap t set a = case when t.a < 30 then t.a + 20 else t.a - 20 end
  from opl_heap t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
begin;
update opl_heap t set a = case when t.a < 30 then t.a + 20 else t.a - 20 end
  from opl_heap t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
select 'heap/self_join/split_update' as scenario,
       (select string_agg(tableoid::regclass || ':' || a || ':' || c, ','
                          order by c)
          from opl_heap where c < 0) as targets,
       (select count(*) from opl_heap) as rows_left;
rollback;

-- self-join split UPDATE of the distribution key
explain (costs off)
update opl_heap t set k = t.k + 2 from opl_heap t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
begin;
update opl_heap t set k = t.k + 2 from opl_heap t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
select 'heap/self_join/split_update_distkey' as scenario,
       (select string_agg(tableoid::regclass || ':' || k || ':' || c, ','
                          order by c)
          from opl_heap where c < 0) as targets,
       (select count(*) from opl_heap) as rows_left;
rollback;

-- the same five on opl_ao
explain (costs off)
delete from opl_ao t using opl_ao t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
begin;
delete from opl_ao t using opl_ao t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
select 'ao/self_join/delete' as scenario,
       (select count(*) from opl_ao where c < 0) as targets_left,
       (select count(*) from opl_ao) as rows_left;
rollback;

explain (costs off)
delete from opl_ao t using opl_other o where t.k = o.k and t.a >= 20;
begin;
delete from opl_ao t using opl_other o where t.k = o.k and t.a >= 20;
select 'ao/other_table/delete' as scenario,
       (select count(*) from opl_ao where c < 0) as targets_left,
       (select count(*) from opl_ao) as rows_left,
       (select count(*) from opl_other) as other_rows;
rollback;

explain (costs off)
update opl_ao t set c = t.c - 100 from opl_ao t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
begin;
update opl_ao t set c = t.c - 100 from opl_ao t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
select 'ao/self_join/update' as scenario,
       (select string_agg(tableoid::regclass || ':' || a || ':' || c, ','
                          order by c)
          from opl_ao where c < 0) as targets,
       (select count(*) from opl_ao) as rows_left;
rollback;

explain (costs off)
update opl_ao t set a = case when t.a < 30 then t.a + 20 else t.a - 20 end
  from opl_ao t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
begin;
update opl_ao t set a = case when t.a < 30 then t.a + 20 else t.a - 20 end
  from opl_ao t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
select 'ao/self_join/split_update' as scenario,
       (select string_agg(tableoid::regclass || ':' || a || ':' || c, ','
                          order by c)
          from opl_ao where c < 0) as targets,
       (select count(*) from opl_ao) as rows_left;
rollback;

explain (costs off)
update opl_ao t set k = t.k + 2 from opl_ao t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
begin;
update opl_ao t set k = t.k + 2 from opl_ao t2
 where t.k = t2.k and t.c = -t2.c and t.a >= 20;
select 'ao/self_join/split_update_distkey' as scenario,
       (select string_agg(tableoid::regclass || ':' || k || ':' || c, ','
                          order by c)
          from opl_ao where c < 0) as targets,
       (select count(*) from opl_ao) as rows_left;
rollback;

reset optimizer;
drop table opl_heap, opl_ao, opl_other;

-- WHPG: a split UPDATE (GPORCA moves a row to another leaf as
-- a DELETE and an INSERT) whose join matches a target row more than once.
-- The first match's DELETE half deletes the row; the later ones find it
-- already deleted by this command, and their INSERT halves must be dropped
-- too, so that the row moves once, as under the Postgres planner.  This
-- used to fail with "multiple updates to a row by the same query is not
-- allowed".  Rows (1,1,1) and (1,11,101) are on the same segment and the
-- first rows of their leaves, so they have the same ctid, and a dropped
-- INSERT half must be matched to its DELETE half by leaf as well as ctid.
-- Only a plan that does not bring each row's halves back to back, the
-- DMLAction Sort of opm_u below, holds both rows' skips at once.
create table opm (k int, a int, c int) distributed by (k)
  partition by range (a) (start (0) end (40) every (10));
insert into opm values (1, 1, 1), (2, 2, 2), (3, 3, 3), (4, 4, 4),
                       (1, 11, 101), (2, 12, 102);
create table opm_s (k int, c int) distributed by (k);
insert into opm_s values (1, 1), (1, 1), (2, 2), (2, 2), (2, 2), (3, 3),
                         (1, 101), (2, 102), (2, 102);
analyze opm;
analyze opm_s;
create table opm_ao (like opm) with (appendonly = true) distributed by (k)
  partition by range (a) (start (0) end (40) every (10));
insert into opm_ao select * from opm;
create table opm_co (like opm) with (appendonly = true, orientation = column)
  distributed by (k)
  partition by range (a) (start (0) end (40) every (10));
insert into opm_co select * from opm;

set optimizer = on;
-- joined on the distribution key: no Motion between Split and Update
explain (costs off)
update opm t set a = t.a + 20 from opm_s s where t.k = s.k and t.c = s.c;
begin;
update opm t set a = t.a + 20 from opm_s s where t.k = s.k and t.c = s.c;
\echo :ROW_COUNT
select tableoid::regclass, * from opm order by k, a;
rollback;

-- joined on another column: both halves pass a Redistribute Motion on the
-- distribution key, which the UPDATE leaves alone
explain (costs off)
update opm t set a = t.a + 20 from opm_s s where t.c = s.c;
begin;
update opm t set a = t.a + 20 from opm_s s where t.c = s.c;
\echo :ROW_COUNT
select tableoid::regclass, * from opm order by k, a;
rollback;

-- the new version stays in the row's leaf
explain (costs off)
update opm t set a = t.a + 1 from opm_s s where t.c = s.c;
begin;
update opm t set a = t.a + 1 from opm_s s where t.c = s.c;
\echo :ROW_COUNT
select tableoid::regclass, * from opm order by k, a;
rollback;

-- the matches of a row give it different new values, in different leaves:
-- one version of each row, with the value of one of its matches
create table opm_x (c int, x int) distributed by (c);
insert into opm_x values (1, 5), (1, 15), (1, 25), (2, 32), (2, 2),
                         (101, 31), (101, 1);
analyze opm_x;
explain (costs off)
update opm t set a = x.x from opm_x x where t.c = x.c;
begin;
update opm t set a = x.x from opm_x x where t.c = x.c;
\echo :ROW_COUNT
select t.k, t.c, count(*) as versions,
       bool_and(t.a in (select x.x from opm_x x where x.c = t.c))
         as from_a_match
from opm t where t.c in (select c from opm_x)
group by t.k, t.c order by t.k, t.c;
rollback;

-- the target is broadcast to a join with each segment's matches: the
-- halves of a row's matches come from all segments
create table opm_b (k int, a int, c int) distributed by (k)
  partition by range (a) (start (0) end (40) every (10));
insert into opm_b select i, i % 10, i from generate_series(1, 9) i;
create table opm_bs (k int, c int) distributed by (k);
insert into opm_bs select i, i % 6 + 1 from generate_series(1, 600) i;
analyze opm_b;
analyze opm_bs;
explain (costs off)
update opm_b t set a = t.a + 20 from opm_bs s where t.c between s.c and s.c;
begin;
update opm_b t set a = t.a + 20 from opm_bs s where t.c between s.c and s.c;
\echo :ROW_COUNT
select tableoid::regclass, * from opm_b order by k, a;
rollback;

-- a DEFAULT partition, moved into and out of
create table opm_d (k int, a int, c int) distributed by (k)
  partition by range (a) (start (0) end (20) every (10), default partition dflt);
insert into opm_d select * from opm;
analyze opm_d;
explain (costs off)
update opm_d t set a = t.a + 20 from opm_s s where t.c = s.c;
begin;
update opm_d t set a = t.a + 20 from opm_s s where t.c = s.c;
\echo :ROW_COUNT
select tableoid::regclass, * from opm_d order by k, a;
update opm_d t set a = t.a - 20 from opm_s s where t.c = s.c;
\echo :ROW_COUNT
select tableoid::regclass, * from opm_d order by k, a;
rollback;

-- a unique index on the target: GPORCA sorts the halves by DMLAction,
-- every DELETE half first, across the Motion or with none
create table opm_u (k int, a int, c int, primary key (k, a)) distributed by (k)
  partition by range (a) (start (0) end (40) every (10));
insert into opm_u select * from opm;
analyze opm_u;
explain (costs off)
update opm_u t set a = t.a + 20 from opm_s s where t.c = s.c;
begin;
update opm_u t set a = t.a + 20 from opm_s s where t.c = s.c;
\echo :ROW_COUNT
select tableoid::regclass, * from opm_u order by k, a;
rollback;
set optimizer_enable_indexscan = off;
set optimizer_enable_dynamicindexscan = off;
explain (costs off)
update opm_u t set a = t.a + 20 from opm_s s where t.k = s.k and t.c = s.c;
begin;
update opm_u t set a = t.a + 20 from opm_s s where t.k = s.k and t.c = s.c;
\echo :ROW_COUNT
select tableoid::regclass, * from opm_u order by k, a;
rollback;
reset optimizer_enable_indexscan;
reset optimizer_enable_dynamicindexscan;

-- a composite distribution key the UPDATE leaves alone
create table opm_kc (k int, a int, c int) distributed by (k, c)
  partition by range (a) (start (0) end (40) every (10));
insert into opm_kc select * from opm;
analyze opm_kc;
explain (costs off)
update opm_kc t set a = t.a + 20 from opm_s s where t.c = s.c;
begin;
update opm_kc t set a = t.a + 20 from opm_s s where t.c = s.c;
\echo :ROW_COUNT
select tableoid::regclass, * from opm_kc order by k, a;
rollback;

-- a randomly distributed target: an Explicit Redistribute Motion sends
-- both halves to the segment the row's gp_segment_id names, which the
-- SplitUpdate copies into the INSERT half.  The new version stays on the
-- row's segment.
create table opm_rd (k int, a int, c int) distributed randomly
  partition by range (a) (start (0) end (40) every (10));
insert into opm_rd select * from opm;
analyze opm_rd;
create table opm_rd_seg as select k, a, gp_segment_id as seg from opm_rd
  distributed by (k);
explain (costs off)
update opm_rd t set a = t.a + 20 from opm_s s where t.c = s.c;
begin;
update opm_rd t set a = t.a + 20 from opm_s s where t.c = s.c;
\echo :ROW_COUNT
select t.tableoid::regclass, t.*, t.gp_segment_id = r.seg as same_segment
from opm_rd t join opm_rd_seg r on t.k = r.k and t.a % 20 = r.a
order by k, a;
rollback;

-- append-optimized leaves
explain (costs off)
update opm_ao t set a = t.a + 20 from opm_s s where t.c = s.c;
begin;
update opm_ao t set a = t.a + 20 from opm_s s where t.c = s.c;
\echo :ROW_COUNT
select tableoid::regclass, * from opm_ao order by k, a;
rollback;
explain (costs off)
update opm_co t set a = t.a + 20 from opm_s s where t.c = s.c;
begin;
update opm_co t set a = t.a + 20 from opm_s s where t.c = s.c;
\echo :ROW_COUNT
select tableoid::regclass, * from opm_co order by k, a;
rollback;

-- an UPDATE of the distribution key sends the INSERT half elsewhere: still
-- an error, as under the Postgres planner, also when it changes one column
-- of two
explain (costs off)
update opm t set k = t.k + 10, a = t.a + 20 from opm_s s where t.c = s.c;
update opm t set k = t.k + 10, a = t.a + 20 from opm_s s where t.c = s.c;
explain (costs off)
update opm_kc t set c = t.c + 1, a = t.a + 20 from opm_s s where t.c = s.c;
update opm_kc t set c = t.c + 1, a = t.a + 20 from opm_s s where t.c = s.c;
set optimizer = off;
update opm t set k = t.k + 10, a = t.a + 20 from opm_s s where t.c = s.c;

-- the Postgres planner moves each row once too
explain (costs off)
update opm t set a = t.a + 20 from opm_s s where t.c = s.c;
begin;
update opm t set a = t.a + 20 from opm_s s where t.c = s.c;
\echo :ROW_COUNT
select tableoid::regclass, * from opm order by k, a;
rollback;

reset optimizer;
drop table opm, opm_s, opm_ao, opm_co, opm_x, opm_b, opm_bs, opm_d, opm_u,
  opm_kc, opm_rd, opm_rd_seg;

-- the leaf each row is routed to, by its partition key, is the leaf its
-- tableoid column names, also for a leaf of another column layout and for
-- the default partition
create table opm_l (a int, b int, c int) distributed by (c)
  partition by range (b);
create table opm_l1 partition of opm_l for values from (0) to (10);
create table opm_l2 (x int, a int, b int, c int) distributed by (c);
alter table opm_l2 drop column x;
alter table opm_l attach partition opm_l2 for values from (10) to (20);
create table opm_ld partition of opm_l default;
insert into opm_l select i, i % 30, i % 5 from generate_series(1, 60) i;
create table opm_ls (c int) distributed by (c);
insert into opm_ls select i % 5 from generate_series(1, 15) i;
analyze opm_l;
analyze opm_ls;
set optimizer = on;
explain (costs off)
update opm_l t set b = t.b + 10 from opm_ls s where t.c = s.c;
update opm_l t set b = t.b + 10 from opm_ls s where t.c = s.c;
select tableoid::regclass, count(*), sum(a), sum(b) from opm_l
  group by 1 order by 1;
reset optimizer;
drop table opm_l, opm_ls;

-- a later match of a row gives it a partition key no partition accepts: its
-- dropped INSERT half is not routed, so the row moves once, with the value
-- of its first match, as under the Postgres planner.  A Nested Loop meets
-- the matches in opm_rs's order.
create table opm_r (k int, a int, c int) distributed by (k)
  partition by range (a) (start (0) end (40) every (10));
insert into opm_r values (1, 5, 1);
create table opm_rs (k int, c int, newa int) distributed by (k);
insert into opm_rs values (1, 1, 25), (1, 1, 99);
analyze opm_r;
analyze opm_rs;
set optimizer = on;
set optimizer_enable_hashjoin = off;
explain (costs off)
update opm_r t set a = s.newa from opm_rs s where t.k = s.k and t.c = s.c;
begin;
update opm_r t set a = s.newa from opm_rs s where t.k = s.k and t.c = s.c;
\echo :ROW_COUNT
select tableoid::regclass, * from opm_r;
rollback;
reset optimizer_enable_hashjoin;
set optimizer = off;
set enable_hashjoin = off;
set enable_mergejoin = off;
begin;
update opm_r t set a = s.newa from opm_rs s where t.k = s.k and t.c = s.c;
\echo :ROW_COUNT
select tableoid::regclass, * from opm_r;
rollback;
reset enable_hashjoin;
reset enable_mergejoin;
reset optimizer;
drop table opm_r, opm_rs;

-- WHPG: AO and AOCO targets read by a Dynamic Bitmap Heap Scan.  The junk
-- tableoid column must name the source leaf on this path too (the AO
-- access methods used to leave it 0, which failed every such split UPDATE
-- with "split update row of relation 0 was routed to relation ..."), with
-- and without duplicate matches.  The same UPDATEs under the Postgres
-- planner follow for comparison.
create table opm_aoi (k int, a int, c int) with (appendonly = true)
  distributed by (k)
  partition by range (a) (start (0) end (40) every (10));
create table opm_coi (k int, a int, c int)
  with (appendonly = true, orientation = column)
  distributed by (k)
  partition by range (a) (start (0) end (40) every (10));
create index on opm_aoi (c);
create index on opm_coi (c);
insert into opm_aoi select g, g % 40, g % 700 from generate_series(1, 7000) g;
insert into opm_coi select * from opm_aoi;
create table opm_is (c int) distributed by (c);
insert into opm_is values (5), (5);
analyze opm_aoi;
analyze opm_coi;
analyze opm_is;

set optimizer = on;
set optimizer_enable_dynamictablescan = off;
explain (costs off)
update opm_aoi set a = a + 10 where c = 5 and a < 30;
begin;
update opm_aoi set a = a + 10 where c = 5 and a < 30;
\echo :ROW_COUNT
select tableoid::regclass, a, count(*) from opm_aoi where c = 5
 group by 1, 2 order by 1, 2;
rollback;
begin;
update opm_coi set a = a + 10 where c = 5 and a < 30;
\echo :ROW_COUNT
select tableoid::regclass, a, count(*) from opm_coi where c = 5
 group by 1, 2 order by 1, 2;
rollback;
explain (costs off)
update opm_aoi t set a = t.a + 10 from opm_is s where t.c = s.c and t.a < 30;
begin;
update opm_aoi t set a = t.a + 10 from opm_is s where t.c = s.c and t.a < 30;
\echo :ROW_COUNT
select tableoid::regclass, a, count(*) from opm_aoi where c = 5
 group by 1, 2 order by 1, 2;
rollback;
begin;
update opm_coi t set a = t.a + 10 from opm_is s where t.c = s.c and t.a < 30;
\echo :ROW_COUNT
select tableoid::regclass, a, count(*) from opm_coi where c = 5
 group by 1, 2 order by 1, 2;
rollback;
reset optimizer_enable_dynamictablescan;
set optimizer = off;
set enable_seqscan = off;
begin;
update opm_aoi t set a = t.a + 10 from opm_is s where t.c = s.c and t.a < 30;
\echo :ROW_COUNT
select tableoid::regclass, a, count(*) from opm_aoi where c = 5
 group by 1, 2 order by 1, 2;
rollback;
reset enable_seqscan;
reset optimizer;
drop table opm_aoi, opm_coi, opm_is;
