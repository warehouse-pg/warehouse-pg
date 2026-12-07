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
-- "action" has no type.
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

-- Github issue 9790.
-- Previously, CTAS with no data won't handle the 'WITH' clause
CREATE TABLE ctas_base(a int, b int);
CREATE TABLE ctas_aocs WITH (appendonly=true, orientation=column) AS SELECT * FROM ctas_base WITH NO DATA;
SELECT * FROM ctas_aocs;
DROP TABLE ctas_base;
DROP TABLE ctas_aocs;

-- Github Issue 10760
-- Previously CTAS with Initplan will dispatch oids twice
create table t1_github_issue_10760(a int, b int) distributed randomly;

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


-- CTAS into AOCS table with not crash
-- See github issue: https://github.com/greenplum-db/gpdb/issues/12936

set gp_default_storage_options to 'appendonly=true,blocksize=32768,compresstype=zstd,compresslevel=1,checksum=true,orientation=column';
CREATE TABLE test_issue_12936 AS (SELECT 'test' as test) WITH NO DATA;
SELECT * FROM test_issue_12936;
SELECT reloptions, attnum, attoptions FROM pg_class c JOIN pg_attribute_encoding ON (oid = attrelid) WHERE relname = 'test_issue_12936';
-- CREATE TABLE AS EXECUTE takes the same DISTRIBUTED clauses as CTAS from a
-- query, with and without WITH NO DATA.
PREPARE ctas_ex_q(int) AS SELECT g AS a, 'r' || g AS b FROM generate_series(1, 6) g WHERE g > $1;

SET optimizer = on;
CREATE TABLE ctas_ex_hash AS EXECUTE ctas_ex_q(2) DISTRIBUTED BY (b);
CREATE TABLE ctas_ex_rand AS EXECUTE ctas_ex_q(2) WITH DATA DISTRIBUTED RANDOMLY;
CREATE TABLE ctas_ex_repl AS EXECUTE ctas_ex_q(2) DISTRIBUTED REPLICATED;
CREATE TABLE ctas_ex_nodata AS EXECUTE ctas_ex_q(2) WITH NO DATA DISTRIBUTED BY (b);
CREATE TABLE ctas_ex_cols(x, y) AS EXECUTE ctas_ex_q(2) DISTRIBUTED BY (y);
SET optimizer = off;
CREATE TABLE ctas_ex_hash_off AS EXECUTE ctas_ex_q(2) DISTRIBUTED BY (b);
CREATE TABLE ctas_ex_rand_off AS EXECUTE ctas_ex_q(2) DISTRIBUTED RANDOMLY;
CREATE TABLE ctas_ex_repl_off AS EXECUTE ctas_ex_q(2) DISTRIBUTED REPLICATED;
RESET optimizer;
SELECT localoid::regclass AS tbl, policytype, distkey
FROM gp_distribution_policy
WHERE localoid::regclass::text LIKE 'ctas_ex_%'
ORDER BY localoid::regclass::text;
SELECT count(*) FROM ctas_ex_nodata;
SELECT * FROM ctas_ex_cols ORDER BY x;
SELECT count(*) FROM ctas_ex_hash_off;
SELECT count(*) FROM ctas_ex_repl_off;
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
