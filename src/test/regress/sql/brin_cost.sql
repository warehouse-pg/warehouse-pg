--
-- Plan choice for BRIN indexes.
--
-- A BRIN scan reads whole block ranges, so what it costs depends on how many
-- ranges the matching rows are spread over.  GPORCA estimates that from the
-- index's pages_per_range and from the correlation between the column and the
-- physical row order, as the planner does: an ordered column gets the index,
-- an unordered one does not, and a nested loop does not probe the index once
-- per outer row when each probe would read the whole table.
--
create schema brin_cost;
set search_path = brin_cost;

-- heap, column in physical order and the same values in random order
create table brin_cost_heap (id int, ordered int, shuffled int, pad text) distributed by (id);
insert into brin_cost_heap
  select g, g, (hashint4(g) & 2147483647) % 100000, 'x' from generate_series(1, 100000) g;
create index brin_cost_heap_ordered on brin_cost_heap using brin (ordered) with (pages_per_range = 1);
create index brin_cost_heap_shuffled on brin_cost_heap using brin (shuffled) with (pages_per_range = 1);
-- The whole table is sampled, so that the correlation of the shuffled column
-- is the same on every run: with a 30000-row sample it comes out high enough
-- now and then for a scan of the index to look cheaper.
set default_statistics_target = 400;
analyze brin_cost_heap;
reset default_statistics_target;

explain (costs off)
select count(pad) from brin_cost_heap where ordered >= 5000 and ordered < 6000;
select count(pad) from brin_cost_heap where ordered >= 5000 and ordered < 6000;
explain (costs off)
select count(pad) from brin_cost_heap where ordered = 5000;
select count(pad) from brin_cost_heap where ordered = 5000;
explain (costs off)
select count(pad) from brin_cost_heap where shuffled >= 5000 and shuffled < 6000;
select count(pad) from brin_cost_heap where shuffled >= 5000 and shuffled < 6000;
explain (costs off)
select count(pad) from brin_cost_heap where shuffled = 5000;
select count(pad) from brin_cost_heap where shuffled = 5000;

-- conditions on other columns: they are a filter above either scan and are
-- charged on the rows the scan reads, so they do not tip the choice. The
-- scan of the shuffled column's index reads the whole table and stays the
-- more expensive one; the ordered column keeps its index.
explain (costs off)
select count(*) from brin_cost_heap where shuffled = 5000 and id > 0 and pad = 'x';
select count(*) from brin_cost_heap where shuffled = 5000 and id > 0 and pad = 'x';
explain (costs off)
select count(*) from brin_cost_heap where ordered = 5000 and id > 0 and pad = 'x';
select count(*) from brin_cost_heap where ordered = 5000 and id > 0 and pad = 'x';

-- two ranges combined with OR: the scan visits the ranges of both probes,
-- so the ordered column still gets the index and the shuffled one does not
explain (costs off)
select count(pad) from brin_cost_heap
 where ordered between 5000 and 5999 or ordered between 50000 and 50999;
select count(pad) from brin_cost_heap
 where ordered between 5000 and 5999 or ordered between 50000 and 50999;
explain (costs off)
select count(pad) from brin_cost_heap
 where shuffled between 5000 and 5999 or shuffled between 50000 and 50999;
select count(pad) from brin_cost_heap
 where shuffled between 5000 and 5999 or shuffled between 50000 and 50999;

-- both columns in one condition: a BitmapOr visits the ranges of each of its
-- children, so the shuffled column makes the OR as costly as reading the
-- table; a BitmapAnd visits only the ranges all of its children mark, so the
-- ordered column keeps the AND cheap
explain (costs off)
select count(pad) from brin_cost_heap
 where ordered between 5000 and 5999 or shuffled between 5000 and 5999;
select count(pad) from brin_cost_heap
 where ordered between 5000 and 5999 or shuffled between 5000 and 5999;
explain (costs off)
select count(pad) from brin_cost_heap
 where ordered between 5000 and 5999 and shuffled between 0 and 90000;
select count(pad) from brin_cost_heap
 where ordered between 5000 and 5999 and shuffled between 0 and 90000;

-- a few outer rows joined to the indexed column
create table brin_cost_keys (k int) distributed by (k);
insert into brin_cost_keys select g * 9000 from generate_series(1, 10) g;
analyze brin_cost_keys;
explain (costs off)
select count(pad) from brin_cost_keys, brin_cost_heap where shuffled = k;
select count(pad) from brin_cost_keys, brin_cost_heap where shuffled = k;

-- append-optimized, row oriented: a block range is a logical block of 32768
-- rows, so the table needs several of them on each segment
create table brin_cost_ao (id int, ordered int, pad text)
  with (appendonly = true, orientation = row) distributed by (id);
insert into brin_cost_ao select g, g, 'x' from generate_series(1, 600000) g;
create index brin_cost_ao_ordered on brin_cost_ao using brin (ordered);
analyze brin_cost_ao;
explain (costs off)
select count(pad) from brin_cost_ao where ordered >= 5000 and ordered < 6000;
select count(pad) from brin_cost_ao where ordered >= 5000 and ordered < 6000;

-- partitioned: the correlation is taken from the leaves, and the leaf that
-- holds a single row has none
create table brin_cost_part (id int, ordered int, pad text) distributed by (id)
  partition by range (ordered) (start (1) end (100001) every (25000), default partition extra);
insert into brin_cost_part select g, g, 'x' from generate_series(1, 100000) g;
insert into brin_cost_part values (0, 200000, 'x');
create index brin_cost_part_ordered on brin_cost_part using brin (ordered) with (pages_per_range = 1);
analyze brin_cost_part;
explain (costs off)
select count(pad) from brin_cost_part where ordered >= 5000 and ordered < 6000;
select count(pad) from brin_cost_part where ordered >= 5000 and ordered < 6000;

-- the leaves count by their rows: 60 rows in random order in the default
-- partition do not hide the order of the 100000 rows in the other leaves
create table brin_cost_part_stray (id int, ordered int, pad text) distributed by (id)
  partition by range (ordered) (start (1) end (100001) every (25000), default partition extra);
insert into brin_cost_part_stray select g, g, 'x' from generate_series(1, 100000) g;
insert into brin_cost_part_stray
  select g, 200000 + (hashint4(g) & 2147483647) % 100000, 'x' from generate_series(1, 60) g;
create index brin_cost_part_stray_ordered on brin_cost_part_stray using brin (ordered) with (pages_per_range = 1);
analyze brin_cost_part_stray;
select c.relname, c.reltuples, abs(s.correlation) > 0.9 as ordered
  from pg_class c join pg_stats s on s.schemaname = 'brin_cost' and s.tablename = c.relname and s.attname = 'ordered'
 where c.relname like 'brin_cost_part_stray_1_prt%' order by 1;
explain (costs off)
select count(pad) from brin_cost_part_stray where ordered >= 5000 and ordered < 6000;
select count(pad) from brin_cost_part_stray where ordered >= 5000 and ordered < 6000;

-- a replicated table: every segment holds all the rows, so an index scan
-- that reads every range reads as many rows as a scan of the table does
create table brin_cost_rep (id int, ordered int, shuffled int, pad text) distributed replicated;
insert into brin_cost_rep
  select g, g, (hashint4(g) & 2147483647) % 100000, 'x' from generate_series(1, 100000) g;
create index brin_cost_rep_ordered on brin_cost_rep using brin (ordered) with (pages_per_range = 1);
create index brin_cost_rep_shuffled on brin_cost_rep using brin (shuffled) with (pages_per_range = 1);
set default_statistics_target = 400;
analyze brin_cost_rep;
reset default_statistics_target;
explain (costs off)
select count(pad) from brin_cost_rep where ordered >= 5000 and ordered < 6000;
select count(pad) from brin_cost_rep where ordered >= 5000 and ordered < 6000;
explain (costs off)
select count(pad) from brin_cost_rep where shuffled >= 5000 and shuffled < 6000;
select count(pad) from brin_cost_rep where shuffled >= 5000 and shuffled < 6000;

-- a root declared without a storage clause over an append-optimized leaf,
-- and an index that does not set pages_per_range: the range size is the
-- default of the leaf's storage, one logical block
create table brin_cost_part_ao (id int, ordered int, pad text) distributed by (id)
  partition by range (ordered);
create table brin_cost_part_ao_1 partition of brin_cost_part_ao
  for values from (1) to (600001) using ao_row;
insert into brin_cost_part_ao select g, g, 'x' from generate_series(1, 600000) g;
create index brin_cost_part_ao_ordered on brin_cost_part_ao using brin (ordered);
analyze brin_cost_part_ao;
explain (costs off)
select count(pad) from brin_cost_part_ao where ordered >= 5000 and ordered < 6000;
select count(pad) from brin_cost_part_ao where ordered >= 5000 and ordered < 6000;

reset search_path;
drop schema brin_cost cascade;
