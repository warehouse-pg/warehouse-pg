--
-- UPDATE and DELETE on a replicated table, joined with other tables and
-- subqueries in many ways.
--
-- The copies of a replicated table do not share ctids, so every segment has to
-- scan its own copy of the target, and whatever the target is joined with has
-- to reach every segment with the same rows.  Rather than list plans, this
-- test builds the statements from parts and checks each one:
--
--   * it runs without an error, if the same statement runs on a hash
--     distributed table with the same rows;
--   * afterwards all copies of the replicated table are the same;
--   * and they hold what the hash distributed table holds.
--
-- Only the statements that fail a check are printed.
--
create schema rpt_dml_shapes;
set search_path = rpt_dml_shapes, public;
create extension if not exists gp_debug_numsegments;

create table tr(id int, c int, d int) distributed replicated;
create table th(id int, c int, d int) distributed by (id);
create table a_rep(id int, k int, v int) distributed replicated;
create table a_hash(id int, k int, v int) distributed by (id);
create table b_hash(id int, w int) distributed by (id);
create table b_rep(id int, w int) distributed replicated;
create table s_rep(k int, v int) distributed replicated;
create table s_hash(k int, v int) distributed by (k);
-- replicated tables that are on fewer segments than the target
select gp_debug_set_create_table_default_numsegments(1);
create table a_r1(id int, k int, v int) distributed replicated;
create table s_r1(k int, v int) distributed replicated;
select gp_debug_reset_create_table_default_numsegments();

insert into a_rep select i, i % 5, i % 3 from generate_series(1, 12) i;
insert into a_hash select * from a_rep;
insert into a_r1 select * from a_rep;
insert into b_hash select i, i * 10 from generate_series(1, 12) i;
insert into b_rep select * from b_hash;
insert into s_rep select i, i % 4 from generate_series(1, 12) i;
insert into s_hash select * from s_rep;
insert into s_r1 select * from s_rep;
insert into tr select i, i % 4, i % 3 from generate_series(1, 12) i;
insert into th select * from tr;
analyze tr; analyze th; analyze a_rep; analyze a_hash; analyze a_r1;
analyze b_hash; analyze b_rep; analyze s_rep; analyze s_hash; analyze s_r1;

create table shape_results(stmt text, settings text, problem text) distributed by (stmt);

-- Run one statement, with TGT standing for the target, on the hash
-- distributed table and on the replicated table, and record what is wrong.
create function run_shape(stmt text, settings text) returns void language plpgsql as $$
declare
  hash_error text;
  rep_error text;
  differing int;
  mismatched int;
  problem text;
begin
  truncate tr;
  truncate th;
  insert into tr select i, i % 4, i % 3 from generate_series(1, 12) i;
  insert into th select i, i % 4, i % 3 from generate_series(1, 12) i;

  if settings <> '' then
    perform set_config('join_collapse_limit', settings, true);
    perform set_config('from_collapse_limit', settings, true);
  end if;
  begin
    execute replace(stmt, 'TGT', 'th');
  exception when others then
    hash_error := sqlerrm;
  end;
  begin
    execute replace(stmt, 'TGT', 'tr');
  exception when others then
    rep_error := sqlerrm;
  end;
  if settings <> '' then
    perform set_config('join_collapse_limit', '20', true);
    perform set_config('from_collapse_limit', '20', true);
  end if;

  select count(*) into differing
    from (select id, c, d from gp_dist_random('rpt_dml_shapes.tr')
           group by id, c, d having count(*) <> 3) x;
  select count(*) into mismatched
    from ((select id, c, d from tr except select id, c, d from th)
          union all
          (select id, c, d from th except select id, c, d from tr)) y;

  if rep_error is not null and hash_error is null then
    problem := 'error: ' || rep_error;
  elsif differing > 0 then
    problem := 'the copies differ';
  elsif rep_error is null and hash_error is null and mismatched > 0 then
    problem := 'not what the hash distributed table holds';
  end if;
  insert into shape_results values (stmt, settings, problem);
end $$;

-- Build the statements.
create function run_shapes() returns void language plpgsql as $$
declare
  a text;
  s text;
  shape text;
  corr text;
  cond text;
  q text;
  wrapped text;
  pred text;
  preds text[];
  frm text;
  conds text;
  b text[];
begin
  -- other rel 'a': none, or one of three
  foreach a in array array['', 'a_rep', 'a_hash', 'a_r1'] loop
    preds := array[]::text[];
    -- a subquery: not correlated, correlated to the target, to 'a', to both
    foreach corr in array array['none', 't', 'a', 'both'] loop
      continue when a = '' and corr in ('a', 'both');
      cond := case corr when 'none' then 's0.k > 5'
                        when 't' then 's0.v = TGT.c'
                        when 'a' then 's0.v = a.k'
                        else 's0.v = TGT.c and s0.k >= a.k' end;
      foreach s in array array['s_rep', 's_hash', 's_r1'] loop
        foreach shape in array array['lim', 'agg', 'plain'] loop
          q := case shape
                 when 'lim' then format('select k from %s s0 where %s order by k limit 1', s, cond)
                 when 'agg' then format('select max(k) as k from %s s0 where %s', s, cond)
                 else format('select k from %s s0 where %s', s, cond) end;
          wrapped := case when shape = 'plain' then q
                          else format('select s.k from (%s) s', q) end;
          preds := preds || format('TGT.id in (%s)', wrapped);
          preds := preds || format('exists (select 1 from (%s) s where s.k = TGT.id)', q);
          if shape <> 'plain' then
            preds := preds || format('TGT.id not in (%s)', wrapped);
            preds := preds || format('TGT.c <= (%s)', q);
          end if;
        end loop;
      end loop;
    end loop;

    frm := case when a = '' then '' else a || ' a' end;
    conds := case when a = '' then '' else 'TGT.id = a.id and ' end;
    foreach pred in array preds loop
      perform run_shape(format('delete from TGT%s where %s%s',
                               case when a = '' then '' else ' using ' || frm end, conds, pred), '');
      if a in ('', 'a_hash') then
        perform run_shape(format('update TGT set c = c + 100%s where %s%s',
                                 case when a = '' then '' else ' from ' || frm end, conds, pred), '');
      end if;
      -- a fixed join order leaves the planner fewer ways to place the subquery
      if a in ('a_rep', 'a_hash') and pred like 'TGT.id in %' then
        perform run_shape(format('delete from TGT using %s where %s%s', frm, conds, pred), '1');
      end if;
    end loop;

    continue when a = '';
    perform run_shape(format('delete from TGT using %s where TGT.id = a.id', frm), '');
    perform run_shape(format('update TGT set c = a.k + 100 from %s where TGT.id = a.id', frm), '');

    -- a LATERAL subquery correlated to 'a', inner and outer joined
    foreach s in array array['s_rep', 's_hash', 's_r1'] loop
      foreach shape in array array['lim', 'agg'] loop
        q := case shape
               when 'lim' then format('select k from %s s0 where s0.v = a.k order by k limit 1', s)
               else format('select max(k) as k from %s s0 where s0.v = a.k', s) end;
        foreach pred in array array['',
            ' and TGT.id in (select s2.k from (select k from s_rep s0 where s0.v = TGT.c order by k limit 1) s2)'] loop
          perform run_shape(format('delete from TGT using %s, lateral (%s) s where TGT.id = a.id and TGT.d <= s.k%s', frm, q, pred), '');
          perform run_shape(format('update TGT set c = s.k + 100 from %s, lateral (%s) s where TGT.id = a.id and TGT.d <= s.k%s', frm, q, pred), '');
          perform run_shape(format('delete from TGT using %s left join lateral (%s) s on true where TGT.id = a.id and (s.k is null or TGT.d <= s.k)%s', frm, q, pred), '');
          perform run_shape(format('update TGT set c = coalesce(s.k, -1) + 100 from %s left join lateral (%s) s on true where TGT.id = a.id and (s.k is null or TGT.d <= s.k)%s', frm, q, pred), '');
        end loop;
      end loop;
    end loop;
  end loop;

  -- two other rels
  foreach b slice 1 in array array[['a_rep', 'b_hash'], ['a_hash', 'b_rep'], ['a_hash', 'b_hash'], ['a_r1', 'b_hash']] loop
    foreach pred in array array['',
        ' and TGT.id in (select s.k from (select k from s_rep s0 where s0.v = TGT.c order by k limit 1) s)',
        ' and TGT.id in (select s.k from (select k from s_hash s0 where s0.v = a.k order by k limit 1) s)'] loop
      perform run_shape(format('delete from TGT using %s a, %s b where TGT.id = a.id and TGT.id + 0 = b.id%s', b[1], b[2], pred), '');
      perform run_shape(format('update TGT set c = a.k + b.w from %s a, %s b where TGT.id = a.id and TGT.id + 0 = b.id%s', b[1], b[2], pred), '');
    end loop;
  end loop;
end $$;

select run_shapes();

select count(*) as statements, count(problem) as with_a_problem from shape_results;
select problem, settings, stmt from shape_results where problem is not null order by stmt, settings;

set client_min_messages = warning;
drop schema rpt_dml_shapes cascade;
