--
-- Basic tests for replicated table
--
-- start_matchsubs
-- m/\(cost=.*\)/
-- s/\(cost=.*\)//
-- end_matchsubs
create schema rpt;
set search_path to rpt;

---------
-- INSERT
---------
create table foo (x int, y int) distributed replicated;
create table foo1(like foo) distributed replicated;
create table bar (like foo) distributed randomly;
create table bar1 (like foo) distributed by (x);

-- values --> replicated table 
-- random partitioned table --> replicated table
-- hash partitioned table --> replicated table
-- singleQE --> replicated table
-- replicated --> replicated table
insert into bar values (1, 1), (3, 1);
insert into bar1 values (1, 1), (3, 1);
insert into foo1 values (1, 1), (3, 1);
insert into foo select * from bar;
insert into foo select * from bar1;
insert into foo select * from bar order by x limit 1;
insert into foo select * from foo;

select * from foo order by x;
select bar.x, bar.y from bar, (select * from foo) as t1 order by 1,2;
select bar.x, bar.y from bar, (select * from foo order by x limit 1) as t1 order by 1,2;

truncate foo;
truncate foo1;
truncate bar;
truncate bar1;

-- replicated table --> random partitioned table
-- replicated table --> hash partitioned table
insert into foo values (1, 1), (3, 1);
insert into bar select * from foo order by x limit 1;
insert into bar1 select * from foo order by x limit 1;

select * from foo order by x;
select * from bar order by x;
select * from bar1 order by x;

drop table if exists foo;
drop table if exists foo1;
drop table if exists bar;
drop table if exists bar1;

--
-- CREATE UNIQUE INDEX
--
-- create unique index on non-distributed key.
create table foo (x int, y int) distributed replicated;
create table bar (x int, y int) distributed randomly;

-- success
create unique index foo_idx on foo (y);
-- should fail
create unique index bar_idx on bar (y);

drop table if exists foo;
drop table if exists bar;

--
-- CREATE TABLE with both PRIMARY KEY and UNIQUE constraints
--
create table foo (id int primary key, name text unique) distributed replicated;

-- success
insert into foo values (1,'aaa');
insert into foo values (2,'bbb');

-- fail
insert into foo values (1,'ccc');
insert into foo values (3,'aaa');

drop table if exists foo;

--
-- CREATE TABLE
--
--
-- Like
CREATE TABLE parent (
        name            text,
        age                     int4,
        location        point
) distributed replicated;

CREATE TABLE child (like parent) distributed replicated;
CREATE TABLE child1 (like parent) DISTRIBUTED BY (name);
CREATE TABLE child2 (like parent);

-- should be replicated table
\d child
-- should distributed by name
\d child1
-- should be replicated table
\d child2

drop table if exists parent;
drop table if exists child;
drop table if exists child1;
drop table if exists child2;

-- Inherits
CREATE TABLE parent_rep (
        name            text,
        age                     int4,
        location        point
) distributed replicated;

CREATE TABLE parent_part (
        name            text,
        age                     int4,
        location        point
) distributed by (name);

-- inherits from a replicated table, should fail
CREATE TABLE child (
        salary          int4,
        manager         name
) INHERITS (parent_rep);

-- replicated table can not have parents, should fail
CREATE TABLE child (
        salary          int4,
        manager         name
) INHERITS (parent_part) DISTRIBUTED REPLICATED;

drop table if exists parent_rep;
drop table if exists parent_part;
drop table if exists child;

--
-- CTAS
--
-- CTAS from generate_series
create table foo as select i as c1, i as c2
from generate_series(1,3) i distributed replicated;

-- CTAS from replicated table 
create table bar as select * from foo distributed replicated;
select * from bar;

drop table if exists foo;
drop table if exists bar;

-- CTAS from partition table table
create table foo as select i as c1, i as c2
from generate_series(1,3) i;

create table bar as select * from foo distributed replicated;
select * from bar;

drop table if exists foo;
drop table if exists bar;

-- CTAS from singleQE 
create table foo as select i as c1, i as c2
from generate_series(1,3) i;
select * from foo;

create table bar as select * from foo order by c1 limit 1 distributed replicated;
select * from bar;

drop table if exists foo;
drop table if exists bar;

-- Create view can work
create table foo(x int, y int) distributed replicated;
insert into foo values(1,1);

create view v_foo as select * from foo;
select * from v_foo;

drop view v_foo;
drop table if exists foo;

---------
-- Alter
--------
-- Drop distributed key column
create table foo(x int, y int) distributed replicated;
create table bar(like foo) distributed by (x);

insert into foo values(1,1);
insert into bar values(1,1);

-- success
alter table foo drop column x;
-- fail
alter table bar drop column x;

drop table if exists foo;
drop table if exists foo1;
drop table if exists bar;
drop table if exists bar1;

-- Alter gp_distribution_policy
create table foo(x int, y int) distributed replicated;
create table foo1(x int, y int) distributed replicated;
create table bar(x int, y int) distributed by (x);
create table bar1(x int, y int) distributed randomly;

insert into foo select i,i from generate_series(1,10) i;
insert into foo1 select i,i from generate_series(1,10) i;
insert into bar select i,i from generate_series(1,10) i;
insert into bar1 select i,i from generate_series(1,10) i;

-- alter distribution policy of replicated table
alter table foo set distributed by (x);
alter table foo1 set distributed randomly;
-- alter a partitioned table to replicated table
alter table bar set distributed replicated;
alter table bar1 set distributed replicated;

-- verify the new policies
\d foo
\d foo1
\d bar
\d bar1

-- verify the reorganized data
select * from foo;
select * from foo1;
select * from bar;
select * from bar1;

-- alter back
alter table foo set distributed replicated;
alter table foo1 set distributed replicated;
alter table bar set distributed by (x);
alter table bar1 set distributed randomly;

-- verify the policies again
\d foo
\d foo1
\d bar
\d bar1

-- verify the reorganized data again
select * from foo;
select * from foo1;
select * from bar;
select * from bar1;

drop table if exists foo;
drop table if exists foo1;
drop table if exists bar;
drop table if exists bar1;

---------
-- UPDATE / DELETE
---------
create table foo(x int, y int) distributed replicated;
create table bar(x int, y int);
insert into foo values (1, 1), (2, 1);
insert into bar values (1, 2), (2, 2);
update foo set y = 2 where y = 1;
select * from foo;
update foo set y = 1 from bar where bar.y = foo.y;
select * from foo;
delete from foo where y = 1;
select * from foo;

-- Test replicate table within init plan
insert into foo values (1, 1), (2, 1);
select * from bar where exists (select * from foo);

------
-- Test Current Of is disabled for replicated table
------
begin;
declare c1 cursor for select * from foo;
fetch 1 from c1;
delete from foo where current of c1;
abort;

begin;
declare c1 cursor for select * from foo;
fetch 1 from c1;
update foo set y = 1 where current of c1;
abort;

-----
-- Test updatable view works for replicated table
----
truncate foo;
truncate bar;
insert into foo values (1, 1);
insert into foo values (2, 2);
insert into bar values (1, 1);
create view v_foo as select * from foo where y = 1;
begin;
update v_foo set y = 2; 
select * from gp_dist_random('foo');
abort;

update v_foo set y = 3 from bar where bar.y = v_foo.y; 
select * from gp_dist_random('foo');
-- Test gp_segment_id for replicated table
-- gp_segment_id is ambiguous for replicated table, it's been disabled now.
create table baz (c1 int, c2 int) distributed replicated;
create table qux (c1 int, c2 int);

select gp_segment_id from baz;
select xmin from baz;
select xmax from baz;
select ctid from baz;
select * from baz where c2 = gp_segment_id;
select * from baz, qux where baz.c1 = gp_segment_id;
update baz set c2 = gp_segment_id;
update baz set c2 = 1 where gp_segment_id = 1;
update baz set c2 = 1 from qux where gp_segment_id = baz.c1;
insert into baz select i, i from generate_series(1, 1000) i;
vacuum baz;
vacuum full baz;
analyze baz;

-- Test dependencies check when alter table to replicated table
create view v_qux as select ctid from qux;
alter table qux set distributed replicated;
drop view v_qux;
alter table qux set distributed replicated;

-- Test cursor for update also works for replicated table
create table cursor_update (c1 int, c2 int) distributed replicated;
insert into cursor_update select i, i from generate_series(1, 10) i;
begin;
declare c1 cursor for select * from cursor_update order by c2 for update;
fetch next from c1;
end;

-- Test MinMax path on replicated table
create table minmaxtest (x int, y int) distributed replicated;
create index on minmaxtest (x);
insert into minmaxtest select generate_series(1, 10);
set enable_seqscan=off;
select min(x) from minmaxtest;

-- Test replicated on partition table
-- should fail
CREATE TABLE foopart (a int4, b int4) DISTRIBUTED REPLICATED PARTITION BY RANGE (a) (START (1) END (10));
CREATE TABLE foopart (a int4, b int4) PARTITION BY RANGE (a) (START (1) END (10)) ;
-- should fail
ALTER TABLE foopart SET DISTRIBUTED REPLICATED;
ALTER TABLE foopart_1_prt_1 SET DISTRIBUTED REPLICATED;
DROP TABLE foopart;

-- Test that replicated table can't inherit a parent table, and it also
-- can't be inherited by a child table.
-- 1. Replicated table can't inherit a parent table.
CREATE TABLE parent (t text) DISTRIBUTED BY (t);
-- This is not allowed: should fail
CREATE TABLE child () INHERITS (parent) DISTRIBUTED REPLICATED;

CREATE TABLE child (t text) DISTRIBUTED REPLICATED;
-- should fail
ALTER TABLE child INHERIT parent;
DROP TABLE child, parent;

-- 2. Replicated table can't be inherited
CREATE TABLE parent (t text) DISTRIBUTED REPLICATED;
-- should fail
CREATE TABLE child () INHERITS (parent) DISTRIBUTED REPLICATED;
CREATE TABLE child () INHERITS (parent) DISTRIBUTED BY (t);

CREATE TABLE child (t text) DISTRIBUTED REPLICATED;
ALTER TABLE child INHERIT parent;

CREATE TABLE child2(t text) DISTRIBUTED BY (t);
ALTER TABLE child2 INHERIT parent;

DROP TABLE child, child2, parent;

-- volatile replicated
-- General and segmentGeneral locus imply that if the corresponding
-- slice is executed in many different segments should provide the
-- same result data set. Thus, in some cases, General and segmentGeneral
-- can be treated like broadcast. But if the segmentGeneral and general
-- locus path contain volatile functions, they lose the property and
-- can only be treated as singleQE. The following cases are to check that
-- we correctly handle all these cases.

-- FIXME: ORCA does not consider this, we need to fix the cases when ORCA
-- consider this.
create table t_hashdist(a int, b int, c int) distributed by (a);
create table t_replicate_volatile(a int, b int, c int) distributed replicated;

---- pushed down filter
explain (costs off) select * from t_replicate_volatile, t_hashdist where t_replicate_volatile.a > random();

-- join qual
explain (costs off) select * from t_hashdist, t_replicate_volatile x, t_replicate_volatile y where x.a + y.a > random();

-- sublink & subquery
explain (costs off) select * from t_hashdist where a > All (select random() from t_replicate_volatile);
explain (costs off) select * from t_hashdist where a in (select random()::int from t_replicate_volatile);

-- subplan
explain (costs off, verbose) select * from t_hashdist left join t_replicate_volatile on t_hashdist.a > any (select random() from t_replicate_volatile);

-- targetlist
explain (costs off) select * from t_hashdist cross join (select random () from t_replicate_volatile)x;
explain (costs off) select * from t_hashdist cross join (select a, sum(random()) from t_replicate_volatile group by a) x;
explain (costs off) select * from t_hashdist cross join (select random() as k, sum(a) from t_replicate_volatile group by k) x;
explain (costs off) select * from t_hashdist cross join (select a, sum(b) as s from t_replicate_volatile group by a having sum(b) > random() order by a) x ;

-- insert
explain (costs off) insert into t_replicate_volatile select random() from t_replicate_volatile;
explain (costs off) insert into t_replicate_volatile select random(), a, a from generate_series(1, 10) a;
create sequence seq_for_insert_replicated_table;
explain (costs off) insert into t_replicate_volatile select nextval('seq_for_insert_replicated_table');
explain (costs off) select a from t_replicate_volatile union all select * from nextval('seq_for_insert_replicated_table');

-- CTAS
explain (costs off) create table rpt_ctas as select random() from generate_series(1, 10) distributed replicated;
explain (costs off) create table rpt_ctas as select a from generate_series(1, 10) a group by a having sum(a) > random() distributed replicated;

-- update & delete
explain (costs off) update t_replicate_volatile set a = 1 where b > random();
explain (costs off) update t_replicate_volatile set a = 1 from t_replicate_volatile x where x.a + random() = t_replicate_volatile.b;
explain (costs off) update t_replicate_volatile set a = 1 from t_hashdist x where x.a + random() = t_replicate_volatile.b;
explain (costs off) delete from t_replicate_volatile where a < random();
explain (costs off) delete from t_replicate_volatile using t_replicate_volatile x where t_replicate_volatile.a + x.b < random();
explain (costs off) update t_replicate_volatile set a = random();

-- limit
explain (costs off) insert into t_replicate_volatile select * from t_replicate_volatile limit random();
explain (costs off) select * from t_hashdist cross join (select * from t_replicate_volatile limit random()) x;

-- A LATERAL subquery with LIMIT has OuterQuery locus: it can run in any
-- process. Its rows have to be computed in one process and broadcast to a
-- replicated table. If every segment computed them, a volatile function or a
-- LIMIT without ORDER BY would give every segment rows of its own.
create table rpt_vol_o (a int, b int) distributed by (a);
create table rpt_vol_i (a int, b int) distributed by (a);
insert into rpt_vol_o select g, g % 5 from generate_series(1, 20) g;
insert into rpt_vol_i select g, g % 5 from generate_series(1, 20) g;
analyze rpt_vol_o;
analyze rpt_vol_i;
create table rpt_vol_ins (a int, b int, r float8) distributed replicated;
explain (costs off)
insert into rpt_vol_ins
select o.a, s.b, random()
  from rpt_vol_o o join lateral (select * from rpt_vol_i i where i.b = o.b limit 1) s on true;
insert into rpt_vol_ins
select o.a, s.b, random()
  from rpt_vol_o o join lateral (select * from rpt_vol_i i where i.b = o.b limit 1) s on true;
-- The same when the INSERT has to project the rows of the subquery: a column
-- of another type, a column with a default, a list of target columns.
create table rpt_vol_ins_type (a bigint, b int, r float4) distributed replicated;
create table rpt_vol_ins_def (a int, b int, r float8, d int default 7) distributed replicated;
create table rpt_vol_ins_cols (a int, b int, r float8, x int) distributed replicated;
explain (costs off)
insert into rpt_vol_ins_type
select o.a, s.b, random()
  from rpt_vol_o o join lateral (select * from rpt_vol_i i where i.b = o.b limit 1) s on true;
insert into rpt_vol_ins_type
select o.a, s.b, random()
  from rpt_vol_o o join lateral (select * from rpt_vol_i i where i.b = o.b limit 1) s on true;
insert into rpt_vol_ins_def
select o.a, s.b, random()
  from rpt_vol_o o join lateral (select * from rpt_vol_i i where i.b = o.b limit 1) s on true;
insert into rpt_vol_ins_cols (r, a, b)
select random(), o.a, s.b
  from rpt_vol_o o join lateral (select * from rpt_vol_i i where i.b = o.b limit 1) s on true;
explain (costs off)
create table rpt_vol_ctas as
select o.a, s.b, random() r
  from rpt_vol_o o join lateral (select * from rpt_vol_i i where i.b = o.b limit 1) s on true
distributed replicated;
create table rpt_vol_ctas as
select o.a, s.b, random() r
  from rpt_vol_o o join lateral (select * from rpt_vol_i i where i.b = o.b limit 1) s on true
distributed replicated;
create materialized view rpt_vol_mv as
select o.a, s.b, random() r
  from rpt_vol_o o join lateral (select * from rpt_vol_i i where i.b = o.b limit 1) s on true
distributed replicated;
refresh materialized view rpt_vol_mv;
-- The query behind a view.
create view rpt_vol_v as
select o.a, s.b, random() r
  from rpt_vol_o o join lateral (select * from rpt_vol_i i where i.b = o.b limit 1) s on true;
insert into rpt_vol_ins_def select * from rpt_vol_v;
explain (costs off)
create table rpt_vol_ctas_v as select * from rpt_vol_v distributed replicated;
create table rpt_vol_ctas_v as select * from rpt_vol_v distributed replicated;
create materialized view rpt_vol_mv_v as select * from rpt_vol_v distributed replicated;
refresh materialized view rpt_vol_mv_v;
-- The volatile function in the LATERAL subquery, and in the WHERE clause.
create table rpt_vol_ctas_sub as
select o.a, s.r
  from rpt_vol_o o join lateral (select random() r from rpt_vol_i i where i.b = o.b limit 1) s on true
distributed replicated;
create table rpt_vol_ctas_qual as
select o.a, s.b, o.a::float8 r
  from rpt_vol_o o join lateral (select * from rpt_vol_i i where i.b = o.b limit 1) s on true
 where random() < 0.5
distributed replicated;
-- No volatile function, and the outer side is computed in one process: its
-- rows must not stay on one segment.
explain (costs off)
create table rpt_vol_ctas_one as
select o.a, s.b, o.a::float8 r
  from (select * from rpt_vol_o order by a limit 100) o
       join lateral (select * from rpt_vol_i i where i.b = o.b limit 1) s on true
distributed replicated;
create table rpt_vol_ctas_one as
select o.a, s.b, o.a::float8 r
  from (select * from rpt_vol_o order by a limit 100) o
       join lateral (select * from rpt_vol_i i where i.b = o.b limit 1) s on true
distributed replicated;
-- The copies on the three segments are the same: 60 rows, 20 values of r,
-- and 40 values of r where two statements inserted into the table.
select 'insert' t, count(*), count(distinct r) from gp_dist_random('rpt_vol_ins')
union all
select 'insert, type', count(*), count(distinct r) from gp_dist_random('rpt_vol_ins_type')
union all
select 'insert, default and view', count(*), count(distinct r) from gp_dist_random('rpt_vol_ins_def')
union all
select 'insert, columns', count(*), count(distinct r) from gp_dist_random('rpt_vol_ins_cols')
union all
select 'ctas', count(*), count(distinct r) from gp_dist_random('rpt_vol_ctas')
union all
select 'matview', count(*), count(distinct r) from gp_dist_random('rpt_vol_mv')
union all
select 'ctas, view', count(*), count(distinct r) from gp_dist_random('rpt_vol_ctas_v')
union all
select 'matview, view', count(*), count(distinct r) from gp_dist_random('rpt_vol_mv_v')
union all
select 'ctas, subquery', count(*), count(distinct r) from gp_dist_random('rpt_vol_ctas_sub')
union all
select 'ctas, one process', count(*), count(distinct r) from gp_dist_random('rpt_vol_ctas_one')
order by 1;
-- The number of rows is not known here, but every row is on three segments.
select count(*) = 3 * count(distinct r) as same_copies from gp_dist_random('rpt_vol_ctas_qual');
drop materialized view rpt_vol_mv, rpt_vol_mv_v;
drop view rpt_vol_v;
drop table rpt_vol_o, rpt_vol_i, rpt_vol_ins, rpt_vol_ins_type, rpt_vol_ins_def, rpt_vol_ins_cols,
  rpt_vol_ctas, rpt_vol_ctas_v, rpt_vol_ctas_sub, rpt_vol_ctas_qual, rpt_vol_ctas_one;

-- ORCA
-- verify that JOIN derives the inner child distribution if the outer is tainted replicated (in this
-- case, the inner child is the hash distributed table, but the distribution is random because the
-- hash distribution key is not the JOIN key. we want to return the inner distribution because the
-- JOIN key determines the distribution of the JOIN output).
create table dist_tab (a integer, b integer) distributed by (a);
create table rep_tab (c integer) distributed replicated;
create index idx on dist_tab (b);
insert into dist_tab values (1, 2), (2, 2), (2, 1), (1, 1);
insert into rep_tab values (1), (2);
analyze dist_tab;
analyze rep_tab;
set optimizer_enable_hashjoin=off;
set enable_hashjoin=off;
set enable_nestloop=on;
explain select b from dist_tab where b in (select distinct c from rep_tab);
select b from dist_tab where b in (select distinct c from rep_tab);
reset optimizer_enable_hashjoin;
reset enable_hashjoin;
reset enable_nestloop;

create table rand_tab (d integer) distributed randomly;
insert into rand_tab values (1), (2);
analyze rand_tab;

-- Table	Side		Derives
-- rep_tab	pdsOuter	EdtTaintedReplicated
-- rep_tab	pdsInner	EdtHashed
--
-- join derives EdtHashed
explain select c from rep_tab where c in (select distinct c from rep_tab);
select c from rep_tab where c in (select distinct c from rep_tab);

-- Table	Side		Derives
-- dist_tab	pdsOuter	EdtHashed
-- rep_tab	pdsInner	EdtTaintedReplicated 
--
-- join derives EdtHashed
explain select a from dist_tab where a in (select distinct c from rep_tab);
select a from dist_tab where a in (select distinct c from rep_tab);

-- Table	Side		Derives
-- rand_tab	pdsOuter	EdtRandom
-- rep_tab	pdsInner	EdtTaintedReplicated
--
-- join derives EdtRandom
explain select d from rand_tab where d in (select distinct c from rep_tab);
select d from rand_tab where d in (select distinct c from rep_tab);

-- Table	Side		Derives
-- rep_tab	pdsOuter	EdtTaintedReplicated
-- dist_tab	pdsInner	EdtHashed
--
-- join derives EdtHashed
explain select c from rep_tab where c in (select distinct a from dist_tab);
select c from rep_tab where c in (select distinct a from dist_tab);

-- Table	Side		Derives
-- rep_tab	pdsOuter	EdtTaintedReplicated
-- rand_tab	pdsInner	EdtHashed
--
-- join derives EdtHashed
explain select c from rep_tab where c in (select distinct d from rand_tab);
select c from rep_tab where c in (select distinct d from rand_tab);

-- Github Issue 13532
create table t1_13532(a int, b int) distributed replicated;
create table t2_13532(a int, b int) distributed replicated;
create index idx_t2_13532 on t2_13532(b);
explain (costs off) select * from t1_13532 x, t2_13532 y where y.a < random() and x.b = y.b;
set enable_bitmapscan = off;
explain (costs off) select * from t1_13532 x, t2_13532 y where y.a < random() and x.b = y.b;

-- test for optimizer_enable_replicated_table
explain (costs off) select * from rep_tab;
set optimizer_enable_replicated_table=off;
set optimizer_trace_fallback=on;
explain (costs off) select * from rep_tab;
reset optimizer_trace_fallback;
reset optimizer_enable_replicated_table;

-- Ensure plan with Gather Motion node is generated.
drop table if exists t;
create table t (i int, j int) distributed replicated;
insert into t values (1, 2);
explain (costs off) select j, (select j) AS "Correlated Field" from t;
select j, (select j) AS "Correlated Field" from t;
explain (costs off) select j, (select 5) AS "Uncorrelated Field" from t;
select j, (select 5) AS "Uncorrelated Field" from t;

-- REFRESH of a replicated materialized view: it failed with
-- "could not build Motion path".  A new base row must reach every
-- segment's copy.
create table rpt_mv_base (a int, b int) distributed by (a);
insert into rpt_mv_base select g, g * 10 from generate_series(1, 5) g;
create materialized view rpt_mv as select a, b from rpt_mv_base distributed replicated;
insert into rpt_mv_base values (100, 1000);
refresh materialized view rpt_mv;
select a, b from rpt_mv order by a;
select gp_execution_segment() as seg, count(*) from gp_dist_random('rpt_mv') group by 1 order by 1;

-- The copies of a replicated table do not share ctids, so an UPDATE/DELETE
-- must scan its replicated target on every segment, never behind a Motion,
-- also when it is joined with a correlated LATERAL subquery.  The LATERAL
-- side is evaluated once and broadcast, so every copy gets the same rows.
create table rpt_lat_o(id int, k int) distributed by (id);
create table rpt_lat_x(k int, v int) distributed randomly;
create table rpt_lat_h(k int, v int) distributed by (k);
create table rpt_lat_z(id int, w int) distributed by (id);
create table rpt_lat_tgt(id int, c bigint) distributed replicated;
insert into rpt_lat_o select g, g % 5 from generate_series(1, 20) g;
insert into rpt_lat_x select g % 5, g from generate_series(1, 3000) g;
insert into rpt_lat_h select g, g % 5 from generate_series(1, 200) g;
insert into rpt_lat_z select g, g * 10 from generate_series(1, 20) g;
insert into rpt_lat_tgt select g, 0 from generate_series(1, 20) g;
analyze rpt_lat_o;
analyze rpt_lat_x;
analyze rpt_lat_h;
analyze rpt_lat_z;
analyze rpt_lat_tgt;
-- rows that are not the same on all three segments
create view rpt_lat_diff as
  select id, c, count(*) as copies
    from gp_dist_random('rpt_lat_tgt') group by id, c having count(*) <> 3;
explain (costs off)
update rpt_lat_tgt set c = s.c
  from rpt_lat_o o, lateral (select sum(x.v) c from rpt_lat_x x where x.k = o.k) s
 where rpt_lat_tgt.id = o.id;
update rpt_lat_tgt set c = s.c
  from rpt_lat_o o, lateral (select sum(x.v) c from rpt_lat_x x where x.k = o.k) s
 where rpt_lat_tgt.id = o.id;
explain (costs off)
delete from rpt_lat_tgt
 using rpt_lat_o o, lateral (select count(*) c from rpt_lat_h h where h.v = o.k) s
 where rpt_lat_tgt.id = o.id and s.c = 40 and o.id <= 10;
delete from rpt_lat_tgt
 using rpt_lat_o o, lateral (select count(*) c from rpt_lat_h h where h.v = o.k) s
 where rpt_lat_tgt.id = o.id and s.c = 40 and o.id <= 10;
select gp_execution_segment() as seg, count(*), sum(id), min(c), max(c), sum(c)
  from gp_dist_random('rpt_lat_tgt') group by 1 order by 1;
-- a third table, joined with the target only
explain (costs off)
update rpt_lat_tgt set c = s.c + z.w
  from rpt_lat_o o, rpt_lat_z z,
       lateral (select sum(x.v) c from rpt_lat_x x where x.k = o.k) s
 where rpt_lat_tgt.id = o.id and rpt_lat_tgt.id + 0 = z.id;
update rpt_lat_tgt set c = s.c + z.w
  from rpt_lat_o o, rpt_lat_z z,
       lateral (select sum(x.v) c from rpt_lat_x x where x.k = o.k) s
 where rpt_lat_tgt.id = o.id and rpt_lat_tgt.id + 0 = z.id;
select gp_execution_segment() as seg, count(*), sum(id), min(c), max(c), sum(c)
  from gp_dist_random('rpt_lat_tgt') group by 1 order by 1;
-- The LATERAL reads a replicated table that is on fewer segments than the
-- target, as after an expansion.  It has to be evaluated on a segment that
-- has that table.
create extension if not exists gp_debug_numsegments with schema public;
select public.gp_debug_set_create_table_default_numsegments(1);
create table rpt_lat_r1(k int, v int) distributed replicated;
select public.gp_debug_reset_create_table_default_numsegments();
insert into rpt_lat_r1 select g % 5, g from generate_series(1, 40) g;
analyze rpt_lat_r1;
update rpt_lat_tgt set c = s.c
  from rpt_lat_o o, lateral (select sum(r.v) c from rpt_lat_r1 r where r.k = o.k) s
 where rpt_lat_tgt.id = o.id;
select gp_execution_segment() as seg, count(*), sum(id), min(c), max(c), sum(c)
  from gp_dist_random('rpt_lat_tgt') group by 1 order by 1;
-- Results that differ from one evaluation to the next: a volatile function
-- in the LATERAL, a LIMIT without an ORDER BY, and volatile quals on the
-- output of the LATERAL.
update rpt_lat_tgt set c = s.c
  from rpt_lat_o o,
       lateral (select count(*) + (random() * 1000000)::int c from rpt_lat_x x where x.k = o.k) s
 where rpt_lat_tgt.id = o.id;
select * from rpt_lat_diff;
update rpt_lat_tgt set c = s.v
  from rpt_lat_o o, lateral (select v from rpt_lat_x x where x.k = o.k limit 1) s
 where rpt_lat_tgt.id = o.id;
select * from rpt_lat_diff;
delete from rpt_lat_tgt
 using rpt_lat_o o, lateral (select count(*) c from rpt_lat_x x where x.k = o.k) s
 where rpt_lat_tgt.id = o.id and s.c * random() > 300;
select * from rpt_lat_diff;
delete from rpt_lat_tgt
 using rpt_lat_o o, lateral (select v from rpt_lat_x x where x.k = o.k order by v limit 1) s
 where rpt_lat_tgt.id = o.id and s.v * random() > 2;
select * from rpt_lat_diff;
-- A subquery that takes its parameters from the target itself cannot be
-- evaluated before the target is joined, so it is not broadcast: it runs on
-- every segment, below the join that holds the target.  The target is still
-- scanned in place and the copies stay the same.
truncate rpt_lat_tgt;
insert into rpt_lat_tgt select g, g % 5 from generate_series(1, 20) g;
create table rpt_lat_r(k int, v int) distributed replicated;
insert into rpt_lat_r select g, g % 5 from generate_series(1, 20) g;
analyze rpt_lat_tgt;
analyze rpt_lat_r;
explain (costs off)
delete from rpt_lat_tgt where id in
  (select s.k from (select k from rpt_lat_r r where r.v = rpt_lat_tgt.c order by k limit 1) s);
delete from rpt_lat_tgt where id in
  (select s.k from (select k from rpt_lat_r r where r.v = rpt_lat_tgt.c order by k limit 1) s);
select id from rpt_lat_tgt order by 1;
select * from rpt_lat_diff;
update rpt_lat_tgt set c = c + 100 where id in
  (select s.k from (select k from rpt_lat_r r where r.v = rpt_lat_tgt.c order by k limit 1 offset 1) s);
select id, c from rpt_lat_tgt where c >= 100 order by 1;
select * from rpt_lat_diff;
-- the subquery also refers to another rel of the join
explain (costs off)
delete from rpt_lat_tgt using rpt_lat_o o
 where rpt_lat_tgt.id = o.id and rpt_lat_tgt.id in
  (select s.k from (select k from rpt_lat_r r
                     where r.v = rpt_lat_tgt.c and r.k > o.k + 10 order by k limit 1) s);
delete from rpt_lat_tgt using rpt_lat_o o
 where rpt_lat_tgt.id = o.id and rpt_lat_tgt.id in
  (select s.k from (select k from rpt_lat_r r
                     where r.v = rpt_lat_tgt.c and r.k > o.k + 10 order by k limit 1) s);
select id from rpt_lat_tgt order by 1;
select * from rpt_lat_diff;
-- an IN subquery that refers to another rel of the join and not to the
-- target cannot be evaluated first either: its semi-join needs the target
explain (costs off)
delete from rpt_lat_tgt using rpt_lat_o o
 where rpt_lat_tgt.id = o.id and rpt_lat_tgt.id in
  (select s.k from (select k from rpt_lat_r r where r.k >= o.k + 10 order by k limit 1) s);
delete from rpt_lat_tgt using rpt_lat_o o
 where rpt_lat_tgt.id = o.id and rpt_lat_tgt.id in
  (select s.k from (select k from rpt_lat_r r where r.k >= o.k + 10 order by k limit 1) s);
select id from rpt_lat_tgt order by 1;
select * from rpt_lat_diff;
-- the subquery scans a hash-distributed table, or a replicated table on fewer
-- segments than the target: its rows are sent to every segment
explain (costs off)
delete from rpt_lat_tgt where id in
  (select s.k from (select k from rpt_lat_h h where h.v = rpt_lat_tgt.c - 100 order by k limit 1 offset 1) s);
delete from rpt_lat_tgt where id in
  (select s.k from (select k from rpt_lat_h h where h.v = rpt_lat_tgt.c - 100 order by k limit 1 offset 1) s);
select id from rpt_lat_tgt order by 1;
select * from rpt_lat_diff;
explain (costs off)
delete from rpt_lat_tgt where id in
  (select s.v from (select v from rpt_lat_r1 r where r.k = rpt_lat_tgt.c order by v limit 1 offset 3) s);
delete from rpt_lat_tgt where id in
  (select s.v from (select v from rpt_lat_r1 r where r.k = rpt_lat_tgt.c order by v limit 1 offset 3) s);
select id from rpt_lat_tgt order by 1;
select * from rpt_lat_diff;
-- Every segment computes such a subquery for itself, from the rows that are
-- sent to it.  The rows are sorted on all their columns first, so that every
-- segment reads them in the same order and a subquery whose result depends on
-- that order computes the same everywhere: LIMIT or OFFSET without ORDER BY,
-- an ORDER BY that leaves ties, DISTINCT ON, a window function, an aggregate
-- like array_agg or a sum of floats.
explain (costs off)
delete from rpt_lat_tgt where id in
  (select s.k from (select k from rpt_lat_h h where h.v = rpt_lat_tgt.c - 100 limit 1) s);
delete from rpt_lat_tgt where id in
  (select s.k from (select k from rpt_lat_h h where h.v = rpt_lat_tgt.c - 100 limit 1) s);
delete from rpt_lat_tgt where id in
  (select s.k from (select k from rpt_lat_h h where h.v = rpt_lat_tgt.c - 100 offset 1) s);
delete from rpt_lat_tgt where id in
  (select s.k from (select k from rpt_lat_h h where h.v = rpt_lat_tgt.c - 100 order by v limit 3) s);
delete from rpt_lat_tgt where id in
  (select s.k from (select distinct on (v) k from rpt_lat_h h where h.v = rpt_lat_tgt.c - 100) s);
delete from rpt_lat_tgt where id in
  (select s.k from (select k, row_number() over () as rn from rpt_lat_h h
                     where h.v = rpt_lat_tgt.c - 100) s where s.rn = 1);
delete from rpt_lat_tgt where id in
  (select s.k from (select (array_agg(k))[1] as k from rpt_lat_h h
                     where h.v = rpt_lat_tgt.c - 100) s);
delete from rpt_lat_tgt where id in
  (select s.k from (select sum(k::float8)::int as k from rpt_lat_h h
                     where h.v = rpt_lat_tgt.c - 100) s);
select * from rpt_lat_diff;
-- A volatile function is evaluated by every segment for itself, whatever the
-- order of the rows, so such a subquery is not planned this way.
delete from rpt_lat_tgt where id in
  (select s.k from (select k from rpt_lat_h h where h.v = rpt_lat_tgt.c - 100 order by k limit 3) s
    where random() < 0.5);
delete from rpt_lat_tgt where id in
  (select s.k from (select k, random() as r from rpt_lat_h h
                     where h.v = rpt_lat_tgt.c - 100 order by k limit 3) s where s.r < 0.5);
-- A column without a sort operator does not matter: the rows are compared
-- as bytes.
create table rpt_lat_j(k int, v int, j json) distributed by (k);
insert into rpt_lat_j select g, g % 5, '{}' from generate_series(1, 20) g;
delete from rpt_lat_tgt where id in
  (select s.k from (select k from rpt_lat_j h
                     where h.v = rpt_lat_tgt.c - 100 and h.j::text <> rpt_lat_tgt.c::text limit 1) s);
drop table rpt_lat_j;
-- A subquery that reads replicated tables only gets no rows sent: every
-- segment reads its own copy of them, as any statement on them does.
delete from rpt_lat_tgt where id in
  (select s.k from (select k from rpt_lat_r r where r.k >= rpt_lat_tgt.c limit 1) s);
delete from rpt_lat_tgt where id in
  (select s.k from (select (array_agg(k))[1] as k from rpt_lat_r r where r.k >= rpt_lat_tgt.c) s);
select * from rpt_lat_diff;
-- A subquery in the same join that is computed in one process, as one with
-- a LIMIT is, would reach one segment only.  It is not planned this way
-- either.
delete from rpt_lat_tgt where id in
  (select s.v from (select v from rpt_lat_r1 r where r.k = rpt_lat_tgt.c order by v limit 3) s,
                   (select k from rpt_lat_h order by k limit 1000) l
    where s.v = l.k);
select * from rpt_lat_diff;
drop table rpt_lat_r;
drop view rpt_lat_diff;
drop table rpt_lat_o, rpt_lat_x, rpt_lat_h, rpt_lat_z, rpt_lat_r1, rpt_lat_tgt;

-- Every segment computes the whole statement on its own copy of the
-- target, so what the statement reads has to be the same rows in the same
-- order on every segment.  The rows of a Broadcast Motion and the rows of
-- another replicated table are sorted on all their columns for that.
create table rpt_ord_t(id int, c int) distributed replicated;
create table rpt_ord_h(k int, v int) distributed by (k);
create table rpt_ord_z(id int, w int) distributed randomly;
create table rpt_ord_r(id int, w int) distributed replicated;
insert into rpt_ord_t select g, (g - 1) % 5 from generate_series(1, 40) g;
insert into rpt_ord_h select g % 40 + 1, g % 5 from generate_series(1, 400) g;
insert into rpt_ord_z select g % 40 + 1, g from generate_series(1, 3000) g;
-- the copies of rpt_ord_r get these rows in different physical orders
insert into rpt_ord_r select * from rpt_ord_z;
create view rpt_ord_diff as
  select count(*) as differing
    from (select id, c from gp_dist_random('rpt_ord_t')
           group by id, c having count(*) <> 3) x;
-- A subquery that stays a SubPlan, in the WHERE clause and in SET.
explain (costs off)
update rpt_ord_t set c = c + 100 where exists
  (select 1 from (select k from rpt_ord_h h where h.v = rpt_ord_t.c limit 3) s
    where s.k = rpt_ord_t.id);
update rpt_ord_t set c = c + 100 where exists
  (select 1 from (select k from rpt_ord_h h where h.v = rpt_ord_t.c limit 3) s
    where s.k = rpt_ord_t.id);
update rpt_ord_t set c = c + 100 where id not in
  (select s.k from (select k from rpt_ord_h h where h.v = rpt_ord_t.c % 100 limit 3) s
    where s.k is not null);
update rpt_ord_t set c = 1000 + (select k from rpt_ord_h h where h.v = rpt_ord_t.id % 5 limit 1);
select * from rpt_ord_diff;
-- Several source rows match one target row, and the UPDATE takes the first.
explain (costs off)
update rpt_ord_t set c = z.w from rpt_ord_z z where rpt_ord_t.id = z.id;
update rpt_ord_t set c = z.w from rpt_ord_z z where rpt_ord_t.id = z.id;
select * from rpt_ord_diff;
-- The same from a replicated table, which every segment reads from its own
-- copy.
explain (costs off)
update rpt_ord_t set c = r.w + 1 from rpt_ord_r r where rpt_ord_t.id = r.id;
update rpt_ord_t set c = r.w + 1 from rpt_ord_r r where rpt_ord_t.id = r.id;
update rpt_ord_t set c = (select w from rpt_ord_r r where r.id = rpt_ord_t.id limit 1);
select * from rpt_ord_diff;
-- A DELETE that only joins gives the same result for any order: no sort.
explain (costs off)
delete from rpt_ord_t using rpt_ord_z z where rpt_ord_t.id = z.id and z.w < 0;
-- With a LIMIT below, the order matters again.
explain (costs off)
delete from rpt_ord_t where exists
  (select 1 from (select id from rpt_ord_z z where z.w % 5 = rpt_ord_t.id % 5 limit 3) s
    where s.id = rpt_ord_t.id);
delete from rpt_ord_t where exists
  (select 1 from (select id from rpt_ord_z z where z.w % 5 = rpt_ord_t.id % 5 limit 3) s
    where s.id = rpt_ord_t.id);
select * from rpt_ord_diff;
-- A volatile function that every segment would evaluate is refused, also in
-- a SubPlan.  One that is evaluated once, below a Motion, is not.
update rpt_ord_t set c = (select count(*) + (random() * 10)::int from rpt_ord_h h where h.v = rpt_ord_t.id % 5);
delete from rpt_ord_t where exists
  (select 1 from rpt_ord_r r where r.id = rpt_ord_t.id and random() < 0.5);
delete from rpt_ord_t where id in (select k from rpt_ord_h where random() < 2);
select * from rpt_ord_diff;
select count(*) from rpt_ord_t;
-- A source with a unique key has at most one row for a row of the target,
-- and a semi join returns a row of the target once: no sort.
create table rpt_ord_u(k int primary key, w int) distributed replicated;
insert into rpt_ord_u select g, g % 7 from generate_series(1, 12) g;
insert into rpt_ord_t select g, (g - 1) % 5 from generate_series(1, 40) g;
analyze rpt_ord_t;
analyze rpt_ord_u;
explain (costs off)
update rpt_ord_t set c = u.w from rpt_ord_u u where rpt_ord_t.id = u.k;
update rpt_ord_t set c = u.w from rpt_ord_u u where rpt_ord_t.id = u.k;
explain (costs off)
update rpt_ord_t set c = c + 1 where exists
  (select 1 from rpt_ord_u u where u.w = rpt_ord_t.c);
update rpt_ord_t set c = c + 1 where exists
  (select 1 from rpt_ord_u u where u.w = rpt_ord_t.c);
select * from rpt_ord_diff;
-- What RETURNING computes does not go into the table, so a volatile function
-- is fine there.
update rpt_ord_t set c = c + 1 where id < 10 returning id, random() < 2 as r;
with d as (delete from rpt_ord_t where id < 5 returning random() as r)
select count(*) from d;
-- A TABLESAMPLE picks its rows by their physical place, which is not the
-- same in every copy: refused.
update rpt_ord_t set c = c + 1 where id in
  (select id from rpt_ord_r tablesample system (50) repeatable (1));
select * from rpt_ord_diff;
drop table rpt_ord_u;
drop view rpt_ord_diff;
drop table rpt_ord_t, rpt_ord_h, rpt_ord_z, rpt_ord_r;

-- start_ignore
drop schema rpt cascade;
-- end_ignore
