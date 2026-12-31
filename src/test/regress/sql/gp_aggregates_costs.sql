-- start_matchsubs
-- m/\(cost=.*\)/
-- s/\(cost=.*\)//
-- end_matchsubs
create table cost_agg_t1(a int, b int, c int);
insert into cost_agg_t1 select i, random() * 99999, i % 2000 from generate_series(1, 1000000) i;
create table cost_agg_t2 as select * from cost_agg_t1 with no data;
insert into cost_agg_t2 select i, random() * 99999, i % 300000 from generate_series(1, 1000000) i;
analyze cost_agg_t1;
analyze cost_agg_t2;

--
-- Test planner's decisions on aggregates when only little memory is available.
--
set statement_mem= '1800 kB';

-- There are only 2000 distinct values of 'c' in the table, which fits
-- comfortably in an in-memory hash table.
explain select avg(b) from cost_agg_t1 group by c;

-- In the other table, there are 300000 distinct values of 'c', which doesn't
-- fit in statement_mem. The planner chooses to do a single-phase agg for this.
--
-- In the single-phase plan, the aggregation is performed after redistrbuting
-- the data, which means that each node only has to process 1/(# of segments)
-- fraction of the data. That fits in memory, whereas an initial stage before
-- redistributing would not. And it would eliminate only a few rows, anyway.
explain select avg(b) from cost_agg_t2 group by c;

-- But if there are a lot more duplicate values, the two-stage plan becomes
-- cheaper again, even though it doesn't git in memory and has to spill.
insert into cost_agg_t2 select i, random() * 99999,1 from generate_series(1, 200000) i;
analyze cost_agg_t2;
-- GPORCA's partial aggregate streams instead of spilling; in half of
-- 1800 kB it holds a few thousand of the 240K groups each segment sees, so
-- GPORCA keeps one stage.
explain select avg(b) from cost_agg_t2 group by c;


drop table cost_agg_t1;
drop table cost_agg_t2;
reset statement_mem;

-- The following case is to test GUC gp_eager_two_phase_agg for planner
-- When it is set true, planner will choose two stage agg.
create table t_planner_force_multi_stage(a int, b int) distributed randomly;
analyze t_planner_force_multi_stage;
show gp_eager_two_phase_agg;
-- the GUC gp_eager_two_phase_agg is default false, the table contains no data
-- so one stage agg will win.
explain (costs off) select b, sum(a) from t_planner_force_multi_stage group by b;
set gp_eager_two_phase_agg = on;
-- when forcing two stage, it should generate two stage agg plan.
explain (costs off) select b, sum(a) from t_planner_force_multi_stage group by b;
reset gp_eager_two_phase_agg;
drop table t_planner_force_multi_stage;

-- Test user-defined aggregate marked safe to execute on replicated slices without motion
CREATE AGGREGATE my_unsafe_avg (float8)
(
    sfunc = float8_accum,
    stype = float8[],
    finalfunc = float8_avg,
    initcond = '{0,0,0}'
);
CREATE AGGREGATE my_safe_avg (float8)
(
    sfunc = float8_accum,
    stype = float8[],
    finalfunc = float8_avg,
    initcond = '{0,0,0}',
    repsafe = true
);
CREATE TABLE a_reptable (a int) DISTRIBUTED REPLICATED;
CREATE TABLE b_reptable (b int) DISTRIBUTED REPLICATED;
EXPLAIN INSERT INTO a_reptable(a) SELECT my_unsafe_avg(b) FROM b_reptable;
EXPLAIN INSERT INTO a_reptable(a) SELECT my_safe_avg(b) FROM b_reptable;

-- GPORCA estimates the rows its partial (Streaming) HashAggregate emits.
-- Each segment emits the groups it sees, and the rows of a group are spread
-- over the segments.  The aggregate does not spill: once its groups outgrow
-- its memory, half of the query's, it emits them and starts over.  GPORCA
-- keeps one stage when the partial aggregate would combine too few rows.
-- The statistics below describe 30M rows on 3 segments.
set optimizer = on;
set allow_system_table_mods = true;
create table cost_agg_t3 (a int, k30 int, k100 int) distributed by (a);
insert into cost_agg_t3 select i, i, i from generate_series(1, 10) i;
analyze cost_agg_t3;
update pg_class set relpages = 100000, reltuples = 30000000
  where oid = 'cost_agg_t3'::regclass;
update pg_statistic set stanullfrac = 0, stawidth = 4, stadistinct = 1000000,
    stakind1 = 0, stakind2 = 0, stakind3 = 0, stakind4 = 0, stakind5 = 0
  where starelid = 'cost_agg_t3'::regclass and staattnum = 2;
update pg_statistic set stanullfrac = 0, stawidth = 4, stadistinct = 300000,
    stakind1 = 0, stakind2 = 0, stakind3 = 0, stakind4 = 0, stakind5 = 0
  where starelid = 'cost_agg_t3'::regclass and staattnum = 3;
-- 30 rows per value: each segment sees nearly all 1M groups in its 10M rows,
-- so even with memory for all of them the partial aggregates would emit 3M
-- rows for 1M groups.
set statement_mem = '1GB';
explain (costs off) select k30, count(*) from cost_agg_t3 group by k30;
reset statement_mem;
-- 100 rows per value: the 300K groups fit in half of the default
-- statement_mem, but not in half of 20MB.
explain (costs off) select k100, count(*) from cost_agg_t3 group by k100;
set statement_mem = '20MB';
explain (costs off) select k100, count(*) from cost_agg_t3 group by k100;
reset statement_mem;
drop table cost_agg_t3;
-- A join of 10M rows to 500K customers on the customer key, grouped by a
-- column that tells the customers apart: each group belongs to one customer,
-- the join brings a customer's rows to one segment, and the partial
-- aggregate combines 20 rows per group, so GPORCA keeps two stages.  The
-- same number of groups taken from the 10M rows alone are spread over the
-- segments, and GPORCA plans one stage.
create table cost_agg_cust (c_sk int, c_id int) distributed by (c_sk);
create table cost_agg_fact (f_id int, f_csk int) distributed by (f_id);
insert into cost_agg_cust select i, i from generate_series(1, 10) i;
insert into cost_agg_fact select i, i from generate_series(1, 10) i;
analyze cost_agg_cust;
analyze cost_agg_fact;
update pg_class set relpages = 2000, reltuples = 500000
  where oid = 'cost_agg_cust'::regclass;
update pg_class set relpages = 40000, reltuples = 10000000
  where oid = 'cost_agg_fact'::regclass;
update pg_statistic set stanullfrac = 0, stawidth = 4, stadistinct = -1,
    stakind1 = 0, stakind2 = 0, stakind3 = 0, stakind4 = 0, stakind5 = 0
  where starelid in ('cost_agg_cust'::regclass, 'cost_agg_fact'::regclass);
update pg_statistic set stadistinct = 500000
  where starelid = 'cost_agg_fact'::regclass and staattnum = 2;
explain (costs off) select c_id, count(*)
  from cost_agg_fact join cost_agg_cust on f_csk = c_sk group by c_id;
explain (costs off) select f_csk % 500000, count(*) from cost_agg_fact group by 1;
drop table cost_agg_cust;
drop table cost_agg_fact;
reset allow_system_table_mods;
reset optimizer;
