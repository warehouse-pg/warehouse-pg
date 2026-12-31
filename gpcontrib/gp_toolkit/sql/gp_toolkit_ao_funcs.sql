-- Run some basic tests on the gp_toolkit functions that deal with AO segfiles.
-- The exact output varies depending on cluster configuration and concurrent
-- activity in the system, so for most functions, we only do count(*). That
-- at least verifies that they don't crash.

-- Create test tables
--
-- We use DISTRIBUTED BY (c), and have the same c value in all the rows, to
-- put all the rows on the same segment. That way, the test output doesn't
-- depend on the number of segments.

DROP TABLE IF EXISTS toolkit_ao_test;
CREATE TABLE toolkit_ao_test (a INT, b INT, c INT)
  WITH (appendonly=true) DISTRIBUTED BY (c);
CREATE INDEX ON toolkit_ao_test(a);
INSERT INTO toolkit_ao_test SELECT i as a, i as b, 1 FROM generate_series(1,20) AS i;
UPDATE toolkit_ao_test SET b = 0 WHERE a = 1;
DELETE FROM toolkit_ao_test WHERE a = 2;

DROP TABLE IF EXISTS toolkit_aocs_test;
CREATE TABLE toolkit_aocs_test (a INT, b INT, C INT)
  WITH (appendonly=true, orientation=column) DISTRIBUTED BY (c);
CREATE INDEX ON toolkit_aocs_test(a);
INSERT INTO toolkit_aocs_test SELECT i as a, i as b FROM generate_series(1,20) AS i;
UPDATE toolkit_aocs_test SET b = 0 WHERE a = 1;
DELETE FROM toolkit_aocs_test WHERE a = 2;

-- Investigate them with the gp_toolkit functions
SELECT count(*) FROM gp_toolkit.__gp_aoseg_history('toolkit_ao_test');
SELECT count(*) FROM gp_toolkit.__gp_aocsseg('toolkit_aocs_test');
SELECT count(*) FROM gp_toolkit.__gp_aocsseg_history('toolkit_aocs_test');
SELECT count(*) FROM gp_toolkit.__gp_aoseg_history('toolkit_ao_test');
SELECT * FROM gp_toolkit.__gp_aovisimap('toolkit_ao_test');
SELECT count(*) FROM gp_toolkit.__gp_aovisimap_hidden_info('toolkit_ao_test');
SELECT * FROM gp_toolkit.__gp_aovisimap_entry('toolkit_ao_test');
SELECT count(*) FROM gp_toolkit.__gp_aoseg('toolkit_ao_test');
SELECT * FROM gp_toolkit.__gp_aoblkdir('toolkit_ao_test');
SELECT * FROM gp_toolkit.__gp_aoblkdir('toolkit_aocs_test');

CREATE TABLE toolkit_heap_test (a INT) DISTRIBUTED BY (a);
SELECT count(*) FROM gp_toolkit.__gp_aocsseg_history('toolkit_heap_test');
DROP TABLE toolkit_heap_test;

-- The same, but on the segments.
SELECT (t).* FROM (
  SELECT gp_toolkit.__gp_aovisimap('toolkit_ao_test') AS t FROM gp_dist_random('gp_id')
) AS x;
SELECT (t).segno, (t).first_row_num, (t).hidden_tupcount >= 1 as hidden_tupcount_nonzero, (t).bitmap like '01%' as bitmap_starts_with_01 FROM (
  SELECT gp_toolkit.__gp_aovisimap_entry('toolkit_ao_test') AS t FROM gp_dist_random('gp_id')
) AS x;
SELECT (t).* FROM (
  SELECT gp_toolkit.__gp_aoblkdir('toolkit_ao_test') AS t FROM gp_dist_random('gp_id')
) AS x;
SELECT (t).* FROM (
  SELECT gp_toolkit.__gp_aoblkdir('toolkit_aocs_test') AS t FROM gp_dist_random('gp_id')
) AS x;

-- A role without SELECT privilege on the table must not be able to read its
-- append-optimized metadata through these diagnostic functions.  The table
-- owner and superusers are unaffected.  (Each call must raise
-- insufficient_privilege, not return rows; the loop normalizes the error so
-- the output does not depend on which segment rejects the call.)
DROP ROLE IF EXISTS toolkit_ao_unpriv;
CREATE ROLE toolkit_ao_unpriv;
SET ROLE toolkit_ao_unpriv;
DO $$
DECLARE
  qs text[] := ARRAY[
    'SELECT 1 FROM gp_toolkit.__gp_aoseg(''toolkit_ao_test'')',
    'SELECT 1 FROM gp_toolkit.__gp_aoseg_history(''toolkit_ao_test'')',
    'SELECT 1 FROM gp_toolkit.__gp_aocsseg(''toolkit_aocs_test'')',
    'SELECT 1 FROM gp_toolkit.__gp_aocsseg_history(''toolkit_aocs_test'')',
    'SELECT 1 FROM gp_toolkit.__gp_aovisimap(''toolkit_ao_test'')',
    'SELECT 1 FROM gp_toolkit.__gp_aovisimap_hidden_info(''toolkit_ao_test'')',
    'SELECT 1 FROM gp_toolkit.__gp_aovisimap_entry(''toolkit_ao_test'')',
    'SELECT 1 FROM gp_toolkit.__gp_aoblkdir(''toolkit_ao_test'')' ];
  q text;
BEGIN
  FOREACH q IN ARRAY qs LOOP
    BEGIN
      EXECUTE q;
      RAISE NOTICE 'LEAK: %', q;
    EXCEPTION WHEN insufficient_privilege THEN
      RAISE NOTICE 'denied';
    END;
  END LOOP;
END $$;
RESET ROLE;

-- Once SELECT is granted, an authorized non-owner must see exactly what the
-- owner/superuser sees: the returned data is identical (it is the same physical
-- table; privilege does not change its contents).  The segment functions
-- (__gp_aoseg/__gp_aocsseg) are additionally required to be non-empty for this
-- fixture; the visibility-map and block-directory functions may legitimately be
-- empty depending on the data and execution location, so for those we only
-- require that the authorized result matches the superuser result.
GRANT SELECT ON toolkit_ao_test   TO toolkit_ao_unpriv;
GRANT SELECT ON toolkit_aocs_test TO toolkit_ao_unpriv;
DO $$
DECLARE
  -- For each function, aggregate its whole result into one deterministic text
  -- (rows ordered) so we can compare the exact rows the owner and the
  -- authorized role see.  An empty result aggregates to NULL.
  qs text[] := ARRAY[
    'SELECT string_agg(x::text, '','' ORDER BY x::text) FROM gp_toolkit.__gp_aoseg(''toolkit_ao_test'') x',
    'SELECT string_agg(x::text, '','' ORDER BY x::text) FROM gp_toolkit.__gp_aoseg_history(''toolkit_ao_test'') x',
    'SELECT string_agg(x::text, '','' ORDER BY x::text) FROM gp_toolkit.__gp_aocsseg(''toolkit_aocs_test'') x',
    'SELECT string_agg(x::text, '','' ORDER BY x::text) FROM gp_toolkit.__gp_aocsseg_history(''toolkit_aocs_test'') x',
    'SELECT string_agg(x::text, '','' ORDER BY x::text) FROM gp_toolkit.__gp_aovisimap(''toolkit_ao_test'') x',
    'SELECT string_agg(x::text, '','' ORDER BY x::text) FROM gp_toolkit.__gp_aovisimap_hidden_info(''toolkit_ao_test'') x',
    'SELECT string_agg(x::text, '','' ORDER BY x::text) FROM gp_toolkit.__gp_aovisimap_entry(''toolkit_ao_test'') x',
    'SELECT string_agg(x::text, '','' ORDER BY x::text) FROM gp_toolkit.__gp_aoblkdir(''toolkit_ao_test'') x' ];
  i int;
  s_owner text;
  s_role  text;
  all_match      boolean := true;
  aoseg_nonempty   boolean;
  aocsseg_nonempty boolean;
BEGIN
  FOR i IN 1 .. array_length(qs, 1) LOOP
    EXECUTE qs[i] INTO s_owner;
    SET LOCAL ROLE toolkit_ao_unpriv;
    EXECUTE qs[i] INTO s_role;
    RESET ROLE;
    IF s_owner IS DISTINCT FROM s_role THEN
      all_match := false;
    END IF;
    IF i = 1 THEN aoseg_nonempty   := (s_owner IS NOT NULL); END IF;
    IF i = 3 THEN aocsseg_nonempty := (s_owner IS NOT NULL); END IF;
  END LOOP;
  RAISE NOTICE 'authorized result matches owner for all functions = %', all_match;
  RAISE NOTICE '__gp_aoseg nonempty = %',   aoseg_nonempty;
  RAISE NOTICE '__gp_aocsseg nonempty = %', aocsseg_nonempty;
END $$;

-- gp_column_size / gp_column_size_summary must stay usable for a non-superuser.
-- get_column_size() filters out AOCO tables the caller cannot SELECT, so the
-- views return the caller's authorized rows rather than failing the whole query
-- with a permission error.
CREATE TABLE toolkit_cs_ok (a int, b int)
  WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
CREATE TABLE toolkit_cs_no (a int, b int)
  WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
INSERT INTO toolkit_cs_ok SELECT i, i FROM generate_series(1, 20) i;
INSERT INTO toolkit_cs_no SELECT i, i FROM generate_series(1, 20) i;
GRANT SELECT ON toolkit_cs_ok TO toolkit_ao_unpriv;
SET ROLE toolkit_ao_unpriv;
-- only the authorized table is present, and the query does not error
SELECT relname, count(*) > 0 AS has_rows
  FROM gp_toolkit.gp_column_size
  WHERE relname IN ('toolkit_cs_ok', 'toolkit_cs_no')
  GROUP BY relname ORDER BY relname;
SELECT relname
  FROM gp_toolkit.gp_column_size_summary
  WHERE relname IN ('toolkit_cs_ok', 'toolkit_cs_no')
  GROUP BY relname ORDER BY relname;
RESET ROLE;
-- a superuser still sees both
SELECT relname
  FROM gp_toolkit.gp_column_size_summary
  WHERE relname IN ('toolkit_cs_ok', 'toolkit_cs_no')
  GROUP BY relname ORDER BY relname;
DROP TABLE toolkit_cs_ok, toolkit_cs_no;

REVOKE ALL ON toolkit_ao_test, toolkit_aocs_test FROM toolkit_ao_unpriv;
DROP ROLE toolkit_ao_unpriv;
