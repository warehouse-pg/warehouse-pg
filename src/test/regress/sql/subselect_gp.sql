-- start_matchsubs
-- m/\(cost=.*\)/
-- s/\(cost=.*\)//
--
-- m/\(slice.*\)/
-- s/\(slice.*\)//
-- end_matchsubs
-- start_ignore
create schema subselect_gp;
set search_path to subselect_gp, public;
-- end_ignore
set optimizer_enable_coordinator_only_queries = on;
set optimizer_segments = 3;
set optimizer_nestloop_factor = 1.0;

--
-- Base tables for CSQ tests
--

drop table if exists csq_t1_base;
create table csq_t1_base(x int, y int) distributed by (x);

insert into csq_t1_base values(1,2);
insert into csq_t1_base values(2,1);
insert into csq_t1_base values(4,2);

drop table if exists csq_t2_base;
create table csq_t2_base(x int, y int) distributed by (x);

insert into csq_t2_base values(3,2);
insert into csq_t2_base values(3,2);
insert into csq_t2_base values(3,2);
insert into csq_t2_base values(3,2);
insert into csq_t2_base values(3,1);


--
-- Correlated subqueries
--

drop table if exists csq_t1;
drop table if exists csq_t2;

create table csq_t1(x int, y int) distributed by (x);
create table csq_t2(x int, y int) distributed by (x);

insert into csq_t1 select * from csq_t1_base;
insert into csq_t2 select * from csq_t2_base;

select * from csq_t1 where csq_t1.x >ALL (select csq_t2.x from csq_t2 where csq_t2.y=csq_t1.y) order by 1; -- expected (4,2)

--
-- correlations in the targetlist
--

select csq_t1.x, (select sum(bar.x) from csq_t1 bar where bar.x >= csq_t1.x) as sum from csq_t1 order by csq_t1.x;

select csq_t1.x, (select sum(bar.x) from csq_t1 bar where bar.x = csq_t1.x) as sum from csq_t1 order by csq_t1.x;

select csq_t1.x, (select bar.x from csq_t1 bar where bar.x = csq_t1.x) as sum from csq_t1 order by csq_t1.x;

--
-- Correlated subquery in the targetlist: PlaceHolderVar
--

drop table if exists sub_phv;

create table sub_phv(a int, b int) distributed by (a);

insert into sub_phv values(1,1),(2,2);

explain(costs off)
select *, (select ss.y as z from sub_phv t3 limit 1) from sub_phv t1 left join
(select a as x, 42 as y from sub_phv t2) ss on t1.b = ss.x order by 1,2;

select *, (select ss.y as z from sub_phv t3 limit 1) from sub_phv t1 left join 
(select a as x, 42 as y from sub_phv t2) ss on t1.b = ss.x order by 1,2;

--
-- CSQs with partitioned tables
--

drop table if exists csq_t1;
drop table if exists csq_t2;

create table csq_t1(x int, y int) 
distributed by (x)
partition by range (y) ( start (0) end (4) every (1))
;

create table csq_t2(x int, y int) 
distributed by (x)
partition by range (y) ( start (0) end (4) every (1))
;

insert into csq_t1 select * from csq_t1_base;
insert into csq_t2 select * from csq_t2_base;

explain select * from csq_t1 where csq_t1.x >ALL (select csq_t2.x from csq_t2 where csq_t2.y=csq_t1.y) order by 1;

select * from csq_t1 where csq_t1.x >ALL (select csq_t2.x from csq_t2 where csq_t2.y=csq_t1.y) order by 1; -- expected (4,2)

drop table if exists csq_t1;
drop table if exists csq_t2;
drop table if exists csq_t1_base;
drop table if exists csq_t2_base;

--
-- Multi-row subqueries
--

drop table if exists mrs_t1;
create table mrs_t1(x int) distributed by (x);

insert into mrs_t1 select generate_series(1,20);
analyze mrs_t1;

explain select * from mrs_t1 where exists (select x from mrs_t1 where x < -1);
select * from mrs_t1 where exists (select x from mrs_t1 where x < -1) order by 1;

explain select * from mrs_t1 where exists (select x from mrs_t1 where x = 1);
select * from mrs_t1 where exists (select x from mrs_t1 where x = 1) order by 1;

explain select * from mrs_t1 where x in (select x-95 from mrs_t1) or x < 5;
select * from mrs_t1 where x in (select x-95 from mrs_t1) or x < 5 order by 1;

drop table if exists mrs_t1;

--
-- Multi-row subquery from MSTR
--
drop table if exists mrs_u1;
drop table if exists mrs_u2;

create TABLE mrs_u1 (a int, b int);
create TABLE mrs_u2 (a int, b int);

insert into mrs_u1 values (1,2),(11,22);
insert into mrs_u2 values (1,2),(11,22),(33,44);

select * from mrs_u1 join mrs_u2 on mrs_u1.a=mrs_u2.a where mrs_u1.a in (1,11) or mrs_u2.a in (select a from mrs_u1 where a=1) order by 1;

drop table if exists mrs_u1;
drop table if exists mrs_u2;

--
-- Set correct motion type for the subquery
--

drop table if exists gs_tab;

create table gs_tab(a int, b int, c int) distributed by (a);
insert into gs_tab values (1,1,1),(2,2,2);
explain(costs off)
select a from gs_tab t1 where b in
	(select b from gs_tab t2 where c in
		(select c from gs_tab t3)
		or (c >= 2))
	or (b <= 3)
order by a;

select a from gs_tab t1 where b in
	(select b from gs_tab t2 where c in
		(select c from gs_tab t3)
		or (c >= 2))
	or (b <= 3)
order by a;

drop table if exists gs_tab;

--
-- MPP-13758
--

drop table if exists csq_m1;
create table csq_m1();
set allow_system_table_mods=true;
delete from gp_distribution_policy where localoid='csq_m1'::regclass;
reset allow_system_table_mods;
alter table csq_m1 add column x int;
insert into csq_m1 values(1);
analyze csq_m1;

drop table if exists csq_d1;
create table csq_d1(x int) distributed by (x);
insert into csq_d1 select * from csq_m1;
analyze csq_d1;

explain select array(select x from csq_m1); -- no initplan
select array(select x from csq_m1); -- {1}

explain select array(select x from csq_d1); -- initplan
select array(select x from csq_d1); -- {1}

--
-- CSQs involving coordinator-only and distributed tables
--

drop table if exists t3cozlib;

create table t3cozlib (c1 int , c2 varchar) with (appendonly=true, compresstype=zlib, orientation=column) distributed by (c1);

drop table if exists pg_attribute_storage;

create table pg_attribute_storage (attrelid int, attnum int, attoptions text[]) distributed by (attrelid);

insert into pg_attribute_storage values ('t3cozlib'::regclass, 1, E'{\'something\'}');
insert into pg_attribute_storage values ('t3cozlib'::regclass, 2, E'{\'something2\'}');

SELECT a.attname
, pg_catalog.format_type(a.atttypid, a.atttypmod)

, ( SELECT substring(pg_catalog.pg_get_expr(d.adbin, d.adrelid) for 128)
 FROM pg_catalog.pg_attrdef d
WHERE d.adrelid = a.attrelid AND d.adnum = a.attnum AND a.atthasdef
)
, a.attnotnull
, a.attnum
, a.attstorage
, pg_catalog.col_description(a.attrelid, a.attnum)
, ( SELECT s.attoptions
FROM pg_attribute_storage s
WHERE s.attrelid = a.attrelid AND s.attnum = a.attnum
) newcolumn

FROM pg_catalog.pg_attribute a
WHERE a.attrelid = 't3cozlib'::regclass AND a.attnum > 0 AND NOT a.attisdropped
ORDER BY a.attnum
; -- expect to see 2 rows

--
-- More CSQs involving coordinator-only and distributed relations
--

drop table if exists csq_m1;
create table csq_m1();
set allow_system_table_mods=true;
delete from gp_distribution_policy where localoid='csq_m1'::regclass;
reset allow_system_table_mods;
alter table csq_m1 add column x int;
insert into csq_m1 values(1),(2),(3);
analyze csq_m1;

drop table if exists csq_d1;
create table csq_d1(x int) distributed by (x);
insert into csq_d1 select * from csq_m1 where x < 3;
insert into csq_d1 values(4);
analyze csq_d1;

select * from csq_m1;
select * from csq_d1;

--
-- outer plan node is coordinator-only and CSQ has distributed relation
--

explain select * from csq_m1 where x not in (select x from csq_d1) or x < -100; -- gather motion
select * from csq_m1 where x not in (select x from csq_d1) or x < -100; -- (3)

--
-- outer plan node is coordinator-only and CSQ has distributed relation
--

explain select * from csq_d1 where x not in (select x from csq_m1) or x < -100; -- broadcast motion
select * from csq_d1 where x not in (select x from csq_m1) or x < -100; -- (4)

-- drop csq_m1 since we deleted its gp_distribution_policy entry
drop table csq_m1;

--
-- MPP-14441 Don't lose track of initplans
--
drop table if exists csq_t1;
CREATE TABLE csq_t1 (a int, b int, c int, d int, e text) DISTRIBUTED BY (a);
INSERT INTO csq_t1 SELECT i, i/3, i%2, 100-i, 'text'||i  FROM generate_series(1,100) i;

select count(*) from csq_t1 t1 where a > (SELECT x.b FROM ( select avg(a)::int as b,'haha'::text from csq_t1 t2 where t2.a=t1.d) x ) ;

select count(*) from csq_t1 t1 where a > ( select avg(a)::int from csq_t1 t2 where t2.a=t1.d) ;

--
-- correlation in a func expr
--
CREATE OR REPLACE FUNCTION csq_f(a int) RETURNS int AS $$ select $1 $$ LANGUAGE SQL CONTAINS SQL;
DROP TABLE IF EXISTS csq_r;
CREATE TABLE csq_r(a int) distributed by (a);
INSERT INTO csq_r VALUES (1);

-- subqueries shouldn't be pulled into a join if the from clause has a function call
-- with a correlated argument

-- force_explain
explain SELECT * FROM csq_r WHERE a IN (SELECT * FROM csq_f(csq_r.a));

SELECT * FROM csq_r WHERE a IN (SELECT * FROM csq_f(csq_r.a));

-- force_explain
explain SELECT * FROM csq_r WHERE a not IN (SELECT * FROM csq_f(csq_r.a));

SELECT * FROM csq_r WHERE a not IN (SELECT * FROM csq_f(csq_r.a));

-- force_explain
explain SELECT * FROM csq_r WHERE exists (SELECT * FROM csq_f(csq_r.a));

SELECT * FROM csq_r WHERE exists (SELECT * FROM csq_f(csq_r.a));

-- force_explain
explain SELECT * FROM csq_r WHERE not exists (SELECT * FROM csq_f(csq_r.a));

SELECT * FROM csq_r WHERE not exists (SELECT * FROM csq_f(csq_r.a));

-- force_explain
explain SELECT * FROM csq_r WHERE a > (SELECT csq_f FROM csq_f(csq_r.a) limit 1);

SELECT * FROM csq_r WHERE a > (SELECT csq_f FROM csq_f(csq_r.a) limit 1);

-- force_explain
explain SELECT * FROM csq_r WHERE a < ANY (SELECT csq_f FROM csq_f(csq_r.a));

SELECT * FROM csq_r WHERE a < ANY (SELECT csq_f FROM csq_f(csq_r.a));

-- force_explain
explain SELECT * FROM csq_r WHERE a <= ALL (SELECT csq_f FROM csq_f(csq_r.a));

SELECT * FROM csq_r WHERE a <= ALL (SELECT csq_f FROM csq_f(csq_r.a));

-- force_explain
explain SELECT * FROM csq_r WHERE a IN (SELECT csq_f FROM csq_f(csq_r.a),csq_r);

SELECT * FROM csq_r WHERE a IN (SELECT csq_f FROM csq_f(csq_r.a),csq_r);

--
-- Test pullup of expr CSQs to joins
--

--
-- Test data
--

drop table if exists csq_pullup;
create table csq_pullup(t text, n numeric, i int, v varchar(10)) distributed by (t);
insert into csq_pullup values ('abc',1, 2, 'xyz');
analyze csq_pullup;
insert into csq_pullup values ('xyz',2, 3, 'def');  
insert into csq_pullup values ('def',3, 1, 'abc'); 
--
-- Expr CSQs to joins
--

--
-- text, text
--

explain select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.t=t1.t);

select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.t=t1.t);

--
-- text, varchar
--

explain select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.t=t1.v);

select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.t=t1.v);

--
-- numeric, numeric
--

explain select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.n=t1.n);

select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.n=t1.n);

--
-- function(numeric), function(numeric)
--

explain select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.n + 1=t1.n + 1);

select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.n + 1=t1.n + 1);


--
-- function(numeric), function(int)
--

explain select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.n + 1=t1.i + 1);

select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.n + 1=t1.i + 1);

--
-- Test a few cases where pulling up an aggregate subquery is not possible
--

-- subquery contains a LIMIT
explain select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.t=t1.t LIMIT 1);

select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.t=t1.t LIMIT 1);

-- subquery contains a HAVING clause
explain select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.t=t1.t HAVING count(*) < 10);

select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.t=t1.t HAVING count(*) < 10);

-- subquery contains quals of form 'function(outervar, innervar1) = innvervar2'
explain select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.n + t1.n =t1.i);

select * from csq_pullup t0 where 1= (select count(*) from csq_pullup t1 where t0.n + t1.n =t1.i);


--
-- NOT EXISTS CSQs to joins
--

--
-- text, text
--

explain select * from csq_pullup t0 where not exists (select 1 from csq_pullup t1 where t0.t=t1.t and t1.i = 1);

select * from csq_pullup t0 where not exists (select 1 from csq_pullup t1 where t0.t=t1.t and t1.i = 1);

--
-- int, function(int)
--

explain select * from csq_pullup t0 where not exists (select 1 from csq_pullup t1 where t0.i=t1.i + 1);

select * from csq_pullup t0 where not exists (select 1 from csq_pullup t1 where t0.i=t1.i + 1);

--
-- wrong results bug MPP-16477
--

drop table if exists subselect_t1;
drop table if exists subselect_t2;

create table subselect_t1(x int) distributed by (x);
insert into subselect_t1 values(1),(2);

create table subselect_t2(y int) distributed by (y);
insert into subselect_t2 values(1),(2),(2);

analyze subselect_t1;
analyze subselect_t2;

explain select * from subselect_t1 where x in (select y from subselect_t2);

select * from subselect_t1 where x in (select y from subselect_t2);

-- start_ignore
-- Known_opt_diff: MPP-21351
-- end_ignore
explain select * from subselect_t1 where x in (select y from subselect_t2 union all select y from subselect_t2);

select * from subselect_t1 where x in (select y from subselect_t2 union all select y from subselect_t2);

explain select count(*) from subselect_t1 where x in (select y from subselect_t2);

select count(*) from subselect_t1 where x in (select y from subselect_t2);

-- start_ignore
-- Known_opt_diff: MPP-21351
-- end_ignore
explain select count(*) from subselect_t1 where x in (select y from subselect_t2 union all select y from subselect_t2);

select count(*) from subselect_t1 where x in (select y from subselect_t2 union all select y from subselect_t2);

select count(*) from 
       ( select 1 as FIELD_1 union all select 2 as FIELD_1 ) TABLE_1 
       where FIELD_1 in ( select 1 as FIELD_1 union all select 1 as FIELD_1 union all select 1 as FIELD_1 );
       
--
-- Query was deadlocking because of not squelching subplans (MPP-18936)
--
drop table if exists t1; 
drop table if exists t2; 
drop table if exists t3; 
drop table if exists t4; 

CREATE TABLE t1 AS (SELECT generate_series(1, 5000) AS i, generate_series(5001, 10000) AS j);
CREATE TABLE t2 AS (SELECT * FROM t1 WHERE gp_segment_id = 0);
CREATE TABLE t3 AS (SELECT * FROM t1 WHERE gp_segment_id = 1);
CREATE TABLE t4 (i1 int, i2 int); 

set gp_interconnect_queue_depth=1;

-- This query was deadlocking on a 2P system
INSERT INTO t4 
(
SELECT t1.i, (SELECT t3.i FROM t3 WHERE t3.i + 1 = t1.i + 1)
FROM t1, t3
WHERE t1.i = t3.i
)
UNION
(
SELECT t1.i, (SELECT t2.i FROM t2 WHERE t2.i + 1 = t1.i + 1)
FROM t1, t2
WHERE t1.i = t2.i
);

drop table if exists t1; 
drop table if exists t2; 
drop table if exists t3; 
drop table if exists t4; 

--
-- Initplans with no corresponding params should be removed MPP-20600
--

drop table if exists t1;
drop table if exists t2;

create table t1(a int);
create table t2(b int);

select * from t1 where a=1 and a=2 and a > (select t2.b from t2);

explain select * from t1 where a=1 and a=2 and a > (select t2.b from t2);

explain select * from t1 where a=1 and a=2 and a > (select t2.b from t2)
union all
select * from t1 where a=1 and a=2 and a > (select t2.b from t2);

select * from t1 where a=1 and a=2 and a > (select t2.b from t2)
union all
select * from t1 where a=1 and a=2 and a > (select t2.b from t2);

explain select * from t1,
(select * from t1 where a=1 and a=2 and a > (select t2.b from t2)) foo
where t1.a = foo.a;

select * from t1,
(select * from t1 where a=1 and a=2 and a > (select t2.b from t2)) foo
where t1.a = foo.a;

--
-- Correlated subqueries with limit/offset clause must not be pulled up as join
--
insert into t1 values (1);
insert into t2 values (1);
explain select 1 from t1 where a in (select b from t2 where a = 1 limit 1);
explain select 1 from t1 where a in (select b from t2 where a = 1 offset 1);
select 1 from t1 where a in (select b from t2 where a = 1 limit 1);
select 1 from t1 where a in (select b from t2 where a = 1 offset 1);

drop table if exists t1;
drop table if exists t2;

--
-- Test for a bug we used to have with eliminating InitPlans. The subplan,
-- (select max(content) from y), was eliminated when it shouldn't have been.
-- The query is supposed to return 0 rows, but returned > 0 when the bug was
-- present.
--
CREATE TABLE initplan_x (i int4, t text);
insert into initplan_x values
 (1, 'foobar1'),
 (2, 'foobar2'),
 (3, 'foobar3'),
 (4, 'foobar4'),
 (5, 'foobar5');

CREATE TABLE initplan_y (content int4);
insert into initplan_y values (5);

select i, t from initplan_x
except
select g, t from initplan_x,
                 generate_series(0, (select max(content) from initplan_y)) g
order by 1;

drop table if exists initplan_x;
drop table if exists initplan_y;

--
-- Test Initplans that return multiple params.
--
create table initplan_test(i int, j int, m int);
insert into initplan_test values (1,1,1);
select * from initplan_test where row(j, m) = (select j, m from initplan_test where i = 1);

drop table initplan_test;

--
-- apply parallelization for subplan MPP-24563
--
create table t1_mpp_24563 (id int, value int) distributed by (id);
insert into t1_mpp_24563 values (1, 3);

create table t2_mpp_24563 (id int, value int, seq int) distributed by (id);
insert into t2_mpp_24563 values (1, 7, 5);

explain select row_number() over (order by seq asc) as id, foo.cnt
from
(select seq, (select count(*) from t1_mpp_24563 t1 where t1.id = t2.id) cnt from
	t2_mpp_24563 t2 where value = 7) foo;

drop table t1_mpp_24563;
drop table t2_mpp_24563;

--
-- MPP-20470 update the flow of node after parallelizing subplan.
--
CREATE TABLE t_mpp_20470 (
    col_date timestamp without time zone,
    col_name character varying(6),
    col_expiry date
) DISTRIBUTED BY (col_date) PARTITION BY RANGE(col_date)
(
START ('2013-05-10 00:00:00'::timestamp without time zone) END ('2013-05-11
	00:00:00'::timestamp without time zone) WITH (tablename='t_mpp_20470_ptr1', appendonly=false ),
START ('2013-05-24 00:00:00'::timestamp without time zone) END ('2013-05-25
	00:00:00'::timestamp without time zone) WITH (tablename='t_mpp_20470_ptr2', appendonly=false )
);

COPY t_mpp_20470 from STDIN delimiter '|' null '';
2013-05-10 00:00:00|OPTCUR|2013-05-29
2013-05-10 04:35:20|OPTCUR|2013-05-29
2013-05-24 03:10:30|FUTCUR|2014-04-28
2013-05-24 05:32:34|OPTCUR|2013-05-29
\.

create view v1_mpp_20470 as
SELECT
CASE
	WHEN  b.col_name::text = 'FUTCUR'::text
	THEN  ( SELECT count(a.col_expiry) AS count FROM t_mpp_20470 a WHERE
		a.col_name::text = b.col_name::text)::text
	ELSE 'Q2'::text END  AS  cc,  1 AS nn
FROM t_mpp_20470 b;

explain SELECT  cc, sum(nn) over() FROM v1_mpp_20470;

drop view v1_mpp_20470;
drop table t_mpp_20470;

create table tbl_25484(id int, num int) distributed by (id);
insert into tbl_25484 values(1, 1), (2, 2), (3, 3);
select id from tbl_25484 where 3 = (select 3 where 3 = (select num));
drop table tbl_25484;
reset optimizer_segments;
reset optimizer_nestloop_factor;

--
-- Test case that once triggered a bug in the IN-clause pull-up code.
--
SELECT p.id
    FROM (SELECT * FROM generate_series(1,10) id
          WHERE id IN (
              SELECT 1
              UNION ALL
              SELECT 0)) p;

--
-- Verify another bug in the IN-clause pull-up code. This returned some
-- rows from xsupplier twice, because of a bug in detecting whether a
-- Redistribute node was needed.
--
CREATE TABLE xlineitem (l_orderkey int4, l_suppkey int4) distributed by (l_orderkey);
insert into xlineitem select g+3, g from generate_series(10,100) g;
insert into xlineitem select g+1, g from generate_series(10,100) g;
insert into xlineitem select g, g from generate_series(10,100) g;

CREATE TABLE xsupplier (s_suppkey int4, s_name text) distributed by (s_suppkey);
insert into xsupplier select g, 'foo' || g from generate_series(1,10) g;

select s_name from xsupplier
where s_suppkey in (
  select g.l_suppkey from xlineitem g
) ;

--
-- Another case that failed at one point. (A planner bug in pulling up a
-- subquery with constant distribution key, 1, in the outer queries.)
--
create table nested_in_tbl(tc1 int, tc2 int) distributed by (tc1);
select * from nested_in_tbl t1  where tc1 in
  (select 1 from nested_in_tbl t2 where tc1 in
    (select 1 from nested_in_tbl t3 where t3.tc2 = t2.tc2));
drop table nested_in_tbl;

--
-- Window query with a function scan that has non-correlated subquery.
--
SELECT rank() over (partition by min(c) order by min(c)) AS p_rank FROM (SELECT d AS c FROM (values(1)) d1, generate_series(0,(SELECT 2)) AS d) tt GROUP BY c;

--
-- Remove unused subplans
--
create table foo(a int, b int) distributed by (a) partition by range(b) (start(1) end(3) every(1));
create table bar(a int, b int) distributed by (a);

with CT as (select a from foo except select a from bar)
select * from foo
where exists (select 1 from CT where CT.a = foo.a);

drop table foo;
drop table bar;

--
-- Multiple SUBPLAN nodes referring to the same plan_id
--
CREATE TABLE bar_s (c integer, d character varying(10));
INSERT INTO bar_s VALUES (9,9);
ANALYZE bar_s;
SELECT * FROM bar_s T1 WHERE c = (SELECT max(c) FROM bar_s T2 WHERE T2.d = T1.d GROUP BY c) AND c < 10;
CREATE TABLE foo_s (a integer, b integer)  PARTITION BY RANGE(b)
    (PARTITION sub_one START (1) END (10),
     PARTITION sub_two START (11) END (22));
INSERT INTO foo_s VALUES (9,9);
INSERT INTO foo_s VALUES (2,9);
SELECT bar_s.c from bar_s, foo_s WHERE foo_s.a=2 AND foo_s.b = (SELECT max(b) FROM foo_s WHERE bar_s.c = 9);
CREATE TABLE baz_s (i int4);
INSERT INTO baz_s VALUES (9);
ANALYZE baz_s;

-- In this query, the planner avoids using SubPlan 1 in the qual in the join,
-- because it avoids picking SubPlans from an equivalence class, when it has
-- other choices.
SELECT bar_s.c FROM bar_s, foo_s WHERE foo_s.b = (SELECT max(i) FROM baz_s WHERE bar_s.c = 9) AND foo_s.b = bar_s.d::int4;

-- Same as above, but with another subquery, so it must use a SubPlan. There
-- are two references to the same SubPlan in the plan, on different slices.
explain SELECT bar_s.c FROM bar_s, foo_s WHERE foo_s.b = (SELECT max(i) FROM baz_s WHERE bar_s.c = 9) AND foo_s.b = (select bar_s.d::int4);
SELECT bar_s.c FROM bar_s, foo_s WHERE foo_s.b = (SELECT max(i) FROM baz_s WHERE bar_s.c = 9) AND foo_s.b = (select bar_s.d::int4);

DROP TABLE bar_s;
DROP TABLE foo_s;
DROP TABLE baz_s;

--
-- EXPLAIN tests for queries in subselect.sql to significant plan changes
--

-- Set up some simple test tables

CREATE TABLE SUBSELECT_TBL (
  f1 integer,
  f2 integer,
  f3 float
);

INSERT INTO SUBSELECT_TBL VALUES (1, 2, 3);
INSERT INTO SUBSELECT_TBL VALUES (2, 3, 4);
INSERT INTO SUBSELECT_TBL VALUES (3, 4, 5);
INSERT INTO SUBSELECT_TBL VALUES (1, 1, 1);
INSERT INTO SUBSELECT_TBL VALUES (2, 2, 2);
INSERT INTO SUBSELECT_TBL VALUES (3, 3, 3);
INSERT INTO SUBSELECT_TBL VALUES (6, 7, 8);
INSERT INTO SUBSELECT_TBL VALUES (8, 9, NULL);

ANALYZE SUBSELECT_TBL;

-- Uncorrelated subselects

EXPLAIN SELECT '' AS six, f1 AS "Uncorrelated Field" FROM SUBSELECT_TBL
  WHERE f1 IN (SELECT f2 FROM SUBSELECT_TBL) ORDER BY 2;

EXPLAIN SELECT '' AS six, f1 AS "Uncorrelated Field" FROM SUBSELECT_TBL
  WHERE f1 IN (SELECT f2 FROM SUBSELECT_TBL WHERE
    f2 IN (SELECT f1 FROM SUBSELECT_TBL)) ORDER BY 2;

EXPLAIN SELECT '' AS three, f1, f2
  FROM SUBSELECT_TBL
  WHERE (f1, f2) NOT IN (SELECT f2, CAST(f3 AS int4) FROM SUBSELECT_TBL
                         WHERE f3 IS NOT NULL) ORDER BY 2,3;

ANALYZE tenk1;
EXPLAIN SELECT * FROM tenk1 a, tenk1 b
WHERE (a.unique1,b.unique2) IN (SELECT unique1,unique2 FROM tenk1 c);

-- Correlated subselects

EXPLAIN SELECT '' AS six, f1 AS "Correlated Field", f2 AS "Second Field"
  FROM SUBSELECT_TBL upper
  WHERE f1 IN (SELECT f2 FROM SUBSELECT_TBL WHERE f1 = upper.f1) ORDER BY 2,3;

EXPLAIN SELECT '' AS six, f1 AS "Correlated Field", f3 AS "Second Field"
  FROM SUBSELECT_TBL upper
  WHERE f1 IN
    (SELECT f2 FROM SUBSELECT_TBL WHERE CAST(upper.f2 AS float) = f3) ORDER BY 2,3;

EXPLAIN SELECT '' AS six, f1 AS "Correlated Field", f3 AS "Second Field"
  FROM SUBSELECT_TBL upper
  WHERE f3 IN (SELECT upper.f1 + f2 FROM SUBSELECT_TBL
               WHERE f2 = CAST(f3 AS integer)) ORDER BY 2,3;

EXPLAIN SELECT '' AS five, f1 AS "Correlated Field"
  FROM SUBSELECT_TBL
  WHERE (f1, f2) IN (SELECT f2, CAST(f3 AS int4) FROM SUBSELECT_TBL
                     WHERE f3 IS NOT NULL) ORDER BY 2;

-- Test simplify group-by/order-by inside subquery if sublink pull-up is possible
EXPLAIN SELECT '' AS six, f1 AS "Correlated Field", f2 AS "Second Field"
  FROM SUBSELECT_TBL upper
  WHERE f1 IN (SELECT f2 FROM SUBSELECT_TBL WHERE f1 = upper.f1 GROUP BY f2);

EXPLAIN SELECT '' AS six, f1 AS "Correlated Field", f2 AS "Second Field"
  FROM SUBSELECT_TBL upper
  WHERE f1 IN (SELECT f2 FROM SUBSELECT_TBL WHERE f1 = upper.f1  GROUP BY f2 LIMIT 3);

EXPLAIN SELECT '' AS six, f1 AS "Correlated Field", f2 AS "Second Field"
  FROM SUBSELECT_TBL upper
  WHERE f1 IN (SELECT f2 FROM SUBSELECT_TBL WHERE f1 = upper.f1 ORDER BY f2);

EXPLAIN SELECT '' AS six, f1 AS "Correlated Field", f2 AS "Second Field"
  FROM SUBSELECT_TBL upper
  WHERE f1 IN (SELECT f2 FROM SUBSELECT_TBL WHERE f1 = upper.f1  ORDER BY f2 LIMIT 3);


--
-- Test cases to catch unpleasant interactions between IN-join processing
-- and subquery pullup.
--

EXPLAIN select count(*) from
  (select 1 from tenk1 a
   where unique1 IN (select hundred from tenk1 b)) ss;
EXPLAIN select count(distinct ss.ten) from
  (select ten from tenk1 a
   where unique1 IN (select hundred from tenk1 b)) ss;
EXPLAIN select count(*) from
  (select 1 from tenk1 a
   where unique1 IN (select distinct hundred from tenk1 b)) ss;
EXPLAIN select count(distinct ss.ten) from
  (select ten from tenk1 a
   where unique1 IN (select distinct hundred from tenk1 b)) ss;

--
-- Commit 41efb83 remove unused subplans in planner stage, it
-- will shows only the subplan actually be used.
--
EXPLAIN SELECT EXISTS(SELECT * FROM tenk1 WHERE tenk1.unique1 = tenk2.unique1) FROM tenk2 LIMIT 1;

SELECT EXISTS(SELECT * FROM tenk1 WHERE tenk1.unique1 = tenk2.unique1) FROM tenk2 LIMIT 1;

--
-- Ensure that NOT is not lost during subquery pull-up
--
SELECT 1 AS col1 WHERE NOT (SELECT 1 = 1);

--
-- Test sane behavior in case of semi join semantics
--
-- start_ignore
DROP TABLE IF EXISTS dedup_test1;
DROP TABLE IF EXISTS dedup_test2;
DROP TABLE IF EXISTS dedup_test3;
-- end_ignore
CREATE TABLE dedup_test1 ( a int, b int ) DISTRIBUTED BY (a);
CREATE TABLE dedup_test2 ( e int, f int ) DISTRIBUTED BY (e);
CREATE TABLE dedup_test3 ( a int, b int, c int) DISTRIBUTED BY (a) PARTITION BY RANGE(c) (START(1) END(2) EVERY(1)); 

INSERT INTO dedup_test1 select i, i from generate_series(1,4)i;
INSERT INTO dedup_test2 select i, i from generate_series(1,4)i;
INSERT INTO dedup_test3 select 1, 1, 1 from generate_series(1,10);
ANALYZE dedup_test1;
ANALYZE dedup_test2;
ANALYZE dedup_test3;

EXPLAIN SELECT * FROM dedup_test1 INNER JOIN dedup_test2 ON dedup_test1.a= dedup_test2.e WHERE (a) IN (SELECT a FROM dedup_test3);
SELECT * FROM dedup_test1 INNER JOIN dedup_test2 ON dedup_test1.a= dedup_test2.e WHERE (a) IN (SELECT a FROM dedup_test3);

-- Test planner to check if it optimizes the join and marks it as a dummy join
EXPLAIN SELECT * FROM dedup_test3, dedup_test1 WHERE c = 7 AND dedup_test3.b IN (SELECT b FROM dedup_test1);
EXPLAIN SELECT * FROM dedup_test3, dedup_test1 WHERE c = 7 AND dedup_test3.b IN (SELECT a FROM dedup_test1);
EXPLAIN SELECT * FROM dedup_test3, dedup_test1 WHERE c = 7 AND EXISTS (SELECT b FROM dedup_test1) AND dedup_test3.b IN (SELECT b FROM dedup_test1);


-- More dedup semi-join tests.
create table dedup_tab (a int4) distributed by(a) ;
insert into dedup_tab select g from  generate_series(1,100) g;
analyze dedup_tab;

create table dedup_reptab (a int4) distributed replicated;
insert into dedup_reptab select generate_series(1,1);
analyze dedup_reptab;

-- Replicated table on the inner side of the join. The replicated table needs
-- be broadcast from a single node to the others, with a unique RowIdExpr
-- tacked on, because even though all the rows are available in all the
-- segments, you cannot distinguish join rows generated by the same "logical"
-- row otherwise.
explain (costs off)
select * from dedup_reptab r where r.a in (select t.a/10 from dedup_tab t);
select * from dedup_reptab r where r.a in (select t.a/10 from dedup_tab t);

-- Try the same with a General-locus function. In GPDB 6 and below, this
-- generated a plan that did create the same logical row ID on each segment,
-- on the assumption that an immutable function generates the result rows
-- in the same order on all segments. We no longer assume that, and generate
-- the same plan with a broadcast as the case with a replicated table.
--
-- We have to create a custom function for this, instead of using
-- generate_series() directly, because the rows-estimate for generate_series()
-- is so high that we don't get the plan we want. (After PostgreSQL v12 we
-- could though, because the cost estimation of functions was improved.)
create function dedup_srf() RETURNS SETOF int AS $$
  begin
    return query select generate_series(1, 3);
  end;
$$ LANGUAGE plpgsql IMMUTABLE ROWS 3;

create function dedup_srf_stable() RETURNS SETOF int AS $$
  begin
    return query select generate_series(1, 3);
  end;
$$ LANGUAGE plpgsql STABLE ROWS 3;

create function dedup_srf_volatile() RETURNS SETOF int AS $$
  begin
    return query select generate_series(1, 3);
  end;
$$ LANGUAGE plpgsql VOLATILE ROWS 3;

explain (costs off)
select * from dedup_srf() r(a) where r.a in (select t.a/10 from dedup_tab t);
select * from dedup_srf() r(a) where r.a in (select t.a/10 from dedup_tab t);

explain (costs off)
select * from dedup_srf_stable() r(a) where r.a in (select t.a/10 from dedup_tab t);
select * from dedup_srf_stable() r(a) where r.a in (select t.a/10 from dedup_tab t);

explain (costs off)
select * from dedup_srf_volatile() r(a) where r.a in (select t.a/10 from dedup_tab t);
select * from dedup_srf_volatile() r(a) where r.a in (select t.a/10 from dedup_tab t);

-- Also test it with non-SRFs. In principle, since the function returns exactly
-- one row, no deduplication would be needed in these cases. But the planner
-- doesn't recognize that currently, so you get the same kind of plan as with
-- set-returning functions.
create function dedup_func() RETURNS int AS $$
  select 5;
$$ LANGUAGE SQL IMMUTABLE;
create function dedup_func_stable() RETURNS int AS $$
  select 5;
$$ LANGUAGE SQL STABLE;
create function dedup_func_volatile() RETURNS int AS $$
  select 5;
$$ LANGUAGE SQL VOLATILE;

explain (costs off)
select * from dedup_func() r(a) where r.a in (select t.a/10 from dedup_tab t);
select * from dedup_func() r(a) where r.a in (select t.a/10 from dedup_tab t);

explain (costs off)
select * from dedup_func_stable() r(a) where r.a in (select t.a/10 from dedup_tab t);
select * from dedup_func_stable() r(a) where r.a in (select t.a/10 from dedup_tab t);

explain (costs off)
select * from dedup_func_volatile() r(a) where r.a in (select t.a/10 from dedup_tab t);
select * from dedup_func_volatile() r(a) where r.a in (select t.a/10 from dedup_tab t);


--
-- Test init/main plan are not both parallel
--
create table init_main_plan_parallel (c1 int, c2 int);
-- case 1: init plan is parallel, main plan is not.
select relname from pg_class where exists(select * from init_main_plan_parallel);
-- case2: init plan is not parallel, main plan is parallel
select * from init_main_plan_parallel where exists (select * from pg_class);


-- A subplan whose targetlist might be expanded to make sure all entries of its
-- hashExpr are in its targetlist, test the motion node above it also updated
-- its targetlist, otherwise, a wrong answer or a crash happens.
DROP TABLE IF EXISTS TEST_IN;
CREATE TABLE TEST_IN(
    C01  FLOAT,
    C02  NUMERIC(10,0)
) DISTRIBUTED RANDOMLY;

--insert repeatable records:
INSERT INTO TEST_IN
SELECT
    ROUND(RANDOM()*1E1),ROUND(RANDOM()*1E1)
FROM GENERATE_SERIES(1,1E4::BIGINT) I;

ANALYZE TEST_IN;

SELECT COUNT(*) FROM
TEST_IN A
WHERE A.C01 IN(SELECT C02 FROM TEST_IN);

--
-- Variant of the test in upstream 'subselect' test, for PostgreSQL bug #14924
-- At one point, this produced wrong results on GPDB for different reasons than
-- the original bug: we forgot to handle the VALUES list in the function to
-- mutate a plan tree (plan_tree_mutator()).
--
create temp table onerowtmp as select 1;
select val.x
  from generate_series(1,10) as s(i),
  lateral (
    values ((select s.i + 1 from onerowtmp)), (s.i + 101)
  ) as val(x)
where s.i < 10 and val.x < 110;

-- EXISTS sublink simplication

drop table if exists simplify_sub;

create table simplify_sub (i int) distributed by (i);
insert into simplify_sub values (1);
insert into simplify_sub values (2);
analyze simplify_sub;

-- limit n
explain (costs off)
select * from simplify_sub t1 where exists (select 1 from simplify_sub t2 where t1.i = t2.i limit 1);
select * from simplify_sub t1 where exists (select 1 from simplify_sub t2 where t1.i = t2.i limit 1);

explain (costs off)
select * from simplify_sub t1 where not exists (select 1 from simplify_sub t2 where t1.i = t2.i limit 1);
select * from simplify_sub t1 where not exists (select 1 from simplify_sub t2 where t1.i = t2.i limit 1);

explain (costs off)
select * from simplify_sub t1 where exists (select 1 from simplify_sub t2 where t1.i = t2.i limit 0);
select * from simplify_sub t1 where exists (select 1 from simplify_sub t2 where t1.i = t2.i limit 0);

explain (costs off)
select * from simplify_sub t1 where not exists (select 1 from simplify_sub t2 where t1.i = t2.i limit 0);
select * from simplify_sub t1 where not exists (select 1 from simplify_sub t2 where t1.i = t2.i limit 0);

explain (costs off)
select * from simplify_sub t1 where exists (select 1 from simplify_sub t2 where t1.i = t2.i limit all);
select * from simplify_sub t1 where exists (select 1 from simplify_sub t2 where t1.i = t2.i limit all);

explain (costs off)
select * from simplify_sub t1 where not exists (select 1 from simplify_sub t2 where t1.i = t2.i limit all);
select * from simplify_sub t1 where not exists (select 1 from simplify_sub t2 where t1.i = t2.i limit all);

explain (costs off)
select * from simplify_sub t1 where exists (select 1 from simplify_sub t2 where t1.i = t2.i limit NULL);
select * from simplify_sub t1 where exists (select 1 from simplify_sub t2 where t1.i = t2.i limit NULL);

explain (costs off)
select * from simplify_sub t1 where not exists (select 1 from simplify_sub t2 where t1.i = t2.i limit NULL);
select * from simplify_sub t1 where not exists (select 1 from simplify_sub t2 where t1.i = t2.i limit NULL);

-- aggregates without GROUP BY or HAVING
explain (costs off)
select * from simplify_sub t1 where exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i);
select * from simplify_sub t1 where exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i);

explain (costs off)
select * from simplify_sub t1 where not exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i);
select * from simplify_sub t1 where not exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i);

explain (costs off)
select * from simplify_sub t1 where exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i offset 0);
select * from simplify_sub t1 where exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i offset 0);

explain (costs off)
select * from simplify_sub t1 where not exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i offset 0);
select * from simplify_sub t1 where not exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i offset 0);

explain (costs off)
select * from simplify_sub t1 where exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i offset 1);
select * from simplify_sub t1 where exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i offset 1);

explain (costs off)
select * from simplify_sub t1 where not exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i offset 1);
select * from simplify_sub t1 where not exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i offset 1);

explain (costs off)
select * from simplify_sub t1 where exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i offset NULL);
select * from simplify_sub t1 where exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i offset NULL);

explain (costs off)
select * from simplify_sub t1 where not exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i offset NULL);
select * from simplify_sub t1 where not exists (select sum(t2.i) from simplify_sub t2 where t1.i = t2.i offset NULL);

drop table if exists simplify_sub;

-- Correlated EXISTS sublink with an aggregate and GROUP BY. simplify_EXISTS_query
-- used to throw away the subquery's targetlist but keep the GROUP BY clause, which
-- caused an "ORDER/GROUP BY expression not found in targetlist" error when the
-- sublink couldn't be pulled up as a join (correlation outside the WHERE clause).
drop table if exists simplify_grp_foo, simplify_grp_bar, simplify_grp_buz;
create table simplify_grp_foo (a int, b int) distributed by (a);
create table simplify_grp_bar (c int, d int) distributed by (c);
create table simplify_grp_buz (x int, y int) distributed by (x);
insert into simplify_grp_foo values (1, 10);
insert into simplify_grp_bar values (1, 5), (1, 7);
insert into simplify_grp_buz values (99, 99);

-- foo.b = 10 matches no bar row in the join clause, so EXISTS is false
select * from simplify_grp_foo foo
where exists (select max(d) from simplify_grp_bar bar
              join simplify_grp_buz buz on bar.c = foo.b
              where foo.a = bar.c group by d);
-- ... and NOT EXISTS is true
select * from simplify_grp_foo foo
where not exists (select max(d) from simplify_grp_bar bar
                  join simplify_grp_buz buz on bar.c = foo.b
                  where foo.a = bar.c group by d);
update simplify_grp_foo set b = 1;
-- now the subquery's join produces rows, so EXISTS is true
select * from simplify_grp_foo foo
where exists (select max(d) from simplify_grp_bar bar
              join simplify_grp_buz buz on bar.c = foo.b
              where foo.a = bar.c group by d);
-- an aggregate without GROUP BY always returns one row, so EXISTS must remain
-- true even though no bar row satisfies the correlated qual
select * from simplify_grp_foo foo
where exists (select max(d) from simplify_grp_bar bar where foo.a = bar.c + 100);
drop table simplify_grp_foo, simplify_grp_bar, simplify_grp_buz;

--
-- Test a couple of cases where a SubPlan is used in a Motion's hash key.
--
create table foo (i int4, j int4) distributed by (i);
create table bar (i int4, j int4) distributed by (i);
create table baz (i int4, j int4) distributed by (i);
insert into foo select g, g from generate_series(1, 10) g;
insert into bar values (1, 1);
insert into baz select g, g from generate_series(5, 100) g;
analyze foo;
analyze bar;
analyze baz;

explain (verbose, costs off)
select * from foo left outer join baz on (select bar.i from bar where bar.i = foo.i) + 1  = baz.j;
select * from foo left outer join baz on (select bar.i from bar where bar.i = foo.i) + 1  = baz.j;

-- This is a variant of a query in the upstream 'subselect' test, with the
-- twist that baz.i is the distribution key for the table. In the plan, the
-- CASE WHEN construct with SubPlan is used as Hash Key in the Redistribute
-- Motion. It is a planned as a hashed SubPlan. (We had a bug at one point,
-- where the hashed SubPlan was added to the target list twice, which
-- caused an error at runtime when the executor tried to build the hash
-- table twice, because the Motion in the SubPlan couldn't be rescanned.)
explain (verbose, costs off)
select * from foo where
  (case when foo.i in (select a.i from baz a) then foo.i else null end) in
  (select b.i from baz b);
select * from foo where
  (case when foo.i in (select a.i from baz a) then foo.i else null end) in
  (select b.i from baz b);

-- When creating plan with subquery and CTE, it sets the useless flow for the plan.
-- But we only need flow for the topmost plan and child of the motion. See commit
-- https://github.com/greenplum-db/gpdb/commit/93abe741cd67f04958e2951edff02b45ab6e280f for detail
-- The extra flow will cause subplan set wrong motionType and cause an ERROR
-- unexpected gang size: XX
-- This related to issue: https://github.com/greenplum-db/gpdb/issues/12371
create table extra_flow_dist(a int, b int, c date);
create table extra_flow_dist1(a int, b int);

insert into extra_flow_dist select i, i, '1949-10-01'::date from generate_series(1, 10)i;
insert into extra_flow_dist1 select i, i from generate_series(20, 22)i;

-- case 1 subplan with outer general locus (CTE and subquery)
explain (verbose, costs off) with run_dt as (
	select
	(
	  select c from extra_flow_dist where b = x  -- subplan's outer is the below general locus path
	) dt
	from (select ( max(1) ) x) a  -- general locus
)
select * from run_dt, extra_flow_dist1
where dt < '2010-01-01'::date;

with run_dt as (
	select
	(
	  select c from extra_flow_dist where b = x
	) dt
	from (select ( max(1) ) x) a
)
select * from run_dt, extra_flow_dist1
where dt < '2010-01-01'::date;

create table extra_flow_rand(a int) distributed replicated;
insert into extra_flow_rand values (1);

-- case 2 for subplan with outer segment general locus (CTE and subquery)
explain (verbose, costs off) with run_dt as (
	select
	(
		select c from extra_flow_dist where b = x  -- subplan's outer is the below segment general locus path
	) dt
	from (select a x from extra_flow_rand) a  -- segment general locus
)
select * from run_dt, extra_flow_dist1
where dt < '2010-01-01'::date;

with run_dt as (
	select
	(
		select c from extra_flow_dist where b = x
	) dt
	from (select a x from extra_flow_rand) a
)
select * from run_dt, extra_flow_dist1
where dt < '2010-01-01'::date;

-- case 3 for subplan with outer entry locus (CTE and subquery)
explain (verbose, costs off) with run_dt as (
	select
	(
		select c from extra_flow_dist where b = x  -- subplan's outer is the below entry locus path
	) dt
	from (select 1 x from pg_class limit 1) a  -- entry locus
)
select * from run_dt, extra_flow_dist1
where dt < '2010-01-01'::date;

with run_dt as (
	select
	(
		select c from extra_flow_dist where b = x  -- subplan's outer is the below entry locus path
	) dt
	from (select 1 x from pg_class limit 1) a  -- entry locus
)
select * from run_dt, extra_flow_dist1
where dt < '2010-01-01'::date;

-- case 4 subplan with outer segment general locus without param in subplan (CTE and subquery)
explain (verbose, costs off) with run_dt as (
	select x, y dt
	from (select a x from extra_flow_rand ) a  -- segment general locus
	left join (select max(1) y) aaa
	on a.x > any (select random() from extra_flow_dist)  -- subplan's outer is the above segment general locus path
)
select * from run_dt, extra_flow_dist1
where dt < extra_flow_dist1.a;

-- case 5 for subplan with outer entry locus without param in subplan (CTE and subquery)
explain (verbose, costs off) with run_dt as (
	select x, y dt
	from (select relnatts x from pg_class ) a  -- entry locus
	left join (select max(1) y) aaa
	on a.x > any (select random() from extra_flow_dist)  -- subplan's outer is the above entry loucs
)
select * from run_dt, extra_flow_dist1
where dt < extra_flow_dist1.a;

-- case 6 without CTE, nested subquery should not add extral flow
explain (verbose, costs off) select * from (
	select dt from (
		select
		(
			select c from extra_flow_dist where b = x  -- subplan's outer is the below general locus path
		) dt
		from (select ( max(1) ) x) a  -- general locus
		union
		select
		(
			select c from extra_flow_dist where b = x  -- subplan's outer is the below general locus path
		) dt
		from (select ( max(1) ) x) aa  -- general locus
	) tbl
) run_dt,
extra_flow_dist1
where dt < '2010-01-01'::date;

-- Check DISTINCT ON clause and ORDER BY clause in SubLink, See https://github.com/greenplum-db/gpdb/issues/12656.
-- For EXISTS SubLink, we don’t need to care about the data deduplication problem, we can delete DISTINCT ON clause and
-- ORDER BY clause with confidence, because we only care about whether the data exists.
-- But for ANY SubLink, wo can't do this, because we not only care about the existence of data, but also the content of
-- the data.
create table issue_12656 (
    i int,
    j int
) distributed by (i);

insert into issue_12656 values (1, 10001), (1, 10002);

-- case 1, check basic DISTINCT ON
explain (costs off, verbose)
select * from issue_12656 where (i, j) in (select distinct on (i) i, j from issue_12656);

select * from issue_12656 where (i, j) in (select distinct on (i) i, j from issue_12656);

-- case 2, check DISTINCT ON and ORDER BY
explain (costs off, verbose)
select * from issue_12656 where (i, j) in (select distinct on (i) i, j from issue_12656 order by i, j asc);

select * from issue_12656 where (i, j) in (select distinct on (i) i, j from issue_12656 order by i, j asc);

explain (costs off, verbose)
select * from issue_12656 where (i, j) in (select distinct on (i) i, j from issue_12656 order by i, j desc);

select * from issue_12656 where (i, j) in (select distinct on (i) i, j from issue_12656 order by i, j desc);

-- case 3, check correlated DISTINCT ON
explain select * from issue_12656 a where (i, j) in
(select distinct on (i) i, j from issue_12656 b where a.i=b.i order by i, j asc);

select * from issue_12656 a where (i, j) in
(select distinct on (i) i, j from issue_12656 b where a.i=b.i order by i, j asc);

---
--- Test param info is preserved when bringing a path to OuterQuery locus
---
drop table if exists param_t;

create table param_t (i int, j int);
insert into param_t select i, i from generate_series(1,10)i;
analyze param_t;

explain (costs off)
select * from param_t a where a.i in
	(select count(b.j) from param_t b, param_t c,
		lateral (select * from param_t d where d.j = c.j limit 10) s
	where s.i = a.i
	);
select * from param_t a where a.i in
	(select count(b.j) from param_t b, param_t c,
		lateral (select * from param_t d where d.j = c.j limit 10) s
	where s.i = a.i
	);


drop table if exists param_t;

-- A guard test case for gpexpand's populate SQL
-- Some simple notes and background is: we want to compute
-- table size efficiently, it is better to avoid invoke
-- pg_relation_size() in serial on QD, since this function
-- will dispatch for each tuple. The bad pattern SQL is like
--   select pg_relation_size(oid) from pg_class where xxx
-- The idea is force pg_relations_size is evaluated on each
-- segment and the sum the result together to get the final
-- result. To make sure correctness, we have to evaluate
-- pg_relation_size before any motion. The skill here is
-- to wrap this in a subquery, due to volatile of pg_relation_size,
-- this subquery won't be pulled up. Plus the skill of
-- gp_dist_random('pg_class') we can achieve this goal.

-- the below test is to verify the plan, we should see pg_relation_size
-- is evaludated on each segment and then motion then sum together. The
-- SQL pattern is a catalog join a table size "dict".

set gp_enable_multiphase_agg = on;
-- force nestloop join to make test stable since we
-- are testing plan and do not care about where we
-- put hash table.
set enable_hashjoin = off;
set enable_nestloop = on;
set enable_indexscan = off;
set enable_bitmapscan = off;

explain (verbose on, costs off)
with cte(table_oid, size) as
(
   select
     table_oid,
     sum(size) size
   from (
     select oid,
          pg_relation_size(oid)
     from gp_dist_random('pg_class')
   ) x(table_oid, size)
  group by table_oid
)
select pc.relname, ts.size
from pg_class pc, cte ts
where pc.oid = ts.table_oid;

set gp_enable_multiphase_agg = off;

explain (verbose on, costs off)
with cte(table_oid, size) as
(
   select
     table_oid,
     sum(size) size
   from (
     select oid,
          pg_relation_size(oid)
     from gp_dist_random('pg_class')
   ) x(table_oid, size)
  group by table_oid
)
select pc.relname, ts.size
from pg_class pc, cte ts
where pc.oid = ts.table_oid;

reset gp_enable_multiphase_agg;
reset enable_hashjoin;
reset enable_nestloop;
reset enable_indexscan;
reset enable_bitmapscan;
create table sublink_outer_table(a int, b int) distributed by(b);
create table sublink_inner_table(x int, y bigint) distributed by(y);

set optimizer to off;
explain select t.* from sublink_outer_table t join (select y ,10*avg(x) s from sublink_inner_table group by y) RR on RR.y = t.b and t.a > rr.s;
explain select * from sublink_outer_table T where a > (select 10*avg(x) from sublink_inner_table R where T.b=R.y);

set enable_hashagg to off;
explain select t.* from sublink_outer_table t join (select y ,10*avg(x) s from sublink_inner_table group by y) RR on RR.y = t.b and t.a > rr.s;
explain select * from sublink_outer_table T where a > (select 10*avg(x) from sublink_inner_table R where T.b=R.y);
drop table sublink_outer_table;
drop table sublink_inner_table;
reset optimizer;
reset enable_hashagg;

-- Ensure sub-queries with order by outer reference can be decorrelated and executed correctly.
create table r(a int, b int, c int) distributed by (a);
create table s(a int, b int, c int) distributed by (a);
insert into r values (1,2,3);
insert into s values (1,2,10);
explain (costs off) select * from r where b in (select b from s where c=10 order by r.c);
select * from r where b in (select b from s where c=10 order by r.c);
explain (costs off) select * from r where b in (select b from s where c=10 order by r.c limit 2);
select * from r where b in (select b from s where c=10 order by r.c limit 2);
explain (costs off) select * from r where b in (select b from s where c=10 order by r.c, b);
select * from r where b in (select b from s where c=10 order by r.c, b);
explain (costs off) select * from r where b in (select b from s where c=10 order by r.c, b limit 2);
select * from r where b in (select b from s where c=10 order by r.c, b limit 2);
explain (costs off) select * from r where b in (select b from s where c=10 order by c);
select * from r where b in (select b from s where c=10 order by c);
explain (costs off) select * from r where b in (select b from s where c=10 order by c limit 2);
select * from r where b in (select b from s where c=10 order by c limit 2);

-- Test nested query with aggregate inside a sublink,
-- ORCA should correctly normalize the aggregate expression inside the
-- sublink's nested query and the column variable accessed in aggregate should
-- be accessible to the aggregate after the normalization of query.
-- If the query is not supported, ORCA should gracefully fallback to postgres
explain (COSTS OFF) with t0 AS (
    SELECT
       ROW_TO_JSON((SELECT x FROM (SELECT max(t.b)) x))
       AS c
    FROM r
        JOIN s ON true
        JOIN s as t ON  true
   )
SELECT c FROM t0;

-- Test push predicate into subquery
-- more details could be found at https://github.com/greenplum-db/gpdb/issues/8429
CREATE TABLE foo_predicate_pushdown (a int, b  int);
CREATE TABLE bar_predicate_pushdown (c int, d int);
explain (costs off) select * from (   
 select distinct (select bar.c from bar_predicate_pushdown bar where c = foo.b) as ss from foo_predicate_pushdown foo
) ABC where ABC.ss = 5;
DROP TABLE foo_predicate_pushdown;
DROP TABLE bar_predicate_pushdown;

--
-- Test case for ORCA semi join with random table
-- See https://github.com/greenplum-db/gpdb/issues/16611
--
--- case for random distribute 
create table table_left (l1 int, l2 int) distributed by (l1);
create table table_right (r1 int, r2 int) distributed randomly;
create index table_right_idx on table_right(r1);
insert into table_left values (1,1);
insert into table_right select i, i from generate_series(1, 300) i;
insert into table_right select 1, 1 from generate_series(1, 100) i;

--- make sure the same value (1,1) rows are inserted into different segments
select count(distinct gp_segment_id) > 1 from table_right where r1 = 1;
analyze table_left;
analyze table_right;

-- two types of semi join tests
explain (costs off) select * from table_left where exists (select 1 from table_right where l1 = r1);
select * from table_left where exists (select 1 from table_right where l1 = r1);
explain (costs off) select * from table_left where l1 in (select r1 from table_right);
select * from table_left where exists (select 1 from table_right where l1 = r1);

--- case for replicate distribute
alter table table_right set distributed replicated;
explain (costs off) select * from table_left where exists (select 1 from table_right where l1 = r1);
select * from table_left where exists (select 1 from table_right where l1 = r1);
explain (costs off) select * from table_left where l1 in (select r1 from table_right);
select * from table_left where exists (select 1 from table_right where l1 = r1);

--- case for partition table with random distribute
drop table table_right;
create table table_right (r1 int, r2 int) distributed randomly partition by range (r1) ( start (0) end (300) every (100));
create index table_right_idx on table_right(r1);
insert into table_right select i, i from generate_series(1, 299) i;
insert into table_right select 1, 1 from generate_series(1, 100) i;
analyze table_right;
explain (costs off) select * from table_left where exists (select 1 from table_right where l1 = r1);
select * from table_left where exists (select 1 from table_right where l1 = r1);
explain (costs off) select * from table_left where l1 in (select r1 from table_right);
select * from table_left where exists (select 1 from table_right where l1 = r1);

-- clean up
drop table table_left;
drop table table_right;
-- test cross params of initplan
-- https://github.com/greenplum-db/gpdb/issues/16268
create table tmp (a varchar, b varchar, c varchar);
select (SELECT EXISTS
                 (SELECT
                  FROM pg_views
                  WHERE schemaname = a)) from tmp;
drop table tmp;

-- Test LEAST() and GREATEST() with an embedded subquery
drop table if exists foo;

create table foo (a int, b int) distributed by(a);
insert into foo values (1, 2), (2, 3), (3, 4);
analyze foo;

explain (costs off) select foo.a from foo where foo.a <= LEAST(foo.b, (SELECT 1), NULL);
select foo.a from foo where foo.a <= LEAST(foo.b, (SELECT 1), NULL);

explain (costs off) select foo.a from foo where foo.a <= GREATEST(foo.b, (SELECT 1), NULL);
select foo.a from foo where foo.a <= GREATEST(foo.b, (SELECT 1), NULL);

explain (costs off) select least((select 5), greatest(b, NULL, (select 1)), a) from foo;
select least((select 5), greatest(b, NULL, (select 1)), a) from foo;

drop table foo;
-- Test subquery within ScalarArrayRef or ScalarArrayRefIndexList
drop table if exists bar;

create table bar (a int[], b int[][]) distributed by(a);
insert into bar values (ARRAY[1, 2, 3], ARRAY[[1, 2, 3], [4, 5, 6]]);
analyze bar;

explain (costs off) select (select a from bar)[1] from bar;
select (select a from bar)[1] from bar;

explain (costs off) select (select a from bar)[(select 1)] from bar;
select (select a from bar)[(select 1)] from bar;

explain (costs off) select (select b from bar)[1][1:3] from bar;
select (select b from bar)[1][1:3] from bar;

explain (costs off) select (select b from bar)[(select 1)][1:3] from bar;
select (select b from bar)[(select 1)][1:3] from bar;
drop table bar;

create table outer_foo(a int primary key, b int);
create table inner_bar(a int, b int) distributed randomly;
insert into outer_foo values (generate_series(1,20), generate_series(11,30));
insert into inner_bar values (generate_series(1,20), generate_series(25,44));
set optimizer to off;
explain (costs off) select t1.a from outer_foo t1,  LATERAL(SELECT  distinct t2.a from inner_bar t2 where t1.b=t2.b) q order by 1;
explain (costs off) select t1.a from outer_foo t1,  LATERAL(SELECT  distinct t2.a from inner_bar t2 where t1.b=t2.b) q;
select t1.a from outer_foo t1,  LATERAL(SELECT  distinct t2.a from inner_bar t2 where t1.b=t2.b) q order by 1;

create table t(a int, b int);
explain (costs off) with cte(x) as (select t1.a from outer_foo t1, LATERAL(SELECT distinct t2.a from inner_bar t2 where t1.b=t2.b) q order by 1)
select * from t where a > (select count(1) from cte where x > t.a + random());

with cte(x) as (select t1.a from outer_foo t1, LATERAL(SELECT distinct t2.a from inner_bar t2 where t1.b=t2.b) q order by 1)
select * from t where a > (select count(1) from cte where x > t.a + random());

reset optimizer;
drop table outer_foo;
drop table inner_bar;
drop table t;

-- Test subplan relids problem wrapped by PlaceHolderVar
drop table if exists foo;
drop table if exists bar;
drop table if exists buz;

create table foo(a int, b int);
create table bar(c int, d int);
create table buz(i int, j int);

explain select * from foo
where EXISTS (
    select * from bar where
        case when EXISTS (select foo.a from buz where bar.d is NULL)
        then 0 else 1 end
        = bar.c
);

drop table foo;
drop table bar;
drop table buz;

-- Using different data type
create table foo (a varchar(30));
create table bar (c varchar(20));
create table buz (i varchar(20), j varchar(20));

explain select c
from bar
left join buz on bar.c = (
	case when buz.j in (select a from foo) 
	then buz.j ELSE '' END );

-- Clear
drop table foo;
drop table bar;
drop table buz;

-- Test the correctness of EXPR SubLink pull up, the tests ensure that we select
-- the correct join type (LEFT/INNER) or add proper COALESCE node for expression.
drop table if exists foo, bar;
create table foo (a int, b int);
create table bar (x int, y int);

set gp_enable_multiphase_agg = off;

insert into foo select i,i+1 from generate_series(1,20) i;
insert into bar select i%6+1,i+2 from generate_series(1,20) i;

-- Non-strict aggregate functions, such as COUNT(*), the subquery must be rewritten
-- using a LEFT JOIN combined with COALESCE() to ensure that NULL cases are properly handled.
explain (costs off)
select count(*) from foo where a > (select count(*) from bar where foo.a = bar.x);
select count(*) from foo where a > (select count(*) from bar where foo.a = bar.x);

explain (costs off)
select count(*) from foo where a > (select (count(*) + 10) * 2 from bar where foo.a = bar.x);
select count(*) from foo where a > (select (count(*) + 10) * 2 from bar where foo.a = bar.x);

-- should not pull up it
explain (costs off)
select count(*) from foo where a > (select (count(*) + foo.b) * 2 from bar where foo.a = bar.x);
select count(*) from foo where a > (select (count(*) + foo.b) * 2 from bar where foo.a = bar.x);

-- Test regr_count
explain (costs off)
select count(*) from foo where a > (select regr_count(x, y) from bar where foo.a = bar.x);
select count(*) from foo where a > (select regr_count(x, y) from bar where foo.a = bar.x);

explain (costs off)
select count(*) from foo where a > (select (regr_count(x, y) + 10) * 2 from bar where foo.a = bar.x);
select count(*) from foo where a > (select (regr_count(x, y) + 10) * 2 from bar where foo.a = bar.x);

-- should not pull up it
explain (costs off)
select count(*) from foo where a > (select (regr_count(x, y) + foo.b) * 2 from bar where foo.a = bar.x);
select count(*) from foo where a > (select (regr_count(x, y) + foo.b) * 2 from bar where foo.a = bar.x);

-- max(), avg(), sum().. such normal strict aggregate function will use INNER JOIN
explain (costs off)
select count(*) from foo where a > (select max(x)  from bar where foo.a = bar.x);
select count(*) from foo where a > (select max(x)  from bar where foo.a = bar.x);

explain (costs off)
select count(*) from foo where a > (select max(x + 3) / 2  from bar where foo.a = bar.x);
select count(*) from foo where a > (select max(x + 3) / 2  from bar where foo.a = bar.x);

-- agg with filter should not be pulled-up
explain (costs off)
select count(*) from foo where a > (select count(*) filter(where x < y + 10) from bar where foo.a = bar.x);
select count(*) from foo where a > (select count(*) filter(where x < y + 10) from bar where foo.a = bar.x);

-- tests for ordered set agg
-- when the functions' aggfinalextra is false, we can use INNER JOIN
explain (costs off)
select count(*) from foo where a + 5 > (select percentile_cont(0.5) within group(order by x) from bar where foo.a = bar.x);
select count(*) from foo where a + 5 > (select percentile_cont(0.5) within group(order by x) from bar where foo.a = bar.x);

-- but for aggfinalextra is true, we do nothing
explain (costs off)
select count(*) from foo where a + 5 > (select percentile_disc(0.5) within group(order by x) from bar where foo.a = bar.x);
select count(*) from foo where a + 5 > (select percentile_disc(0.5) within group(order by x) from bar where foo.a = bar.x);

-- test for string agg
explain (costs off)
select count(*) from foo where a::text = (select string_agg(x::text, ',') from bar where foo.a = bar.x);
select count(*) from foo where a::text = (select string_agg(x::text, ',') from bar where foo.a = bar.x);

-- tests for User Defined Aggregate (UDA)
create or replace function pair_add(state bigint, x int, y int)
returns bigint as $$
    select coalesce(state, 0) + coalesce(x, 0) + coalesce(y, 0);
$$ language sql immutable;

create aggregate sum_pair(int, int) (
    sfunc = pair_add,
    stype = bigint,
    initcond = '0'
);

explain (costs off)
select count(*) from foo where a > (select sum_pair(x, y) from bar where foo.a = bar.x);
select count(*) from foo where a > (select sum_pair(x, y) from bar where foo.a = bar.x);

-- tests for user defined operator
-- make sure that a valid join plan (either inner or left) is generated
create function special_gt (a int, b int) returns boolean as $$
select
    case
        when b is null
            then true else a > b
        end;
$$
language sql;

create operator >>>
(
  function = special_gt,
  leftarg = int,
  rightarg = int
);

explain (costs off)
select count(*) from foo where a >>> (select count(*)::int from bar where foo.a = bar.x);
select count(*) from foo where a >>> (select count(*)::int from bar where foo.a = bar.x);

explain (costs off)
select count(*) from foo where a >>> (select max(y)::int from bar where foo.a = bar.x);
select count(*) from foo where a >>> (select max(y)::int from bar where foo.a = bar.x);

-- create a case where bar.x matches but bar.y is NULL for all rows.
-- expected: 20
delete from foo;
delete from bar;
insert into foo select i,i+1 from generate_series(1,20) i;
insert into bar select i%6+1, NULL::int from generate_series(1,20) i;

explain (costs off)
select count(*) from foo where a > (select regr_count(x, y) from bar where foo.a = bar.x);
select count(*) from foo where a > (select regr_count(x, y) from bar where foo.a = bar.x);

drop table foo;
drop table bar;

--
-- EntryDB path: a correlated subquery that joins a coordinator-only (Entry)
-- catalog table (gp_segment_configuration) with a distributed table.  Such a
-- SubPlan must execute on the coordinator: it scans an Entry catalog (whose
-- rows only exist there) and needs the outer correlation parameter, which GPDB
-- cannot pass across a Motion.  A correlated SubPlan runs in the slice that
-- produces its parameter, so when the outer query scans the parameter-producing
-- table on the segments, the SubPlan runs there too -- scanning the catalog on
-- the segments (wrong/empty data) or crashing when the parameter crosses a
-- Motion.  The planner now forces the outer query's base rels to Entry
-- (coordinator) locus (force_entry, see distribute_restrictinfo_to_rels() and
-- bring_to_entry()), so the parameter is produced on the coordinator and the
-- SubPlan is evaluated above the gather Motion, where the catalog is local.
-- This is exercised below with the SubPlan in the target list, in WHERE and in
-- HAVING.
--
create table gp_entry_outer(x int) distributed by (x);
insert into gp_entry_outer values (1), (2), (3);
create table gp_tmp(a int, b int, c int) distributed by (a);
insert into gp_tmp select i, i, i from generate_series(1, 10) i;
create table gp_segment(a int, b text) distributed by (a);
insert into gp_segment values (1, 'no_such_host');
-- Correlated on dbid: for each outer x, count catalog rows whose dbid = x and
-- whose dbid also appears in the distributed gp_tmp (1..10).  dbids 1, 2 and 3
-- always exist, so each outer row yields exactly 1 -- deterministic regardless
-- of the cluster's segment count.
select x, (select count(*)
           from gp_segment_configuration s
           join gp_tmp t2 on s.dbid = t2.b
           where s.dbid = gp_entry_outer.x) as cnt
from gp_entry_outer order by x;
-- The original report shape (correlated on hostname).  Use a hostname that does
-- not exist so the count is a deterministic 0 on any cluster.
select (select count(*)
        from gp_segment_configuration s
        join gp_tmp t2 on s.dbid = t2.b
        where s.hostname = gp_segment.b) from gp_segment;
-- Same correlated SubPlan in a WHERE clause: the SubPlan-bearing qual is lifted
-- above the Entry gather.  All three outer rows qualify (count 1 > 0).
select x from gp_entry_outer o
where (select count(*)
       from gp_segment_configuration s
       join gp_tmp t2 on s.dbid = t2.b
       where s.dbid = o.x) > 0
order by x;
-- Same WHERE-clause SubPlan under a bare count(*), where no column of the outer
-- rel is otherwise selected.  The correlation Var must still be carried through
-- the gather Motion (regression: "variable not found in subplan target list").
-- All three outer rows qualify, so the count is 3.
--
-- Also lock the plan shape so a future change that silently moves the SubPlan
-- back below the Motion is caught even if it no longer errors.  The fix is in
-- the Postgres planner, so scope the EXPLAIN to it with SET LOCAL inside a
-- transaction (self-restoring); that way both the planner and the ORCA expected
-- files show the same plan.  costs are omitted -- they are not stable across
-- cluster sizes.
begin;
set local optimizer = off;
explain (costs off)
select count(*) from gp_entry_outer o
where (select count(*)
       from gp_segment_configuration s
       join gp_tmp t2 on s.dbid = t2.b
       where s.dbid = o.x) > 0;
rollback;
select count(*) from gp_entry_outer o
where (select count(*)
       from gp_segment_configuration s
       join gp_tmp t2 on s.dbid = t2.b
       where s.dbid = o.x) > 0;
-- ... and in a HAVING clause, correlated on the grouping key.
select o.x from gp_entry_outer o
group by o.x
having (select count(*)
        from gp_segment_configuration s
        join gp_tmp t2 on s.dbid = t2.b
        where s.dbid = o.x) > 0
order by o.x;
-- WHPG: a correlated scan of the catalog with no join.  Nothing
-- forces this SubPlan to the coordinator (force_entry needs a distributed
-- rel in the subquery), so it is evaluated on the segments, reading their
-- empty copies of gp_segment_configuration: this returned 0 for both rows,
-- although the second row holds dbid 1's real hostname.  Refused now.
select (select count(*)
        from gp_segment_configuration s
        where s.hostname = gp_segment.b) from gp_segment;
drop table gp_entry_outer;
drop table gp_segment;
drop table gp_tmp;

--
-- An init plan whose root slice runs on the QD can set PARAM_EXEC params
-- other than its outputs: here, the NestLoop param that passes o.s to the
-- LATERAL subquery. Once the init plan has finished, that param points to a
-- freed outer tuple. Only init plan outputs must be dispatched to the QEs;
-- serializing the stale NestLoop param for the next dispatch (the second
-- init plan, then the main plan) used to crash the QD.
--
create table initplan_nlparam_t1 (a int, s text) distributed by (a);
create table initplan_nlparam_t2 (a int, b int) distributed by (a);
insert into initplan_nlparam_t1 select i, repeat('x', 100) || i from generate_series(1, 20) i;
insert into initplan_nlparam_t2 select i, i from generate_series(1, 100) i;
analyze initplan_nlparam_t1;
analyze initplan_nlparam_t2;
explain (costs off)
select (select max(x.l)
        from (select s from initplan_nlparam_t1 order by a limit 10) o,
             lateral (select length(o.s) + g as l from generate_series(1, 2) g offset 0) x) m1,
       (select max(a) from initplan_nlparam_t2) m2
from initplan_nlparam_t2 limit 1;
select (select max(x.l)
        from (select s from initplan_nlparam_t1 order by a limit 10) o,
             lateral (select length(o.s) + g as l from generate_series(1, 2) g offset 0) x) m1,
       (select max(a) from initplan_nlparam_t2) m2
from initplan_nlparam_t2 limit 1;
-- Same, with the stale param in the only init plan: the main plan's
-- dispatch serializes it.
select (select max(x.l)
        from (select s from initplan_nlparam_t1 order by a limit 10) o,
             lateral (select length(o.s) + g as l from generate_series(1, 2) g offset 0) x) m1
from initplan_nlparam_t2 limit 1;
drop table initplan_nlparam_t1;
drop table initplan_nlparam_t2;

--
-- WHPG: correlated SubPlans over a relation whose rows exist on
-- the coordinator only (gp_segment_configuration and the other coordinator-
-- only catalogs, a DISTRIBUTED COORDINATOR ONLY table, an EXECUTE ON
-- COORDINATOR external table or function).  A SubPlan is evaluated in the
-- slice that references it, and the planner lets a Motion-free catalog scan
-- run there as if every process read the same rows; for these relations a
-- segment reads an empty copy, so the queries silently returned wrong
-- results, or planned a correlated qual below a Motion (illegal rescan,
-- frozen parameter).  Until the planner builds a correct plan for them,
-- cdbllize_decorate_subplans_with_motions() refuses such a plan with a clear
-- error.  The shapes that force_entry already runs on the coordinator keep
-- working (see above).  The Postgres planner is used throughout: GPORCA
-- falls back to it for these catalogs, and the checks are planner-side.
--
set optimizer = off;
create table co_outer (id int, k int) distributed by (id);
create table co_mid (k int, w int, d int) distributed by (k);
create table co_dim (a int, b int) distributed by (a);
create table co_join (k int, w int) distributed by (k);
create table co_rep (a int) distributed replicated;
create table co_only (a int, b int) distributed coordinator only;
insert into co_outer select i, i % 20 from generate_series(1, 20) i;
insert into co_mid select i % 20, i, (i % 3) + 1 from generate_series(1, 200) i;
insert into co_dim select i, i from generate_series(1, 10) i;
insert into co_join select i, i from generate_series(0, 19) i;
insert into co_rep select generate_series(1, 3);
insert into co_only select i, i from generate_series(1, 10) i;
analyze co_outer;
analyze co_mid;
analyze co_dim;
analyze co_join;
analyze co_rep;
analyze co_only;
-- The shape a DBA writes: no distributed rel in the SubPlan.  Returned NULL
-- for every row (the segments' copies are empty).
select t.gp_segment_id,
       (select hostname from gp_segment_configuration s
        where s.content = t.gp_segment_id and s.role = 'p') as host
from co_outer t where t.id <= 3 order by 1;
select e.id, (select count(*) from gp_segment_configuration s
              where s.dbid = e.id) as cnt
from co_outer e where e.id <= 3 or e.id = 15 order by 1;
-- The same through TABLESAMPLE: a Sample Scan is a relation scan too.
-- Returned 0 for every row.
select e.id, (select count(*) from gp_segment_configuration s tablesample system (100)
              where s.dbid = e.id) as cnt
from co_outer e where e.id <= 3 order by 1;
-- (a) the correlation parameter is an aggregate: force_entry pins nothing
-- for it, so the SubPlan runs on the segments and reads their empty copy.
-- Failed with "unexpected gang size" before.
select o.id, (select count(*) from gp_segment_configuration s
              join co_dim t on s.dbid = t.b
              where s.dbid = sum(o.k)) as cnt
from co_outer o where o.id <= 3 group by o.id order by 1;
-- (b) nested two levels: force_entry pins only the middle level, and the
-- inner SubPlan still runs on the segments.  Returned 200 for every row.
select o.id, (select count(*) from co_mid m
              where m.w > o.k
                and (select count(*) from gp_segment_configuration s
                     join co_dim t on s.dbid = t.b
                     where s.dbid = m.d) > 0) as cnt
from co_outer o where o.id <= 3 order by 1;
-- (c)/(d) the parameter is a PlaceHolderVar from the nullable side of an
-- outer join, in the target list and in WHERE.
select e.id, (select count(*) from gp_segment_configuration s
              join co_dim t on s.dbid = t.b where s.dbid = ss.y) as cnt
from co_outer e
left join (select k, coalesce(k, 0) % 3 + 1 as y from co_join) ss on e.id = ss.k
where e.id <= 3 order by 1;
select e.id from co_outer e
left join (select k, coalesce(k, 0) % 3 + 1 as y from co_join) ss on e.id = ss.k
where e.id <= 3
  and (select count(*) from gp_segment_configuration s
       join co_dim t on s.dbid = t.b where s.dbid = ss.y) > 0
order by 1;
-- a PlaceHolderVar with no Var inside
select o.id, (select count(*) from gp_segment_configuration s
              join co_dim t on s.dbid = t.b where s.dbid = ss.one) as cnt
from co_outer o left join (select 1 as one) ss on o.id = 1
where o.id <= 3 order by 1;
-- (e) an aggregate over a rel joined in the outer query
select e.id, (select count(*) from gp_segment_configuration s
              join co_dim t on s.dbid = t.b
              where s.dbid = max(co_join.w) % 3 + 1) as cnt
from co_outer e left join co_join on e.id = co_join.k
where e.id <= 3 group by e.id order by 1;
-- (f) a plain Var of a rel joined in the outer query: force_entry gathers
-- co_join to the coordinator and the join then redistributes it, a Motion
-- directly on a Motion.  This tripped an assertion in make_motion().
select e.id, (select count(*) from gp_segment_configuration s
              join co_dim t on s.dbid = t.b
              where s.dbid = co_join.w % 3 + 1) as cnt
from co_outer e join co_join on e.id = co_join.k where e.id <= 3 order by 1;
-- (g) a skip-level reference through an OFFSET 0 subquery.  Silently wrong
-- before.
select o.id, (select count(*) from
                (select * from co_mid m where m.w > o.k
                   and (select count(*) from gp_segment_configuration s
                        join co_dim t on s.dbid = t.b where s.dbid = m.d) > 0
                 offset 0) ss) as cnt
from co_outer o where o.id <= 3 order by 1;
-- (h) the correlation sits on the distributed rel only: nothing is forced,
-- and the catalog scan is placed in the segment slice as is.
select o.id, (select count(*) from gp_segment_configuration s
              join co_dim t on s.dbid = t.b
              where t.a > o.k - 100 and s.dbid <= 3) as cnt
from co_outer o where o.id <= 3 order by 1;
-- the catalog behind a MATERIALIZED CTE, an OFFSET 0 subquery and a UNION ALL
select e.id, (with c as materialized (select dbid from gp_segment_configuration)
              select count(*) from c join co_dim t on c.dbid = t.b
              where c.dbid = e.id) as cnt
from co_outer e where e.id <= 3 order by 1;
select e.id, (select count(*) from
                (select dbid from gp_segment_configuration offset 0) s
              where s.dbid = e.id) as cnt
from co_outer e where e.id <= 3 order by 1;
select e.id, (select count(*) from
                (select dbid from gp_segment_configuration
                 union all
                 select dbid from gp_segment_configuration) s
              where s.dbid = e.id) as cnt
from co_outer e where e.id <= 3 order by 1;
-- = ANY / NOT IN over a set holding a NULL, ORDER BY ... LIMIT 1, EXISTS in
-- the target list, and a catalog filtered down to no rows: on a segment the
-- set was always empty.
select e.id,
       e.id - 2 = any (select nullif(s.dbid, 2) from gp_segment_configuration s
                       where s.dbid <= 3 and s.dbid < e.id) as eq_any
from co_outer e where e.id <= 3 or e.id = 15 order by 1;
select e.id,
       e.id - 2 not in (select nullif(s.dbid, 2) from gp_segment_configuration s
                        where s.dbid <= 3 and s.dbid < e.id) as not_in
from co_outer e where e.id <= 3 or e.id = 15 order by 1;
select e.id, (select s.dbid from gp_segment_configuration s
              where s.dbid > e.id and s.dbid <= 3
              order by s.dbid limit 1) as next_dbid
from co_outer e where e.id <= 3 order by 1;
select e.id, exists (select 1 from gp_segment_configuration s
                     where s.dbid = e.id) as found
from co_outer e where e.id <= 3 or e.id = 15 order by 1;
select e.id, (select count(*) from gp_segment_configuration s
              where s.dbid < 0 and s.dbid <> e.id) as cnt
from co_outer e where e.id <= 3 order by 1;
-- DML and CTAS whose SubPlan reads the catalog
begin;
update co_outer set k = (select count(*) from gp_segment_configuration s
                         where s.dbid = co_outer.id)
where id <= 3 or id = 15;
rollback;
begin;
create table co_ctas as
select e.id, (select count(*) from gp_segment_configuration s
              where s.dbid = e.id) as cnt
from co_outer e where (e.id <= 3 or e.id = 15) distributed by (id);
rollback;
-- a LATERAL subquery of the main query: the planner evaluates it on the
-- coordinator, so it keeps working
select e.id, l.cnt from co_outer e,
  lateral (select count(*) as cnt from gp_segment_configuration s
           where s.dbid = e.id) l
where e.id <= 3 order by 1;
-- The correlation parameter is an expression over the outer Var: the
-- parameter itself is still the plain Var, so force_entry pins the outer rel
-- to the coordinator and this keeps working.
select o.id, (select count(*) from gp_segment_configuration s
              join co_dim t on s.dbid = t.b
              where s.dbid = o.id + 0) as cnt
from co_outer o where o.id <= 3 order by 1;
-- The outer query reads a recursive CTE.  The planner cannot plan this shape
-- here ("Passing parameters across motion"), independently of the checks
-- above; recorded as it is.  (The outer query joined to a writable CTE over
-- a replicated table fails likewise, "could not devise a query plan", but
-- trips an assertion in cdbpath.c on cassert builds, so it is not kept here.)
with recursive r(n) as (
  select 1
  union all
  select r.n + 1 from r join co_dim t on t.a = r.n + 1 where r.n < 3)
select r.n, (select count(*) from gp_segment_configuration s
             join co_dim t on s.dbid = t.b where s.dbid = r.n) as cnt
from r order by 1;
-- A LATERAL reference and a skip-level reference in one subquery: the
-- catalog scan is placed on the segments and refused.
select o.id, (select count(*) from (values (1), (2), (3)) v(x),
              lateral (select s.dbid from gp_segment_configuration s
                       join co_dim t on s.dbid = t.b
                       where s.dbid = v.x and s.dbid <= o.k offset 0) l) as cnt
from co_outer o where o.id <= 3 order by 1;
-- The outer query on the coordinator: a General (function scan) or an Entry
-- (catalog) outer relation.  The SubPlan runs in the coordinator's process
-- and reads the coordinator's rows: dbids 1, 2 and 3 exist on any cluster.
select g, (select count(*) from gp_segment_configuration s
           where s.dbid = g) as cnt
from generate_series(1, 3) g order by 1;
select c.relname, (select count(*) from gp_segment_configuration s
                   where s.dbid = c.relnatts) as cnt
from pg_class c where c.relname in ('co_outer', 'co_mid') order by 1;
-- A replicated outer relation is read on one segment, so the SubPlan runs
-- there.
select r.a, (select count(*) from gp_segment_configuration s
             where s.dbid = r.a) as cnt
from co_rep r order by 1;
-- A view that is not flattened (it aggregates): the catalog scan sits under
-- a SubqueryScan placed on the segments.  Returned NULL for every row.
create view co_view_agg as
  select dbid, count(*) as n from gp_segment_configuration group by dbid;
select o.id, (select v.n from co_view_agg v where v.dbid = o.id) as n
from co_outer o where o.id <= 3 order by 1;
drop view co_view_agg;
-- The generic plan of a prepared statement.  Returned 0 for every row.
set plan_cache_mode = force_generic_plan;
prepare co_q(int) as
  select o.id, (select count(*) from gp_segment_configuration s
                where s.dbid = o.id) as cnt
  from co_outer o where o.id <= $1 order by 1;
execute co_q(3);
deallocate co_q;
reset plan_cache_mode;
-- Other relations with coordinator-only rows: the metadata tracking catalog,
-- a DISTRIBUTED COORDINATOR ONLY table, an EXECUTE ON COORDINATOR external
-- table, an EXECUTE ON COORDINATOR function in FROM and in the target list
-- of a subquery without FROM, and an EXECUTE ON INITPLAN function.
-- The external table and the functions report where they ran (-1 on the
-- coordinator), so a run on a segment could not pass for the right answer.
create table co_ops (name text, relid oid) distributed randomly;
insert into co_ops
  select a, 'co_outer'::regclass from unnest(array['CREATE', 'ANALYZE']) a;
select o.name, (select count(*) from pg_stat_last_operation l
                where l.staactionname = o.name
                  and l.objid = o.relid) as cnt
from co_ops o order by 1;
select e.id, (select count(*) from co_only x where x.a = e.id) as cnt
from co_outer e where e.id <= 3 order by 1;
create external web table co_ext (a int)
  execute 'echo $GP_SEGMENT_ID' on coordinator format 'text';
select e.id, (select count(*) from co_ext x where x.a = e.id - 2) as cnt
from co_outer e where e.id <= 3 order by 1;
create function co_contentid() returns setof int as
  $$ select current_setting('gp_contentid')::int $$
  language sql execute on coordinator;
select e.id, (select count(*) from co_contentid() f(c)
              join co_dim t on t.b = f.c + 2
              where t.a = e.id) as cnt
from co_outer e where e.id <= 3 order by 1;
select e.id, (select count(*) from (select co_contentid() c) f
              where f.c = e.id - 2) as cnt
from co_outer e where e.id <= 3 order by 1;
create function co_contentid_i() returns setof int as
  $$ select current_setting('gp_contentid')::int $$
  language sql execute on initplan;
select e.id, (select count(*) from co_contentid_i() f(c)
              join co_dim t on t.b = f.c + 2
              where t.a = e.id) as cnt
from co_outer e where e.id <= 3 order by 1;
-- A catalog that every segment carries keeps being read in place, and a
-- correlated subquery over a distributed table is not affected.
select e.id, (select count(*) from pg_class c
              join co_dim t on t.a = e.id
              where c.relname = 'co_dim') as cnt
from co_outer e where e.id <= 3 order by 1;
select e.id, (select count(*) from co_dim t where t.b = e.id) as cnt
from co_outer e where e.id <= 3 or e.id = 15 order by 1;
-- gp_dist_random() asks for each segment's own copy of what it reads, empty
-- or not, so it is exempt from the check: a correlated SubPlan over
-- gp_dist_random('<catalog>'), one over gp_dist_random('<view>') of the
-- catalog, and a plain scan of such a view with no SubPlan at all.  All 0,
-- as asked.
select o.id, (select count(*) from gp_dist_random('gp_segment_configuration') s
              where s.dbid = o.id) as cnt
from co_outer o where o.id <= 3 order by 1;
create view co_seg_view as select dbid, content from gp_segment_configuration;
select o.id, (select count(*) from gp_dist_random('co_seg_view') s
              where s.dbid = o.id) as cnt
from co_outer o where o.id <= 3 order by 1;
select count(*) from gp_dist_random('co_seg_view');
drop view co_seg_view;
drop function co_contentid();
drop function co_contentid_i();
drop external table co_ext;
drop table co_ops;
drop table co_only;
drop table co_rep;
drop table co_join;
drop table co_dim;
drop table co_mid;
drop table co_outer;
reset optimizer;

--
-- A row value from an init plan is sent to the segments as an executor
-- parameter.  It carries the record typmod of the QD, which the segments have
-- to map to their own.  Start new sessions, so that the typmods are known.
--
create table initplan_record_t (a int, b int) distributed by (a);
insert into initplan_record_t select i, i * 10 from generate_series(1, 10) i;
analyze initplan_record_t;
\c -
set search_path to subselect_gp, public;
-- the segments have not registered the type
select a, (select row(a, b) from initplan_record_t where a = 3)::text as r
from initplan_record_t order by a limit 2;
\c -
set search_path to subselect_gp, public;
-- the QD registers (int, int) first and the segments (int, int, int), so
-- both have a type with the first typmod
select row(1, 2) as qd_first;
select a, row(a, b, a) as seg_first from initplan_record_t order by a limit 2;
select a, (select row(a, b) from initplan_record_t where a = 3)::text as r
from initplan_record_t order by a limit 2;
select count(*) from initplan_record_t
where (select row(a, b) from initplan_record_t where a = 3)::text = '(3,30)';
-- an array of rows, a row in a row, and a whole-row value
select a, array(select row(a, b) from initplan_record_t where a < 3 order by a)::text as r
from initplan_record_t order by a limit 1;
select a, (select row(a, row(b, 'x'::text)) from initplan_record_t where a = 3)::text as r
from initplan_record_t order by a limit 1;
select a, (select t from initplan_record_t t where a = 3)::text as r
from initplan_record_t order by a limit 1;
-- two init plans, used in a slice below a join
select count(*) from initplan_record_t t1 join initplan_record_t t2 on t1.b = t2.b
where (select row(a, b) from initplan_record_t where a = 3)::text = '(3,30)'
  and (select row(b) from initplan_record_t where a = 4)::text = '(40)';
-- an array of rows as an external parameter
prepare initplan_record_p(record[]) as
  select count(*) from initplan_record_t where row(a, b)::text = ($1)[1]::text;
execute initplan_record_p(array[row(3, 30)]);
deallocate initplan_record_p;
drop table initplan_record_t;
