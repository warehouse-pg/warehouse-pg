--
-- WHPG: the copies of a SubPlan that land in one slice share one subplan.
-- The planner copies a SubPlan in an appendrel parent's expressions once
-- per child, and each copy of a subplan that runs elsewhere carried its own
-- Motion, so a filter with two hashed SubPlans over a table with 4 leaves
-- had 8 Broadcast Motions of the same rows.  Now the leaves' scans, which
-- run in one slice, share one copy of each, and a Materialize lets each
-- SubPlan reread it to build its hash table.
--
create schema subplan_appendrel_share;
set search_path = subplan_appendrel_share;
set optimizer = off;

create table sh_dim (x int, g int) distributed by (x);
insert into sh_dim select i, i % 5 from generate_series(1, 50) i;
create table sh_p (id int, k int, s text) distributed by (id)
  partition by range (k) (start (0) end (100) every (25));
insert into sh_p select i, i % 100, 'q' || i from generate_series(1, 1000) i;
create table sh_np (like sh_p) distributed by (id);
insert into sh_np select * from sh_p;
analyze sh_dim;
analyze sh_p;
analyze sh_np;
explain (costs off)
select count(*) from sh_p t
 where t.k is null
    or (exists (select 1 from sh_dim d where d.x = t.k and d.g = 3)
        and t.s like 'q%')
    or t.k in (select x from sh_dim where g = 4);
select count(*) from sh_p t
 where t.k is null
    or (exists (select 1 from sh_dim d where d.x = t.k and d.g = 3)
        and t.s like 'q%')
    or t.k in (select x from sh_dim where g = 4);
select count(*) from sh_np t
 where t.k is null
    or (exists (select 1 from sh_dim d where d.x = t.k and d.g = 3)
        and t.s like 'q%')
    or t.k in (select x from sh_dim where g = 4);

-- EXPLAIN ANALYZE collects the stats of the shared subplan's slice once
create function sh_analyze(q text) returns setof text language plpgsql as $$
declare
  l text;
begin
  for l in execute 'explain (analyze, costs off, timing off, summary off) ' || q
  loop
    if l ~ 'SubPlan|Motion|Materialize' then
      return next regexp_replace(l, ' *\(actual.*', '');
    end if;
  end loop;
end $$;
select sh_analyze('select count(*) from sh_p t
                    where t.k is null or t.k in (select x from sh_dim where g = 4)');

-- a DELETE through the root shares the subplan too
explain (costs off)
delete from sh_p t where t.k is null or t.k in (select x from sh_dim where g = 4);
begin;
delete from sh_p t where t.k is null or t.k in (select x from sh_dim where g = 4);
select count(*) from sh_p;
rollback;
select count(*) from sh_np t
 where not (t.k is null or t.k in (select x from sh_dim where g = 4));

-- a leaf that runs on the coordinator is in another slice: it keeps a copy
-- of its own, brought there by a Gather Motion
create external web table sh_ext (id int, k int, s text)
  execute 'printf "1001|90|q1001\n1002|94|q1002\n"' on coordinator
  format 'text' (delimiter '|');
create table sh_pe (id int, k int, s text) distributed by (id)
  partition by range (k);
create table sh_pe_1 partition of sh_pe for values from (0) to (50);
alter table sh_pe attach partition sh_ext for values from (50) to (100);
insert into sh_pe_1 select i, i % 50, 'q' || i from generate_series(1, 500) i;
analyze sh_pe_1;
explain (costs off)
select count(*) from sh_pe t
 where t.k is null or t.k in (select x from sh_dim where g = 4);
select count(*) from sh_pe t
 where t.k is null or t.k in (select x from sh_dim where g = 4);

reset optimizer;
reset search_path;
drop schema subplan_appendrel_share cascade;
