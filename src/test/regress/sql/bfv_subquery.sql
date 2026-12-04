-- count number of certain operators in a given plan
-- start_matchsubs
-- m/\(cost=.*\)/
-- s/\(cost=.*\)//
-- end_matchsubs
-- start_ignore
create language plpython3u;
-- end_ignore

create or replace function count_operator(query text, operator text) returns int as
$$
rv = plpy.execute('EXPLAIN ' + query)
search_text = operator
result = 0
for i in range(len(rv)):
    cur_line = rv[i]['QUERY PLAN']
    if search_text.lower() in cur_line.lower():
        result = result+1
return result
$$
language plpython3u;

--start_ignore
DROP TABLE IF EXISTS bfv_subquery_p;
DROP TABLE IF EXISTS bfv_subquery_r;
--end_ignore

-- subquery over partitioned table
CREATE TABLE bfv_subquery_(a int, b int) partition by range(b) (start(1) end(10));
CREATE TABLE bfv_subquery_r (a int, b int);
INSERT INTO bfv_subquery_ SELECT i,i FROM generate_series(1,9)i;
INSERT INTO bfv_subquery_r SELECT i,i FROM generate_series(1,9)i;

SELECT a FROM bfv_subquery_r WHERE b < ( SELECT 0.5 * sum(a) FROM bfv_subquery_ WHERE b >= 3) ORDER BY 1;
	
--start_ignore
drop table if exists bfv_subquery_r2;
drop table if exists s;
--end_ignore

-- subquery with distinct and outer references	

create table bfv_subquery_r2(a int, b int) distributed by (a);
create table bfv_subquery_s2(a int, b int) distributed by (a);

insert into bfv_subquery_r2 values (1,1);
insert into bfv_subquery_r2 values (2,1);
insert into bfv_subquery_r2 values (2,NULL);
insert into bfv_subquery_r2 values (NULL,0);
insert into bfv_subquery_r2 values (NULL,NULL);

insert into bfv_subquery_s2 values (2,2);
insert into bfv_subquery_s2 values (1,0);
insert into bfv_subquery_s2 values (1,1);

select * from bfv_subquery_r2 
where a = (select x.a from (select distinct a from bfv_subquery_s2 where bfv_subquery_s2.b = bfv_subquery_r2	.b) x);

-- start_ignore
DROP FUNCTION IF EXISTS csq_f(a int);
-- end_ignore
CREATE FUNCTION csq_f(a int) RETURNS int AS $$ select $1 $$ LANGUAGE SQL;

--start_ignore
DROP TABLE IF EXISTS csq_r;
--end_ignore

CREATE TABLE csq_r(a int);
INSERT INTO csq_r VALUES (1);

SELECT * FROM csq_r WHERE a IN (SELECT * FROM csq_f(csq_r.a));

-- subquery in the select list

--start_ignore
drop table if exists  bfv_subquery_t1;
drop table if exists  bfv_subquery_t2;
--end_ignore

create table  bfv_subquery_t1(i int, j int);
create table  bfv_subquery_t2(i int, j int);

insert into  bfv_subquery_t1 select i, i%5 from generate_series(1,10)i;
insert into  bfv_subquery_t2 values (1, 10);

select count_operator('select bfv_subquery_t1.i, (select bfv_subquery_t1.i from bfv_subquery_t2) from bfv_subquery_t1;', 'Seq Scan') > 0;

select bfv_subquery_t1.i, (select bfv_subquery_t1.i from bfv_subquery_t2) from bfv_subquery_t1 order by 1, 2;

-- start_ignore
drop table if exists bfv_subquery_t3;
drop table if exists bfv_subquery_s3;
-- end_ignore

create table bfv_subquery_t3(a int, b int);
insert into bfv_subquery_t3 values (1,4),(0,3);

create table bfv_subquery_s3(i int, j int);

-- ALL subquery

select * from bfv_subquery_t3 where a < all (select i from bfv_subquery_s3 limit 1) order by a;

select * from bfv_subquery_t3 where a < all (select i from bfv_subquery_s3) order by a;

select * from bfv_subquery_t3 where a < all (select i from bfv_subquery_s3 limit 2) order by a;

select * from bfv_subquery_t3 where a < all (select i from bfv_subquery_s3) order by a;

-- Direct Dispatch caused reader gang process hanging  on start_xact_command

DROP TABLE IF EXISTS bfv_subquery_a1;
DROP TABLE IF EXISTS bfv_subquery_b1;
CREATE TABLE bfv_subquery_a1(i INT, j INT);
INSERT INTO bfv_subquery_a1(SELECT i, i * i FROM generate_series(1, 10) AS i);
CREATE TABLE bfv_subquery_b1(i INT, j INT);
INSERT INTO bfv_subquery_b1(SELECT i, i * i FROM generate_series(1, 10) AS i);

SELECT  bfv_subquery_a1.* FROM bfv_subquery_a1 INNER JOIN bfv_subquery_b1 ON  bfv_subquery_a1.i =  bfv_subquery_b1.i WHERE  bfv_subquery_a1.j NOT IN (SELECT j FROM bfv_subquery_a1 a2 where a2.j =  bfv_subquery_b1.j) and  bfv_subquery_a1.i = 1;

DROP TABLE IF EXISTS bfv_subquery_a2;

CREATE TABLE bfv_subquery_a2(i INT, j INT);
INSERT INTO bfv_subquery_a2(SELECT i, i * i FROM generate_series(1, 10) AS i);

SELECT bfv_subquery_a2.* FROM bfv_subquery_a2 WHERE bfv_subquery_a2.j NOT IN (SELECT j FROM bfv_subquery_a2 a2 where a2.j = bfv_subquery_a2.j) and bfv_subquery_a2.i = 1;

-- prohibit plans with Motions above outer references

--start_ignore
drop table if exists  bfv_subquery_foo1;
--end_ignore

create table  bfv_subquery_foo1(a integer, b integer) distributed by (a);
							 
insert into  bfv_subquery_foo1 values(1,1);
insert into  bfv_subquery_foo1 values(2,2);

select 
(select a from  bfv_subquery_foo1 inner1 where inner1.a=outer1.a  
union 
select b from  bfv_subquery_foo1 inner2 where inner2.b=outer1.b) 
from  bfv_subquery_foo1 outer1;

-- using of subqueries with unnest with IN or NOT IN predicates

select 1 where 22 not in (SELECT unnest(array[1,2]));

select 1 where 22 in (SELECT unnest(array[1,2]));

select 1 where 22  in (SELECT unnest(array[1,2,22]));

select 1 where 22 not in (SELECT unnest(array[1,2,22]));

-- start_ignore
drop table if exists mpp_t1;
drop table if exists mpp_t2;
drop table if exists mpp_t3;

create table mpp_t1(a int,b int) distributed by (a); 
create table mpp_t2(a int,b int) distributed by (b);
create table mpp_t3(like mpp_t1);
-- end_ignore

select * from mpp_t1 where a=1 and a=2 and a > (select mpp_t2.b from mpp_t2);
select * from mpp_t1 where a<1 and a>2 and a > (select mpp_t2.b from mpp_t2);
select * from mpp_t3 where a in ( select a from mpp_t1 where a<1 and a>2 and a > (select mpp_t2.b from mpp_t2));
select * from mpp_t3 where a <1 and a=1 and a in ( select a from mpp_t1 where a > (select mpp_t2.b from mpp_t2));
select * from mpp_t1 where a <1 and a=1 and a in ( select a from mpp_t1 where a > (select mpp_t2.b from mpp_t2));
select * from mpp_t1 where a = (select a FROM mpp_t2 where mpp_t2.b > (select max(b) from mpp_t3 group by b) and mpp_t2.b=1 and mpp_t2.b=2);

-- start_ignore
drop table if exists mpp_t1;
drop table if exists mpp_t2;
drop table if exists mpp_t3;
-- end_ignore

--
-- Test case for when there is case clause in join filter
--

-- start_ignore
drop table if exists t_case_subquery1;
-- end_ignore

create table t_case_subquery1 (a int, b int, c text);
insert into t_case_subquery1 values(1, 5, NULL), (1, 2, NULL);

select t1.* from t_case_subquery1 t1 where t1.b = (
  select max(b) from t_case_subquery1 t2 where t1.a = t2.a and t2.b < 5 and
    case
    when t1.c is not null and t2.c is not null
    then t1.c = t2.c
    end
);
-- start_ignore
drop table if exists t_case_subquery1;
-- end_ignore

--
-- Test case for if coalesce is needed for specific cases where a subquery with
-- count aggregate has to return 0 or null. Count returns 0 on empty relations
-- where other queries return NULL.
--

-- start_ignore
drop table if exists t_coalesce_count_subquery;
drop table if exists t_coalesce_count_subquery_empty;
drop table if exists t_coalesce_count_subquery_empty2;
CREATE TABLE t_coalesce_count_subquery(a, b) AS VALUES (1, 1);
CREATE TABLE t_coalesce_count_subquery_empty(c int, d int);
CREATE TABLE t_coalesce_count_subquery_empty2(e int, f int);
-- end_ignore

SELECT (SELECT count(*) FROM t_coalesce_count_subquery_empty where c = a) FROM t_coalesce_count_subquery;

SELECT (SELECT COUNT(*) FROM t_coalesce_count_subquery_empty GROUP BY c LIMIT 1) FROM t_coalesce_count_subquery;

SELECT (SELECT a1 FROM (SELECT count(*) FROM t_coalesce_count_subquery_empty2 group by e
        union all
        SELECT count(*) from t_coalesce_count_subquery_empty group by c) x(a1) LIMIT 1)
FROM t_coalesce_count_subquery;

SELECT (SELECT a1 FROM (SELECT count(*) from t_coalesce_count_subquery_empty group by c
        union all
        SELECT count(*) FROM t_coalesce_count_subquery_empty2 group by e) x(a1) LIMIT 1)
FROM t_coalesce_count_subquery;

-- start_ignore
drop table if exists t_coalesce_count_subquery;
drop table if exists t_coalesce_count_subquery_empty;
drop table if exists t_coalesce_count_subquery_empty2;
-- start_ignore
drop table if exists t_outer;
drop table if exists t_inner;

create table t_outer (a oid, b tid);
create table t_inner (c int);
-- end_ignore
SET enable_nestloop=off;
SET enable_hashjoin=off;
set enable_mergejoin = on;
select * from t_outer where t_outer.b not in (select ctid from t_inner);

RESET enable_nestloop;
RESET enable_hashjoin;
RESET enable_mergejoin;

-- start_ignore
drop table if exists t_outer;
drop table if exists t_inner;
-- end_ignore

--
-- In some cases of a NOT EXISTS subquery, planner mistook one side of the
-- predicate as a (derived or direct) attribute on the inner relation, and
-- incorrectly decorrelated the subquery into a JOIN

-- start_ignore
drop table if exists foo;
drop table if exists bar;
create table foo(a, b) as (values (1, 'a'), (2, 'b'));
create table bar(c, d) as (values (1, 'a'), (2, 'b'));
-- end_ignore

select * from foo where not exists (select * from bar where foo.a + bar.c = 1);
select * from foo where not exists (select * from bar where foo.b || bar.d = 'hola');

select * from foo where not exists (select * from bar where foo.a = foo.a + 1);
select * from foo where not exists (select * from bar where foo.b = foo.b || 'a');

select * from foo where foo.a = (select min(bar.c) from bar where foo.b || bar.d = 'bb');

drop table foo, bar;

--
-- Test subquery with rescan of RESULT node
--
create table foo_rescan_result(a, b) as (values (1, 2), (1, 1));
create table bar_rescan_result(a, b) as (values (1, 1));

select * from foo_rescan_result t1
where (select count(*) from bar_rescan_result where t1.a=t1.b) > 0;
--
-- subqueries with unnest in projectlist
--
-- start_ignore
DROP TABLE IF EXISTS A;
CREATE TABLE A AS SELECT ARRAY[1,2,3] AS X;
INSERT INTO A VALUES(NULL::int4[]);
-- end_ignore

SELECT (NOT EXISTS (SELECT UNNEST(X))) AS B FROM A;
SELECT (EXISTS (SELECT UNNEST(X))) AS B FROM A;
EXPLAIN SELECT (EXISTS (SELECT UNNEST(X))) AS B FROM A;

DROP TABLE A;

--
-- Test the ctid in function scan
--

create table t1(a int) ;
insert into t1 select i from generate_series(1, 100000) i;
analyze t1;
select count(*) from pg_backend_pid() b(a) where b.a % 100000 in (select a from t1);
drop table t1;

-- Test filter of RESULT node with a LIMIT parent
-- Historically, when ORCA generates a RESULT node with a LIMIT parent, 
-- the parent node's tuple bound is pushed down to the RESULT node's
-- child node. This could cause the query to return a subset of the 
-- actual result, if the RESULT node has a filter. This is because the
-- tuple bound was applied before the filter. 
-- Now, we allow tuple bound push down only if the RESULT node DOES NOT
-- have a filter.

-- start_ignore
drop table if exists with_test1;
drop table if exists with_test2;
create table with_test1 (i int, value int) distributed by (i);
insert into with_test1 select i%10, i%30 from generate_series(0, 99) i;
create table with_test2 (i int, value int);
insert into with_test2 select i%100, i%300 from generate_series(0, 999) i;
-- end_ignore

with my_group_sum(i, total) as (select i, sum(value) from with_test1 group by i)
select with_test2.* from with_test2
where value < all (select total from my_group_sum where my_group_sum.i = with_test2.i)
order by 1,2
limit 15;

-- Test case for Issue 15794, 15767 and 15793
create table t_15767 (c0 int, c1 int);
insert into t_15767 values(1,0),(2,1);

select max(c0) from t_15767
union all
select max(c0) from t_15767
group by 1*t_15767.c0;

drop table t_15767;

create table t2_15794(
  id integer,
  x double precision,
  y double precision,
  position double precision[]
);

insert into t2_15794 values (1,1,1,array[1,1]);
insert into t2_15794 values (2,2,2,array[2,2]);

select array_agg(length) from (
select (
array_upper( position, 1)
- array_lower( position, 1) + 1
) as length,
array_lower( position, 1) as lower
from t2_15794
group by length, lower) t;

drop table t2_15794;

create table t1_15793 (c0 int);
create table t2_15793 (c0 int);
select * from t1_15793 cross join t2_15793 where not ((t1_15793.c0)+(t1_15793.c0)!=(t2_15793.c0));

drop table t1_15793;
drop table t2_15793;
--
-- Test NULL vs 0 semantics of scalar subqueries over count() aggregates.
--
-- A scalar subquery yields NULL when a row-eliminating operator (a
-- correlated filter above the aggregate, or a join) eliminates the
-- aggregate's output row; it yields 0 only when the count aggregate itself
-- runs over empty input. ORCA used to wrap such subquery outputs in
-- COALESCE(count, 0) whenever it could find a count() aggregate anywhere
-- below, resurrecting eliminated rows as 0.
--
-- correlated filter above the aggregate: eliminated row must be NULL
select v.c, (select cnt from (select count(*) cnt from generate_series(1,4)) s
             where v.c) as cnt
from (values (false),(true)) v(c) order by 1;
-- same, phrased through HAVING over an empty grouping set
select v.c, (select count(*) from generate_series(1,4) group by () having v.c) as cnt
from (values (false),(true)) v(c) order by 1;
-- control: correlated filter below the aggregate still yields count = 0
select v.x, (select count(*) from generate_series(1,4) g where g < v.x) as cnt
from (values (0),(3)) v(x) order by 1;
-- join above the aggregate, join input non-empty: count over empty input is 0
select v.x, (select cnt from (select 1 z from generate_series(1,1) limit 1) t,
             (select count(*) cnt from generate_series(1,4) g where g < v.x) y) as cnt
from (values (0),(3)) v(x) order by 1;
-- join above the aggregate, join input empty: subquery must be NULL
select v.x, (select cnt from (select 1 z from generate_series(1,0) limit 1) t,
             (select count(*) cnt from generate_series(1,4) g where g < v.x) y) as cnt
from (values (0),(3)) v(x) order by 1;

--
-- WHPG: a correlated SubPlan must recompute everything below a Result node
-- when the outer row changes.
--
-- ORCA computed a Result's extParam/allParam before attaching its child, so
-- the sets missed the Params used below it. A SubPlan rescan propagates the
-- changed Params down only through nodes whose allParam holds them, so the
-- nodes under such a Result were never told about the new outer row: a Sort
-- or a FunctionScan there kept returning the rows of the first outer row.
--
create table bfv_subq_rescan_t (id int, p int) distributed by (id);
create table bfv_subq_rescan_o (k int, v int) distributed by (k);
insert into bfv_subq_rescan_t select g, g % 12 from generate_series(1, 120) g;
insert into bfv_subq_rescan_t values (200, null), (201, 3), (null, 2);
insert into bfv_subq_rescan_o select g, g % 8 from generate_series(1, 16) g;
insert into bfv_subq_rescan_o values (17, null), (18, 0);
analyze bfv_subq_rescan_t;
analyze bfv_subq_rescan_o;
-- Aggregate -> Result -> Limit -> Sort -> Result(Filter: p <= o.v): the
-- subquery's rows for every v in 0..7 include v itself, so only the row
-- with v NULL (empty subquery) qualifies.
select o.k from bfv_subq_rescan_o o
where o.v <> all (select id % 8 from bfv_subq_rescan_t where p <= o.v
                  order by id limit 10)
order by 1;
-- Result -> Limit -> ... -> Sort -> HashAggregate -> Result(Filter: p <= o.v):
-- the rows with v in 1..7 qualify.
select count(*) from bfv_subq_rescan_o o
where o.v in (select id % 8
              from (select id, max(p) mp from bfv_subq_rescan_t
                    where p <= o.v group by id order by id limit 50) g
              where mp > id % 5);
-- Aggregate -> Result(Filter) -> FunctionScan(unnest(t.a)): each row's
-- filtered array must be its own.
create table bfv_subq_rescan_unnest (id int, a int[]) distributed by (id);
insert into bfv_subq_rescan_unnest select i, array[i, i * 10] from generate_series(1, 30) i;
select count(*) from bfv_subq_rescan_unnest t
where (select array_agg(u) from unnest(t.a) u where u < 1000) = t.a;
-- Aggregate -> Result -> ProjectSet -> Limit -> Sort -> ... -> Result(Filter:
-- p <= o.v): the Result and ProjectSet nodes built for the SRF need the
-- Params too. Each array doubles the first three ids with p <= o.v, so rows
-- with the same v get the same array.
select o.k, o.v,
       (select array_agg(x order by x)
        from (select generate_series(1, 2) * id x
              from (select id from bfv_subq_rescan_t
                    where p <= o.v group by id order by id limit 3) g) s)
from bfv_subq_rescan_o o order by o.k;
drop table bfv_subq_rescan_t, bfv_subq_rescan_o, bfv_subq_rescan_unnest;
