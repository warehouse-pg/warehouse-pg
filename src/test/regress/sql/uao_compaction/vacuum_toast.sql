-- @Description Check that VACUUM keeps the toast table of an AO table small
--
-- Compaction moves the live rows out of a segment file.  The toast values
-- of a moved row must stay as they are, not be stored again with the old
-- copy left behind in the toast table, where nothing points to it.  And
-- VACUUM FULL must rewrite the toast table, as it does for a heap table.
-- The toast values of a dropped column must go away with the rows that
-- compaction moves or throws away.

CREATE TABLE uao_vacuum_toast (a INT, c TEXT) WITH (appendonly=true) DISTRIBUTED BY (a);
ALTER TABLE uao_vacuum_toast ALTER COLUMN c SET STORAGE EXTERNAL;

-- The number of values in the toast table, on all segments
CREATE FUNCTION uao_vacuum_toast_values(rel regclass DEFAULT 'uao_vacuum_toast')
RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
	n bigint;
BEGIN
	EXECUTE format('SELECT count(DISTINCT (gp_segment_id, chunk_id)) FROM gp_dist_random(%L)',
				   (SELECT reltoastrelid::regclass FROM pg_class
					WHERE oid = rel))
	INTO n;
	RETURN n;
END $$;

-- The relfilenodes of the toast table, on all segments
CREATE FUNCTION uao_vacuum_toast_filenodes() RETURNS oid[] LANGUAGE sql AS $$
	SELECT array_agg(pg_relation_filenode(reltoastrelid) ORDER BY gp_segment_id)
	FROM gp_dist_random('pg_class') WHERE oid = 'uao_vacuum_toast'::regclass
$$;

INSERT INTO uao_vacuum_toast SELECT i, repeat(md5(i::text), 400) FROM generate_series(1, 100) i;
ANALYZE uao_vacuum_toast;
SELECT uao_vacuum_toast_values();

-- A lazy VACUUM compacts and moves the 70 rows left
DELETE FROM uao_vacuum_toast WHERE a <= 30;
VACUUM uao_vacuum_toast;
SELECT uao_vacuum_toast_values();

-- VACUUM FULL compacts again, and rewrites the toast table
UPDATE uao_vacuum_toast SET c = repeat(md5((a + 1000)::text), 400) WHERE a > 90;
SELECT uao_vacuum_toast_values();
SELECT uao_vacuum_toast_filenodes() AS filenodes \gset
VACUUM FULL uao_vacuum_toast;
SELECT uao_vacuum_toast_values();
SELECT bool_and(o <> n) AS toast_rewritten
FROM unnest(:'filenodes'::oid[], uao_vacuum_toast_filenodes()) AS u(o, n);

SELECT count(*),
	   count(*) FILTER (WHERE c = repeat(md5((CASE WHEN a > 90 THEN a + 1000 ELSE a END)::text), 400)) AS intact
FROM uao_vacuum_toast;

-- Compaction moves the 60 rows that hold a value of the dropped column c
CREATE TABLE uao_vacuum_toast_dropped (a INT, c TEXT, b INT)
	WITH (appendonly=true) DISTRIBUTED BY (a);
ALTER TABLE uao_vacuum_toast_dropped ALTER COLUMN c SET STORAGE EXTERNAL;
INSERT INTO uao_vacuum_toast_dropped
	SELECT i, repeat(md5(i::text), 400), i FROM generate_series(1, 60) i;
ALTER TABLE uao_vacuum_toast_dropped DROP COLUMN c;
INSERT INTO uao_vacuum_toast_dropped SELECT i, i FROM generate_series(61, 90) i;
SELECT uao_vacuum_toast_values('uao_vacuum_toast_dropped');
DELETE FROM uao_vacuum_toast_dropped WHERE a > 60;
VACUUM uao_vacuum_toast_dropped;
SELECT uao_vacuum_toast_values('uao_vacuum_toast_dropped');

-- and throws away the 30 deleted rows that hold a value of the dropped column d
ALTER TABLE uao_vacuum_toast_dropped ADD COLUMN d TEXT;
ALTER TABLE uao_vacuum_toast_dropped ALTER COLUMN d SET STORAGE EXTERNAL;
INSERT INTO uao_vacuum_toast_dropped
	SELECT i, i, repeat(md5(i::text), 400) FROM generate_series(61, 90) i;
ALTER TABLE uao_vacuum_toast_dropped DROP COLUMN d;
SELECT uao_vacuum_toast_values('uao_vacuum_toast_dropped');
DELETE FROM uao_vacuum_toast_dropped WHERE a > 60;
VACUUM FULL uao_vacuum_toast_dropped;
SELECT uao_vacuum_toast_values('uao_vacuum_toast_dropped');

SELECT count(*), count(*) FILTER (WHERE b = a) AS intact FROM uao_vacuum_toast_dropped;

DROP FUNCTION uao_vacuum_toast_values(regclass);
DROP FUNCTION uao_vacuum_toast_filenodes();
