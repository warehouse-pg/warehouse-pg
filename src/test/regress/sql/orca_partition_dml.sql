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
