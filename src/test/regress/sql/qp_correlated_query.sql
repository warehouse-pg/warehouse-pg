-- ----------------------------------------------------------------------
-- Test: setup.sql
-- ----------------------------------------------------------------------
-- start_matchsubs
-- m/\(cost=.*\)/
-- s/\(cost=.*\)//
--
-- m/\(slice\d+; segments: \d+\)/
-- s/\(slice\d+; segments: \d+\)//
-- end_matchsubs
create schema qp_correlated_query;
set search_path to qp_correlated_query;
set optimizer_trace_fallback TO on;

-- ----------------------------------------------------------------------
-- Test: csq_heap_in.sql (Correlated Subquery: CSQ using IN clause (Heap))
-- ----------------------------------------------------------------------
begin;
create table qp_csq_t1(a int, b int) distributed by (a);
insert into qp_csq_t1 values (1,2);
insert into qp_csq_t1 values (3,4);
insert into qp_csq_t1 values (5,6);
insert into qp_csq_t1 values (7,8);

analyze qp_csq_t1;

create table qp_csq_t2(x int,y int) distributed by (x);
insert into qp_csq_t2 values(1,1);
insert into qp_csq_t2 values(3,9);
insert into qp_csq_t2 values(5,25);
insert into qp_csq_t2 values(7,49);

analyze qp_csq_t2;

create table qp_csq_t3(c int, d text) distributed by (c);
insert into qp_csq_t3 values(1,'one');
insert into qp_csq_t3 values(3,'three');
insert into qp_csq_t3 values(5,'five');
insert into qp_csq_t3 values(7,'seven');

analyze qp_csq_t3;

create table A(i integer, j integer) distributed by (i);
insert into A values(1,1);
insert into A values(19,5);
insert into A values(99,62);
insert into A values(1,1);
insert into A values(78,-1);

analyze A;

create table B(i integer, j integer) distributed by (i);
insert into B values(1,43);
insert into B values(88,1);
insert into B values(-1,62);
insert into B values(1,1);
insert into B values(32,5);
insert into B values(2,7);

analyze B;

create table C(i integer, j integer) distributed by (i);
insert into C values(1,889);
insert into C values(288,1);
insert into C values(-1,625);
insert into C values(32,65);
insert into C values(32,62);
insert into C values(3,-1);
insert into C values(99,7);
insert into C values(78,62);
insert into C values(2,7);

analyze C;

create table D(i integer, j integer) distributed by (j);
insert into D values(1,1);
insert into D values(19,5);
insert into D values(99,62);
insert into D values(1,1);
insert into D values(78,-1);

analyze D;

create table E(i integer, j integer) distributed by (i);
insert into E values(1,889);
insert into E values(288,1);
insert into E values(-1,625);
insert into E values(32,65);
insert into E values(32,62);
insert into E values(3,-1);
insert into E values(99,7);
insert into E values(78,62);

analyze E;

commit;

-- -- -- --
-- Basic queries with IN clause
-- -- -- --
select a, x from qp_csq_t1, qp_csq_t2 where qp_csq_t1.a in (select x);
select A.i from A where A.i in (select B.i from B where A.i = B.i) order by A.i;
select * from B where exists (select * from C,A where C.j = A.j and B.i in (select C.i from C where C.i = A.i and C.i != 10)) order by 1, 2;

select * from B where not exists (select * from C,A where C.j = A.j and B.i in (select C.i from C where C.i = A.i and C.i != 10)) order by 1,2;
select * from A where not exists (select * from C,B where C.j = A.j and B.i in (select C.i from C where C.i = B.i and C.i != 10));

select A.i, B.i, C.j from A, B, C where A.j = (select C.j from C where C.j = A.j and C.i in (select B.i from B where C.i = B.i and B.i !=10)) order by A.i, B.i, C.j limit 10; 
select A.i, B.i, C.j from A, B, C where A.j in (select C.j from C where C.j = A.j and C.i in (select B.i from B where C.i = B.i and B.i !=10)) order by A.i, B.i, C.j limit 10; 
select A.i, B.i, C.j from A, B, C where A.j = any(select sum(C.j) from C where C.j = A.j and C.i in (select B.i from B where C.i = B.i and B.i !=10)) order by A.i, B.i, C.j limit 10;
select A.i, B.i, C.j from A, B, C where A.j in ( select C.j from C where exists(select C.i from C,A where C.i = A.i and C.i =10)) order by A.i, B.i, C.j limit 10;
select A.i, B.i, C.j from A, B, C where A.j in (select C.j from C where C.j = A.j and not exists (select sum(B.i) from B where C.i = B.i and C.i !=10)) order by A.i, B.i, C.j limit 10;


-- Test for sublink pull-up based on both left-hand and right-hand input
explain (costs off)
select * from A where exists (select * from B where A.i in (select C.i from C where C.i = B.i));
select * from A where exists (select * from B where A.i in (select C.i from C where C.i = B.i));


-- Test for ALL_SUBLINK pull-up based on both left-hand and right-hand input
explain (costs off)
select * from A,B where exists (select * from C where B.i not in (select C.i from C where C.i != 10));
select * from A,B where exists (select * from C where B.i not in (select C.i from C where C.i != 10));

-- -- -- --
-- Basic queries with NOT IN clause
-- -- -- --
select a, x from qp_csq_t1, qp_csq_t2 where qp_csq_t1.a not in (select x) order by a,x;
select A.i from A where A.i not in (select B.i from B where A.i = B.i) order by A.i;
select * from A where exists (select * from B,C where C.j = A.j and B.i not in (select sum(C.i) from C where C.i = B.i and C.i != 10)) order by 1,2;
select * from A,B where exists (select * from E where E.j = A.j and B.i not in (select E.i from E where E.i != 10)) order by 1,2,3,4;

select * from B where not exists (select * from A,C where C.j = A.j and B.i in (select max(C.i) from C where C.i = A.i and C.i != 10)) order by 1, 2;
select * from B where not exists (select * from A,C where C.j = A.j and B.i not in (select max(C.i) from C where C.i = A.i and C.i != 10)) order by 1, 2;
select * from A where not exists (select * from B,C where C.j = A.j and B.i not in (select max(C.i) from C where C.i = B.i and C.i != 10)) order by 1, 2;

select A.i, B.i, C.j from A, B, C where A.j not in (select C.j from C where C.j = A.j and C.i not in (select B.i from B where C.i = B.i and B.i !=10)) order by A.i, B.i, C.j limit 10; 
select A.i, B.i, C.j from A, B, C where A.j = any(select sum(C.j) from C where C.j = A.j and C.i not in (select B.i from B where C.i = B.i and B.i !=10)) order by A.i, B.i, C.j limit 10;
select A.i, B.i, C.j from A, B, C where A.j not in ( select C.j from C where exists(select C.i from C,A where C.i = A.i and C.i =10)) order by A.i, B.i, C.j limit 10;
select A.i, B.i, C.j from A, B, C where A.j not in (select C.j from C where C.j = A.j and not exists (select sum(B.i) from B where C.i = B.i and C.i !=10)) order by A.i, B.i, C.j limit 10;
select A.j from A, B, C where A.j = (select C.j from C where C.j = A.j and C.i in (select B.i from B where C.i = B.i and B.i !=10)) order by A.j limit 10;

-- MPP-14222
explain select A.i, B.i, C.j from A, B, C where A.j = (select C.j from C where C.j = A.j and C.i not in (select B.i from B where C.i = B.i and B.i !=10)) order by A.i, B.i, C.j limit 10;
select A.i, B.i, C.j from A, B, C where A.j = (select C.j from C where C.j = A.j and C.i not in (select B.i from B where C.i = B.i and B.i !=10)) order by A.i, B.i, C.j limit 10;
explain select A.j from A, B, C where A.j = (select C.j from C where C.j = A.j and C.i not in (select B.i from B where C.i = B.i and B.i !=10)) order by A.j limit 10;
select A.j from A, B, C where A.j = (select C.j from C where C.j = A.j and C.i not in (select B.i from B where C.i = B.i and B.i !=10)) order by A.j limit 10;

explain select A.i from A where A.j = (select C.j from C where C.j = A.j and C.i = any (select B.i from B where C.i = B.i and B.i !=10));
select A.i from A where A.j = (select C.j from C where C.j = A.j and C.i = any (select B.i from B where C.i = B.i and B.i !=10));


-- ----------------------------------------------------------------------
-- Test: csq_heap_any.sql - Correlated Subquery: CSQ using ANY clause (Heap)
-- ----------------------------------------------------------------------


-- -- -- --
-- Basic queries with ANY clause
-- -- -- --
select a, x from qp_csq_t1, qp_csq_t2 where qp_csq_t1.a = any (select x);
select a, x from qp_csq_t1, qp_csq_t2 where qp_csq_t1.a = any (select x) order by a, x;
select A.i from A where A.i = any (select B.i from B where A.i = B.i) order by A.i;

select * from A where A.j = any (select C.j from C where C.j = A.j) order by 1,2;
select * from A,B where A.j = any (select C.j from C where C.j = A.j and B.i = any (select C.i from C)) order by 1,2,3,4;
select * from A where A.j = any (select C.j from C,B where C.j = A.j and B.i = any (select C.i from C)) order by 1,2;
select * from A where A.j = any (select C.j from C,B where C.j = A.j and B.i = any (select C.i from C where C.i != 10 and C.i = B.i)) order by 1,2;
-- Planner should fail due to skip-level correlation not supported. ORCA should pass
select * from A,B where A.j = any (select C.j from C where C.j = A.j and B.i = any (select C.i from C where C.i != 10 and C.i = A.i)) order by 1,2,3,4;

explain select A.i, B.i, C.j from A, B, C where A.j = (select C.j from C where C.j = A.j and C.i = any (select B.i from B where C.i = B.i and B.i !=10)) order by A.i, B.i, C.j limit 10;
select A.i, B.i, C.j from A, B, C where A.j = (select C.j from C where C.j = A.j and C.i = any (select B.i from B where C.i = B.i and B.i !=10)) order by A.i, B.i, C.j limit 10;
explain select A.i, B.i, C.j from A, B, C where A.j = any ( select C.j from C where not exists(select C.i from C,A where C.i = A.i and C.i =10)) order by A.i, B.i, C.j limit 10;
select A.i, B.i, C.j from A, B, C where A.j = any ( select C.j from C where not exists(select C.i from C,A where C.i = A.i and C.i =10)) order by A.i, B.i, C.j limit 10;
explain select A.i, B.i, C.j from A, B, C where A.j = any (select C.j from C where C.j = A.j and not exists (select sum(B.i) from B where C.i = B.i and C.i !=10)) order by A.i, B.i, C.j limit 10;
select A.i, B.i, C.j from A, B, C where A.j = any (select C.j from C where C.j = A.j and not exists (select sum(B.i) from B where C.i = B.i and C.i !=10)) order by A.i, B.i, C.j limit 10;


-- ----------------------------------------------------------------------
-- Test: Correlated Subquery: CSQ using ALL clause (Heap)
-- ----------------------------------------------------------------------


-- -- -- --
-- Basic queries with ALL clause
-- -- -- --
select a, x from qp_csq_t1, qp_csq_t2 where qp_csq_t1.a = all (select x) order by a;
select A.i from A where A.i = all (select B.i from B where A.i = B.i) order by A.i;

select * from A,B where exists (select * from C where C.j = A.j and B.i = all (select min(C.j) from C)) order by 1,2,3,4;
select * from A,B where exists (select * from C where C.j = A.j and B.i = all (select min(C.j) from C where C.j = 1)) order by 1,2,3,4;
select * from A,B where exists (select * from C where C.j = A.j and B.i = all (select min(C.j) from C where C.j = B.j)) order by 1,2,3,4;
explain select A.i, B.i, C.j from A, B, C where A.j = (select sum(C.j) from C where C.j = A.j and C.i = all (select B.i from B where C.i = B.i and B.i !=10)) order by A.i, B.i, C.j limit 10;
select A.i, B.i, C.j from A, B, C where A.j = (select sum(C.j) from C where C.j = A.j and C.i = all (select B.i from B where C.i = B.i and B.i !=10)) order by A.i, B.i, C.j limit 10;
explain select A.i, B.i, C.j from A, B, C where A.j < all ( select C.j from C where not exists(select C.i from C,A where C.i = A.i and C.i =10)) order by A.i, B.i, C.j limit 10;
select A.i, B.i, C.j from A, B, C where A.j < all ( select C.j from C where not exists(select C.i from C,A where C.i = A.i and C.i =10)) order by A.i, B.i, C.j limit 10;
explain select A.i, B.i, C.j from A, B, C where A.j = all (select C.j from C where C.j = A.j and not exists (select sum(B.i) from B where C.i = B.i and C.i !=10)) order by A.i, B.i, C.j limit 10;
select A.i, B.i, C.j from A, B, C where A.j = all (select C.j from C where C.j = A.j and not exists (select sum(B.i) from B where C.i = B.i and C.i !=10)) order by A.i, B.i, C.j limit 10;

-- -- -- --
-- Test ALL clause with subqueries
-- -- -- --
create table qp_csq_all_t1(a int) distributed by (a);
create table qp_csq_all_t2(b int) distributed by (b);

insert into qp_csq_all_t1 values (null);
select * from qp_csq_all_t1 where (select a from qp_csq_all_t1 limit 1) = all(select b from qp_csq_all_t2);

truncate qp_csq_all_t1, qp_csq_all_t2;
insert into qp_csq_all_t2 values (null);
select * from qp_csq_all_t1 where (select a from qp_csq_all_t1 limit 1) = all(select b from qp_csq_all_t2);

truncate qp_csq_all_t1, qp_csq_all_t2;
insert into qp_csq_all_t1 values (1);
select * from qp_csq_all_t1 where (select a from qp_csq_all_t1 limit 1) = all(select b from qp_csq_all_t2);

truncate qp_csq_all_t1, qp_csq_all_t2;
insert into qp_csq_all_t2 values (1);
select * from qp_csq_all_t1 where (select a from qp_csq_all_t1 limit 1) = all(select b from qp_csq_all_t2);

truncate qp_csq_all_t1, qp_csq_all_t2;
insert into qp_csq_all_t1 values (1);
insert into qp_csq_all_t2 values (1);
select * from qp_csq_all_t1 where (select a from qp_csq_all_t1 limit 1) = all(select b from qp_csq_all_t2);

truncate qp_csq_all_t1, qp_csq_all_t2;
insert into qp_csq_all_t1 values (1);
insert into qp_csq_all_t2 values (2);
select * from qp_csq_all_t1 where (select a from qp_csq_all_t1 limit 1) = all(select b from qp_csq_all_t2);


-- ----------------------------------------------------------------------
-- Test: Correlated Subquery: CSQ using EXISTS clause (Heap)
-- ----------------------------------------------------------------------


-- -- -- -- 
-- Basic queries with EXISTS clause
-- -- -- --
select b from qp_csq_t1 where exists(select * from qp_csq_t2 where y=a);
select b from qp_csq_t1 where exists(select * from qp_csq_t2 where y=a) order by b;
select A.i from A where exists(select B.i from B where A.i = B.i) order by A.i;

-- with CTE 
with t as (select 1) select b from qp_csq_t1 where exists(select * from qp_csq_t2 where y=a);
with t as (select * from qp_csq_t2) select b from qp_csq_t1 where exists(select * from t where y=a);

select * from A where exists (select * from C where C.j = A.j) order by 1,2;
select * from A where exists (select * from C,B where C.j = A.j and exists (select * from C where C.i = B.i)) order by 1,2;
select * from A,B where exists (select * from C where C.j = A.j and exists (select * from C where C.i = B.i));

select * from A where exists (select * from B, C where C.j = A.j and exists (select sum(C.i) from C where C.i != 10 and C.i = B.i)) order by 1, 2;
select * from A where exists (select * from C where C.j = A.j and exists (select sum(C.i) from C where C.i !=10 and C.i = A.i)) order by 1, 2;

select A.i, B.i, C.j from A, B, C where A.j = (select C.j from C where C.j = A.j and exists (select B.i from B where C.i = B.i and B.i !=10)) order by A.i, B.i, C.j limit 20;
select A.i, B.i, C.j from A, B, C where exists (select C.j from C where C.j = A.j and exists (select sum(B.i) from B where C.i = B.i and C.i !=10)) order by A.i, B.i, C.j limit 20;

select * from A where exists (select * from C where C.j = A.j and not exists (select sum(B.i) from B where B.i = C.i));

select * from A where exists (select * from C where C.i = A.i and exists (select * from B where C.j = B.j and B.j < 10)) order by 1,2;
select * from A where exists (select * from C where C.i = A.i and exists (select * from B where C.j = B.j and A.j < 10));
select * from A where exists (select * from C where C.i = A.i and not exists (select * from B where C.j = B.j and B.j < 10)) order by 1,2;

select * from A,B,C where C.i = A.i and exists (select C.j where C.j = B.j and A.j < 10);
-- -- -- --
-- Basic queries with NOT EXISTS clause
-- -- -- --
select b from qp_csq_t1 where not exists(select * from qp_csq_t2 where y=a);
select b from qp_csq_t1 where not exists(select * from qp_csq_t2 where y=a) order by b;
select A.i from A where not exists(select B.i from B where A.i = B.i) order by A.i;

select * from A where not exists (select * from C,B where C.j = A.j and exists (select * from C where C.i = B.i and C.j < B.j)) order by 1,2;
select * from A where exists (select * from C,B where C.j = A.j and not exists (select * from C where C.i = B.i and C.j < B.j)) order by 1,2;
select * from A where exists (select * from C,B where C.j = A.j and exists (select * from C where C.i = B.i and C.j < B.j)) order by 1,2;

select A.i, B.i, C.j from A, B, C where A.j = (select C.j from C where C.j = A.j and not exists (select B.i from B where C.i = B.i and B.i !=10)) order by A.i, B.i, C.j limit 10;
select A.i, B.i, C.j from A, B, C where A.j = (select C.j from C where C.j = A.j and not exists (select sum(B.i) from B where C.i = B.i and C.i !=10)) order by A.i, B.i, C.j limit 10;
select * from A where not exists (select sum(C.i) from C where C.i = A.i);
explain select * from A where not exists (select sum(C.i) from C where C.i = A.i limit 0);
select * from A where not exists (select sum(C.i) from C where C.i = A.i limit 0);
explain select * from A where not exists (select sum(C.i) from C where C.i = A.i limit 5 offset 3);
select * from A where not exists (select sum(C.i) from C where C.i = A.i limit 5 offset 3);
explain select * from A where not exists (select sum(C.i) from C where C.i = A.i limit 1 offset 0);
select * from A where not exists (select sum(C.i) from C where C.i = A.i limit 1 offset 0);
explain select C.j from C where not exists (select max(B.i) from B  where C.i = B.i having max(B.i) is not null) order by C.j;
select C.j from C where not exists (select max(B.i) from B  where C.i = B.i having max(B.i) is not null) order by C.j;
explain select C.j from C where not exists (select max(B.i) from B  where C.i = B.i offset 1000) order by C.j;
select C.j from C where not exists (select max(B.i) from B  where C.i = B.i offset 1000) order by C.j;
explain select C.j from C where not exists (select rank() over (order by B.i) from B  where C.i = B.i) order by C.j;
select C.j from C where not exists (select rank() over (order by B.i) from B  where C.i = B.i) order by C.j;
explain select * from A where not exists (select sum(C.i) from C where C.i = A.i group by a.i);
select * from A where not exists (select sum(C.i) from C where C.i = A.i group by a.i);
explain select A.i from A where not exists (select B.i from B where B.i in (select C.i from C) and B.i = A.i);
select A.i from A where not exists (select B.i from B where B.i in (select C.i from C) and B.i = A.i);
explain select * from B where not exists (select * from C,A where C.i in (select C.i from C where C.i = A.i and C.i != 10) AND B.i = C.i);
select * from B where not exists (select * from C,A where C.i in (select C.i from C where C.i = A.i and C.i != 10) AND B.i = C.i);
explain select * from A where A.i in (select C.j from C,B where B.i in (select i from C));
select * from A where A.i in (select C.j from C,B where B.i in (select i from C));
explain select * from A where not exists (select sum(c.i) from C where C.i = A.i group by C.i having c.i > 3);
select * from A where not exists (select sum(c.i) from C where C.i = A.i group by C.i having c.i > 3);


-- ----------------------------------------------------------------------
-- Test:  Correlated Subquery: CSQ using DML (Heap) 
-- ----------------------------------------------------------------------
begin;
create table qp_csq_t4(a int, b int) distributed by (b);
insert into qp_csq_t4 values (1,2);
insert into qp_csq_t4 values (3,4);
insert into qp_csq_t4 values (5,6);
insert into qp_csq_t4 values (7,8);
analyze qp_csq_t4;
commit;

-- -- -- --
-- Basic CSQ with UPDATE statements
-- -- -- --
select * from qp_csq_t4 order by a;
update qp_csq_t4 set a = (select y from qp_csq_t2 where x=a) where b < 8;
select * from qp_csq_t4 order by a;
update qp_csq_t4 set a = 9999 where qp_csq_t4.a = (select max(x) from qp_csq_t2);
select * from qp_csq_t4 order by a;
update qp_csq_t4 set a = (select max(y) from qp_csq_t2 where x=a) where qp_csq_t4.a = (select min(x) from qp_csq_t2);
select * from qp_csq_t4 order by a;
update qp_csq_t4 set a = 8888 where (select (y*2)>b from qp_csq_t2 where a=x);
select * from qp_csq_t4 order by a;
update qp_csq_t4 set a = 3333 where qp_csq_t4.a in (select x from qp_csq_t2);
select * from qp_csq_t4 order by a;

update D set i = 11111 from C where C.i = D.i and exists (select C.j from C,B where C.j = B.j and D.j < 10);
select * from D;
update D set i = 22222 from C where C.i = D.i and not exists (select C.j from C,B where C.j = B.j and D.j < 10);
select * from D;

-- -- -- --
-- Basic CSQ with DELETE statements
-- -- -- --
select * from qp_csq_t4 order by a;
delete from qp_csq_t4 where a <= (select min(y) from qp_csq_t2 where x=a);
select * from qp_csq_t4 order by a;
delete from qp_csq_t4 where qp_csq_t4.a = (select min(x) from qp_csq_t2);
select * from qp_csq_t4 order by a;
delete from qp_csq_t4 where exists (select (y*2)>b from qp_csq_t2 where a=x);
select * from qp_csq_t4 order by a;
delete from qp_csq_t4  where qp_csq_t4.a = (select x from qp_csq_t2 where a=x);
select * from qp_csq_t4 order by a;

delete from  D TableD where exists (select C.j from C, B where C.j = B.j and TableD.j < 10);
select * from D order by D.i;
delete from D TableD where not exists (select C.j from C,B where C.j = B.j and TableD.j < 10);
select * from D order by D.i;



-- ----------------------------------------------------------------------
-- Test: Correlated Subquery: CSQ using WHERE clause (Heap)
-- ----------------------------------------------------------------------


-- -- -- --
-- Basic queries with WHERE clause
-- -- -- --
select a, (select y from qp_csq_t2 where x=a) from qp_csq_t1 where b < 8 order by a;
select a, x from qp_csq_t2, qp_csq_t1 where qp_csq_t1.a = (select x) order by a;
select a from qp_csq_t1 where (select (y*2)>b from qp_csq_t2 where a=x) order by a;
SELECT a, (SELECT d FROM qp_csq_t3 WHERE a=c) FROM qp_csq_t1 GROUP BY a order by a;

-- Planner should fail due to skip-level correlation not supported. ORCA should pass
SELECT a, (SELECT (SELECT d FROM qp_csq_t3 WHERE a=c)) FROM qp_csq_t1 GROUP BY a order by a;

-- ----------------------------------------------------------------------
-- Test: Correlated Subquery: CSQ in select list (Heap) 
-- ----------------------------------------------------------------------


-- -- -- --
-- Basic queries in SELECT list
-- -- -- --
select A.i, (select C.j from C group by C.j having max(C.j) = any (select min(B.j) from B)) as C_j from A,B,C where A.i = 99 order by A.i, C_j limit 10;
select (select avg(x) from qp_csq_t1, qp_csq_t2 where qp_csq_t1.a = any (select x)) as avg_x from qp_csq_t1 order by 1;

-- Planner should fail due to skip-level correlation not supported. Query should not cause segfault like in issue #12054.
select A.j, (select array_agg(a_B) from (select B.j, (select array_agg(a_C) from (select C.j from C where C.i = A.i) a_C) from B where B.i = A.i order by A.j) a_B) from A;
-- Planner should fail due to skip-level correlation not supported. Query should not return wrong results like in issue #12054.
select A.j, (select array_agg(a_B) from (select B.j, (select sum(a_C.j) from (select C.j from C where C.i = A.i) a_C) from B where B.i = A.i order by A.j) a_B) from A;

-- ----------------------------------------------------------------------
-- Test: Correlated Subquery: CSQ with multiple columns (Heap)
-- ----------------------------------------------------------------------

select A.i, B.i from A, B where (A.i,A.j) = (select min(B.i),min(B.j) from B where B.i = A.i) order by A.i, B.i;
select A.i, B.i from A, B where (A.i,A.j) = all(select B.i,B.j from B where B.i = A.i) order by A.i, B.i;
select A.i, B.i from A, B where not exists (select B.i,B.j from B where B.i = A.i) order by A.i, B.i;
select A.i, B.i from A, B where (A.i,A.j) in (select B.i,B.j from B where B.i = A.i) order by A.i, B.i;

select A.i, B.i,C.i from A, B, C where (A.i,B.i) = any (select A.i, B.i from A,B where A.i = C.i and B.i = C.i) order by A.i, B.i, C.i;
select A.i, B.i,C.i from A, B, C where not exists (select A.i, B.i from A,B where A.i = C.i and B.i = C.i) order by A.i, B.i, C.i;
select A.i, B.i,C.i from A, B, C where (A.i,B.i) in (select A.i, B.i from A,B where A.i = C.i and B.i = C.i) order by A.i, B.i, C.i;

select * from A,B,C where (A.i,B.i) = any (select A.i, B.i from A,B where A.i < C.i and B.i = C.i and C.i not in (select A.i from A where A.j = 1 and A.j = B.j)) order by 1,2,3,4,5,6;

select A.i as A_i, B.i as B_i,C.i as C_i from A, B, C where (A.i,B.i) = (select min(A.i), min(B.i) from A,B where A.i = C.i and B.i = C.i) order by A_i, B_i, C_i;

-- ----------------------------------------------------------------------
-- Test: Correlated Subquery: CSQ using HAVING clause (Heap) 
-- ----------------------------------------------------------------------

-- -- -- --
-- Basic queries with HAVING clause
-- -- -- -- 
select A.i from A group by A.i having min(A.i) not in (select B.i from B where A.i = B.i) order by A.i;
select A.i, B.i, C.j from A, B, C group by A.j,A.i,B.i,C.j having max(A.j) = any(select max(C.j) from C where C.j = A.j) order by A.i, B.i, C.j limit 10; 
select A.i, B.i, C.j from A, B, C where exists (select C.j from C group by C.j having max(C.j) = all (select min(B.j) from B)) order by A.i, B.i, C.j limit 10;

begin;
create table csq_emp(name text, department text, salary numeric);
insert into csq_emp values('a','adept',11200.00);
insert into csq_emp values('b','adept',22222.00);
insert into csq_emp values('c','bdept',99222.00);
analyze csq_emp;
commit;

SELECT name, department, salary FROM csq_emp ea group by name, department,salary
  HAVING avg(salary) >
    (SELECT MAX(salary) FROM csq_emp eb WHERE eb.department = ea.department);


-- ----------------------------------------------------------------------
-- Test: Correlated Subquery: CSQ with multi-row subqueries (Heap)
-- ----------------------------------------------------------------------

-- Multi-row queries (See http://www.java2s.com/Tutorial/Oracle/0040__Query-Select/0680__Multiple-Row-Subquery.htm)
-- Using IN clause with multi-row subqueries
begin;
create table Employee(
      ID                 VARCHAR(4)         NOT NULL,
      First_Name         VARCHAR(10),
      Last_Name          VARCHAR(10),
      Start_Date         DATE,
      End_Date           DATE,
      Salary             Decimal(8,2),
      City               VARCHAR(10),
      Description        VARCHAR(15)
   ) distributed by(ID);
insert into Employee(ID, First_Name, Last_Name, Start_Date, End_Date, Salary, City, Description) 
    values ('01','Jason', 'Martin', to_date('19960725','YYYYMMDD'), to_date('20060725','YYYYMMDD'), 1234.56, 'Toronto',  'Programmer');
insert into Employee(ID,  First_Name, Last_Name, Start_Date, End_Date, Salary,  City, Description)
    values ('02','Alison',   'Mathews', to_date('19760321','YYYYMMDD'), to_date('19860221','YYYYMMDD'), 6661.78, 'Vancouver','Tester');
insert into Employee(ID, First_Name, Last_Name, Start_Date, End_Date, Salary, City, Description)
    values('03','James',    'Smith',   to_date('19781212','YYYYMMDD'), to_date('19900315','YYYYMMDD'), 6544.78, 'Vancouver','Tester');
insert into Employee(ID, First_Name, Last_Name, Start_Date, End_Date, Salary, City, Description)
    values('04','Celia',    'Rice',    to_date('19821024','YYYYMMDD'), to_date('19990421','YYYYMMDD'), 2344.78, 'Vancouver','Manager');
insert into Employee(ID, First_Name, Last_Name, Start_Date, End_Date, Salary, City, Description)
    values('05','Robert',   'Black',   to_date('19840115','YYYYMMDD'), to_date('19980808','YYYYMMDD'), 2334.78, 'Vancouver','Tester');
insert into Employee(ID, First_Name, Last_Name, Start_Date, End_Date, Salary, City, Description)
    values('06','Linda',    'Green',   to_date('19870730','YYYYMMDD'), to_date('19960104','YYYYMMDD'), 4322.78,'New York',  'Tester');
insert into Employee(ID, First_Name, Last_Name, Start_Date, End_Date, Salary, City, Description)
    values('07','David',    'Larry',   to_date('19901231','YYYYMMDD'), to_date('19980212','YYYYMMDD'), 7897.78,'New York',  'Manager');
insert into Employee(ID, First_Name, Last_Name, Start_Date, End_Date, Salary, City, Description)
    values('08','James',    'Cat',     to_date('19960917','YYYYMMDD'), to_date('20020415','YYYYMMDD'), 1232.78,'Vancouver', 'Tester');
analyze Employee;

create table job (
      EMPNO         VARCHAR(4),
      jobtitle      VARCHAR(20)
    );
insert into job (EMPNO, Jobtitle) values ('01','Tester');
insert into job (EMPNO, Jobtitle) values ('02','Accountant');
insert into job (EMPNO, Jobtitle) values ('03','Developer');
insert into job (EMPNO, Jobtitle) values ('04','COder');
insert into job (EMPNO, Jobtitle) values ('05','Director');
insert into job (EMPNO, Jobtitle) values ('06','Mediator');
insert into job (EMPNO, Jobtitle) values ('07','Proffessor');
insert into job (EMPNO, Jobtitle) values ('08','Programmer');
insert into job (EMPNO, Jobtitle) values ('09','Developer');
analyze job;

commit;

SELECT id, first_name FROM employee WHERE id IN 
    (SELECT id FROM employee WHERE first_name LIKE '%e%') order by id;

-- Multiple Column Subqueries
SELECT id, first_name, salary from employee
    where (id, salary) IN
        (SELECT id, MIN(salary) FROM employee GROUP BY id) order by id;

-- Uses NOT IN to check if an id is not in the list of id values in the employee table
SELECT id, first_name, last_name
  FROM employee
  WHERE id NOT IN (SELECT empno FROM job);

-- Using UPDATE  (Update products that aren't selling)
begin;
CREATE TABLE product_order (
         product_name  VARCHAR(25),
         salesperson   VARCHAR(3),
         order_date    DATE,
         quantity      decimal(4,2)
    );
INSERT INTO product_order VALUES ('Product 1', 'CA', '14-JUL-03', 1);
INSERT INTO product_order VALUES ('Product 2', 'BB', '14-JUL-03', 75);
INSERT INTO product_order VALUES ('Product 3', 'GA', '14-JUL-03', 2);
INSERT INTO product_order VALUES ('Product 4', 'GA', '15-JUL-03', 8);
INSERT INTO product_order VALUES ('Product 4', 'GA', '15-JUL-03', 8);
INSERT INTO product_order VALUES ('Product 6', 'CA', '16-JUL-03', 5);
INSERT INTO product_order VALUES ('Product 7', 'CA', '17-JUL-03', 1);
analyze product_order;

CREATE TABLE product (
         product_name     VARCHAR(25) PRIMARY KEY,
         product_price    decimal(4,2),
         quantity_on_hand decimal(5,0),
         last_stock_date  DATE
    ) distributed by (product_name);
INSERT INTO product VALUES ('Product 1', 99,  1,    '15-JAN-03');
INSERT INTO product VALUES ('Product 2', 75,  1000, '15-JAN-02');
INSERT INTO product VALUES ('Product 3', 50,  100,  '15-JAN-03');
INSERT INTO product VALUES ('Product 4', 25,  10000, null);
INSERT INTO product VALUES ('Product 5', 9.95,1234, '15-JAN-04');
INSERT INTO product VALUES ('Product 6', 45,  1,    TO_DATE('December 31, 2008, 11:30 P.M.','Month dd, YYYY, HH:MI P.M.'));
analyze product;
commit;

UPDATE product SET product_price = product_price * .9 
    where product_name NOT IN (SELECT DISTINCT product_name FROM product_order);

SELECT * FROM  product order by product_name;

-- Show products that aren't selling
SELECT * FROM product
	 WHERE  product_name NOT IN (SELECT DISTINCT product_name FROM product_order)
	 ORDER BY product_name;

-- ----------------------------------------------------------------------
-- Test: Misc Queries
-- ----------------------------------------------------------------------
create table with_test1 (i int, t text, value int);
insert into with_test1 select i%10, 'text' || i%20, i%30 from generate_series(0, 99) i;
analyze with_test1;

create table with_test2 (i int, t text, value int);
insert into with_test2 select i%100, 'text' || i%200, i%300 from generate_series(0, 999) i;
insert into with_test2
select i, i || '', total
from (select i, sum(value) as total from with_test1 group by i) as tmp;

analyze with_test2;

select with_test2.* from with_test2
where value < any (select sum(value) from with_test1 group by i having i = with_test2.i) order by i, t, value;

select with_test2.* from with_test2
where value < all (select sum(value) from with_test1 group by i having i = with_test2.i) order by i, t, value;

drop table if exists csq_emp;
create table csq_emp(name text, department text, salary numeric) distributed by (name);
insert into csq_emp values('a','adept',11200.00);
insert into csq_emp values('b','adept',22222.00);
insert into csq_emp values('c','bdept',99222.00);
insert into csq_emp values('d','adept',23211.00);
insert into csq_emp values('e','adept',45222.00);
insert into csq_emp values('f','adept',992222.00);
insert into csq_emp values('g','adept',90343.00);
insert into csq_emp values('h','adept',11200.00);
insert into csq_emp values('i','bdept',11200.00);
insert into csq_emp values('j','adept',11200.00);
analyze csq_emp;

SELECT name, department, salary FROM csq_emp ea
  WHERE salary IN
    (SELECT MAX(salary) FROM csq_emp eb WHERE eb.department = ea.department) order by name, department;

SELECT name, department, salary FROM csq_emp ea
  WHERE  salary = ANY
    (SELECT MAX(salary) FROM csq_emp eb WHERE eb.department = ea.department) order by name, department;

SELECT name, department, salary FROM csq_emp ea
  WHERE salary = 
    (SELECT MAX(salary) FROM csq_emp eb WHERE eb.department = ea.department) order by name, department, salary;

SELECT name, department, salary FROM csq_emp ea 
  WHERE salary > 
    (SELECT MAX(salary) FROM csq_emp eb WHERE eb.department = ea.department) order by name, department, salary;

SELECT name, department, salary FROM csq_emp ea 
  WHERE salary < 
    (SELECT MAX(salary) FROM csq_emp eb WHERE eb.department = ea.department) order by name, department, salary;

SELECT name, department, salary FROM csq_emp ea 
  WHERE salary IN 
    (SELECT MAX(salary) FROM csq_emp eb WHERE eb.department = ea.department) order by name, department, salary;

SELECT name, department, salary FROM csq_emp ea 
  WHERE salary NOT IN 
    (SELECT MAX(salary) FROM csq_emp eb WHERE eb.department = ea.department) order by name, department, salary;

SELECT name, department, salary FROM csq_emp ea 
  WHERE  salary = ANY 
    (SELECT MAX(salary) FROM csq_emp eb WHERE eb.department = ea.department) order by name, department, salary;

SELECT name, department, salary FROM csq_emp ea 
  WHERE salary = ALL 
    (SELECT MAX(salary) FROM csq_emp eb WHERE eb.department = ea.department) order by name, department, salary;

SELECT name, department, salary FROM csq_emp ea group by name, department,salary
  HAVING avg(salary) >
    (SELECT MAX(salary) FROM csq_emp eb WHERE eb.department = ea.department) order by name, department, salary;

SELECT name, department, salary FROM csq_emp ea group by name, department,salary
  HAVING avg(salary) > ALL
    (SELECT salary FROM csq_emp eb WHERE eb.department = ea.department) order by name, department, salary;


CREATE OR REPLACE FUNCTION f(a int) RETURNS int AS $$ select $1 $$ LANGUAGE SQL;
CREATE TABLE t1(a int) distributed by (a);
INSERT INTO t1 VALUES (1);
analyze t1;

SELECT * FROM t1 WHERE a IN (SELECT * FROM f(t1.a));

SELECT * FROM t1 WHERE exists (SELECT * FROM f(t1.a));

SELECT * FROM t1 where a not in (SELECT f FROM f(t1.a));


CREATE TABLE tversion (
    rnum integer NOT NULL,
    c1 integer,
    cver character(6),
    cnnull integer,
    ccnull character(1)
) DISTRIBUTED BY (rnum);

COPY tversion (rnum, c1, cver, cnnull, ccnull) FROM stdin;
0	1	1.0   	\N	\N
\.

CREATE TABLE qp_tjoin1 (
    rnum integer NOT NULL,
    c1 integer,
    c2 integer
) DISTRIBUTED BY (rnum);

CREATE TABLE qp_tjoin2 (
    rnum integer NOT NULL,
    c1 integer,
    c2 character(2)
) DISTRIBUTED BY (rnum);

CREATE TABLE qp_tjoin3 (
    rnum integer NOT NULL,
    c1 integer,
    c2 character(2)
) DISTRIBUTED BY (rnum);

CREATE TABLE qp_tjoin4 (
    rnum integer NOT NULL,
    c1 integer,
    c2 character(2)
) DISTRIBUTED BY (rnum);

COPY qp_tjoin1 (rnum, c1, c2) FROM stdin;
1	20	25
0	10	15
2	\N	50
\.

COPY qp_tjoin2 (rnum, c1, c2) FROM stdin;
1	15	DD
0	10	BB
3	10	FF
2	\N	EE
\.

COPY qp_tjoin3 (rnum, c1, c2) FROM stdin;
1	15	YY
0	10	XX
\.

COPY qp_tjoin4 (rnum, c1, c2) FROM stdin;
0	20	ZZ
\.

analyze tversion;
analyze qp_tjoin1;
analyze qp_tjoin2;
analyze qp_tjoin3;
analyze qp_tjoin4;

select qp_tjoin1.rnum, qp_tjoin1.c1, case when 10 in ( select 1 from tversion ) then 'yes' else 'no' end from qp_tjoin1 order by rnum;

select rnum, c1, c2 from qp_tjoin2 where 50 not in ( select c2 from qp_tjoin1 where c2=25) order by rnum;

select rnum, c1, c2 from qp_tjoin2 where 20 > all ( select c1 from qp_tjoin1 where c1 = 100) order by rnum;

select rnum, c1, c2 from qp_tjoin2 where 75 > all ( select c2 from qp_tjoin1) order by rnum;

select rnum, c1, c2 from qp_tjoin2 where 20 > all ( select c1 from qp_tjoin1) order by rnum;

CREATE TABLE qp_tab1(a int, b int);
CREATE TABLE qp_tab2(c int, d int);
CREATE TABLE qp_tab3(e int, f int);
INSERT INTO qp_tab1 VALUES (1,2);
INSERT INTO qp_tab2 VALUES (3,4);
INSERT INTO qp_tab3 VALUES (4,5);
ANALYZE qp_tab1;
ANALYZE qp_tab2;
ANALYZE qp_tab3;

EXPLAIN SELECT a FROM qp_tab1 f1 LEFT JOIN qp_tab2 on a=c WHERE NOT EXISTS(SELECT 1 FROM qp_tab1 f2 WHERE f1.a = f2.a);

EXPLAIN SELECT DISTINCT a FROM qp_tab1 WHERE NOT (SELECT TRUE FROM qp_tab2 WHERE EXISTS (SELECT * FROM qp_tab3 WHERE qp_tab2.c = qp_tab3.e));
SELECT DISTINCT a FROM qp_tab1 WHERE NOT (SELECT TRUE FROM qp_tab2 WHERE EXISTS (SELECT * FROM qp_tab3 WHERE qp_tab2.c = qp_tab3.e));

-- ----------------------------------------------------------------------
-- Test: non-equivalence clauses
-- ----------------------------------------------------------------------
CREATE TABLE qp_non_eq_a (i int, f float8);
CREATE TABLE qp_non_eq_b (i int, f float8);
INSERT INTO qp_non_eq_a VALUES (1, '0'), (2, '-0');
INSERT INTO qp_non_eq_b VALUES (3, '0'), (1, '-0');
ANALYZE qp_non_eq_a;
ANALYZE qp_non_eq_b;

EXPLAIN SELECT * FROM qp_non_eq_a, qp_non_eq_b WHERE qp_non_eq_a.f = qp_non_eq_b.f AND qp_non_eq_a.f::text <> '-0';
SELECT * FROM qp_non_eq_a, qp_non_eq_b WHERE qp_non_eq_a.f = qp_non_eq_b.f AND qp_non_eq_a.f::text <> '-0';

EXPLAIN SELECT * FROM qp_non_eq_a INNER JOIN qp_non_eq_b ON qp_non_eq_a.f = qp_non_eq_b.f AND CASE WHEN qp_non_eq_b.f::text = '-0' THEN 1 ELSE -1::float8 END < '0';
SELECT * FROM qp_non_eq_a INNER JOIN qp_non_eq_b ON qp_non_eq_a.f = qp_non_eq_b.f AND CASE WHEN qp_non_eq_b.f::text = '-0' THEN 1 ELSE -1::float8 END < '0';

EXPLAIN SELECT * FROM qp_non_eq_a, qp_non_eq_b WHERE qp_non_eq_a.i = qp_non_eq_b.i AND qp_non_eq_a.i = ANY('{1,2,3}'::integer[]);
SELECT * FROM qp_non_eq_a, qp_non_eq_b WHERE qp_non_eq_a.i = qp_non_eq_b.i AND qp_non_eq_a.i = ANY('{1,2,3}'::integer[]);

EXPLAIN SELECT * FROM qp_non_eq_a, qp_non_eq_b WHERE qp_non_eq_a.i = qp_non_eq_b.i AND qp_non_eq_a.i = ANY('{1,2,3}'::numeric[]);
SELECT * FROM qp_non_eq_a, qp_non_eq_b WHERE qp_non_eq_a.i = qp_non_eq_b.i AND qp_non_eq_a.i = ANY('{1,2,3}'::numeric[]);

-- ----------------------------------------------------------------------
-- Test: Nestloop within a correlated subquery.
-- Nestloop get empty results from outer in the first run and we cannot
-- squelch (early end of retrieval) inner node if the outer expected to
-- be rescanned.
-- ----------------------------------------------------------------------
CREATE TABLE qp_nl_tab1 (c1 int, c2 int);
CREATE TABLE qp_nl_tab2 (c1 int, c2 int);
INSERT INTO qp_nl_tab1 values (1, 0), (1, 1);
INSERT INTO qp_nl_tab2 values (1, 1), (1, 1);
ANALYZE qp_nl_tab2;
VACUUM qp_nl_tab2;
SELECT * FROM qp_nl_tab1 t1 WHERE t1.c1 + 5 > ANY(SELECT t2.c2 FROM qp_nl_tab2 t2, generate_series(1, 1) i WHERE i = t1.c2 LIMIT 1);


-- ----------------------------------------------------------------------
-- Test: Various single & skip-level correlated subqueries
-- ----------------------------------------------------------------------
DROP TABLE IF EXISTS t1;
DROP TABLE IF EXISTS supplier;
create table t1(a int, b int);
create table supplier(city text);
insert into t1 values (1, 1), (2, 2), (3, 3);
insert into supplier values ('a'),('b'),('c'),('d'),('e');
analyze t1;
analyze supplier;

set optimizer_enforce_subplans = 1;

-- with TVF
explain select x1.a, (select count(*) from generate_series(1, x1.a)) from t1 x1;
select x1.a, (select count(*) from generate_series(1, x1.a)) from t1 x1;

-- with limit
explain select t1.a, (select count(*) c from (select city from supplier limit t1.a) x) from t1;
select t1.a, (select count(*) c from (select city from supplier limit t1.a) x) from t1;

-- with nested join
explain select t1.*, (select count(*) as ct from generate_series(1, a), t1) from t1;
select t1.*, (select count(*) as ct from generate_series(1, a), t1) from t1;

explain select * from t1 where 0 < (select count(*) from generate_series(1, a), t1);
select * from t1 where 0 < (select count(*) from generate_series(1, a), t1);

reset optimizer_enforce_subplans;

DROP TABLE IF EXISTS t1;
DROP TABLE IF EXISTS supplier;

--------------------------------------------------------------------------------
-- Planner should fail due to skip-level correlation not supported. Query should
-- not cause segfault on ORCA. Currently ORCA is falling back to planner which
-- is undesired. Github Issue #15693
--------------------------------------------------------------------------------
CREATE TABLE skip_correlated_t1 (
    a INT,
    b INT
) DISTRIBUTED BY (a);

CREATE TABLE skip_correlated_t2 (
    a INT,
    b INT
) DISTRIBUTED BY (a);

CREATE TABLE skip_correlated_t3 (
    a INT,
    b INT
) DISTRIBUTED BY (a);

CREATE TABLE skip_correlated_t4 (
    a INT,
    b INT
) DISTRIBUTED BY (a);

EXPLAIN (COSTS OFF)
SELECT *
FROM skip_correlated_t1
WHERE EXISTS (
    SELECT skip_correlated_t2.a
    FROM skip_correlated_t2
             LEFT JOIN skip_correlated_t3 ON EXISTS (
        SELECT skip_correlated_t1.b
        FROM skip_correlated_t2
    )
);

EXPLAIN (COSTS OFF)
SELECT *
FROM skip_correlated_t1
WHERE EXISTS (
    SELECT skip_correlated_t2.a
    FROM skip_correlated_t2
             LEFT JOIN skip_correlated_t3 ON (
        EXISTS (
            SELECT 1
            FROM skip_correlated_t2
            WHERE a > skip_correlated_t1.b
        )
        )
);

EXPLAIN (COSTS OFF)
SELECT *
FROM skip_correlated_t1
WHERE EXISTS (
    SELECT skip_correlated_t2.a
    FROM skip_correlated_t2
             INNER JOIN skip_correlated_t3 ON skip_correlated_t2.a = skip_correlated_t3.a
             LEFT JOIN skip_correlated_t4 ON (
        EXISTS (
            SELECT skip_correlated_t1.b
            FROM skip_correlated_t2
        )
        )
);

--------------------------------------------------------------------------------
-- Query should not cause segfault on ORCA. Will fallback to planner as no plan
-- is computed by ORCA. Github Issue #15693
--------------------------------------------------------------------------------
EXPLAIN (COSTS OFF)
SELECT *
FROM skip_correlated_t1
WHERE EXISTS (
    SELECT skip_correlated_t2.a
    FROM skip_correlated_t2
             LEFT JOIN skip_correlated_t3 ON skip_correlated_t3.a = ALL (
        SELECT skip_correlated_t1.a
        FROM skip_correlated_t2
    )
);

DROP TABLE skip_correlated_t1;
DROP TABLE skip_correlated_t2;
DROP TABLE skip_correlated_t3;
DROP TABLE skip_correlated_t4;

--------------------------------------------------------------------------------
-- A correlated qual on a partitioned relation is held in the parent rel's
-- upperrestrictinfo and applied by bring_to_outer_query() above the parent's
-- Append. Such a relation must not be joined or aggregated partitionwise: the
-- child joins and aggregates are built from the children's paths, below that
-- Result, and would lose the qual. Each query must give the same answer with
-- partitionwise planning on and off.
--------------------------------------------------------------------------------
create table pwj_outer (id int, k int) distributed by (id);
create table pwj_a (k int, v int) partition by range (k) distributed by (k);
create table pwj_a_1 partition of pwj_a for values from (0) to (10);
create table pwj_a_2 partition of pwj_a for values from (10) to (20);
create table pwj_b (k int, w int) partition by range (k) distributed by (k);
create table pwj_b_1 partition of pwj_b for values from (0) to (10);
create table pwj_b_2 partition of pwj_b for values from (10) to (20);
create index on pwj_b (k);
insert into pwj_outer select i, i % 20 from generate_series(1, 20) i;
insert into pwj_a select i % 20, i from generate_series(1, 200) i;
insert into pwj_b select i % 20, i from generate_series(1, 200) i;
analyze pwj_outer;
analyze pwj_a;
analyze pwj_b;

-- reference: not partitionwise, the qual is applied in a Result above the join
set enable_partitionwise_join = off;
set enable_nestloop = on;
set enable_hashjoin = off;
set enable_mergejoin = off;
select o.id, o.k, (select count(*) from pwj_a a join pwj_b b on a.k = b.k and b.w > o.k) as cnt
from pwj_outer o where o.id <= 3 order by 1;

-- partitionwise join: same query, must give the same counts
set enable_partitionwise_join = on;
explain (costs off)
select (select count(*) from pwj_a a join pwj_b b on a.k = b.k and b.w > o.k)
from pwj_outer o where o.id = 1;
select o.id, o.k, (select count(*) from pwj_a a join pwj_b b on a.k = b.k and b.w > o.k) as cnt
from pwj_outer o where o.id <= 3 order by 1;

-- partitionwise aggregate: count(*) must not count the unfiltered rows, and
-- GROUP BY the partition key must not fail with "ORDER/GROUP BY expression
-- not found in targetlist"
set enable_partitionwise_aggregate = off;
select o.id, o.k, (select count(*) from pwj_b b where b.w > o.k) as cnt
from pwj_outer o where o.id <= 3 order by 1;
select o.id, o.k, (select sum(c) from (select b.k, count(*) as c from pwj_b b where b.w > o.k group by b.k) s) as cnt
from pwj_outer o where o.id <= 3 order by 1;
set enable_partitionwise_aggregate = on;
explain (costs off)
select (select count(*) from pwj_b b where b.w > o.k)
from pwj_outer o where o.id = 1;
select o.id, o.k, (select count(*) from pwj_b b where b.w > o.k) as cnt
from pwj_outer o where o.id <= 3 order by 1;
explain (costs off)
select (select sum(c) from (select b.k, count(*) as c from pwj_b b where b.w > o.k group by b.k) s)
from pwj_outer o where o.id = 1;
select o.id, o.k, (select sum(c) from (select b.k, count(*) as c from pwj_b b where b.w > o.k group by b.k) s) as cnt
from pwj_outer o where o.id <= 3 order by 1;

reset enable_partitionwise_aggregate;
reset enable_partitionwise_join;
reset enable_nestloop;
reset enable_hashjoin;
reset enable_mergejoin;
drop table pwj_outer;
drop table pwj_a;
drop table pwj_b;

--------------------------------------------------------------------------------
-- WHPG: a correlated IN / op ANY subquery over a derived table
-- with a constant column and a LIMIT. GPORCA pulls the constant column's
-- Project above the Select that holds the quantified comparison; the
-- correlated apply must still find the comparison under that Project and
-- keep it as its predicate, not plan the subquery as a scalar SubPlan
-- (which errors as soon as the subquery returns more than one row).
-- Expect 16 and 14 rows.
--------------------------------------------------------------------------------
create table ranked_items (id int, p int) distributed by (id);
create table probe_rows (k int, v int) distributed by (k);
insert into ranked_items select g, g % 12 from generate_series(1, 120) g;
insert into probe_rows select g, g % 8 from generate_series(1, 16) g;
analyze ranked_items;
analyze probe_rows;

explain (costs off)
select count(*) from probe_rows o
 where o.v in (select id % 8
                 from (select id, 0 w from ranked_items
                        where p <= o.v order by id limit 10) s);
select count(*) from probe_rows o
 where o.v in (select id % 8
                 from (select id, 0 w from ranked_items
                        where p <= o.v order by id limit 10) s);

explain (costs off)
select count(*) from probe_rows o
 where o.v < any (select id % 8
                    from (select id, 0 w from ranked_items
                           where p <= o.v order by id limit 10) s);
select count(*) from probe_rows o
 where o.v < any (select id % 8
                    from (select id, 0 w from ranked_items
                           where p <= o.v order by id limit 10) s);

-- WHPG: without the LIMIT, GPORCA's preprocessor rewrites
-- "a IN (SELECT <expr> FROM ...)" whose <expr> uses no column of the
-- subquery into "a = <expr> AND EXISTS (...)". <expr> must be the project
-- element that defines the subquery's column: here the derived table's
-- project list only defines w (0 or o.k), while id comes from below it, so
-- o.v must be compared with id, not with w. Expect 14, 14 and 16.
explain (costs off)
select count(*) from probe_rows o
 where o.v in (select id
                 from (select id, 0 w from ranked_items
                        where p <= o.v) s);
select count(*) from probe_rows o
 where o.v in (select id
                 from (select id, 0 w from ranked_items
                        where p <= o.v) s);

explain (costs off)
select count(*) from probe_rows o
 where o.v in (select id
                 from (select id, o.k w from ranked_items
                        where p <= o.v) s);
select count(*) from probe_rows o
 where o.v in (select id
                 from (select id, o.k w from ranked_items
                        where p <= o.v) s);

explain (costs off)
select count(*) from probe_rows o
 where o.v < any (select id
                    from (select id, 0 w from ranked_items
                           where p <= o.v) s);
select count(*) from probe_rows o
 where o.v < any (select id
                    from (select id, 0 w from ranked_items
                           where p <= o.v) s);

-- WHPG: two constant columns, neither of which defines the
-- subquery's column id: the rewrite must not use either of them. Expect 14.
explain (costs off)
select count(*) from probe_rows o
 where o.v in (select id
                 from (select id, 0 w1, 1 w2 from ranked_items
                        where p <= o.v) s);
select count(*) from probe_rows o
 where o.v in (select id
                 from (select id, 0 w1, 1 w2 from ranked_items
                        where p <= o.v) s);

-- WHPG: the subquery's column x is an outer reference defined
-- by the second element of the project list: the rewrite compares o.v with
-- o.k (x), not with 0 (w), giving a "v = k" filter on probe_rows. Expect 7.
explain (costs off)
select count(*) from probe_rows o
 where o.v in (select x
                 from (select 0 w, o.k x from ranked_items
                        where p <= o.v) s);
select count(*) from probe_rows o
 where o.v in (select x
                 from (select 0 w, o.k x from ranked_items
                        where p <= o.v) s);

-- WHPG: the same rewrite must leave a volatile <expr> alone:
-- the subquery evaluates it once per inner row, "a = <expr> AND EXISTS"
-- would evaluate it once per outer row. volatile_ident() is plpgsql so that
-- it is not inlined; it returns its argument, so the count is deterministic
-- (8), and the plan must show an ANY SubPlan, not a filter on probe_rows.
create function volatile_ident(int) returns int volatile language plpgsql
  as 'begin return $1; end';

explain (costs off)
select count(*) from probe_rows o
 where o.v in (select volatile_ident(o.v % 4)
                 from ranked_items where p <= o.v);
select count(*) from probe_rows o
 where o.v in (select volatile_ident(o.v % 4)
                 from ranked_items where p <= o.v);

drop function volatile_ident(int);
drop table ranked_items;
drop table probe_rows;

--------------------------------------------------------------------------------
-- WHPG: a correlated subquery whose VALUES list, XMLTABLE or FROM-less
-- SELECT reads an outer column, joined to a distributed table. The scan
-- has to run in the slice that sets the outer Param, like a function
-- scan, so the join brings the distributed table there rather than
-- running the scan below a Motion, where the Param has no value. Also
-- covers a restriction on the scan that reads an outer column, and the
-- LATERAL forms.
-- Expect 100 | 2747 everywhere but the restriction queries (100 | 297).
--------------------------------------------------------------------------------
create table ol_vtf_o (id int, x int, y int, xx xml) distributed by (id);
insert into ol_vtf_o select g, g % 50, g % 7,
  ('<r><i>' || g % 50 || '</i><i>' || g % 7 || '</i></r>')::xml
  from generate_series(1, 100) g;
create table ol_vtf_k (id int, v int) distributed by (id);
insert into ol_vtf_k select g, g from generate_series(1, 1000) g;
analyze ol_vtf_o;
analyze ol_vtf_k;

-- the expected sums, without VALUES
select count(*), sum(coalesce((select sum(k.v) from ol_vtf_k k where k.id = o.x), 0)
                   + coalesce((select sum(k.v) from ol_vtf_k k where k.id = o.y), 0))
  from ol_vtf_o o;

explain (costs off)
select count(*), sum((select sum(k.v) from (values (o.x), (o.y)) v(a)
                        join ol_vtf_k k on k.id = v.a)) from ol_vtf_o o;
select count(*), sum((select sum(k.v) from (values (o.x), (o.y)) v(a)
                        join ol_vtf_k k on k.id = v.a)) from ol_vtf_o o;

explain (costs off)
select count(*), sum((select sum(k.v)
    from xmltable('/r/i' passing o.xx columns i int path '.') x
    join ol_vtf_k k on k.id = x.i)) from ol_vtf_o o;
select count(*), sum((select sum(k.v)
    from xmltable('/r/i' passing o.xx columns i int path '.') x
    join ol_vtf_k k on k.id = x.i)) from ol_vtf_o o;

-- a UNION ALL of FROM-less SELECTs or of one-row VALUES
explain (costs off)
select count(*), sum((select sum(k.v)
    from (select o.x as a union all select o.y) u
    join ol_vtf_k k on k.id = u.a)) from ol_vtf_o o;
select count(*), sum((select sum(k.v)
    from (select o.x as a union all select o.y) u
    join ol_vtf_k k on k.id = u.a)) from ol_vtf_o o;
explain (costs off)
select count(*), sum((select sum(k.v)
    from (values (o.x) union all values (o.y)) u(a)
    join ol_vtf_k k on k.id = u.a)) from ol_vtf_o o;
select count(*), sum((select sum(k.v)
    from (values (o.x) union all values (o.y)) u(a)
    join ol_vtf_k k on k.id = u.a)) from ol_vtf_o o;

-- the outer column only in a restriction on the scan
explain (costs off)
select count(*), sum((select sum(k.v)
    from (values (1), (2), (3), (4), (5), (6)) v(a)
    join ol_vtf_k k on k.id = v.a where v.a = o.y)) from ol_vtf_o o;
select count(*), sum((select sum(k.v)
    from (values (1), (2), (3), (4), (5), (6)) v(a)
    join ol_vtf_k k on k.id = v.a where v.a = o.y)) from ol_vtf_o o;
explain (costs off)
select count(*), sum((select sum(k.v)
    from xmltable('/r/i' passing ('<r><i>1</i><i>2</i><i>3</i><i>4</i><i>5</i><i>6</i></r>'::xml)
                  columns i int path '.') x
    join ol_vtf_k k on k.id = x.i where x.i = o.y)) from ol_vtf_o o;
select count(*), sum((select sum(k.v)
    from xmltable('/r/i' passing ('<r><i>1</i><i>2</i><i>3</i><i>4</i><i>5</i><i>6</i></r>'::xml)
                  columns i int path '.') x
    join ol_vtf_k k on k.id = x.i where x.i = o.y)) from ol_vtf_o o;

-- LATERAL
explain (costs off)
select count(*), sum(c.s) from ol_vtf_o o
  left join lateral (select sum(k.v) s from (values (o.x), (o.y)) v(a)
                     join ol_vtf_k k on k.id = v.a) c on true;
select count(*), sum(c.s) from ol_vtf_o o
  left join lateral (select sum(k.v) s from (values (o.x), (o.y)) v(a)
                     join ol_vtf_k k on k.id = v.a) c on true;
select count(*), sum(c.s) from ol_vtf_o o
  left join lateral (select sum(k.v) s
    from xmltable('/r/i' passing o.xx columns i int path '.') x
    join ol_vtf_k k on k.id = x.i) c on true;

drop table ol_vtf_o;
drop table ol_vtf_k;

-- ----------------------------------------------------------------------
-- Test: teardown.sql
-- ----------------------------------------------------------------------
set client_min_messages='warning';
drop schema qp_correlated_query cascade;
reset optimizer_trace_fallback;
