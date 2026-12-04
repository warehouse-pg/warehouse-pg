-- Test using an external table in a subquery.
--
-- We used to have a bug where the scan on the external table was not
-- broadcast to all nodes, so each segment scanned only its own portion
-- of the external table, when the scan was in a subquery. In that case,
-- the count(*) calculated for each value below was 1, but it should be
-- equal to the number of segments, because this external table produces
-- the same rows on every segment.
-- start_matchsubs
-- m/\(cost=.*\)/
-- s/\(cost=.*\)//
-- end_matchsubs

CREATE EXTERNAL WEB TABLE echotable (c1 int, c2 int, c3 int) EXECUTE
'echo "1,2,3"; echo "4,5,6";' FORMAT 'TEXT' (DELIMITER ',');

create table test_ext_foo (c1 int, c2 int4);
insert into test_ext_foo select g, g from generate_series(1, 20) g;

-- This should return 2 and 5, as the two rows are duplicated in
-- every segment (assuming you have at least two segments in your
-- cluster).
select c2 from echotable group by c2 having count(*) >= 2;

select * from test_ext_foo as o
where (select count(*) from echotable as i where i.c2 = o.c2) >= 2;

-- Planner test to make sure the initplan is not removed for function scan
explain select * from generate_series(1,2) s1 join pg_class on true where s1=(select pg_backend_pid());

-- Planner test: constant folding in subplan testexpr  produces no error
create table subselect_t1 (a int, b int, c int) distributed by (a);
create table subselect_t2 (a int, b int, c int) distributed by (a);

insert into subselect_t1 values (1,1,1);
insert into subselect_t2 values (1,1,1);

select * from subselect_t1 where NULL in (select c from subselect_t2);
select * from subselect_t1 where NULL in (select c from subselect_t2) and exists (select generate_series(1,2));

-- Planner test to make sure initplan is removed when no param is used
select * from subselect_t2 where false and exists (select generate_series(1,2));


--
-- Test running Init Plans in a query that runs in a function in a QE.
-- Init Plans get special treatment in the QD, for queries that are
-- dispatched. The point of this test is to make sure the Init Plans work
-- correctly when they *don't* need the special treatment, in local queries
-- in QEs.
--
create temp table datetab (start timestamp, stop timestamp);
insert into datetab values ('2019-01-01', '2019-01-10');

-- A function, that contains a query with a subquery that can be turned into
-- an Init Plan.
create or replace function number_of_days(start timestamp, stop timestamp) returns text
as $$
declare
  result text;
begin
  result := 'full days: ' || (select count(g) from generate_series(start, stop, '1 day') g)::text;

  return result;
end;
$$ language plpgsql;

-- Run the function in QEs.
select number_of_days(start, stop) from datetab;

-- Check delay eager free in squelch functions
CREATE TABLE subselect2_foo (a int, b int);
CREATE TABLE subselect2_bar (c int, d int);
CREATE TABLE subselect2_baz (x int, y int);

INSERT INTO subselect2_foo VALUES (1,1), (1,2);
INSERT INTO subselect2_bar VALUES (1,1);

SELECT *, (SELECT x FROM subselect2_baz EXCEPT SELECT c FROM subselect2_bar WHERE d = a) FROM subselect2_foo;

--
-- Unique-ify the inner side of a semi join on a column that can't be part
-- of a hashed locus: money is btree-comparable but its hash opclass is not
-- the default, tsvector has no hash opclass, xid's '=' is not
-- mergejoinable.  Such columns must be left out of the redistribution key
-- (gathering to a single segment when nothing is left), instead of failing
-- an assertion or erroring out in the planner.
--
CREATE TABLE subselect2_money_f (id int, k money, v int, t tsvector, x xid) DISTRIBUTED BY (id);
CREATE TABLE subselect2_money_d (k money, v int, t tsvector, x xid) DISTRIBUTED RANDOMLY;
INSERT INTO subselect2_money_f
  SELECT i, ((i % 200) / 4.0)::numeric::money, i % 5,
         to_tsvector('w' || (i % 10)), (i % 10)::text::xid
  FROM generate_series(1, 2000) i;
INSERT INTO subselect2_money_d
  SELECT (g / 2.0)::numeric::money, g % 5,
         to_tsvector('w' || (g % 3)), (g % 3)::text::xid
  FROM generate_series(0, 20) g;
CREATE INDEX subselect2_money_f_k ON subselect2_money_f (k);
CREATE INDEX subselect2_money_f_vk ON subselect2_money_f (v, k);
ANALYZE subselect2_money_f;
ANALYZE subselect2_money_d;

SELECT count(*) FROM subselect2_money_f WHERE k IN (SELECT k FROM subselect2_money_d);
SELECT count(*) FROM subselect2_money_f WHERE (v, k) IN (SELECT v, k FROM subselect2_money_d);
SELECT count(*) FROM subselect2_money_f WHERE t IN (SELECT t FROM subselect2_money_d);
SELECT count(*) FROM subselect2_money_f WHERE x IN (SELECT x FROM subselect2_money_d);

-- Make the planner pick the unique-ified inner path.
set optimizer = off;
set enable_hashjoin = off;
set enable_mergejoin = off;
set enable_nestloop = on;
-- nothing left to hash on: gather to a single segment
explain (costs off)
SELECT count(*) FROM subselect2_money_f WHERE k IN (SELECT k FROM subselect2_money_d);
SELECT count(*) FROM subselect2_money_f WHERE k IN (SELECT k FROM subselect2_money_d);
-- hash on v only
explain (costs off)
SELECT count(*) FROM subselect2_money_f WHERE (v, k) IN (SELECT v, k FROM subselect2_money_d);
SELECT count(*) FROM subselect2_money_f WHERE (v, k) IN (SELECT v, k FROM subselect2_money_d);
reset enable_hashjoin;
reset enable_mergejoin;
reset enable_nestloop;
reset optimizer;
