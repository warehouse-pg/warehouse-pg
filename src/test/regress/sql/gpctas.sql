set optimizer_print_missing_stats = off;
drop table if exists ctas_src;
drop table if exists ctas_dst;

create table ctas_src (domain integer, class integer, attr text, value integer) distributed by (domain);
insert into ctas_src values(1, 1, 'A', 1);
insert into ctas_src values(2, 1, 'A', 0);
insert into ctas_src values(3, 0, 'B', 1);

-- MPP-2859
create table ctas_dst as 
SELECT attr, class, (select count(distinct class) from ctas_src) as dclass FROM ctas_src GROUP BY attr, class distributed by (attr);

drop table ctas_dst;

create table ctas_dst as 
SELECT attr, class, (select max(class) from ctas_src) as maxclass FROM ctas_src GROUP BY attr, class distributed by (attr);

drop table ctas_dst;

create table ctas_dst as 
SELECT attr, class, (select count(distinct class) from ctas_src) as dclass, (select max(class) from ctas_src) as maxclass, (select min(class) from ctas_src) as minclass FROM ctas_src GROUP BY attr, class distributed by (attr);

-- MPP-4298: "unknown" datatypes.
drop table if exists ctas_foo;
drop table if exists ctas_bar;
drop table if exists ctas_baz;

create table ctas_foo as select * from generate_series(1, 100);
create table ctas_bar as select a.generate_series as a, b.generate_series as b from ctas_foo a, ctas_foo b;

create table ctas_baz as select 'delete me' as action, * from ctas_bar distributed by (a);
-- "action" becomes text
\d ctas_baz
select action, b from ctas_baz order by 1,2 limit 5;
select action, b from ctas_baz order by 2 limit 5;
select action::text, b from ctas_baz order by 1,2 limit 5;

alter table ctas_baz alter column action type text;
\d ctas_baz
select action, b from ctas_baz order by 1,2 limit 5;
select action, b from ctas_baz order by 2 limit 5;
select action::text, b from ctas_baz order by 1,2 limit 5;

-- Test CTAS with a function that executes another query that's dispatched.
-- Once upon a time, we had a bug in dispatching the table's OID in this
-- scenario.
create table ctas_input(x int);
insert into ctas_input select * from generate_series(1, 10);

CREATE FUNCTION ctas_inputArray() RETURNS INT[] AS $$
DECLARE theArray INT[];
BEGIN
   SELECT array(SELECT * FROM ctas_input ORDER BY x) INTO theArray;
   RETURN theArray;
--EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'Catching the exception ...%', SQLERRM;
END;
$$ LANGUAGE plpgsql;

create table ctas_output as select ctas_inputArray()::int[] as x;


-- Test CTAS with VALUES.

CREATE TEMP TABLE yolo(i, j, k) AS (VALUES (0,0,0), (1, NULL, 0), (2, NULL, 0), (3, NULL, 0)) DISTRIBUTED BY (i);


--
-- Test that the rows are distributed correctly in CTAS, even if the query
-- has an ORDER BY. This used to tickle a bug at one point.
--

DROP TABLE IF EXISTS ctas_src, ctas_dst;

CREATE TABLE ctas_src(
col1 int4,
col2 decimal,
col3 char,
col4 boolean,
col5 int
) DISTRIBUTED by(col4);

-- I'm not sure why, but dropping a column was crucial to tickling the
-- original bug.
ALTER TABLE ctas_src DROP COLUMN col2;
INSERT INTO ctas_src(col1, col3,col4,col5)
    SELECT g, 'a',True,g from generate_series(1,5) g;

CREATE TABLE ctas_dst as SELECT col1,col3,col4,col5 FROM ctas_src order by 1;

-- This will fail to find some of the rows, if they're distributed incorrectly.
SELECT * FROM ctas_src, ctas_dst WHERE ctas_src.col1 = ctas_dst.col1;

-- Github Issue 9365: https://github.com/greenplum-db/gpdb/issues/9365
-- Previously, the following CTAS case miss dispatching OIDs to QEs, which leads to
-- errors.
CREATE OR REPLACE FUNCTION array_unnest_2d_to_1d(
  x ANYARRAY,
  OUT unnest_row_id INT,
  OUT unnest_result ANYARRAY
)
RETURNS SETOF RECORD
AS
$BODY$
  SELECT t2.r::int, array_agg($1[t2.r][t2.c] order by t2.c) FROM
  (
    SELECT generate_series(array_lower($1,2),array_upper($1,2)) as c, t1.r
    FROM
    (
      SELECT generate_series(array_lower($1,1),array_upper($1,1)) as r
    ) t1
  ) t2
GROUP BY t2.r
$BODY$ LANGUAGE SQL IMMUTABLE
;

DROP TABLE IF EXISTS unnest_2d_tbl01;
CREATE TABLE unnest_2d_tbl01 (id INT, val DOUBLE PRECISION[][]);
INSERT INTO unnest_2d_tbl01 VALUES
  (1, ARRAY[[1::float8,2],[3::float8,4],[5::float8,6],[7::float8,8]]),
  (2, ARRAY[[101::float8,202],[303::float8,404],[505::float8,606]])
;
DROP TABLE IF EXISTS unnest_2d_tbl01_out;
-- The following CTAS fails previously, see Github Issue 9365
CREATE TABLE unnest_2d_tbl01_out AS
  SELECT id, (array_unnest_2d_to_1d(val)).* FROM unnest_2d_tbl01;

-- Github issue 9790.
-- Previously, CTAS with no data won't handle the 'WITH' clause
CREATE TABLE ctas_base(a int, b int);
CREATE TABLE ctas_aocs WITH (appendonly=true, orientation=column) AS SELECT * FROM ctas_base WITH NO DATA;
SELECT * FROM ctas_aocs;
DROP TABLE ctas_base;
DROP TABLE ctas_aocs;

-- Github Issue 10760
-- Previously CTAS with Initplan will dispatch oids twice
-- start_ignore
DROP TABLE IF EXISTS t1_github_issue_10760;
DROP TABLE IF EXISTS t2_github_issue_10760;

create table t1_github_issue_10760(a int, b int) distributed randomly;
-- end_ignore

-- Because there is no Initplan in ORCA of this test case, there is no
-- 10760 problem in ORCA. So here manually set the optimizer to
-- ensure that there is Initplan in the execution plan.
set optimizer=off;
explain select * from t1_github_issue_10760 where b > (select count(*) from t1_github_issue_10760);

begin;
        create table t2_github_issue_10760 as select * from t1_github_issue_10760 where b > (select count(*) from t1_github_issue_10760) distributed randomly;
        drop table t2_github_issue_10760;
        create table t2_github_issue_10760 as select * from t1_github_issue_10760 where b > (select count(*) from t1_github_issue_10760) distributed randomly;
end;

select count (distinct oid) from  (select oid from pg_class where relname = 't2_github_issue_10760' union all select oid from gp_dist_random('pg_class') where relname = 't2_github_issue_10760')x;

drop table t1_github_issue_10760;
drop table t2_github_issue_10760;

reset optimizer;

-- CTAS with no data will not lead to catalog inconsistent
-- See github issue: https://github.com/greenplum-db/gpdb/issues/11999
create or replace function mv_action_select_issue_11999() returns bool language sql as
'declare c cursor for select 1/0; select true';

create materialized view sro_mv_issue_11999 as select mv_action_select_issue_11999() with no data;
create table t_sro_mv_issue_11999 as select mv_action_select_issue_11999() with no data;

select count(*)
from
(
  select localoid, policytype, numsegments, distkey
  from gp_distribution_policy
  where localoid::regclass::text = 'sro_mv_issue_11999' or
        localoid::regclass::text = 't_sro_mv_issue_11999'
  union all
  select localoid, policytype, numsegments, distkey
  from gp_dist_random('gp_distribution_policy')
  where localoid::regclass::text = 'sro_mv_issue_11999' or
        localoid::regclass::text = 't_sro_mv_issue_11999'
)x;

select count(distinct (localoid, policytype, numsegments, distkey))
from
(
  select localoid, policytype, numsegments, distkey
  from gp_distribution_policy
  where localoid::regclass::text = 'sro_mv_issue_11999' or
        localoid::regclass::text = 't_sro_mv_issue_11999'
  union all
  select localoid, policytype, numsegments, distkey
  from gp_dist_random('gp_distribution_policy')
  where localoid::regclass::text = 'sro_mv_issue_11999' or
        localoid::regclass::text = 't_sro_mv_issue_11999'
)x;

-- then refresh should error out
refresh materialized view sro_mv_issue_11999;


-- Test CTAS + initplan, and an exception was raised in preprocess_initplans
CREATE OR REPLACE FUNCTION public.exception_func()
 RETURNS refcursor
 LANGUAGE plpgsql
AS $function$declare cname refcursor = 'result'; begin open cname for select 1; raise sqlstate '02000'; return cname; exception when sqlstate '02000' then  return cname; end;$function$;

SELECT exception_func() INTO TEMPORARY test_tmp1;

SELECT * FROM test_tmp1;

CREATE TEMPORARY TABLE test_tmp2 AS SELECT exception_func();

SELECT * FROM test_tmp2;

DROP FUNCTION public.exception_func();
DROP TABLE test_tmp1;
DROP TABLE test_tmp2;

-- EXPLAIN ANALYZE CREATE TABLE AS EXECUTE creates and fills the target table
-- like CREATE TABLE AS EXECUTE does.  It used to crash, because the plan was
-- missing the into-clause.  The plans and the distribution NOTICE differ
-- between the optimizers, so check the resulting tables instead.
CREATE TABLE ctas_ea_src(a int, b text) DISTRIBUTED BY (a);
INSERT INTO ctas_ea_src SELECT i, 'r' || i FROM generate_series(1, 6) i;
PREPARE ctas_ea_q AS SELECT * FROM ctas_ea_src;
-- start_ignore
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF)
  CREATE TABLE ctas_ea_t AS EXECUTE ctas_ea_q;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF)
  CREATE TABLE ctas_ea_nodata AS EXECUTE ctas_ea_q WITH NO DATA;
EXPLAIN (COSTS OFF) CREATE TABLE ctas_ea_plain AS EXECUTE ctas_ea_q;
-- end_ignore
SELECT * FROM ctas_ea_t ORDER BY a;
SELECT count(*) FROM ctas_ea_nodata;
-- Plain EXPLAIN does not create the table.
SELECT to_regclass('ctas_ea_plain');
-- The CTAS state of the EXPLAIN runs stays out of the cached plan, so a
-- plain EXECUTE still returns all the rows.
EXECUTE ctas_ea_q;
-- DISTRIBUTED BY is honored as in CREATE TABLE AS EXECUTE.
-- start_ignore
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF)
  CREATE TABLE ctas_ea_dist AS EXECUTE ctas_ea_q DISTRIBUTED BY (b);
-- end_ignore
SELECT policytype, distkey FROM gp_distribution_policy
WHERE localoid = 'ctas_ea_dist'::regclass;
SELECT count(*) FROM ctas_ea_dist;
-- A prepared statement that is not a single SELECT is rejected, with or
-- without ANALYZE, and nothing is run or created.  The rule turns the
-- INSERT into two statements.
CREATE TABLE ctas_ea_ruled(a int) DISTRIBUTED BY (a);
CREATE TABLE ctas_ea_log(a int) DISTRIBUTED BY (a);
CREATE RULE ctas_ea_rule AS ON INSERT TO ctas_ea_ruled
  DO ALSO INSERT INTO ctas_ea_log VALUES (new.a);
PREPARE ctas_ea_ins AS INSERT INTO ctas_ea_src VALUES (7, 'r7') RETURNING *;
PREPARE ctas_ea_rins AS INSERT INTO ctas_ea_ruled VALUES (1);
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF)
  CREATE TABLE ctas_ea_bad AS EXECUTE ctas_ea_ins;
EXPLAIN (COSTS OFF) CREATE TABLE ctas_ea_bad AS EXECUTE ctas_ea_ins;
EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF)
  CREATE TABLE ctas_ea_bad AS EXECUTE ctas_ea_rins;
SELECT count(*) FROM ctas_ea_src;
SELECT count(*) FROM ctas_ea_ruled;
SELECT count(*) FROM ctas_ea_log;
SELECT to_regclass('ctas_ea_bad');
DEALLOCATE ctas_ea_q;
DEALLOCATE ctas_ea_ins;
DEALLOCATE ctas_ea_rins;
DROP TABLE ctas_ea_src, ctas_ea_t, ctas_ea_nodata, ctas_ea_dist,
  ctas_ea_ruled, ctas_ea_log;

-- CREATE TABLE IF NOT EXISTS ... AS takes the same DISTRIBUTED clauses as
-- plain CTAS, and an existing name is skipped without touching its policy.
CREATE TABLE IF NOT EXISTS ctas_ine_hash AS SELECT 1 AS a, 2 AS b DISTRIBUTED BY (b);
CREATE TABLE IF NOT EXISTS ctas_ine_rand AS SELECT 1 AS a DISTRIBUTED RANDOMLY;
CREATE TABLE IF NOT EXISTS ctas_ine_repl AS SELECT 1 AS a DISTRIBUTED REPLICATED;
CREATE TABLE IF NOT EXISTS ctas_ine_nodata AS SELECT 1 AS a WITH NO DATA DISTRIBUTED BY (a);
SELECT localoid::regclass AS tbl, policytype, distkey
FROM gp_distribution_policy
WHERE localoid::regclass::text LIKE 'ctas_ine%' ORDER BY localoid::regclass::text;
SELECT count(*) FROM ctas_ine_nodata;
CREATE TABLE IF NOT EXISTS ctas_ine_hash AS SELECT 3 AS a, 4 AS b DISTRIBUTED RANDOMLY;
SELECT * FROM ctas_ine_hash;
SELECT policytype, distkey FROM gp_distribution_policy WHERE localoid = 'ctas_ine_hash'::regclass;
-- A partition spec is rejected for the IF NOT EXISTS form as well.
CREATE TABLE IF NOT EXISTS ctas_ine_part AS SELECT 1 AS a
DISTRIBUTED BY (a) PARTITION BY RANGE (a) (START (1) END (30) EVERY (10));

DROP TABLE ctas_ine_hash, ctas_ine_rand, ctas_ine_repl, ctas_ine_nodata;

-- CREATE TABLE AS EXECUTE takes the same DISTRIBUTED clauses as CTAS from a
-- query, with and without IF NOT EXISTS and WITH NO DATA.  An existing name
-- under IF NOT EXISTS is skipped with its policy unchanged.
PREPARE ctas_ex_q(int) AS SELECT g AS a, 'r' || g AS b FROM generate_series(1, 6) g WHERE g > $1;

SET optimizer = on;
CREATE TABLE ctas_ex_hash AS EXECUTE ctas_ex_q(2) DISTRIBUTED BY (b);
CREATE TABLE ctas_ex_rand AS EXECUTE ctas_ex_q(2) WITH DATA DISTRIBUTED RANDOMLY;
CREATE TABLE IF NOT EXISTS ctas_ex_repl AS EXECUTE ctas_ex_q(2) DISTRIBUTED REPLICATED;
CREATE TABLE ctas_ex_nodata AS EXECUTE ctas_ex_q(2) WITH NO DATA DISTRIBUTED BY (b);
CREATE TABLE ctas_ex_cols(x, y) AS EXECUTE ctas_ex_q(2) DISTRIBUTED BY (y);
SET optimizer = off;
CREATE TABLE ctas_ex_hash_off AS EXECUTE ctas_ex_q(2) DISTRIBUTED BY (b);
CREATE TABLE ctas_ex_rand_off AS EXECUTE ctas_ex_q(2) DISTRIBUTED RANDOMLY;
CREATE TABLE IF NOT EXISTS ctas_ex_repl_off AS EXECUTE ctas_ex_q(2) DISTRIBUTED REPLICATED;
RESET optimizer;
SELECT localoid::regclass AS tbl, policytype, distkey
FROM gp_distribution_policy
WHERE localoid::regclass::text LIKE 'ctas_ex_%'
ORDER BY localoid::regclass::text;
SELECT count(*) FROM ctas_ex_nodata;
SELECT * FROM ctas_ex_cols ORDER BY x;
SELECT count(*) FROM ctas_ex_hash_off;
SELECT count(*) FROM ctas_ex_repl_off;

CREATE TABLE IF NOT EXISTS ctas_ex_hash AS EXECUTE ctas_ex_q(2) DISTRIBUTED RANDOMLY;
SELECT policytype, distkey FROM gp_distribution_policy WHERE localoid = 'ctas_ex_hash'::regclass;
CREATE TABLE ctas_ex_bad AS EXECUTE ctas_ex_q(2) DISTRIBUTED BY (nosuch);

-- The row count of a replicated target is the table's, not the sum over
-- segments.
DO $$
DECLARE n bigint;
BEGIN
  EXECUTE 'CREATE TABLE ctas_ex_cnt AS EXECUTE ctas_ex_q(2) DISTRIBUTED REPLICATED';
  GET DIAGNOSTICS n = ROW_COUNT;
  RAISE NOTICE 'rows: %', n;
END $$;
DROP TABLE ctas_ex_cnt;

-- A plain EXECUTE after a CTAS EXECUTE of the same statement is unaffected by
-- the CTAS, with or without a DISTRIBUTED clause.
CREATE TABLE ctas_ex_dsrc(a int, b text) DISTRIBUTED BY (a);
INSERT INTO ctas_ex_dsrc SELECT g, 'r' || g FROM generate_series(1, 6) g;
PREPARE ctas_ex_dq(int) AS SELECT a, b FROM ctas_ex_dsrc WHERE a > $1;
CREATE TABLE ctas_ex_dt AS EXECUTE ctas_ex_dq(2) DISTRIBUTED BY (b);
EXECUTE ctas_ex_dq(2);
CREATE TABLE ctas_ex_dn AS EXECUTE ctas_ex_dq(2);
EXECUTE ctas_ex_dq(2);
DEALLOCATE ctas_ex_dq;
DROP TABLE ctas_ex_dt, ctas_ex_dn, ctas_ex_dsrc;

-- Only a SELECT can be the source of a CTAS EXECUTE.
PREPARE ctas_ex_ins AS INSERT INTO ctas_ex_hash VALUES (100, 'x') RETURNING a, b;
CREATE TABLE ctas_ex_bad AS EXECUTE ctas_ex_ins;
DEALLOCATE ctas_ex_ins;

-- Same, when a DO ALSO rule expands the prepared statement into two queries.
CREATE TABLE ctas_ex_rlog(a int) DISTRIBUTED BY (a);
CREATE RULE ctas_ex_rr AS ON INSERT TO ctas_ex_hash DO ALSO
  INSERT INTO ctas_ex_rlog VALUES (new.a);
PREPARE ctas_ex_ins2 AS INSERT INTO ctas_ex_hash VALUES (101, 'y') RETURNING a, b;
CREATE TABLE ctas_ex_bad2 AS EXECUTE ctas_ex_ins2;
DEALLOCATE ctas_ex_ins2;
DROP RULE ctas_ex_rr ON ctas_ex_hash;
DROP TABLE ctas_ex_rlog;

DEALLOCATE ctas_ex_q;
DROP TABLE ctas_ex_hash, ctas_ex_rand, ctas_ex_repl, ctas_ex_nodata, ctas_ex_cols,
  ctas_ex_hash_off, ctas_ex_rand_off, ctas_ex_repl_off;


-- A column that the query casts to a type with a type modifier gets that
-- type modifier, whichever optimizer plans the query.  A call of the function
-- that does the cast is not a cast: its column has no type modifier, even
-- next to the cast it is equal to.
CREATE TABLE ctas_typmod_src (id int, n numeric, t text, c char(10), ts timestamp, b bit(8))
  DISTRIBUTED BY (id);
INSERT INTO ctas_typmod_src VALUES
  (1, 1.23456, 'abcdefghijklmnopqrstuvwxyz', 'abcdefghij', '2026-01-02 03:04:05.678901', B'10101010');
CREATE TABLE ctas_typmod AS
  SELECT id, n::numeric(14,2) AS n_num, t::varchar(12) AS t_vc, c::char(3) AS c_ch,
         ts::timestamp(0) AS ts_0, b::bit(4) AS b_4, (n + 1)::numeric(14,2) AS expr_num,
         "numeric"(n, 917510) AS n_call, n::numeric(14,2) AS n_num2
  FROM ctas_typmod_src DISTRIBUTED BY (id);
SELECT attname, format_type(atttypid, atttypmod) FROM pg_attribute
  WHERE attrelid = 'ctas_typmod'::regclass AND attnum > 0 ORDER BY attnum;
SELECT * FROM ctas_typmod;
-- the columns enforce their type modifiers
INSERT INTO ctas_typmod (id, t_vc) VALUES (2, 'zzzzzzzzzzzzzzzzzzzz');
INSERT INTO ctas_typmod (id, n_num) VALUES (3, 9.87654);
SELECT id, n_num FROM ctas_typmod WHERE id = 3;
SELECT id, "numeric"(n, 917510) AS n_call, n::numeric(14,2) AS n_num, t::varchar(12) AS t_vc
  INTO ctas_typmod_into FROM ctas_typmod_src;
SELECT attname, format_type(atttypid, atttypmod) FROM pg_attribute
  WHERE attrelid = 'ctas_typmod_into'::regclass AND attnum > 0 ORDER BY attnum;
DROP TABLE ctas_typmod_src, ctas_typmod, ctas_typmod_into;

-- The same for a cast that needs no function because it only widens the
-- type, and for a cast inside a COALESCE or a subquery.
CREATE TABLE ctas_typmod_src (id int, n numeric(10,2), v varchar(10), un numeric, ut text)
  DISTRIBUTED BY (id);
INSERT INTO ctas_typmod_src SELECT i, i, i::text, i, i::text FROM generate_series(1, 5) i;
CREATE TABLE ctas_typmod_widen AS
  SELECT id, n::numeric(14,2) AS n_num, v::varchar(20) AS v_vc
  FROM ctas_typmod_src DISTRIBUTED BY (id);
CREATE TABLE ctas_typmod_coalesce AS
  SELECT DISTINCT coalesce(un::numeric(14,2), 0::numeric(14,2)) AS un_num
  FROM ctas_typmod_src DISTRIBUTED BY (un_num);
CREATE TABLE ctas_typmod_subquery AS
  SELECT id, (SELECT b.ut::varchar(12) FROM ctas_typmod_src b WHERE b.id < a.id ORDER BY b.id LIMIT 1) AS ut_vc
  FROM ctas_typmod_src a DISTRIBUTED BY (id);
SELECT c.relname, a.attname, format_type(a.atttypid, a.atttypmod)
  FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
  WHERE c.relname IN ('ctas_typmod_widen', 'ctas_typmod_coalesce', 'ctas_typmod_subquery')
    AND a.attnum > 0 ORDER BY c.relname, a.attnum;
SELECT * FROM ctas_typmod_widen ORDER BY id;
SELECT * FROM ctas_typmod_coalesce ORDER BY un_num;
SELECT * FROM ctas_typmod_subquery ORDER BY id;
DROP TABLE ctas_typmod_src, ctas_typmod_widen, ctas_typmod_coalesce, ctas_typmod_subquery;

-- The column of a UNION whose branches differ in their type modifiers has
-- none, and holds the values of every branch.
CREATE TABLE ctas_typmod_short (id int, v varchar(5), n numeric(10,2)) DISTRIBUTED BY (id);
CREATE TABLE ctas_typmod_long (id int, v varchar(20), n numeric) DISTRIBUTED BY (id);
INSERT INTO ctas_typmod_short VALUES (1, 'abc', 1.5);
INSERT INTO ctas_typmod_long VALUES (1, 'longer than five', 2.123456);
CREATE TABLE ctas_typmod_union AS
  SELECT v, n FROM ctas_typmod_short UNION SELECT v, n FROM ctas_typmod_long
  DISTRIBUTED BY (v);
CREATE TABLE ctas_typmod_union_all AS
  SELECT v, n FROM ctas_typmod_short UNION ALL SELECT v, n FROM ctas_typmod_long
  DISTRIBUTED BY (v);
SELECT c.relname, a.attname, format_type(a.atttypid, a.atttypmod)
  FROM pg_attribute a JOIN pg_class c ON c.oid = a.attrelid
  WHERE c.relname IN ('ctas_typmod_union', 'ctas_typmod_union_all')
    AND a.attnum > 0 ORDER BY c.relname, a.attnum;
SELECT * FROM ctas_typmod_union ORDER BY v;
SELECT * FROM ctas_typmod_union_all ORDER BY v;
INSERT INTO ctas_typmod_union VALUES ('another long value', 3.14159);
DROP TABLE ctas_typmod_short, ctas_typmod_long, ctas_typmod_union, ctas_typmod_union_all;

-- A materialized view keeps the type modifier of a cast column as well.
CREATE TABLE ctas_typmod_src (id int, n numeric, t text) DISTRIBUTED BY (id);
INSERT INTO ctas_typmod_src VALUES (1, 1.23456, 'abcdefghijklmnopqrstuvwxyz');
CREATE MATERIALIZED VIEW ctas_typmod_mv AS
  SELECT id, n::numeric(14,2) AS n_num, t::varchar(12) AS t_vc
  FROM ctas_typmod_src DISTRIBUTED BY (id);
SELECT attname, format_type(atttypid, atttypmod) FROM pg_attribute
  WHERE attrelid = 'ctas_typmod_mv'::regclass AND attnum > 0 ORDER BY attnum;
SELECT * FROM ctas_typmod_mv;
DROP MATERIALIZED VIEW ctas_typmod_mv;
DROP TABLE ctas_typmod_src;
