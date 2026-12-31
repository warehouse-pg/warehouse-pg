-- The last digits of some of the results vary from one invocation to another,
-- because the intermediate operations are done in arbitrary order when rows
-- are flowing from different segments in different order. Mask those
-- differences by setting 'extra_float_digits'. This isn't enough for all of
-- the queries, so a few also use TO_CHAR() to truncate the results further.
-- start_matchsubs
-- m/\(cost=.*\)/
-- s/\(cost=.*\)//
-- end_matchsubs
set extra_float_digits=0;

SET optimizer_trace_fallback to on;

drop table if exists dqa_t1;
drop table if exists dqa_t2;

create table dqa_t1 (d int, i int, c char, dt date);
create table dqa_t2 (d int, i int, c char, dt date);

insert into dqa_t1 select i%23, i%12, (i%10) || '', '2009-06-10'::date + ( (i%34) || ' days')::interval
from generate_series(0, 99) i;
insert into dqa_t2 select i%34, i%45, (i%10) || '', '2009-06-10'::date + ( (i%56) || ' days')::interval
from generate_series(0, 99) i;
analyze dqa_t1;
analyze dqa_t2;

-- With the default very small cost, the planner often prefer to just Gather
-- all the rows to the QD. We want to test the more complicated multi-tage DQA
-- plans here, without using a huge number of rows.
set gp_motion_cost_per_row=1;

set enable_hashagg=on;
set enable_groupagg=off;

-- Also run EXPLAIN on each of these queries, to make sure you get an efficient plan,
-- and not e.g. a naive one that just pulls all the rows to the QD.

-- Distinct keys are distribution keys
select count(distinct d) from dqa_t1;
explain (costs off) select count(distinct d) from dqa_t1;
select count(distinct d) from dqa_t1 group by i;
explain (costs off) select count(distinct d) from dqa_t1 group by i;

select count(distinct d), sum(distinct d) from dqa_t1 group by i;
explain (costs off) select count(distinct d), sum(distinct d) from dqa_t1 group by i;

select count(distinct d), count(distinct dt) from dqa_t1;
explain (costs off) select count(distinct d), count(distinct dt) from dqa_t1;
select count(distinct d), count(distinct c), count(distinct dt) from dqa_t1;
explain (costs off) select count(distinct d), count(distinct c), count(distinct dt) from dqa_t1;

select count(distinct d), count(distinct dt) from dqa_t1 group by c;
explain (costs off) select count(distinct d), count(distinct dt) from dqa_t1 group by c;
select count(distinct d), count(distinct dt) from dqa_t1 group by d;
explain (costs off) select count(distinct d), count(distinct dt) from dqa_t1 group by d;

select count(distinct dqa_t1.d) from dqa_t1, dqa_t2 where dqa_t1.d = dqa_t2.d;
explain (costs off) select count(distinct dqa_t1.d) from dqa_t1, dqa_t2 where dqa_t1.d = dqa_t2.d;
select count(distinct dqa_t1.d) from dqa_t1, dqa_t2 where dqa_t1.d = dqa_t2.d group by dqa_t2.dt;
explain (costs off) select count(distinct dqa_t1.d) from dqa_t1, dqa_t2 where dqa_t1.d = dqa_t2.d group by dqa_t2.dt;

-- Distinct keys are not distribution keys
select count(distinct c) from dqa_t1;
explain (costs off) select count(distinct c) from dqa_t1;
select count(distinct c) from dqa_t1 group by dt;
explain (costs off) select count(distinct c) from dqa_t1 group by dt;
select count(distinct c) from dqa_t1 group by d;
explain (costs off) select count(distinct c) from dqa_t1 group by d;

select count(distinct i), sum(distinct i) from dqa_t1 group by c;
explain (costs off) select count(distinct i), sum(distinct i) from dqa_t1 group by c;

select count(distinct c), count(distinct dt) from dqa_t1;
explain (costs off) select count(distinct c), count(distinct dt) from dqa_t1;
select count(distinct c), count(distinct dt), i from dqa_t1 group by i;
explain (costs off) select count(distinct c), count(distinct dt), i from dqa_t1 group by i;
select count(distinct i), count(distinct c), d from dqa_t1 group by d;
explain (costs off) select count(distinct i), count(distinct c), d from dqa_t1 group by d;

select count(distinct dqa_t1.dt) from dqa_t1, dqa_t2 where dqa_t1.c = dqa_t2.c;
explain (costs off) select count(distinct dqa_t1.dt) from dqa_t1, dqa_t2 where dqa_t1.c = dqa_t2.c;
select count(distinct dqa_t1.dt) from dqa_t1, dqa_t2 where dqa_t1.c = dqa_t2.c group by dqa_t2.dt;
explain (costs off) select count(distinct dqa_t1.dt) from dqa_t1, dqa_t2 where dqa_t1.c = dqa_t2.c group by dqa_t2.dt;

-- multidqa with groupby and order by
select sum(distinct d), count(distinct i), count(distinct c),i,c from dqa_t1 group by i,c order by i,c;
explain (costs off) select sum(distinct d), count(distinct i), count(distinct c),i,c from dqa_t1 group by i,c order by i,c;

-- multi args singledqa
--
-- corr() is a float8 sum split across the segments and combined in whichever
-- order the partial aggregates arrive, so the last digit of the raw result is
-- not stable across runs; print it through to_char at a precision that is.
select to_char(corr(distinct d, i), '9.99999999999999') from dqa_t1;
explain (costs off) select to_char(corr(distinct d, i), '9.99999999999999') from dqa_t1;

-- multi args singledqa with group by
select to_char(corr(distinct d, i), '9.99999999999999') from dqa_t1 group by d;
explain (costs off) select to_char(corr(distinct d, i), '9.99999999999999') from dqa_t1 group by d;

select to_char(corr(distinct d, i), '9.99999999999999') from dqa_t1 group by c;
explain (costs off) select to_char(corr(distinct d, i), '9.99999999999999') from dqa_t1 group by c;

-- multi args multidqa
select count(distinct c), to_char(corr(distinct d, i), '9.99999999999999') from dqa_t1;
explain (costs off) select count(distinct c), to_char(corr(distinct d, i), '9.99999999999999') from dqa_t1;

select count(distinct d), to_char(corr(distinct d, i), '9.99999999999999') from dqa_t1;
explain (costs off) select count(distinct d), to_char(corr(distinct d, i), '9.99999999999999') from dqa_t1;

select count(distinct d), count(distinct i), to_char(corr(distinct d, i), '9.99999999999999') from dqa_t1;
explain (costs off) select count(distinct d), count(distinct i), to_char(corr(distinct d, i), '9.99999999999999') from dqa_t1;

select count(distinct c), count(distinct d), count(distinct i), to_char(corr(distinct d, i), '9.99999999999999') from dqa_t1;
explain (costs off) select count(distinct c), count(distinct d), count(distinct i), to_char(corr(distinct d, i), '9.99999999999999') from dqa_t1;

-- multi args multidqa with group by
select count(distinct c), to_char(corr(distinct d, i), '9.99999999999999'), d from dqa_t1 group by d;
explain (costs off) select count(distinct c), to_char(corr(distinct d, i), '9.99999999999999'), d from dqa_t1 group by d;

select count(distinct c), to_char(corr(distinct d, i), '9.99999999999999'), d, i from dqa_t1 group by d,i;
explain (costs off) select count(distinct c), to_char(corr(distinct d, i), '9.99999999999999'), d, i from dqa_t1 group by d,i;

select count(distinct c), to_char(corr(distinct d, i), '9.99999999999999'), dt from dqa_t1 group by dt;
explain (costs off) select count(distinct c), to_char(corr(distinct d, i), '9.99999999999999'), dt from dqa_t1 group by dt;

select count(distinct d), to_char(corr(distinct d, i), '9.99999999999999'), i from dqa_t1 group by i;
explain (costs off) select count(distinct d), to_char(corr(distinct d, i), '9.99999999999999'), i from dqa_t1 group by i;

select count(distinct d), to_char(corr(distinct d, i), '9.99999999999999'), d from dqa_t1 group by d;
explain (costs off) select count(distinct d), to_char(corr(distinct d, i), '9.99999999999999'), d from dqa_t1 group by d;

select count(distinct d),  to_char(corr(distinct d, i), '9.99999999999999'), c from dqa_t1 group by c;
explain (costs off) select count(distinct d),  to_char(corr(distinct d, i), '9.99999999999999'), c from dqa_t1 group by c;

-- MPP-19037
drop table if exists fact_route_aggregation;
drop table if exists dim_devices;

CREATE TABLE fact_route_aggregation
(      
    device_id integer,
    is_route integer ,   
    is_pedestrian integer,
    user_id integer,
    pedestrian_route_length_in_meters integer,
    in_car_route_length_in_meters integer 
) DISTRIBUTED BY (device_id);

insert into fact_route_aggregation select generate_series(1,700),generate_series(200,300),generate_series(300,400), generate_series(400,500),generate_series(500,600),generate_series(600,700);
analyze fact_route_aggregation;

CREATE TABLE dim_devices
(      
    device_id integer,
    platform integer
) DISTRIBUTED BY (device_id);

-- Repro query from the JIRA
select  distinct 
count(distinct case  when T218094.is_route >= 1 or T218094.is_pedestrian >= 1 then T218094.user_id else NULL end ) as c1,
     sum(cast(T218094.is_route + T218094.is_pedestrian as  DOUBLE PRECISION  )) as c2,
     sum(cast(T218094.is_pedestrian as  DOUBLE PRECISION  )) as c3,
     count(distinct case  when T218094.is_pedestrian >= 1 then T218094.user_id else NULL end ) as c4,
     sum(T218094.pedestrian_route_length_in_meters / 1000.0) as c5,
     sum(T218094.in_car_route_length_in_meters / 1000.0) as c6,
     sum(cast(T218094.is_route as  DOUBLE PRECISION  )) as c7,
     count(distinct case  when T218094.is_route >= 1 then T218094.user_id else NULL end ) as c8,
     T43883.platform as c9
from 
     dim_devices T43883,
     fact_route_aggregation T218094
where  ( T43883.device_id = T218094.device_id ) 
group by T43883.platform;

-- cleanup
drop table fact_route_aggreagation;
drop table dim_devices;


-- other test queries for mpp-19037
drop table if exists t1_mdqa;
drop table if exists t2_mdqa;

create table t1_mdqa(a int, b int, c varchar);
create table t2_mdqa(a int, b int, c varchar);

insert into t1_mdqa select i % 5 , i % 10, i || 'value' from generate_series(1, 20) i;
insert into t1_mdqa select i % 5 , i % 10, i || 'value' from generate_series(1, 20) i;
analyze t1_mdqa;

insert into t2_mdqa select i % 10 , i % 5, i || 'value' from generate_series(1, 20) i;
insert into t2_mdqa select i % 10 , i % 5, i || 'value' from generate_series(1, 20) i;
analyze t2_mdqa;

-- simple mdqa
select count(distinct t1.a), count(distinct t2.b), t1.c, t2.c from t1_mdqa t1, t2_mdqa t2 where t1.c = t2.c group by t1.c, t2.c order by t1.c;

-- distinct on top of some mdqas
select distinct sum(distinct t1.a), avg(t2.a), sum(distinct t2.b), t1.a, t2.b from t1_mdqa t1, t2_mdqa t2 where t1.a = t2.a group by t1.a, t2.b order by t1.a;

select distinct sum (distinct t1.a), avg(distinct t2.a), sum(distinct t2.b), t1.c from t1_mdqa t1, t2_mdqa t2 where t1.a = t2.a group by t1.c order by t1.c;

-- distinct on group by fields
select distinct t1.c , sum(distinct t1.a), count(t2.b), sum(distinct t2.b) from t1_mdqa t1, t2_mdqa t2 where t1.a = t2.a group by t1.c order by t1.c;


-- distinct on normal aggregates
select distinct sum(t1.a), avg(distinct t2.a), sum(distinct (t1.a + t2.a)), t1.a, t2.b from t1_mdqa t1, t2_mdqa t2 where t1.a = t2.a group by t1.a, t2.b order by t1.a;

select distinct avg(t1.a + t2.b), count(distinct t1.c), count(distinct char_length(t1.c)), t1.a, t2.b from t1_mdqa t1, t2_mdqa t2 where t1.a = t2.a group by t1.a, t2.b order by t1.a;


-- cleanup
drop table t1_mdqa;
drop table t2_mdqa;


-- other queries from MPP-19037
drop table if exists gp_dqa_r;
drop table if exists gp_dqa_s;

create table gp_dqa_r (a int, b int, c int);
create table gp_dqa_s (d int, e int, f int);

insert into gp_dqa_r  select i , i %10, i%5 from generate_series(1,20) i;
insert into gp_dqa_s select i, i %15, i%10 from generate_series(1,30) i;
analyze gp_dqa_r;
analyze gp_dqa_s;

select a, d, count(distinct b) as c1, count(distinct c) as c2 from gp_dqa_r, gp_dqa_s where ( e = a ) group by d, a order by a,d;

select distinct 
count(distinct case when b >= 1 or c >= 1 then b else NULL end ) as c1,
sum(cast(b + c as DOUBLE PRECISION )) as c2,
sum(cast(c as DOUBLE PRECISION )) as c3,
count(distinct case when b >= 1 then b else NULL end ) as c2,
d as c9
from gp_dqa_r, gp_dqa_s
where ( e = a ) 
group by d order by c9;


select distinct 
count(distinct case when b >= 1 or c >= 1 then b else NULL end ) as c1,
count(distinct case when b >= 1 then b else NULL end ) as c2,
d as c9
from gp_dqa_r, gp_dqa_s
where ( e = a ) 
group by d order by c9;


select distinct count(distinct b) as c1, count(distinct c) as c2, d as c9
from gp_dqa_r, gp_dqa_s
where ( e = a ) 
group by d order by c9;

select distinct d, count(distinct b) as c1, count(distinct c) as c2, d as c9 from gp_dqa_r, gp_dqa_s group by d order by c9;

select distinct d, count(distinct b) as c1, count(distinct c) as c2, d as c9 from gp_dqa_r, gp_dqa_s group by d, a order by c9;

select distinct count(distinct b) as c1, count(distinct c) as c2 from gp_dqa_r, gp_dqa_s;

select distinct count(distinct b) as c1, count(distinct c) as c2 from gp_dqa_r;

select distinct count(distinct b) as c1, count(distinct c) as c2, d, a from gp_dqa_r, gp_dqa_s where ( e = a)group by d, a order by a,d;

select distinct count(distinct b) as c1, count(distinct c) as c2, d from gp_dqa_r, gp_dqa_s group by d, a order by d,a;

select distinct count(distinct b) as c1, count(distinct c) as c2, d from gp_dqa_r, gp_dqa_s group by d, a order by d;

select distinct count(distinct b) as c1, count(distinct c) as c2, d from gp_dqa_r, gp_dqa_s group by d order by d;

-- cleanup
drop table gp_dqa_r;
drop table gp_dqa_s;

-- setup
drop table if exists gp_dqa_t1;
drop table if exists gp_dqa_t2;
create table gp_dqa_t1 (a int, b int) distributed by (a);
create table gp_dqa_t2 (a int, c int) distributed by (a);

insert into gp_dqa_t1 select i , i %5 from generate_series(1,10) i;
insert into gp_dqa_t2 select i , i %4 from generate_series(1,10) i;
analyze gp_dqa_t1;
analyze gp_dqa_t2;

select distinct A.a, sum(distinct A.b), count(distinct B.c) from gp_dqa_t1 A left join gp_dqa_t2 B on (A.a = B.a) group by A.a order by A.a;

select distinct A.a, sum(distinct A.b), count(distinct B.c) from gp_dqa_t1 A right join gp_dqa_t2 B on (A.a = B.a) group by A.a order by A.a;

-- Most of the above test queries got planned as hash aggregates. Repeat
-- a few of them as group aggregates
set enable_hashagg=off;
set enable_groupagg=on;

select count(distinct d) from dqa_t1 group by i;
explain (costs off) select count(distinct d) from dqa_t1 group by i;

select count(distinct d), count(distinct c), count(distinct dt) from dqa_t1;
select count(distinct c), count(distinct dt), i from dqa_t1 group by i;


-- cleanup
drop table gp_dqa_t1;
drop table gp_dqa_t2;

create table foo_mdqa(x int, y int);

SELECT distinct C.z, count(distinct FS.x), count(distinct FS.y) FROM (SELECT 1 AS z FROM generate_series(1,10)) C, foo_mdqa FS GROUP BY z;

SELECT distinct C.z, count(distinct FS.x), count(distinct FS.y) FROM (SELECT i AS z FROM generate_series(1,10) i) C, foo_mdqa FS GROUP BY z;


drop table foo_mdqa;

-- non-strict agg test

-- Like COUNT(col), but also counts NULLs
create or replace function countall_trans(c int, newval int) returns int as $$
  SELECT $1 + 1;
$$ language sql;
create aggregate countall(sfunc = countall_trans, basetype = int, stype = int, initcond = 0, combinefunc = int4pl);

-- Test table
create table nonullstab (a int, b int);
insert into nonullstab select 1, 1 from generate_series(1, 100);

-- This returns wrong result. countall(distinct a) should return 1.
select countall(distinct a), count(distinct b) from nonullstab;

-- multi DQA with filter test
set enable_hashagg=on;
set enable_groupagg=off;

create table dqa_f1(a int, b int, c int) distributed by (a);
create table dqa_f2(x int, y int, z int) distributed by (x);

insert into dqa_f1 select i%17, i%5 , i%3 from generate_series(1,1000) i;
insert into dqa_f2 select i % 13, i % 5 , i % 11 from generate_series(1,1000) i;
analyze dqa_f1;
analyze dqa_f2;

select sum(distinct a) filter (where a > 0), sum(distinct b) filter (where a > 0) from dqa_f1;

select sum(distinct a) filter (where a > 0), sum(distinct b) filter (where a > 0) from dqa_f1 group by b;

select sum(distinct a) filter (where a > 0), sum(distinct b) filter (where a > 0) from dqa_f1 group by c;

select sum(distinct a) filter (where a in (select x from dqa_f2 where x = a)), sum(distinct b) filter (where a > 0) from dqa_f1;

select sum(distinct a) filter (where a in (select x from dqa_f2 where x = a)), sum(distinct b) filter (where a > 0) from dqa_f1 group by c;

select count(distinct a) filter (where a > 3),count( distinct b) filter (where a > 4), sum(distinct b) filter( where a > 4) from dqa_f1;

-- fix hang of multi-dqa with filter (https://github.com/greenplum-db/gpdb/issues/14728)
select count(distinct a) filter (where a > 3), count(distinct b) from dqa_f1;

explain select sum(distinct a) filter (where a > 0), sum(distinct b) filter (where a > 0) from dqa_f1;

explain select sum(distinct a) filter (where a > 0), sum(distinct b) filter (where a > 0) from dqa_f1 group by b;

explain select sum(distinct a) filter (where a > 0), sum(distinct b) filter (where a > 0) from dqa_f1 group by c;

explain select sum(distinct a) filter (where a in (select x from dqa_f2 where x = a)), sum(distinct b) filter (where a > 0) from dqa_f1;

explain select sum(distinct a) filter (where a in (select x from dqa_f2 where x = a)), sum(distinct b) filter (where a > 0) from dqa_f1 group by c;

explain select count(distinct a) filter (where a > 3),count( distinct b) filter (where a > 4), sum(distinct b) filter( where a > 4) from dqa_f1;

-- MultiDQA with filter (enable_hashagg = off)
-- Related issue: https://github.com/greenplum-db/gpdb/issues/14728#issuecomment-1422341729
set enable_hashagg = off;
set enable_groupagg = on;

select count(distinct a) filter (where a > 3), count(distinct b) from dqa_f1;

explain (verbose, costs off)select count(distinct a) filter (where a > 3), count(distinct b) from dqa_f1;

set enable_hashagg = on;
set enable_groupagg = off;

-- single DQA with agg
-- the following SQL should use two stage agg
explain select count(distinct a), sum(b), sum(c) from dqa_f1;
select count(distinct a), sum(b), sum(c) from dqa_f1;

-- multi DQA with primary key
create table dqa_unique(a int, b int, c int, d int, primary key(a, b));
insert into dqa_unique select i%3, i%5, i%7, i%9 from generate_series(1, 10) i;
analyze dqa_unique;

explain(verbose on, costs off) select count(distinct a), count(distinct d), c from dqa_unique group by a, b;
select count(distinct a), count(distinct d), c from dqa_unique group by a, b;

-- multi DQA with type conversions
create table dqa_f3(a character varying, b bigint) distributed by (a);
insert into dqa_f3 values ('123', 2), ('213', 0), ('231', 2), ('312', 0), ('321', 2), ('132', 1), ('4', 0);
analyze dqa_f3;

-- Case 1: When converting the type of column 'a' from 'VARCHAR' to 'TEXT' in DQA expression, instead of generating a new column '(a)::text'
-- by TupleSplit, we can reference the column 'a' as part of hash-key in Redistribute-Motion directly, since the conversion is binary-compatible.
-- ->  Redistribute Motion 3:3  (slice2; segments: 3)
--       Output: b, a, ((b)::text), (AggExprId)
--       Hash Key: ((b)::text), a, (AggExprId)
--     ...
--     ->  TupleSplit
--           Output: b, a, ((b)::text), AggExprId
--           Split by Col: (((dqa_f3.b)::text)), (dqa_f3.a)
--           ->  Seq Scan on public.dqa_f3
--                 Output: b, a, (b)::text
select count(distinct (b)::text) as b, count(distinct (a)::text) as a from dqa_f3;
explain (verbose, costs off) select count(distinct (b)::text) as b, count(distinct (a)::text) as a from dqa_f3;

-- Case 2: Same as the above one, but convert the type of column 'a' to 'varchar' via binary-compatible types.
select count(distinct (b)::text) as b, count(distinct (a)::text::varchar) as a from dqa_f3;
explain (verbose, costs off) select count(distinct (b)::text) as b, count(distinct (a)::text::varchar) as a from dqa_f3;

-- Case 3: When converting the type of column 'a' from 'varchar' to 'int' in DQA expression, TupleSplit should generate an additional
-- column '(a)::integer' as part of hash-key in Redistribute-Motion, since the conversion is not binary-compatible.
-- ->  Redistribute Motion 3:3  (slice2; segments: 3)
--       Output: b, a, ((b)::text), ((a)::integer), (AggExprId)
--       Hash Key: ((b)::text), ((a)::integer), (AggExprId)
--     ...
--     ->  TupleSplit
--           Output: b, a, ((b)::text), ((a)::integer), AggExprId
--           Split by Col: (((dqa_f3.b)::text)), (((dqa_f3.a)::integer))
--           ->  Seq Scan on public.dqa_f3
--                 Output: b, a, (b)::text, (a)::integer
select count(distinct (b)::text) as b, count(distinct (a)::int) as a from dqa_f3;
explain (verbose, costs off) select count(distinct (b)::text) as b, count(distinct (a)::int) as a from dqa_f3;

-- Case 4: When converting the type of column 'a' from 'varchar' to 'int' to 'varchar', TupleSplit should generate an additional
-- column '(a)::integer::varchar' as part of hash-key in Redistribute-Motion.
select count(distinct (b)::text) as b, count(distinct (a)::int::varchar) as a from dqa_f3;
explain (verbose, costs off) select count(distinct (b)::text) as b, count(distinct (a)::int::varchar) as a from dqa_f3;
drop table dqa_f3;

-- fix dqa bug when optimizer_force_multistage_agg is on
set optimizer_force_multistage_agg = on;
create table multiagg1(a int, b bigint, c int);
create table multiagg2(a int, b bigint, c numeric(8, 4));
insert into multiagg1 values(generate_series(1, 10), generate_series(1, 10), generate_series(1, 10));
insert into multiagg2 values(generate_series(1, 10), generate_series(1, 10), 555.55);
analyze multiagg1;
analyze multiagg2;

explain (verbose, costs off) select count(distinct b), sum(c) from multiagg1;
select count(distinct b), sum(c) from multiagg1;

explain (verbose, costs off) select count(distinct b), sum(c) from multiagg2;
select count(distinct b), sum(c) from multiagg2;
drop table multiagg1;
drop table multiagg2;

-- Support Multi-stage DQA with ride along aggregation in ORCA
-- Historically, Agg aggsplit is identically equal to Aggref aggsplit
-- In ORCA's attempt to support intermediate aggregation
-- The two are allowed to differ
-- Now Agg aggsplit is derived as bitwise OR of its children Aggref aggsplit
-- The plan is to eventually make Agg aggsplit a dummy
-- And use Aggref aggsplit to build trans/combine functions
set optimizer_force_multistage_agg=on;
create table num_table(id int, a bigint, b int, c numeric);
insert into num_table values(1,1,1,1),(2,2,2,2),(3,3,3,3);
analyze num_table;

-- count(distinct a) is a simple aggregation
-- sum(b) is a split aggregation
-- Before the fix, in the final aggregation of sum(b)
-- the executor mistakenly built a trans func instead of a combine func
-- The trans func building process errored out due to mismatch between
-- the input type (int) and trans type (bigint), and caused missing plan
explain select count(distinct a), sum(b) from num_table;
select count(distinct a), sum(b) from num_table;

explain select count(distinct a), sum(b) from num_table group by id;
select count(distinct a), sum(b) from num_table group by id;

-- count(distinct a) is a simple aggregation
-- sum(c) is a split aggregation
-- Before the fix, the final aggregation of sum(c) was mistakenly
-- treated as simple aggregation, and led to the missing 
-- deserialization step in the aggregation execution prep
-- Numeric aggregation serializes partial aggregation states
-- The executor then evaluated the aggregation state without deserializing it first
-- This led to the creation of garbage NaN count, and caused NaN output
explain select count(distinct a), sum(c) from num_table;
select count(distinct a), sum(c) from num_table;

explain select id, count(distinct a), avg(b), sum(c) from num_table group by grouping sets ((id,c));
select id, count(distinct a), avg(b), sum(c) from num_table group by grouping sets ((id,c));

explain (verbose on, costs off) select count(distinct b) from num_table group by c;
select count(distinct b) from num_table group by c;

reset optimizer_force_multistage_agg;

-- DQA with Agg(Intermediate Agg)
set enable_hashagg=on;
set enable_groupagg=off;

create table dqa_f3(a int, b int, c int, d int, e int ) distributed by (a);
insert into dqa_f3 select i % 17, i % 5 , i % 3, i %10, i % 7 from generate_series(1,1000) i;
analyze dqa_f3;

/*
 * Test distinct or group by column is distributed key
 *
 * 1. If the input's locus matches the DISTINCT, but not GROUP BY:
 *
 *  HashAggregate
 *     -> Redistribute (according to GROUP BY)
 *         -> HashAggregate (to eliminate duplicates)
 *             -> input (hashed by GROUP BY + DISTINCT)
 *
 * 2. If the input's locus matches the GROUP BY(don't care DISTINCT any more):
 *
 *  HashAggregate (to aggregate)
 *     -> HashAggregate (to eliminate duplicates)
 *           -> input (hashed by GROUP BY)
 *
 */
explain (verbose on, costs off)select sum(Distinct a), count(b), sum(c) from dqa_f3 group by e;
select sum(Distinct a), count(b), sum(c) from dqa_f3 group by e;

explain (verbose on, costs off) select sum(Distinct e), count(b), sum(c) from dqa_f3 group by a;
select sum(Distinct e), count(b), sum(c) from dqa_f3 group by a;

/*
 *  Test both distinct and group by column are not distributed key 
 *
 *  HashAgg (to aggregate)
 *     -> HashAgg (to eliminate duplicates)
 *          -> Redistribute (according to GROUP BY)
 *               -> Streaming HashAgg (to eliminate duplicates)
 *                    -> input
 *
 */
explain (verbose on, costs off) select sum(Distinct c), count(a), sum(d) from dqa_f3 group by b;
select sum(Distinct c), count(a), sum(d) from dqa_f3 group by b;

explain (verbose on, costs off) select sum(Distinct c), count(a), sum(d) from dqa_f3 group by b order by b;
select sum(Distinct c), count(a), sum(d) from dqa_f3 group by b order by b;

explain (verbose on, costs off) select distinct sum(Distinct c), count(a), sum(d) from dqa_f3 group by b;
select distinct sum(Distinct c), count(a), sum(d) from dqa_f3 group by b;

explain (verbose on, costs off) select sum(Distinct c), count(a), sum(d) from dqa_f3 group by b having avg(e) > 3;
select sum(Distinct c), count(a), sum(d) from dqa_f3 group by b having avg(e) > 3;

explain (verbose on, costs off)
select sum(Distinct sub.c), count(a), sum(d)
            from dqa_f3 left join(select x, coalesce(y, 5) as c from dqa_f2) as sub
            on sub.x = dqa_f3.e group by b;
select sum(Distinct sub.c), count(a), sum(d)
            from dqa_f3 left join(select x, coalesce(y, 5) as c from dqa_f2) as sub
            on sub.x = dqa_f3.e group by b;

-- Test gp_enable_agg_distinct_pruning is off on this branch
set gp_enable_agg_distinct_pruning = off;
explain (verbose on, costs off) select sum(Distinct c), count(a), sum(d) from dqa_f3 group by b;
select sum(Distinct c), count(a), sum(d) from dqa_f3 group by b;
reset gp_enable_agg_distinct_pruning;

/*
 * Test multistage through Gather Motion(grouplocus cannot hashed or not exist)
 *
 *  Finalize Aggregate
 *     -> Gather Motion
 *          -> Partial Aggregate
 *              -> HashAggregate, to remove duplicates
 *                  -> Redistribute Motion (according to DISTINCT arg)
 *                      -> Streaming HashAgg (to eliminate duplicates)
 *                          -> input
 */
explain (verbose on, costs off) select sum(Distinct b), count(c), sum(a) from dqa_f3;
select sum(Distinct b), count(c), sum(a) from dqa_f3;

explain (verbose on, costs off) select distinct sum(Distinct b), count(c), sum(a) from dqa_f3;
select distinct sum(Distinct b), count(c), sum(a) from dqa_f3;

explain (verbose on, costs off) select sum(Distinct b), count(c) filter(where c > 1), sum(a) from dqa_f3;
select sum(Distinct b), count(c) filter(where c > 1), sum(a) from dqa_f3;

drop table dqa_f3;

-- Test some corner case of dqa ex.NULL
create table dqa_f4(a int, b int, c int);
insert into dqa_f4 values(null, null, null);
insert into dqa_f4 values(1, 1, 1);
insert into dqa_f4 values(2, 2, 2);
analyze dqa_f4;

select count(distinct a), count(distinct b) from dqa_f4 group by c;

set optimizer_enable_multiple_distinct_aggs=on;
explain (verbose on, costs off) select count(distinct a), count(distinct b) from dqa_f4 group by c;
select count(distinct a), count(distinct b) from dqa_f4 group by c;
reset optimizer_enable_multiple_distinct_aggs;

drop table dqa_f4;

-- Test multi-dqa with normal agg
create table dqa_f3(a int, b int, c int, d int, e int);
insert into dqa_f3 select i%23, i%12, i % 10, i %5, i % 3 from generate_series(0, 99) i;
analyze dqa_f3;

-- Test normal case
explain (verbose on, costs off) select count(distinct a), count(distinct b), sum(c), sum(d), count(*) from dqa_f3;
select count(distinct a), count(distinct b), sum(c), sum(d), count(*) from dqa_f3;
select count(distinct a), count(distinct b), sum(c), sum(d), count(*) from dqa_f3 group by e;

select count(distinct a), count(distinct b), sum(a), sum(b), count(*) from dqa_f3;

-- Test DQA with Agg Filter
explain (verbose, costs off)
select sum(distinct b) filter (where c > 4) from dqa_f3;
select sum(distinct b) filter (where c > 4) from dqa_f3;

explain (verbose, costs off)
select sum(distinct b) filter (where c > 4) from dqa_f3 group by a;
select sum(distinct b) filter (where c > 4) from dqa_f3 group by a;

explain (verbose, costs off)
select sum(distinct b) filter (where c > 4) from dqa_f3 group by b;
select sum(distinct b) filter (where c > 4) from dqa_f3 group by b;

explain (verbose, costs off)
select sum(distinct d) filter (where c > 4), sum(distinct b) filter (where c > 4), sum(distinct b) filter (where c > 4) from dqa_f3;
select sum(distinct d) filter (where c > 4), sum(distinct b) filter (where c > 4), sum(distinct b) filter (where c > 4) from dqa_f3;

explain (verbose, costs off)
select sum(distinct d) filter (where c > 4), sum(distinct b) filter (where c > 4), sum(distinct b) filter (where c > 4) from dqa_f3 group by a;
select sum(distinct d) filter (where c > 4), sum(distinct b) filter (where c > 4), sum(distinct b) filter (where c > 4) from dqa_f3 group by a;

explain (verbose, costs off)
select sum(distinct d) filter (where c > 4), sum(distinct b) filter (where c > 4), sum(distinct b) filter (where c > 4) from dqa_f3 group by b;
select sum(distinct d) filter (where c > 4), sum(distinct b) filter (where c > 4), sum(distinct b) filter (where c > 4) from dqa_f3 group by b;

-- Test multi distinct in aggregation
explain (verbose on, costs off) select count(distinct c), count(distinct d), to_char(corr(distinct b, a), '9.99999999999999'), sum(b + a), count(*) from dqa_f3;
select count(distinct c), count(distinct d), to_char(corr(distinct b, a), '9.99999999999999'), sum(b + a), count(*) from dqa_f3;
select count(distinct c), count(distinct d), to_char(corr(distinct b, a), '9.99999999999999'), sum(b + a), count(*) from dqa_f3 group by e;

-- Test order by mixed
explain (verbose on, costs off) select count(distinct a), count(distinct b), sum(a), sum(b), count(*) from dqa_f3 group by c order by c;
select count(distinct a), count(distinct b), sum(a), sum(b), count(*) from dqa_f3 group by c order by c;

-- test unsupport case
explain (verbose on, costs off) select count(distinct a), count(distinct b), sum(c), sum(a + b) from dqa_f3;
select count(distinct a), count(distinct b), sum(c), sum(a + b) from dqa_f3;
explain (verbose on, costs off) select count(distinct c), count(distinct d), to_char(corr(distinct b, a), '9.99999999999999'), sum(b + c) from dqa_f3;
select count(distinct c), count(distinct d), to_char(corr(distinct b, a), '9.99999999999999'), sum(b + c) from dqa_f3;
explain (verbose on, costs off) select count(distinct a) filter(where a > 1), count(distinct b), sum(c) from dqa_f3;
select count(distinct a) filter(where a > 1), count(distinct b), sum(c) from dqa_f3;

set gp_enable_agg_distinct_pruning = off;
set gp_eager_two_phase_agg = on;
explain (verbose on, costs off) select count(distinct a), count(distinct b), sum(c), sum(d), count(*) from dqa_f3;
select count(distinct a), count(distinct b), sum(c), sum(d), count(*) from dqa_f3;
select count(distinct c), count(distinct d), to_char(corr(distinct b, a), '9.99999999999999'), sum(b + a), count(*) from dqa_f3;
select count(distinct a), count(distinct b), sum(a), sum(b), count(*) from dqa_f3 group by c order by c;

drop table dqa_f3;

-- Test group key, more details could be found at 
-- https://github.com/warehouse-pg/warehouse-pg/pull/20
CREATE TABLE part_f (
    p_partkey     INT NOT NULL,
    p_brand       CHAR(10),
    p_type        VARCHAR(25),
    p_size        INT
) DISTRIBUTED BY (p_partkey);

CREATE TABLE partsupp_f (
    ps_partkey    INT,
    ps_suppkey    INT
) DISTRIBUTED BY (ps_partkey);

SET enable_groupagg = off;

EXPLAIN SELECT COUNT(DISTINCT ps_suppkey) AS supplier_cnt
FROM part_f, partsupp_f WHERE p_partkey = ps_partkey
GROUP BY p_brand, p_type, p_size ORDER BY supplier_cnt DESC;

DROP TABLE part_f;
DROP TABLE partsupp_f;

RESET enable_groupagg;

-- Test DQA with having clauses
CREATE TABLE sales (
  sale_key   varchar(50),
  cust_no    varchar(11),
  sale_date  date,
  sale_amt   numeric(18,3)
) DISTRIBUTED BY (sale_key);

INSERT INTO sales (sale_date, sale_key, cust_no, sale_amt)
SELECT
    '2026-04-01'::date + ((c + r) % (c % 7 + 1)) AS sale_date,
    'KEY-' || i AS sale_key,
    'C' || lpad((c + 1)::text, 4, '0') AS cust_no,
    ((c % 20 + 1) * 1000)::numeric(18,3) AS sale_amt
FROM (
    SELECT
        i,
        (i - 1) % 1000 AS c,
        (i - 1) / 1000 AS r
    FROM generate_series(1, 10000) s(i)
) sub;

EXPLAIN (COSTS OFF, VERBOSE)
SELECT count(*) FROM (
  SELECT cust_no, sum(sale_amt), count(distinct sale_date)
  FROM sales GROUP BY cust_no
  HAVING sum(sale_amt) >= 100000 AND count(distinct sale_date) >= 5
)as sub;

-- Without this patch, this SQL will output 78, which is not correct
SELECT count(*) FROM (
  SELECT cust_no, sum(sale_amt), count(distinct sale_date)
  FROM sales GROUP BY cust_no
  HAVING sum(sale_amt) >= 100000 AND count(distinct sale_date) >= 5
)as sub;

-- Test Multi-DQA with having clause
SET optimizer_enable_multiple_distinct_aggs=on;

EXPLAIN (COSTS OFF, VERBOSE)
SELECT count(*) FROM (
  SELECT cust_no, sum(distinct sale_amt), count(distinct sale_date)
  FROM sales GROUP BY cust_no
  HAVING sum(sale_amt) >= 100000 AND count(distinct sale_date) >= 5
)as sub;

SELECT count(*) FROM (
  SELECT cust_no, sum(distinct sale_amt), count(distinct sale_date)
  FROM sales GROUP BY cust_no
  HAVING sum(sale_amt) >= 100000 AND count(distinct sale_date) >= 5
)as sub;

DROP TABLE sales;

-----------------------------------------------------------------------------
-- Tests for multiple distinct-qualified aggregates
-----------------------------------------------------------------------------
CREATE SCHEMA IF NOT EXISTS schema_mdqa;
SET search_path = schema_mdqa, public;

SET optimizer_enable_multiple_distinct_aggs = on;

-----------------------------------------------------------------------------
-- Setup: two partitioned tables, one heap table.
-----------------------------------------------------------------------------

-- Partitioned, distributed by group-by key.
CREATE TABLE mdqa_part(
  a int,    -- group-by key + distribution key
  b int,    -- DISTINCT arg
  c int,    -- DISTINCT arg
  d int     -- unused unless explicitly referenced
)
DISTRIBUTED BY (a)
PARTITION BY RANGE(a) (
  START (0) END (100) EVERY (50),
  DEFAULT PARTITION other
);
INSERT INTO mdqa_part SELECT i, i%5, i%3, i%7 FROM generate_series(1, 100) i;
CREATE INDEX mdqa_part_b_idx ON mdqa_part(b);
ANALYZE mdqa_part;


-- Partitioned, distributed by a column NOT used in the query.
CREATE TABLE mdqa_dist_unused(
  a int,        -- group-by key
  b int,
  c int,
  dist_col int  -- distribution key, never referenced in any test query
)
DISTRIBUTED BY (dist_col)
PARTITION BY RANGE(a) (
  START (0) END (100) EVERY (50),
  DEFAULT PARTITION other
);
INSERT INTO mdqa_dist_unused SELECT i, i%5, i%3, i%11
  FROM generate_series(1, 100) i;
ANALYZE mdqa_dist_unused;


-- Non-partitioned control. Same shape, heap table.
CREATE TABLE mdqa_heap(a int, b int, c int, d int) DISTRIBUTED BY (a);
INSERT INTO mdqa_heap SELECT i, i%5, i%3, i%7 FROM generate_series(1, 100) i;
ANALYZE mdqa_heap;


-- Based on crashing query
CREATE TABLE orders(
  order_date  date,
  account_id  int,
  region      text,
  order_id    int,
  amount      numeric(15,2)
)
DISTRIBUTED BY (account_id)
PARTITION BY RANGE(order_date) (
  START ('2026-04-01'::date) END ('2026-04-08'::date) EVERY ('1 day'::interval),
  DEFAULT PARTITION other
);
INSERT INTO orders
  SELECT ('2026-04-01'::date + ((i % 7) || ' days')::interval)::date,
         i % 20,
         CASE WHEN i % 3 = 0 THEN 'NORTH' ELSE 'SOUTH' END,
         i,
         (i * 1000)::numeric(15,2)
  FROM generate_series(1, 200) i;
ANALYZE orders;


-----------------------------------------------------------------------------
-- Test 1 - minimal MDQA on partitioned table.
-----------------------------------------------------------------------------
EXPLAIN (COSTS OFF)
SELECT a,
       count(DISTINCT b) AS cnt_b,
       count(DISTINCT c) AS cnt_c
  FROM mdqa_part
 GROUP BY a;

-----------------------------------------------------------------------------
-- Test 2 - with selective predicate + index to encourage a dynamic scan.
-----------------------------------------------------------------------------
EXPLAIN (COSTS OFF)
SELECT a,
       count(DISTINCT b) AS cnt_b,
       count(DISTINCT c) AS cnt_c
  FROM mdqa_part
 WHERE b BETWEEN 0 AND 2
 GROUP BY a;

-----------------------------------------------------------------------------
-- Test 3 - system column (ctid) as a DISTINCT argument.
-- Validates the fix correctly INCLUDES referenced system columns in the
-- CTEproducer
-----------------------------------------------------------------------------
EXPLAIN (COSTS OFF)
SELECT a,
       count(DISTINCT ctid) AS distinct_rows,
       count(DISTINCT b)    AS distinct_b
  FROM mdqa_part
 GROUP BY a;

-----------------------------------------------------------------------------
-- Test 4 - group-by key referenced ONLY in GROUP BY clause —
-----------------------------------------------------------------------------
EXPLAIN (COSTS OFF)
SELECT count(DISTINCT b),
       count(DISTINCT c)
  FROM mdqa_part
 GROUP BY a;

-----------------------------------------------------------------------------
-- Test 5 - distribution key NOT referenced anywhere in the query.
-----------------------------------------------------------------------------
EXPLAIN (COSTS OFF)
SELECT a,
       count(DISTINCT b),
       count(DISTINCT c)
  FROM mdqa_dist_unused
 GROUP BY a;

-----------------------------------------------------------------------------
-- Test 6 - MDQA with NO GROUP BY (single global aggregation).
-----------------------------------------------------------------------------
EXPLAIN (COSTS OFF)
SELECT count(DISTINCT b),
       count(DISTINCT c)
  FROM mdqa_part;

-----------------------------------------------------------------------------
-- Test 7 - mix of agg functions
-----------------------------------------------------------------------------
EXPLAIN (COSTS OFF)
SELECT a,
       count(DISTINCT b) AS cnt_b,
       sum(DISTINCT c)   AS sum_c,
       avg(DISTINCT b)   AS avg_b,
       min(DISTINCT c)   AS min_c,
       max(DISTINCT d)   AS max_d,
       sum(d)            AS plain_sum_d
  FROM mdqa_part
 GROUP BY a
 ORDER BY a;

-----------------------------------------------------------------------------
-- Test 8 - MDQA over an inline view (subquery in FROM).
-----------------------------------------------------------------------------
EXPLAIN (COSTS OFF)
SELECT a,
       count(DISTINCT b) AS cnt_b,
       count(DISTINCT c) AS cnt_c
  FROM (SELECT a, b, c, d
          FROM mdqa_part
         WHERE d > 0) sub
 GROUP BY a
 ORDER BY a;

-----------------------------------------------------------------------------
-- Test 9 - NON-partitioned control for Test 1
-----------------------------------------------------------------------------
EXPLAIN (COSTS OFF)
SELECT a,
       count(DISTINCT b) AS cnt_b,
       count(DISTINCT c) AS cnt_c
  FROM mdqa_heap
 GROUP BY a;

-----------------------------------------------------------------------------
-- Test 10 - no GROUP BY, heap table.
-- Confirms the fix doesn't effect the empty-keys / heap path either.
-----------------------------------------------------------------------------
EXPLAIN (COSTS OFF)
SELECT count(DISTINCT b),
       count(DISTINCT c)
  FROM mdqa_heap;

-----------------------------------------------------------------------------
-- Test 11 - shape-equivalent reproducer of the crashing query
-----------------------------------------------------------------------------
EXPLAIN (COSTS OFF)
WITH qualified_accounts AS (
    SELECT o.account_id AS account_id
      FROM orders o
     WHERE o.order_date BETWEEN '2026-04-01'::date AND '2026-04-07'::date
       AND o.region = 'NORTH'
     GROUP BY o.account_id
    HAVING (sum(o.amount) >= 100000.0
            AND count(DISTINCT o.order_date) >= 5.0)
)
SELECT o1.account_id,
       sum(o1.amount)                AS amount_sum,
       count(DISTINCT o1.order_date) AS date_cnt,
       count(DISTINCT o1.account_id) AS account_cnt,
       count(DISTINCT o1.order_id)   AS order_cnt
  FROM orders o1
       JOIN qualified_accounts qa ON (o1.account_id = qa.account_id)
 WHERE o1.order_date BETWEEN '2026-04-01'::date AND '2026-04-07'::date
   AND o1.region = 'NORTH'
 GROUP BY o1.account_id;

-----------------------------------------------------------------------------
-- Test 12 - multi-column GROUP BY.
-----------------------------------------------------------------------------
EXPLAIN (COSTS OFF)
SELECT a, b,
       count(DISTINCT b) AS cnt_b,
       count(DISTINCT c) AS cnt_c
  FROM mdqa_part
 GROUP BY a, b;

-----------------------------------------------------------------------------
-- Test 13 - DQAs referenced from HAVING clause, not SELECT list.
-----------------------------------------------------------------------------
EXPLAIN (COSTS OFF)
SELECT a, sum(d) AS total
  FROM mdqa_part
 GROUP BY a
HAVING count(DISTINCT b) > 1
   AND count(DISTINCT c) > 1;

-----------------------------------------------------------------------------
-- Test 14 - LIST-partitioned table (not RANGE).
-----------------------------------------------------------------------------
CREATE TABLE mdqa_list_part(a int, b int, c int, d int)
DISTRIBUTED BY (a)
PARTITION BY LIST(a) (
  PARTITION p1 VALUES (1, 2, 3),
  PARTITION p2 VALUES (4, 5, 6),
  DEFAULT PARTITION other
);
INSERT INTO mdqa_list_part SELECT i, i%5, i%3, i%7
  FROM generate_series(1, 30) i;
ANALYZE mdqa_list_part;

EXPLAIN (COSTS OFF)
SELECT a,
       count(DISTINCT b) AS cnt_b,
       count(DISTINCT c) AS cnt_c
  FROM mdqa_list_part
 GROUP BY a;

-----------------------------------------------------------------------------
-- Test 15 - partition-eliminated query .
-- Confirms the narrowed producer still works when only a
-- subset of the partitions are reachable.
-----------------------------------------------------------------------------
EXPLAIN (COSTS OFF)
SELECT a,
       count(DISTINCT b) AS cnt_b,
       count(DISTINCT c) AS cnt_c
  FROM mdqa_part
 WHERE a >= 0 AND a < 50    -- prunes the [50,100) and DEFAULT partitions
 GROUP BY a;

-----------------------------------------------------------------------------
-- Test 16 - NULL handling in DQA arguments on a partitioned table.
-----------------------------------------------------------------------------
INSERT INTO mdqa_part VALUES
  (NULL, NULL, NULL, NULL),
  (50,   NULL, 1,    NULL),
  (51,   2,    NULL, 9);
ANALYZE mdqa_part;

EXPLAIN (COSTS OFF)
SELECT a,
       count(DISTINCT b) AS cnt_b,
       count(DISTINCT c) AS cnt_c,
       sum(DISTINCT b)   AS sum_b
  FROM mdqa_part
 GROUP BY a;

-----------------------------------------------------------------------------
-- Test 17 - DISTRIBUTED RANDOMLY + partitioned.
-----------------------------------------------------------------------------
CREATE TABLE mdqa_random_dist(a int, b int, c int, d int)
DISTRIBUTED RANDOMLY
PARTITION BY RANGE(a) (
  START (0) END (100) EVERY (50),
  DEFAULT PARTITION other
);
INSERT INTO mdqa_random_dist SELECT i, i%5, i%3, i%7
  FROM generate_series(1, 100) i;
ANALYZE mdqa_random_dist;

EXPLAIN (COSTS OFF)
SELECT a,
       count(DISTINCT b) AS cnt_b,
       count(DISTINCT c) AS cnt_c
  FROM mdqa_random_dist
 GROUP BY a;

-----------------------------------------------------------------------------
-- Test 18 - PRIMARY KEY on the group-by
-- column, with an unused non-key column.
-----------------------------------------------------------------------------
CREATE TABLE mdqa_pk_grpkey(a int PRIMARY KEY, b int, c int, d int)
DISTRIBUTED BY (a)
PARTITION BY RANGE(a) (
  START (0) END (100) EVERY (50),
  DEFAULT PARTITION other
);
INSERT INTO mdqa_pk_grpkey SELECT i, i%5, i%3, i%7
  FROM generate_series(1, 99) i;
ANALYZE mdqa_pk_grpkey;

EXPLAIN (COSTS OFF)
SELECT a,
       count(DISTINCT b) AS cnt_b,
       count(DISTINCT c) AS cnt_c
  FROM mdqa_pk_grpkey
 GROUP BY a;

-----------------------------------------------------------------------------
-- Test 19 - unused column is TEXT
-----------------------------------------------------------------------------
CREATE TABLE mdqa_text_col(a int, b int, c int, d text)
DISTRIBUTED BY (a)
PARTITION BY RANGE(a) (
  START (0) END (100) EVERY (50),
  DEFAULT PARTITION other
);
INSERT INTO mdqa_text_col
  SELECT i, i%5, i%3, 'row-' || i FROM generate_series(1, 100) i;
ANALYZE mdqa_text_col;

EXPLAIN (COSTS OFF)
SELECT a,
       count(DISTINCT b) AS cnt_b,
       count(DISTINCT c) AS cnt_c
  FROM mdqa_text_col
 GROUP BY a;

-----------------------------------------------------------------------------
-- Cleanup
-----------------------------------------------------------------------------
DROP TABLE mdqa_part;
DROP TABLE mdqa_dist_unused;
DROP TABLE mdqa_heap;
DROP TABLE mdqa_list_part;
DROP TABLE mdqa_random_dist;
DROP TABLE mdqa_pk_grpkey;
DROP TABLE mdqa_text_col;
DROP TABLE orders;
DROP SCHEMA schema_mdqa;
RESET search_path;
RESET optimizer_enable_multiple_distinct_aggs;

-----------------------------------------------------------------------------
-- End of tests for multiple distinct-qualified aggregates
-----------------------------------------------------------------------------

-----------------------------------------------------------------------------
-- A DISTINCT argument that cannot be hashed (money, a row value) after one
-- that can.  The multi-stage plans de-duplicate the DISTINCT arguments by
-- hashing, so they must not be used for any of the aggregates.
-----------------------------------------------------------------------------
create table dqa_nohash (id int, c int, r int, p money) distributed by (id);
insert into dqa_nohash
  select g, g % 50, g % 3, ((g % 97) || '.50')::money
  from generate_series(1, 2000) g;
analyze dqa_nohash;
-- distributed by the first DISTINCT argument
create table dqa_nohash_c (like dqa_nohash) distributed by (c);
insert into dqa_nohash_c select * from dqa_nohash;
analyze dqa_nohash_c;

explain (costs off)
select count(*), count(distinct c), count(distinct p) from dqa_nohash;
select count(*), count(distinct c), count(distinct p) from dqa_nohash;
select count(*), count(distinct c), count(distinct (c, r)) from dqa_nohash;
select r, count(*), count(distinct c), count(distinct p) from dqa_nohash
  group by r order by r;
explain (costs off)
select count(*), count(distinct c), count(distinct p) from dqa_nohash_c;
select count(*), count(distinct c), count(distinct p) from dqa_nohash_c;
-- the argument that cannot be hashed is third.  The planner picks the
-- plan in question only with gp_enable_agg_distinct_pruning on.
reset gp_enable_agg_distinct_pruning;
select count(distinct c), count(distinct r), count(distinct (c, p))
  from dqa_nohash;
-- and only in HAVING
select count(distinct c) from dqa_nohash having count(distinct p) = 97;
select count(distinct c) filter (where r = 1), count(distinct p)
  from dqa_nohash;
-- the argument that cannot be hashed is first
select count(distinct p), count(distinct c), count(*) from dqa_nohash;

drop table dqa_nohash;
drop table dqa_nohash_c;

-----------------------------------------------------------------------------
-- DISTINCT aggregates with the same argument, where only a later one has a
-- FILTER.  The plan that keeps one row per value of the argument must not
-- be used: the FILTER has to see all rows.
-----------------------------------------------------------------------------
create table dqa_filter_later (id int, c int, r int) distributed by (id);
insert into dqa_filter_later
  select g, g % 50, g % 3 from generate_series(1, 2000) g;
analyze dqa_filter_later;

explain (costs off)
select count(distinct c), count(distinct c) filter (where r = 1)
  from dqa_filter_later;
select count(distinct c), count(distinct c) filter (where r = 1)
  from dqa_filter_later;
select count(distinct c), sum(distinct c) filter (where id <= 10), count(*)
  from dqa_filter_later;
select count(distinct c), count(distinct c) filter (where r = 1),
       count(distinct c) filter (where id < 10)
  from dqa_filter_later;
select r, count(distinct c), count(distinct c) filter (where id % 7 = 0)
  from dqa_filter_later group by r order by r;
-- the FILTER on the first one
select count(distinct c) filter (where r = 1), count(distinct c)
  from dqa_filter_later;

drop table dqa_filter_later;

-----------------------------------------------------------------------------
-- A plain aggregate with DISTINCT aggregates on different arguments, no
-- GROUP BY, and no input rows.  The result is one row, also with the
-- multi-stage plan.
-----------------------------------------------------------------------------
create table dqa_empty (id int, c int, t text, n int) distributed by (id);

-- an empty table that was never analyzed, with the default settings
reset gp_eager_two_phase_agg;
explain (costs off)
select count(*), count(distinct c), count(distinct t) from dqa_empty;
select count(*), count(distinct c), count(distinct t) from dqa_empty;
select sum(n), count(distinct c), count(distinct t) from dqa_empty;
select count(*), count(distinct c), count(distinct t) from dqa_empty
  having count(*) = 0;
select count(*), count(distinct c), count(distinct t) from dqa_empty
  having count(*) > 0;
-- with GROUP BY there is no row
select n, count(*), count(distinct c), count(distinct t) from dqa_empty
  group by n;

-- a filter that removes all rows
insert into dqa_empty
  select g, g % 5, 't' || g % 7, g from generate_series(1, 1000) g;
analyze dqa_empty;
set gp_eager_two_phase_agg = on;
explain (costs off)
select count(*), count(distinct c), count(distinct t) from dqa_empty
  where n < 0;
select count(*), count(distinct c), count(distinct t) from dqa_empty
  where n < 0;
select count(*), count(distinct c), count(distinct t) from dqa_empty;
reset gp_eager_two_phase_agg;

drop table dqa_empty;

-----------------------------------------------------------------------------
-- DISTINCT aggregates on different arguments, where the argument of one is
-- also output as it is without being a grouping column: a column that the
-- primary key in GROUP BY determines.  It keeps its value in the result.
-----------------------------------------------------------------------------
create table dqa_keep (id int primary key, c int, n int);
insert into dqa_keep select g, g % 3, g * 10 from generate_series(1, 6) g;
analyze dqa_keep;
create table dqa_keep_part (id int, c int, t text, n int,
                            primary key (id, c)) distributed by (id)
  partition by list (c) (partition a values (0), partition b values (1, 2));
insert into dqa_keep_part
  select g, g % 3, 't' || g % 7, g % 2 from generate_series(1, 3000) g;
analyze dqa_keep_part;

set gp_eager_two_phase_agg = on;
-- on a single table
explain (costs off)
select id, n, count(distinct n), count(distinct c) from dqa_keep group by id;
select id, n, count(distinct n), count(distinct c) from dqa_keep
  group by id order by id;
-- the same inside an expression and in HAVING
select id, n + 1, count(distinct n), count(distinct c) from dqa_keep
  group by id having n > 20 order by id;
-- above a join
select k.id, k.n, count(distinct k.n), count(distinct p.t)
  from dqa_keep k join dqa_keep_part p on p.id % 6 + 1 = k.id
  group by k.id order by k.id;
-- a partitioned table with a primary key of two columns
select id, c, n, count(distinct n), count(distinct t) from dqa_keep_part
  where id <= 4 group by id, c order by id;

-- A GROUP BY expression is kept as a whole.  The columns inside it are not,
-- or the other DISTINCT aggregates would count more values.
select n + c, count(distinct n), count(distinct c), count(distinct id)
  from dqa_keep_part where n + c = 2 group by n + c;
reset gp_eager_two_phase_agg;

drop table dqa_keep;
drop table dqa_keep_part;
