--
-- WHPG: the tableoid system column of rows fetched from append-optimized
-- tables by an index scan, a bitmap heap scan or a sample scan.  The AO and
-- AOCO access methods used to leave the slot's table OID unset on these
-- paths, so tableoid read 0; GPORCA's partitioned UPDATE takes the source
-- leaf of each row from it.
--
set optimizer = off;

create table aot_row (k int, a int, c int) with (appendonly = true)
  distributed by (k)
  partition by range (a) (start (0) end (20) every (10));
create table aot_col (k int, a int, c int)
  with (appendonly = true, orientation = column)
  distributed by (k)
  partition by range (a) (start (0) end (20) every (10));
create index on aot_row (c);
create index on aot_col (c);
insert into aot_row select g, g % 20, g % 100 from generate_series(1, 2000) g;
insert into aot_col select * from aot_row;
analyze aot_row;
analyze aot_col;

set enable_seqscan = off;

-- index scan
set enable_bitmapscan = off;
explain (costs off) select tableoid::regclass, count(*) from aot_row where c in (5, 15) group by 1;
select tableoid::regclass, count(*) from aot_row where c in (5, 15) group by 1 order by 1;
select tableoid::regclass, count(*) from aot_col where c in (5, 15) group by 1 order by 1;
reset enable_bitmapscan;

-- bitmap heap scan
set enable_indexscan = off;
explain (costs off) select tableoid::regclass, count(*) from aot_row where c in (5, 15) group by 1;
select tableoid::regclass, count(*) from aot_row where c in (5, 15) group by 1 order by 1;
select tableoid::regclass, count(*) from aot_col where c in (5, 15) group by 1 order by 1;
reset enable_indexscan;

reset enable_seqscan;

-- sample scan: every sampled row names its own table
select count(*) > 0 as sampled,
       count(*) filter (where tableoid <> 'aot_row_1_prt_1'::regclass) as wrong
  from aot_row_1_prt_1 tablesample system (50) repeatable (1);
select count(*) > 0 as sampled,
       count(*) filter (where tableoid <> 'aot_col_1_prt_1'::regclass) as wrong
  from aot_col_1_prt_1 tablesample bernoulli (50) repeatable (1);

reset optimizer;
drop table aot_row, aot_col;
