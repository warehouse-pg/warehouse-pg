-- start_matchsubs
-- m/\(cost=.*\)/
-- s/\(cost=.*\)//
-- end_matchsubs
SELECT min_val, max_val FROM pg_settings WHERE name = 'gp_resqueue_priority_cpucores_per_segment';

-- Test cursor gang should not be reused if SET command happens.
CREATE OR REPLACE FUNCTION test_set_cursor_func() RETURNS text as $$
DECLARE
  result text;
BEGIN
  EXECUTE 'select setting from pg_settings where name=''temp_buffers''' INTO result;
  RETURN result;
END;
$$ LANGUAGE plpgsql;

SET temp_buffers = 2000;
BEGIN;
  DECLARE set_cusor CURSOR FOR SELECT relname FROM gp_dist_random('pg_class');
  -- The GUC setting should not be dispatched to the cursor gang.
  SET temp_buffers = 3000;
END;

-- Verify the cursor gang is not reused. If the gang is reused, the
-- temp_buffers value on that gang should be old one, i.e. 2000 instead of
-- the new committed 3000.
SELECT * from (SELECT test_set_cursor_func() FROM gp_dist_random('pg_class') limit 1) t1
  JOIN (SELECT test_set_cursor_func() FROM gp_dist_random('pg_class') limit 1) t2 ON TRUE;

RESET temp_buffers;

--
-- Test GUC if cursor is opened
--
-- start_ignore
drop table if exists test_cursor_set_table;
drop function if exists test_set_in_loop();
drop function if exists test_call_set_command();
-- end_ignore

create table test_cursor_set_table as select * from generate_series(1, 100);

CREATE FUNCTION test_set_in_loop () RETURNS numeric
    AS $$
DECLARE
    rec record;
    result numeric;
    tmp numeric;
BEGIN
	result = 0;
FOR rec IN select * from test_cursor_set_table
LOOP
        select test_call_set_command() into tmp;
        result = result + 1;
END LOOP;
return result;
END;
$$
    LANGUAGE plpgsql NO SQL;


CREATE FUNCTION test_call_set_command() returns numeric
AS $$
BEGIN
       execute 'SET gp_workfile_limit_per_query=524;';
       return 0;
END;
$$
    LANGUAGE plpgsql NO SQL;

SELECT * from test_set_in_loop();


CREATE FUNCTION test_set_within_initplan () RETURNS numeric
AS $$
DECLARE
	result numeric;
	tmp RECORD;
BEGIN
	result = 1;
	execute 'SET gp_workfile_limit_per_query=524;';
	select into tmp * from test_cursor_set_table limit 100;
	return result;
END;
$$
	LANGUAGE plpgsql;


CREATE TABLE test_initplan_set_table as select * from test_set_within_initplan();


DROP TABLE if exists test_initplan_set_table;
DROP TABLE if exists test_cursor_set_table;
DROP FUNCTION if exists test_set_in_loop();
DROP FUNCTION if exists test_call_set_command();


-- Set work_mem. It emits a WARNING, but it should only emit it once.
--
-- We used to erroneously set the GUC twice in the QD node, whenever you issue
-- a SET command. If this stops emitting a WARNING in the future, we'll need
-- another way to detect that the GUC's assign-hook is called only once.
set work_mem='1MB';
reset work_mem;

--
-- Test if RESET timezone is dispatched to all slices
--
CREATE TABLE timezone_table AS SELECT * FROM (VALUES (123,1513123564),(123,1512140765),(123,1512173164),(123,1512396441)) foo(a, b) DISTRIBUTED RANDOMLY;

SELECT to_timestamp(b)::timestamp WITH TIME ZONE AS b_ts FROM timezone_table ORDER BY b_ts;
SET timezone= 'America/New_York';
-- Check if it is set correctly on QD.
SELECT to_timestamp(1613123565)::timestamp WITH TIME ZONE;
-- Check if it is set correctly on the QEs.
SELECT to_timestamp(b)::timestamp WITH TIME ZONE AS b_ts FROM timezone_table ORDER BY b_ts;
RESET timezone;
-- Check if it is reset correctly on QD.
SELECT to_timestamp(1613123565)::timestamp WITH TIME ZONE;
-- Check if it is reset correctly on the QEs.
SELECT to_timestamp(b)::timestamp WITH TIME ZONE AS b_ts FROM timezone_table ORDER BY b_ts;

--
-- Test if SET TIME ZONE INTERVAL is dispatched correctly to all segments
--
SET TIME ZONE INTERVAL '04:30:06' HOUR TO MINUTE;
-- Check if it is set correctly on QD.
SELECT to_timestamp(1613123565)::timestamp WITH TIME ZONE;
-- Check if it is set correctly on the QEs.
SELECT to_timestamp(b)::timestamp WITH TIME ZONE AS b_ts FROM timezone_table ORDER BY b_ts;

-- Test default_transaction_isolation and transaction_isolation fallback from serializable to repeatable read
CREATE TABLE test_serializable(a int);
insert into test_serializable values(1);
SET SESSION CHARACTERISTICS AS TRANSACTION ISOLATION LEVEL serializable;
show default_transaction_isolation;
SELECT * FROM test_serializable;
SET default_transaction_isolation = 'read committed';
SET default_transaction_isolation = 'serializable';
show default_transaction_isolation;
SELECT * FROM test_serializable;
SET default_transaction_isolation = 'read committed';

BEGIN TRANSACTION ISOLATION LEVEL serializable;
	show transaction_isolation;
	SELECT * FROM test_serializable;
COMMIT;
DROP TABLE test_serializable;


-- Test single query guc rollback
set allow_segment_DML to on;

set datestyle='german';
select gp_inject_fault('set_variable_fault', 'error', dbid)
from gp_segment_configuration where content=0 and role='p';
set datestyle='sql, mdy';
-- after guc set failed, before next query handle, qd will sync guc
-- to qe. using `select 1` trigger guc reset.
select 1;
select current_setting('datestyle') from gp_dist_random('gp_id');

select gp_inject_fault('all', 'reset', dbid) from gp_segment_configuration;
set allow_segment_DML to off;
--
-- Test DISCARD TEMP.
--
-- There's a test like this in upstream 'guc' test, but this expanded version
-- verifies that temp tables are dropped on segments, too.
--
CREATE TEMP TABLE reset_test ( data text ) ON COMMIT DELETE ROWS;
DISCARD TEMP;
-- Try to create a new temp table with same. Should work.
CREATE TEMP TABLE reset_test ( data text ) ON COMMIT PRESERVE ROWS;

-- Now test that the effects of DISCARD TEMP can be rolled back
BEGIN;
DISCARD TEMP;
ROLLBACK;
-- the table should still exist.
INSERT INTO reset_test VALUES (1);

-- Unlike DISCARD TEMP, DISCARD ALL cannot be run in a transaction.
BEGIN;
DISCARD ALL;
COMMIT;
-- the table should still exist.
INSERT INTO reset_test VALUES (2);
SELECT * FROM reset_test;

-- Also DISCARD ALL does not have cluster wide effects. CREATE will fail as the
-- table will not be dropped in the segments.
DISCARD ALL;
CREATE TEMP TABLE reset_test ( data text ) ON COMMIT PRESERVE ROWS;

CREATE TABLE guc_gp_t1(i int);
INSERT INTO guc_gp_t1 VALUES(1),(2);

-- generate an idle redaer gang by the following query
SELECT count(*) FROM guc_gp_t1, guc_gp_t1 t;

-- test create role and set role in the same transaction
BEGIN;
DROP ROLE IF EXISTS guc_gp_test_role1;
CREATE ROLE guc_gp_test_role1;
SET ROLE guc_gp_test_role1;
RESET ROLE;
END;

-- generate an idle redaer gang by the following query
SELECT count(*) FROM guc_gp_t1, guc_gp_t1 t;

BEGIN ISOLATION LEVEL REPEATABLE READ;
DROP ROLE IF EXISTS guc_gp_test_role2;
CREATE ROLE guc_gp_test_role2;
SET ROLE guc_gp_test_role2;
RESET ROLE;
END;

-- test cursor case
-- cursors are also reader gangs, but they are not idle, thus will not be
-- destroyed by utility statement.
BEGIN;
DECLARE c1 CURSOR FOR SELECT * FROM guc_gp_t1 a, guc_gp_t1 b order by a.i, b.i;
DECLARE c2 CURSOR FOR SELECT * FROM guc_gp_t1 a, guc_gp_t1 b order by a.i, b.i;
FETCH c1;
DROP ROLE IF EXISTS guc_gp_test_role1;
CREATE ROLE guc_gp_test_role1;
SET ROLE guc_gp_test_role1;
RESET ROLE;
FETCH c2;
FETCH c1;
FETCH c2;
END;

DROP TABLE guc_gp_t1;

-- test for string guc is quoted correctly
SET search_path = "'";
SHOW search_path;
SET search_path = '"';
SHOW search_path;
SET search_path = '''';
SHOW search_path;
SET search_path = '''abc''';
SHOW search_path;
SET search_path = '\path';
SHOW search_path;
RESET search_path;

-- A parameter name that needs quoting has to reach the segments as one quoted
-- identifier in the RESET that is sent for RESET, SET ... TO DEFAULT and
-- SET ... FROM CURRENT, as it does in a SET.  The function shows the value on
-- the segments.
CREATE FUNCTION guc_quoted_name_on_segments(text) RETURNS SETOF text VOLATILE
LANGUAGE plpgsql EXECUTE ON ALL SEGMENTS
AS $$ BEGIN RETURN NEXT '[' || current_setting($1) || ']'; END; $$;
SET "guc_gp.name with space" = 'one';
SELECT min(s) AS lowest, max(s) AS highest FROM guc_quoted_name_on_segments('guc_gp.name with space') s;
RESET "guc_gp.name with space";
SELECT min(s) AS lowest, max(s) AS highest FROM guc_quoted_name_on_segments('guc_gp.name with space') s;
SET "guc_gp.name with space" = 'two';
SET "guc_gp.name with space" TO DEFAULT;
SELECT min(s) AS lowest, max(s) AS highest FROM guc_quoted_name_on_segments('guc_gp.name with space') s;
SET "guc_gp.name with space" = 'three';
SET "guc_gp.name with space" FROM CURRENT;
SHOW "guc_gp.name with space";
SET "guc_gp.quote""d; name" = 'four';
SELECT min(s) AS lowest, max(s) AS highest FROM guc_quoted_name_on_segments('guc_gp.quote"d; name') s;
RESET "guc_gp.quote""d; name";
SELECT min(s) AS lowest, max(s) AS highest FROM guc_quoted_name_on_segments('guc_gp.quote"d; name') s;
DROP FUNCTION guc_quoted_name_on_segments(text);

-- Test single query default_tablespace GUC rollback
-- Function just to save default_tablespace GUC to gp_guc_restore_list
CREATE OR REPLACE FUNCTION set_conf_param() RETURNS VOID
AS $$
BEGIN
    EXECUTE 'SELECT 1;';
END;
$$ LANGUAGE plpgsql
SET default_tablespace TO '';
-- Create temp table to create temp schema
CREATE TEMP TABLE just_a_temp_table (a int);
-- Temp schema should be created for each segment
SELECT count(nspname) FROM gp_dist_random('pg_namespace') WHERE nspname LIKE 'pg_temp%';
-- Save default_tablespace GUC to gp_guc_restore_list
SELECT set_conf_param();
-- Trigger default_tablespace GUC restore from gp_guc_restore_list
SELECT 1;
-- When default_tablespace GUC is restored from gp_guc_restore_list
-- successfully no RemoveTempRelationsCallback is called.
-- So check that segments still have temp schemas
SELECT count(nspname) FROM gp_dist_random('pg_namespace') WHERE nspname LIKE 'pg_temp%';
-- Cleanup
DROP TABLE just_a_temp_table;

-- Test single query gp_default_storage_options GUC rollback
-- Function just to save gp_default_storage_options to gp_guc_restore_list
CREATE OR REPLACE FUNCTION set_conf_param() RETURNS VOID
AS $$
BEGIN
    EXECUTE 'SELECT 1;';
END;
$$ LANGUAGE plpgsql
SET gp_default_storage_options TO 'blocksize=32768,compresstype=none,checksum=false';
-- Create temp table to create temp schema
CREATE TEMP TABLE just_a_temp_table (a int);
-- Temp schema should be created for each segment
SELECT count(nspname) FROM gp_dist_random('pg_namespace') WHERE nspname LIKE 'pg_temp%';
-- Save gp_default_storage_options GUC to gp_guc_restore_list
SELECT set_conf_param();
-- Trigger gp_default_storage_options GUC restore from gp_guc_restore_list
SELECT 1;
-- When gp_default_storage_options GUC is restored from gp_guc_restore_list
-- successfully no RemoveTempRelationsCallback is called.
-- So check that segments still have temp schemas
SELECT count(nspname) FROM gp_dist_random('pg_namespace') WHERE nspname LIKE 'pg_temp%';
-- Cleanup
DROP TABLE just_a_temp_table;

-- Test single query lc_numeric GUC rollback
-- Set lc_numeric to OS-friendly value
SET lc_numeric TO 'C';
-- Function just to save lc_numeric GUC to gp_guc_restore_list
CREATE OR REPLACE FUNCTION set_conf_param() RETURNS VOID
AS $$
BEGIN
    EXECUTE 'SELECT 1;';
END;
$$ LANGUAGE plpgsql
SET lc_numeric TO 'C';
-- Create temp table to create temp schema
CREATE TEMP TABLE just_a_temp_table (a int);
-- Temp schema should be created for each segment
SELECT count(nspname) FROM gp_dist_random('pg_namespace') WHERE nspname LIKE 'pg_temp%';
-- Save lc_numeric GUC to gp_guc_restore_list
SELECT set_conf_param();
-- Trigger lc_numeric GUC restore from gp_guc_restore_list
SELECT 1;
-- When lc_numeric GUC is restored from gp_guc_restore_list
-- successfully no RemoveTempRelationsCallback is called.
-- So check that segments still have temp schemas
SELECT count(nspname) FROM gp_dist_random('pg_namespace') WHERE nspname LIKE 'pg_temp%';
-- Cleanup
DROP TABLE just_a_temp_table;

-- Test single query pljava_classpath GUC rollback
-- Function just to save pljava_classpath GUC to gp_guc_restore_list
CREATE OR REPLACE FUNCTION set_conf_param() RETURNS VOID
AS $$
BEGIN
    EXECUTE 'SELECT 1;';
END;
$$ LANGUAGE plpgsql
SET pljava_classpath TO '';
-- Create temp table to create temp schema
CREATE TEMP TABLE just_a_temp_table (a int);
-- Temp schema should be created for each segment
SELECT count(nspname) FROM gp_dist_random('pg_namespace') WHERE nspname LIKE 'pg_temp%';
-- Save pljava_classpath GUC to gp_guc_restore_list
SELECT set_conf_param();
-- Trigger pljava_classpath GUC restore from gp_guc_restore_list
SELECT 1;
-- When pljava_classpath GUC is restored from gp_guc_restore_list
-- successfully no RemoveTempRelationsCallback is called.
-- So check that segments still have temp schemas
SELECT count(nspname) FROM gp_dist_random('pg_namespace') WHERE nspname LIKE 'pg_temp%';
-- Cleanup
DROP TABLE just_a_temp_table;

-- Test single query pljava_vmoptions GUC rollback
-- Function just to save pljava_vmoptions GUC to gp_guc_restore_list
CREATE OR REPLACE FUNCTION set_conf_param() RETURNS VOID
AS $$
BEGIN
    EXECUTE 'SELECT 1;';
END;
$$ LANGUAGE plpgsql
SET pljava_vmoptions TO '';
-- Create temp table to create temp schema
CREATE TEMP TABLE just_a_temp_table (a int);
-- Temp schema should be created for each segment
SELECT count(nspname) FROM gp_dist_random('pg_namespace') WHERE nspname LIKE 'pg_temp%';
-- Save pljava_vmoptions GUC to gp_guc_restore_list
SELECT set_conf_param();
-- Trigger pljava_vmoptions GUC restore from gp_guc_restore_list
SELECT 1;
-- When pljava_vmoptions GUC is restored from gp_guc_restore_list
-- successfully no RemoveTempRelationsCallback is called.
-- So check that segments still have temp schemas
SELECT count(nspname) FROM gp_dist_random('pg_namespace') WHERE nspname LIKE 'pg_temp%';
-- Cleanup
DROP TABLE just_a_temp_table;

-- Test single query GUC TimeZone rollback
-- Set TimeZone to value that has to be quoted due to slash
SET TimeZone TO 'Africa/Mbabane';
-- Function just to save TimeZone to gp_guc_restore_list
CREATE OR REPLACE FUNCTION set_conf_param() RETURNS VOID
AS $$
BEGIN
    EXECUTE 'SELECT 1;';
END;
$$ LANGUAGE plpgsql
SET TimeZone TO 'UTC';
-- Create temp table to create temp schema
CREATE TEMP TABLE just_a_temp_table (a int);
-- Temp schema should be created for each segment
SELECT count(nspname) FROM gp_dist_random('pg_namespace') WHERE nspname LIKE 'pg_temp%';
-- Save TimeZone GUC to gp_guc_restore_list
SELECT set_conf_param();
-- Trigger TimeZone GUC restore from gp_guc_restore_list
SELECT 1;
-- When TimeZone GUC is restored from gp_guc_restore_list
-- successfully no RemoveTempRelationsCallback is called.
-- So check that segments still have temp schemas
SELECT count(nspname) FROM gp_dist_random('pg_namespace') WHERE nspname LIKE 'pg_temp%';
-- Cleanup
DROP TABLE just_a_temp_table;

-- Test single query search_path GUC rollback
-- Add empty value to search_path that caused issues before
-- to verify that rollback it it will be successful.
SET search_path TO public, '';
-- Function just to save default_tablespace GUC to gp_guc_restore_list
CREATE OR REPLACE FUNCTION set_conf_param() RETURNS VOID
AS $$
BEGIN
    EXECUTE 'SELECT 1;';
END;
$$ LANGUAGE plpgsql
SET search_path TO "public";

-- Create temp table to create temp schema
CREATE TEMP TABLE just_a_temp_table (a int);
-- Temp schema should be created for each segment
SELECT count(nspname) FROM gp_dist_random('pg_namespace') WHERE nspname LIKE 'pg_temp%';
-- Save default_tablespace GUC to gp_guc_restore_list
SELECT set_conf_param();
-- Trigger default_tablespace GUC restore from gp_guc_restore_list
SELECT 1;

-- When search_path GUC is restored from gp_guc_restore_list
-- successfully no RemoveTempRelationsCallback is called.
-- So check that segments still have temp schemas
SELECT count(nspname) FROM gp_dist_random('pg_namespace') WHERE nspname LIKE 'pg_temp%';
-- Cleanup
DROP TABLE just_a_temp_table;
RESET search_path;

-- A gang created while a function's SET option, or a SET / SET LOCAL in a
-- transaction block, is in effect must not keep that value after the QD has
-- gone back.  Each case starts a new session, so that its first dispatch
-- creates the gangs.  guc_stale_check() reads DateStyle on the QD, on the
-- writer gang (through the UPDATE) and on reader gangs; current_setting()
-- itself runs on the QD, so the segments are read through a volatile
-- plpgsql function.
CREATE FUNCTION guc_stale_seg_setting(text) RETURNS text VOLATILE LANGUAGE plpgsql
AS $$ BEGIN RETURN current_setting($1); END; $$;
CREATE FUNCTION guc_stale_german() RETURNS int LANGUAGE plpgsql
SET DateStyle TO 'German' AS $$
BEGIN
    PERFORM DISTINCT guc_stale_seg_setting('DateStyle') FROM gp_dist_random('gp_id');
    RETURN 1;
END;
$$;
CREATE FUNCTION guc_stale_inside() RETURNS text LANGUAGE plpgsql
SET DateStyle TO 'German' AS $$
BEGIN
    RETURN (SELECT string_agg(s, ',') FROM
            (SELECT DISTINCT guc_stale_seg_setting('DateStyle') s FROM gp_dist_random('gp_id')) x);
END;
$$;
CREATE TABLE guc_stale_w(id int, v text) DISTRIBUTED BY (id);
INSERT INTO guc_stale_w SELECT g FROM generate_series(1, 30) g;
CREATE FUNCTION guc_stale_check(OUT qd text, OUT writer text, OUT reader text)
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE guc_stale_w SET v = guc_stale_seg_setting('DateStyle');
    SELECT string_agg(DISTINCT v, ',') INTO writer FROM guc_stale_w;
    SELECT string_agg(s, ',') INTO reader FROM
        (SELECT DISTINCT guc_stale_seg_setting('DateStyle') s FROM gp_dist_random('gp_id')) x;
    qd := current_setting('DateStyle');
END;
$$;
-- The segments do not get a function's SET option, whether or not the
-- function creates the gangs.
\c regression
SELECT guc_stale_inside();
-- A function's SET option in a transaction block.
\c regression
BEGIN;
SELECT guc_stale_german();
SELECT * FROM guc_stale_check();
COMMIT;
SELECT * FROM guc_stale_check();
\c regression
BEGIN;
SELECT guc_stale_german();
ROLLBACK;
SELECT * FROM guc_stale_check();
-- ... and in a multi-statement Query, which runs in an implicit block.
\c regression
SELECT guc_stale_german() \; SELECT 1;
SELECT * FROM guc_stale_check();
-- SET is in effect on the segments until ROLLBACK.
\c regression
BEGIN;
SET DateStyle TO 'German';
SELECT * FROM guc_stale_check();
ROLLBACK;
SELECT * FROM guc_stale_check();
-- SET LOCAL until the end of the transaction.
\c regression
BEGIN;
SET LOCAL DateStyle TO 'German';
SELECT * FROM guc_stale_check();
COMMIT;
SELECT * FROM guc_stale_check();
-- The same with gangs that exist before the block: SET reaches the idle
-- reader gangs, which must not keep it after ROLLBACK; a SET LOCAL does not
-- stay on them.
\c regression
SELECT * FROM guc_stale_check();
BEGIN;
SET DateStyle TO 'German';
ROLLBACK;
SELECT * FROM guc_stale_check();
BEGIN;
SET LOCAL DateStyle TO 'German';
COMMIT;
SELECT * FROM guc_stale_check();
-- SET LOCAL in a subtransaction of a function with a SET option, which
-- creates the gangs.
CREATE FUNCTION guc_stale_save_local() RETURNS int LANGUAGE plpgsql
SET DateStyle TO 'German' AS $$
BEGIN
    BEGIN
        SET LOCAL DateStyle TO 'SQL, DMY';
        PERFORM DISTINCT guc_stale_seg_setting('DateStyle') FROM gp_dist_random('gp_id');
    EXCEPTION WHEN raise_exception THEN
        NULL;
    END;
    RETURN 1;
END;
$$;
\c regression
BEGIN;
SELECT guc_stale_save_local();
COMMIT;
SELECT * FROM guc_stale_check();
DROP FUNCTION guc_stale_save_local();
-- SET LOCAL ... TO DEFAULT is dispatched as a plain RESET, which stays on
-- the existing gangs.
\c regression
SET DateStyle TO 'German';
SELECT * FROM guc_stale_check();
BEGIN;
SET LOCAL DateStyle TO DEFAULT;
COMMIT;
SELECT * FROM guc_stale_check();
BEGIN;
SET LOCAL DateStyle TO DEFAULT;
ROLLBACK;
SELECT * FROM guc_stale_check();
RESET DateStyle;
SET TIME ZONE 'Asia/Shanghai';
SELECT DISTINCT guc_stale_seg_setting('TimeZone') FROM gp_dist_random('gp_id');
BEGIN;
SET LOCAL TIME ZONE DEFAULT;
COMMIT;
SELECT current_setting('TimeZone') AS qd,
       (SELECT string_agg(s, ',') FROM
        (SELECT DISTINCT guc_stale_seg_setting('TimeZone') s FROM gp_dist_random('gp_id')) x) AS reader;
RESET TIME ZONE;
-- SET in a subtransaction that is rolled back.
CREATE FUNCTION guc_stale_subxact() RETURNS int LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        SET DateStyle TO 'German';
        PERFORM DISTINCT guc_stale_seg_setting('DateStyle') FROM gp_dist_random('gp_id');
        RAISE EXCEPTION 'undo';
    EXCEPTION WHEN raise_exception THEN
        NULL;
    END;
    RETURN 1;
END;
$$;
\c regression
BEGIN;
SELECT guc_stale_subxact();
COMMIT;
SELECT * FROM guc_stale_check();
DROP FUNCTION guc_stale_subxact();
DROP FUNCTION guc_stale_german();
DROP FUNCTION guc_stale_inside();
DROP FUNCTION guc_stale_check();
DROP TABLE guc_stale_w;
DROP FUNCTION guc_stale_seg_setting(text);

-- Test for resource management commands on log_statement='ddl'
-- Modify log_statement to 'ddl'.
SET log_statement = 'ddl';
-- We don't really modify resources config.
ALTER RESOURCE GROUP default_group SET concurrency -1;
ALTER RESOURCE QUEUE pg_default ACTIVE THRESHOLD -10;
-- Reset
RESET log_statement;

-- Try to set statement_mem > max_statement_mem
SET statement_mem = '4000MB';
RESET statement_mem;

-- enabling gp_force_random_redistribution makes sure random redistribution happens
-- only relevant to postgres optimizer
set optimizer = false;

create table t1_dist_rand(a int) distributed randomly;
create table t2_dist_rand(a int) distributed randomly;
create table t_dist_hash(a int) distributed by (a);

-- with the GUC turned off, redistribution won't happen (no redistribution motion)
set gp_force_random_redistribution = false;
explain insert into t2_dist_rand select * from t1_dist_rand;
explain insert into t2_dist_rand select * from t_dist_hash;

-- with the GUC turned on, redistribution would happen
set gp_force_random_redistribution = true;
explain insert into t2_dist_rand select * from t1_dist_rand;
explain insert into t2_dist_rand select * from t_dist_hash;

reset gp_force_random_redistribution;
reset optimizer;

-- Test that a GUC restore queued while an extended-protocol query is bound does
-- not commit the client's implicit transaction before Describe/Execute, which
-- dropped the unnamed portal and failed with 'portal "" does not exist', and
-- that the restore still reaches the segments once the transaction is done.
-- Both functions change and restore a synced GUC when they are constant-folded
-- at plan time.  guc_xq_dispatch also runs a query on the segments, so the QEs
-- it creates start with its DateStyle and need the restore afterwards.
-- current_setting() runs on the coordinator, so read the segments' value
-- through a volatile plpgsql function.
CREATE FUNCTION guc_xq_seg_setting(text) RETURNS text VOLATILE LANGUAGE plpgsql
AS $$ BEGIN RETURN current_setting($1); END; $$;
CREATE FUNCTION guc_xq_imm(int) RETURNS int IMMUTABLE LANGUAGE sql
SET search_path TO pg_catalog AS 'SELECT $1';
CREATE FUNCTION guc_xq_dispatch(int) RETURNS int IMMUTABLE LANGUAGE plpgsql
SET DateStyle TO 'German' AS $$
BEGIN
    PERFORM DISTINCT guc_xq_seg_setting('DateStyle') FROM gp_dist_random('gp_id');
    RETURN $1;
END;
$$;
\! ./guc_restore_extended_query dbname=regression
DROP FUNCTION guc_xq_imm(int);
DROP FUNCTION guc_xq_dispatch(int);
DROP FUNCTION guc_xq_seg_setting(text);
