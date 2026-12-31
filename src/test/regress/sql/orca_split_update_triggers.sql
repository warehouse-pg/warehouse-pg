-- GPORCA runs a partition-key UPDATE as a split update, whose DELETE and
-- INSERT halves fire no triggers.  The Postgres planner runs it as a
-- cross-partition update: the source leaf's DELETE triggers and the
-- destination leaf's INSERT triggers fire, so a BEFORE DELETE that returns
-- NULL keeps its row, and a BEFORE INSERT can change the new one.  GPORCA
-- moved the kept row and stored the unchanged one; it now falls back when
-- the table or a leaf has INSERT or DELETE triggers.  All rows are on one
-- segment, so the NOTICEs come in a fixed order.
create table ost (k int, a int, c int) distributed by (k)
  partition by range (a) (start (0) end (20) every (10));
insert into ost values (1, 5, 1), (1, 6, 2);
create function ost_keep() returns trigger language plpgsql as $$
begin
  raise notice 'BEFORE DELETE on %: % kept', tg_table_name, old;
  return null;
end $$;
create function ost_bump() returns trigger language plpgsql as $$
begin
  new.c := new.c + 1000;
  return new;
end $$;
create function ost_note() returns trigger language plpgsql as $$
begin
  raise notice 'AFTER % on %: %', tg_op, tg_table_name,
    case tg_op when 'DELETE' then old else new end;
  return null;
end $$;
-- a partitioned table cannot have BEFORE ROW triggers, so the BEFORE
-- triggers go on the leaves
create trigger ost_b before delete on ost_1_prt_1
  for each row when (old.c = 2) execute function ost_keep();
create trigger ost_bi before insert on ost_1_prt_2
  for each row execute function ost_bump();
create trigger ost_ad after delete on ost_1_prt_1
  for each row execute function ost_note();
create trigger ost_ai after insert on ost_1_prt_2
  for each row execute function ost_note();

set optimizer = on;
set optimizer_trace_fallback = on;
explain (costs off)
update ost set a = a + 10;
begin;
update ost set a = a + 10;
select tableoid::regclass, * from ost order by c;
rollback;

-- the same under the Postgres planner
set optimizer = off;
begin;
update ost set a = a + 10;
select tableoid::regclass, * from ost order by c;
rollback;
set optimizer = on;

-- with the distribution key too, both optimizers run a split update and
-- fire none of these triggers; falling back gives the same result
begin;
update ost set a = a + 10, k = k + 1 where c = 1;
select tableoid::regclass, * from ost order by c;
rollback;

-- an AFTER trigger on the root, cloned to every leaf, is enough
drop trigger ost_b on ost_1_prt_1;
drop trigger ost_bi on ost_1_prt_2;
drop trigger ost_ad on ost_1_prt_1;
drop trigger ost_ai on ost_1_prt_2;
create trigger ost_rai after insert on ost
  for each row execute function ost_note();
explain (costs off)
update ost set a = a + 10;
drop trigger ost_rai on ost;

-- without INSERT or DELETE triggers GPORCA plans the split update
explain (costs off)
update ost set a = a + 10;

-- and a non-partitioned table with an INSERT trigger: an UPDATE of the
-- distribution key is a split update under both optimizers
create table ost_np (k int, c int) distributed by (k);
create trigger ost_np_ai after insert on ost_np
  for each row execute function ost_note();
explain (costs off)
update ost_np set k = k + 1;

reset optimizer_trace_fallback;
reset optimizer;
drop table ost, ost_np;
drop function ost_keep(), ost_bump(), ost_note();
