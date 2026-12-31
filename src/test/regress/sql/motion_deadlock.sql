-- detailed background please refer to the thread in gpdb-dev
-- https://groups.google.com/a/greenplum.org/g/gpdb-dev/c/Y4ajINeKeUw
set gp_interconnect_queue_depth =1;
set gp_interconnect_snd_queue_depth =1;
set gp_autostats_mode = none;
set disable_cost = 1e20;
-- To make this test case stable, we need autovacuum
-- to be off.
show autovacuum;

-- NOTES: motion deadlock seems cannot happen under merge join,
-- merge join needs both inner and outer is ordered, which means
-- if there is a motion, there must be a sort node above it.
-- Sort node will exhaust all tuples from motion.

-- ==============================================
-- outer plan & inner plan deadlock
-- ==============================================
create table t_motion_deadlock_1(a int, b int);
create table t_motion_deadlock_2(a int, b int);

insert into t_motion_deadlock_1 select i,i from generate_series(1, 30000)i;
delete from t_motion_deadlock_1 where gp_segment_id <> 1;

insert into t_motion_deadlock_2 select i,i from generate_series(1, 30000)i;
delete from t_motion_deadlock_2 where gp_segment_id <> 0;
insert into t_motion_deadlock_2
select y.a, x.b from t_motion_deadlock_1 x, t_motion_deadlock_2 y limit 10;

-- below plan should redistribute both inner and outer
-- hash join
explain (costs off, verbose)
select count(1)
from
  t_motion_deadlock_1 x,
  t_motion_deadlock_2 y
where x.b = y.b;

select count(1)
from
  t_motion_deadlock_1 x,
  t_motion_deadlock_2 y
where x.b = y.b;

-- nestloop join
set enable_hashjoin = 0; set optimizer_enable_hashjoin = 0;
set enable_nestloop = 1; set optimizer_enable_nljoin = 1;
set enable_mergejoin = 0; set optimizer_enable_mergejoin = 0;

explain (costs off, verbose)
select count(1)
from
  t_motion_deadlock_1 x,
  t_motion_deadlock_2 y
where x.b = y.b;

select count(1)
from
  t_motion_deadlock_1 x,
  t_motion_deadlock_2 y
where x.b = y.b;

-- merge join is OK, but lets also put a case here
set enable_hashjoin = 0; set optimizer_enable_hashjoin = 0;
set enable_nestloop = 0; set optimizer_enable_nljoin = 0;
set enable_mergejoin = 1; set optimizer_enable_mergejoin = 1;

explain (costs off, verbose)
select count(1)
from
  t_motion_deadlock_1 x,
  t_motion_deadlock_2 y
where x.b = y.b;

select count(1)
from
  t_motion_deadlock_1 x,
  t_motion_deadlock_2 y
where x.b = y.b;

reset enable_hashjoin; reset optimizer_enable_hashjoin;
reset enable_nestloop; reset optimizer_enable_nljoin;
reset enable_mergejoin; reset optimizer_enable_mergejoin;

drop table t_motion_deadlock_1;
drop table t_motion_deadlock_2;

-- ==============================================
-- outer plan & joinqual
-- ==============================================
create table t_motion_deadlock_1(a int, b int);
create table t_motion_deadlock_2(a int, b int);
create table t_motion_deadlock_3(a int, b int);

insert into t_motion_deadlock_1 select i,i from generate_series(1, 10000)i;
delete from t_motion_deadlock_1 where gp_segment_id <> 1;
insert into t_motion_deadlock_2 select i,i from generate_series(1, 30)i;
insert into t_motion_deadlock_3 select i,i from generate_series(1, 10000)i;

-- hash join
explain (costs off, verbose)
select count(1)
from
  t_motion_deadlock_1 x join t_motion_deadlock_2 y
  on x.b = y.a and
     x.b + y.a > (select count(1) from t_motion_deadlock_3 z where z.b < x.a + y.b);

select count(1)
from
  t_motion_deadlock_1 x join t_motion_deadlock_2 y
  on x.b = y.a and
     x.b + y.a > (select count(1) from t_motion_deadlock_3 z where z.b < x.a + y.b);

-- nestloop join
set enable_hashjoin = 0; set optimizer_enable_hashjoin = 0;
set enable_nestloop = 1; set optimizer_enable_nljoin = 1;
set enable_mergejoin = 0; set optimizer_enable_mergejoin = 0;

explain (costs off, verbose)
select count(1)
from
  t_motion_deadlock_1 x join t_motion_deadlock_2 y
  on x.b = y.a and
     x.b + y.a > (select count(1) from t_motion_deadlock_3 z where z.b < x.a + y.b);

select count(1)
from
  t_motion_deadlock_1 x join t_motion_deadlock_2 y
  on x.b = y.a and
     x.b + y.a > (select count(1) from t_motion_deadlock_3 z where z.b < x.a + y.b);

-- merge join is OK, but lets also put a case here
set enable_hashjoin = 0; set optimizer_enable_hashjoin = 0;
set enable_nestloop = 0; set optimizer_enable_nljoin = 0;
set enable_mergejoin = 1; set optimizer_enable_mergejoin = 1;

explain (costs off, verbose)
select count(1)
from
  t_motion_deadlock_1 x join t_motion_deadlock_2 y
  on x.b = y.a and
     x.b + y.a > (select count(1) from t_motion_deadlock_3 z where z.b < x.a + y.b);

select count(1)
from
  t_motion_deadlock_1 x join t_motion_deadlock_2 y
  on x.b = y.a and
     x.b + y.a > (select count(1) from t_motion_deadlock_3 z where z.b < x.a + y.b);

reset enable_hashjoin; reset optimizer_enable_hashjoin;
reset enable_nestloop; reset optimizer_enable_nljoin;
reset enable_mergejoin; reset optimizer_enable_mergejoin;

-- ==============================================
-- outer plan & qual
-- ==============================================
-- hash join
explain (costs off, verbose)
select count(1)
from
  t_motion_deadlock_1 x left join t_motion_deadlock_2 y
  on x.b = y.a
where
   x.a is null or exists (select random() from t_motion_deadlock_3 z where z.b < x.a + y.b);

select count(1)
from
  t_motion_deadlock_1 x left join t_motion_deadlock_2 y
  on x.b = y.a
where
   x.a is null or exists (select random() from t_motion_deadlock_3 z where z.b < x.a + y.b);

-- nestloop join
set enable_hashjoin = 0; set optimizer_enable_hashjoin = 0;
set enable_nestloop = 1; set optimizer_enable_nljoin = 1;
set enable_mergejoin = 0; set optimizer_enable_mergejoin = 0;

explain (costs off, verbose)
select count(1)
from
  t_motion_deadlock_1 x left join t_motion_deadlock_2 y
  on x.b = y.a
where
   x.a is null or exists (select random() from t_motion_deadlock_3 z where z.b < x.a + y.b);

select count(1)
from
  t_motion_deadlock_1 x left join t_motion_deadlock_2 y
  on x.b = y.a
where
   x.a is null or exists (select random() from t_motion_deadlock_3 z where z.b < x.a + y.b);

-- merge join is OK, but lets also put a case here
set enable_hashjoin = 0; set optimizer_enable_hashjoin = 0;
set enable_nestloop = 0; set optimizer_enable_nljoin = 0;
set enable_mergejoin = 1; set optimizer_enable_mergejoin = 1;

explain (costs off, verbose)
select count(1)
from
  t_motion_deadlock_1 x left join t_motion_deadlock_2 y
  on x.b = y.a
where
   x.a is null or exists (select random() from t_motion_deadlock_3 z where z.b < x.a + y.b);

select count(1)
from
  t_motion_deadlock_1 x left join t_motion_deadlock_2 y
  on x.b = y.a
where
   x.a is null or exists (select random() from t_motion_deadlock_3 z where z.b < x.a + y.b);

reset enable_hashjoin; reset optimizer_enable_hashjoin;
reset enable_nestloop; reset optimizer_enable_nljoin;
reset enable_mergejoin; reset optimizer_enable_mergejoin;

drop table t_motion_deadlock_1;
drop table t_motion_deadlock_2;
drop table t_motion_deadlock_3;

-- ==============================================
-- outer plan & target list
-- ==============================================
create table t_motion_deadlock_1(a int, b int);
create table t_motion_deadlock_2(a int, b int);
create table t_motion_deadlock_3(a int, b int);

insert into t_motion_deadlock_1 select i,i from generate_series(1, 30000)i;
delete from t_motion_deadlock_1 where gp_segment_id <> 1;
insert into t_motion_deadlock_2 select i,i from generate_series(1, 30)i;
insert into t_motion_deadlock_3 select i,i from generate_series(1, 10000)i;

-- hash join
explain (costs off, verbose)
select
  (select count(1) from t_motion_deadlock_3 z where z.a < x.a + y.b ) s
from t_motion_deadlock_1 x join t_motion_deadlock_2 y on x.b = y.a;

select
  (select count(1) from t_motion_deadlock_3 z where z.a < x.a + y.b ) s
from t_motion_deadlock_1 x join t_motion_deadlock_2 y on x.b = y.a;

-- nestloop join
set enable_hashjoin = 0; set optimizer_enable_hashjoin = 0;
set enable_nestloop = 1; set optimizer_enable_nljoin = 1;
set enable_mergejoin = 0; set optimizer_enable_mergejoin = 0;

explain (costs off, verbose)
select
  (select count(1) from t_motion_deadlock_3 z where z.a < x.a + y.b ) s
from t_motion_deadlock_1 x join t_motion_deadlock_2 y on x.b = y.a;

select
  (select count(1) from t_motion_deadlock_3 z where z.a < x.a + y.b ) s
from t_motion_deadlock_1 x join t_motion_deadlock_2 y on x.b = y.a;

-- merge join is OK, but lets also put a case here
set enable_hashjoin = 0; set optimizer_enable_hashjoin = 0;
set enable_nestloop = 0; set optimizer_enable_nljoin = 0;
set enable_mergejoin = 1; set optimizer_enable_mergejoin = 1;

explain (costs off, verbose)
select
  (select count(1) from t_motion_deadlock_3 z where z.a < x.a + y.b ) s
from t_motion_deadlock_1 x join t_motion_deadlock_2 y on x.b = y.a;

select
  (select count(1) from t_motion_deadlock_3 z where z.a < x.a + y.b ) s
from t_motion_deadlock_1 x join t_motion_deadlock_2 y on x.b = y.a;

reset enable_hashjoin; reset optimizer_enable_hashjoin;
reset enable_nestloop; reset optimizer_enable_nljoin;
reset enable_mergejoin; reset optimizer_enable_mergejoin;

drop table t_motion_deadlock_1;
drop table t_motion_deadlock_2;
drop table t_motion_deadlock_3;

-- ==============================================
-- Test case for Github Issue 15719
-- SubPlan in Check Option of Upatable View
-- ==============================================
create table t1_15719(a int);
create table t2_15719(a int);
create table t3_15719(a int);

create view mv_15719 as
select a from t1_15719
where exists (select 1 from t2_15719 where t2_15719.a = t1_15719.a)
with check option;

insert into t1_15719 select generate_series(1, 30000);
delete from t1_15719 where gp_segment_id <> 2;

insert into t2_15719 select generate_series(1, 30000);
delete from t2_15719 where gp_segment_id <> 2;

explain (costs off, verbose) update mv_15719 set a = 6;
update mv_15719 set a = 6;

drop view mv_15719 cascade;

-- ==============================================
-- WHPG: a hash join with an empty hash table squelches its
-- outer side on the segments where the inner side has no rows (sh has
-- rows on segment 1 only). The outer side holds a SubPlan whose
-- Material shields a Broadcast Motion; squelching that Material did
-- nothing, so on those segments the Broadcast was neither read nor
-- told to stop. They went on to the Redistribute of the second Append
-- arm while segment 1 read the Broadcast, whose senders waited for
-- the other segments: a hang. Now the squelched Material reads the
-- Motion to its end. Expect 20019 | 203229732, as without the ORDER BY.
-- ==============================================
create table so_sqmat (id int, x int) distributed by (id);
insert into so_sqmat select g, g % 300 from generate_series(1, 600) g;
create table sk_sqmat (id int) distributed by (id);
insert into sk_sqmat select g from generate_series(1, 10000) g;
create table sm_sqmat (a int, b int) distributed by (a);
insert into sm_sqmat select g, g from generate_series(1, 20000) g;
create table sh_sqmat (id int) distributed by (id);
insert into sh_sqmat select id from so_sqmat where gp_segment_id = 1 and id <= 60;
analyze so_sqmat;
analyze sk_sqmat;
analyze sm_sqmat;
analyze sh_sqmat;

set statement_timeout = '60s';
explain (costs off)
select count(*), sum(v) from (
  select s.id, s.v
  from (select so.id,
               (select sum(sk.id) from sk_sqmat sk where sk.id % 300 = so.x) v
        from so_sqmat so order by so.x offset 0) s
  join sh_sqmat sh on sh.id = s.id
  union all
  select sm.b, sm.a from sm_sqmat sm join sm_sqmat sm2 on sm.b = sm2.a) z;
select count(*), sum(v) from (
  select s.id, s.v
  from (select so.id,
               (select sum(sk.id) from sk_sqmat sk where sk.id % 300 = so.x) v
        from so_sqmat so order by so.x offset 0) s
  join sh_sqmat sh on sh.id = s.id
  union all
  select sm.b, sm.a from sm_sqmat sm join sm_sqmat sm2 on sm.b = sm2.a) z;

-- A later rescan of the squelched join still reads the SubPlan's rows:
-- the hash table is empty for k = 1000 and not for k = 0 or 30.
create table drv_sqmat (k int) distributed replicated;
insert into drv_sqmat values (1000), (0), (1000), (30), (0);
analyze drv_sqmat;
explain (costs off)
select drv.k,
       (select count(*)
          from (select so.id,
                       (select sum(sk.id) from sk_sqmat sk
                         where sk.id % 300 = so.x) v
                  from so_sqmat so order by so.x offset 0) s
          join sh_sqmat sh on sh.id = s.id and sh.id > drv.k
         where s.v > 0) c
  from drv_sqmat drv order by 1;
select drv.k,
       (select count(*)
          from (select so.id,
                       (select sum(sk.id) from sk_sqmat sk
                         where sk.id % 300 = so.x) v
                  from so_sqmat so order by so.x offset 0) s
          join sh_sqmat sh on sh.id = s.id and sh.id > drv.k
         where s.v > 0) c
  from drv_sqmat drv order by 1;

-- A Limit that is done, and that will not be rescanned, squelches a
-- subtree that never runs again: the Material of the SubPlan in the
-- second Append arm, which never started, stops its Broadcast rather
-- than read it to the end. Reading it again would raise an error.
create table la_sqmat (a int) distributed by (a);
insert into la_sqmat select g from generate_series(1, 100) g;
create table lx_sqmat (a int, b int) distributed by (a);
insert into lx_sqmat select g, g % 10 from generate_series(1, 100) g;
create table lb_sqmat (a int, b int) distributed by (a);
insert into lb_sqmat select g, g % 1000 from generate_series(1, 20000) g;
analyze la_sqmat;
analyze lx_sqmat;
analyze lb_sqmat;
explain (costs off)
select count(*), sum(c) from (
  select a, 0 c from la_sqmat
  union all
  select x.a, (select count(*) from lb_sqmat g where g.b = x.b)
    from lx_sqmat x
  limit 5) z;
select count(*), sum(c) from (
  select a, 0 c from la_sqmat
  union all
  select x.a, (select count(*) from lb_sqmat g where g.b = x.b)
    from lx_sqmat x
  limit 5) z;

-- No REWIND does not mean no rescan: a nestloop with params clears it
-- for its inner side, and still rescans that for each outer row. On
-- a = 1 the first arm meets the LIMIT and squelches the second arm's
-- Material, never read. On a = 2 that Material must still find the rows
-- of its Gather, so the squelch reads them rather than stop it.
create table lv_sqmat (b int, v int) distributed by (b);
insert into lv_sqmat values (1, 100);
analyze lv_sqmat;
explain (costs off)
select o.a, s.* from (values (1), (2)) o(a), lateral (
  select v from lv_sqmat where lv_sqmat.b = o.a
  union all
  select 0 from lx_sqmat
  limit 1) s;
select o.a, s.* from (values (1), (2)) o(a), lateral (
  select v from lv_sqmat where lv_sqmat.b = o.a
  union all
  select 0 from lx_sqmat
  limit 1) s;
reset statement_timeout;

drop table so_sqmat, sk_sqmat, sm_sqmat, sh_sqmat, drv_sqmat;
drop table la_sqmat, lx_sqmat, lb_sqmat, lv_sqmat;

------------
reset gp_interconnect_queue_depth;
reset gp_interconnect_snd_queue_depth;
reset gp_autostats_mode;
reset disable_cost;
