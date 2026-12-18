-- GPORCA Dynamic scans over range-partitioned tables whose leaves do
-- not all share the parent's physical column order.
--
-- GPORCA translates each leaf's partition constraint onto the root table's
-- columns when it performs static partition elimination. The constraint
-- numbers the leaf's columns by their position among the leaf's non-dropped
-- columns, so the translation must pair a root column with the same-named
-- leaf column's own position, never with the root's position. With a
-- positional mapping, a leaf whose partition key sits at a different
-- ordinal than in the root had its constraint rewritten onto whichever root
-- column sits at that ordinal: in t_part the pk=1 leaf's "pk" constraint
-- landed on the root's "k", so a predicate on the non-partition-key column
-- k pruned that leaf ("3 (out of 4)") and lost its rows. In t_mix the
-- reordered leaf's "pk" sits where the root has the text column "s", so
-- the layout guards the by-name contract across differently typed columns
-- as well.
--
-- The heap leaf and the dropped-column leaf of t_part share the root's
-- column order and only broaden the coverage. optimizer_trace_fallback
-- makes a fallback visible, so the absence of a NOTICE proves GPORCA
-- planned each query.
create schema dsq_het;
set search_path = dsq_het;
set optimizer = on;
set optimizer_trace_fallback = on;

create table t_part (id int, pk int, k int, s text)
  using ao_column distributed by (id) partition by range (pk);
create table t_part_p0 partition of t_part for values from (0) to (1);
-- reordered leaf: parent is (id, pk, k, s), this leaf is (s, k, pk, id);
-- pk sits where the root has k (same type)
create table t_part_p1 (s text, k int, pk int, id int)
  using ao_column distributed by (id);
alter table t_part attach partition t_part_p1 for values from (1) to (2);
-- heap leaf (different access method)
create table t_part_p2 (id int, pk int, k int, s text) distributed by (id);
alter table t_part attach partition t_part_p2 for values from (2) to (3);
-- leaf with a dropped column (attno gap)
create table t_part_p3 (id int, pk int, gone int, k int, s text)
  using ao_column distributed by (id);
alter table t_part_p3 drop column gone;
alter table t_part attach partition t_part_p3 for values from (3) to (4);

insert into t_part select i, i % 4, i, 'p' || i from generate_series(1, 4000) i;
analyze t_part;

-- k is NOT the partition key, so every partition must be scanned; the pk=1
-- (reordered) leaf must not be pruned.
explain (costs off) select pk, count(*) from t_part where k = 1733 group by pk;

-- predicate on k lands only in the pk=1 leaf; it must return that row.
select pk, count(*) from t_part where k = 1733 group by pk order by pk;

-- range on k that spans all four leaves: every pk must appear.
select pk, count(*) from t_part where k between 100 and 199 group by pk order by pk;

-- full row from the reordered leaf, values in the right columns.
select id, pk, k, s from t_part where id = 1733;

-- reordered leaf whose pk sits where the root has the text column s
create table t_mix (id int, pk int, s text)
  using ao_column distributed by (id) partition by range (pk);
create table t_mix_p0 partition of t_mix for values from (0) to (1);
create table t_mix_p1 (id int, s text, pk int)
  using ao_column distributed by (id);
alter table t_mix attach partition t_mix_p1 for values from (1) to (2);
insert into t_mix select i, i % 2, 'm' || i from generate_series(1, 100) i;
analyze t_mix;

-- s is not the partition key, so both leaves are scanned, and GPORCA must
-- plan it (no fallback NOTICE).
explain (costs off) select pk, count(*) from t_mix where s = 'm7' group by pk;
select pk, count(*) from t_mix where s like 'm1%' group by pk order by pk;
select id, pk, s from t_mix where id = 7;

-- The same mapping feeds every Dynamic scan type and the scans below UPDATE
-- and DELETE, so cover those too: a heap table with a reordered leaf (pk
-- sits where the root has k), a btree and a bitmap index on k.
create table t_idx (id int, pk int, k int, s text)
  distributed by (id) partition by range (pk);
create table t_idx_p0 partition of t_idx for values from (0) to (1);
create table t_idx_p1 (s text, k int, pk int, id int) distributed by (id);
alter table t_idx attach partition t_idx_p1 for values from (1) to (2);
create table t_idx_p2 partition of t_idx for values from (2) to (3);
insert into t_idx select i, i % 3, i, 'v' || i from generate_series(1, 3000) i;
create index t_idx_k on t_idx (k);
create index t_idx_k_bm on t_idx using bitmap (k);
vacuum analyze t_idx;

-- Dynamic Index Scan: all three partitions, the row is in the reordered leaf
set optimizer_enable_dynamictablescan = off;
set optimizer_enable_dynamicbitmapscan = off;
set optimizer_enable_dynamicindexonlyscan = off;
explain (costs off) select pk, count(*) from t_idx where k = 1735 group by pk;
select pk, count(*) from t_idx where k = 1735 group by pk order by pk;
reset optimizer_enable_dynamictablescan;
reset optimizer_enable_dynamicbitmapscan;
reset optimizer_enable_dynamicindexonlyscan;

-- Dynamic Bitmap Heap Scan
set optimizer_enable_dynamictablescan = off;
set optimizer_enable_dynamicindexscan = off;
set optimizer_enable_dynamicindexonlyscan = off;
explain (costs off) select pk, count(*) from t_idx where k = 1735 group by pk;
select pk, count(*) from t_idx where k = 1735 group by pk order by pk;
reset optimizer_enable_dynamictablescan;
reset optimizer_enable_dynamicindexscan;
reset optimizer_enable_dynamicindexonlyscan;

-- UPDATE and DELETE by the non-key column must reach the reordered leaf
begin;
update t_idx set s = s || '_u' where k = 1735;
select id, pk, k, s from t_idx where id = 1735;
rollback;
begin;
delete from t_idx where k between 1000 and 1011;
-- four of the twelve rows are in each leaf
select pk, count(*) from t_idx group by pk order by pk;
rollback;

-- Dynamic Index Only Scan over a covering index, with an append-optimized
-- reordered leaf
create table t_ios (id int, pk int, k int)
  distributed by (id) partition by range (pk);
create table t_ios_p0 partition of t_ios for values from (0) to (1);
create table t_ios_p1 (k int, id int, pk int)
  with (appendonly=true) distributed by (id);
alter table t_ios attach partition t_ios_p1 for values from (1) to (2);
create table t_ios_p2 partition of t_ios for values from (2) to (3)
  with (appendonly=true);
insert into t_ios select i, i % 3, i from generate_series(1, 3000) i;
create index t_ios_k_pk on t_ios (k, pk);
vacuum analyze t_ios;
set optimizer_enable_dynamictablescan = off;
set optimizer_enable_dynamicindexscan = off;
set optimizer_enable_dynamicbitmapscan = off;
explain (costs off) select k, pk from t_ios where k = 1735;
select k, pk from t_ios where k = 1735;
reset optimizer_enable_dynamictablescan;
reset optimizer_enable_dynamicindexscan;
reset optimizer_enable_dynamicbitmapscan;

-- A dynamic scan on the inner side of a nested loop is rescanned for every
-- outer row and goes through its partitions again each time. The scan it
-- builds for a partition is freed when it leaves the partition, so the
-- executor memory of a segment must not grow with the number of rescans:
-- ten times the outer rows may cost a few megabytes, not tens of them.
create table t_rescan_outer (a int, b int) distributed by (a);
insert into t_rescan_outer select i, i from generate_series(1, 2000) i;
create table t_rescan (id int, k int, pk int)
  distributed by (id) partition by range (pk);
create table t_rescan_p0 partition of t_rescan for values from (0) to (1);
create table t_rescan_p1 partition of t_rescan for values from (1) to (2);
create table t_rescan_p2 partition of t_rescan for values from (2) to (3);
create table t_rescan_p3 partition of t_rescan for values from (3) to (4);
insert into t_rescan select i, i % 500, i % 4 from generate_series(1, 4000) i;
create index t_rescan_k on t_rescan using bitmap (k);
analyze t_rescan_outer;
analyze t_rescan;

-- The largest executor memory any slice reports for a segment, in kB.
create function max_segment_executor_kb(query text) returns bigint
language plpgsql as $$
declare
  line text;
  m text[];
  kb bigint;
begin
  for line in execute 'explain (analyze, costs off, timing off) ' || query
  loop
    m := regexp_match(line, 'Executor memory: \d+K bytes avg x \d+ workers, (\d+)K bytes max');
    if m is not null then
      kb := greatest(coalesce(kb, 0), m[1]::bigint);
    end if;
  end loop;
  if kb is null then
    raise exception 'no "Executor memory" of a segment in the EXPLAIN ANALYZE output';
  end if;
  return kb;
end
$$;

\set rescan_join 'select count(*) from t_rescan_outer o join t_rescan t on t.k = o.b where o.b <= %s'
set optimizer_enable_hashjoin = off;
set optimizer_enable_mergejoin = off;

-- Dynamic Bitmap Heap Scan
set optimizer_enable_dynamictablescan = off;
explain (costs off)
select count(*) from t_rescan_outer o join t_rescan t on t.k = o.b where o.b <= 200;
select count(*) from t_rescan_outer o join t_rescan t on t.k = o.b where o.b <= 200;
select max_segment_executor_kb(format(:'rescan_join', 2000))
     - max_segment_executor_kb(format(:'rescan_join', 200)) < 10000 as bounded;
reset optimizer_enable_dynamictablescan;

-- Dynamic Seq Scan
drop index t_rescan_k;
set optimizer_enable_materialize = off;
explain (costs off)
select count(*) from t_rescan_outer o join t_rescan t on t.k = o.b where o.b <= 200;
select count(*) from t_rescan_outer o join t_rescan t on t.k = o.b where o.b <= 200;
select max_segment_executor_kb(format(:'rescan_join', 2000))
     - max_segment_executor_kb(format(:'rescan_join', 200)) < 10000 as bounded;
reset optimizer_enable_materialize;
reset optimizer_enable_hashjoin;
reset optimizer_enable_mergejoin;

reset optimizer_trace_fallback;
reset search_path;
reset optimizer;
-- start_ignore
drop schema dsq_het cascade;
-- end_ignore
