/* gpcontrib/gp_toolkit/gp_toolkit--1.10--1.11.sql */

-- complain if script is sourced in psql, rather than via ALTER EXTENSION
\echo Use "ALTER EXTENSION gp_toolkit UPDATE TO '1.11'" to load this file. \quit

--------------------------------------------------------------------------------
-- @function:
--        gp_toolkit.get_column_size
--
-- @in:
--        oid - the oid of an append-optimized, column-oriented table
--
-- @out:
--        int - segment id
--        int - attribute number
--        bigint - on-disk size
--        bigint - uncompressed size
--        numeric - compression ratio
--
-- @doc:
--        Report per-segment, per-column storage size for a column-oriented
--        append-optimized table.  This reads the table's append-optimized
--        metadata (via __gp_aocsseg), so it is restricted to callers that may
--        SELECT the table.  Callers without that privilege get an empty result
--        for the table rather than an error, so the gp_column_size and
--        gp_column_size_summary views -- which call this function for every
--        candidate table -- still return the caller's authorized rows instead
--        of failing the whole query.
--
--------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION gp_toolkit.get_column_size(ao_oid oid,
    OUT segment int,
    OUT attnum int,
    OUT size bigint,
    OUT size_uncompressed bigint,
    OUT compression_ratio numeric)
    RETURNS SETOF RECORD AS $$
DECLARE
    ao_rec RECORD;
BEGIN
    -- Only expose storage metadata for tables the caller may SELECT.  Skip the
    -- rest silently so the column-size views degrade to the caller's
    -- authorized tables instead of erroring out.
    IF NOT has_table_privilege(ao_oid, 'SELECT') THEN
        RETURN;
    END IF;

    FOR ao_rec IN
    SELECT segment_id, column_num, sum(eof) AS size, sum(eof_uncompressed) AS size_uncompressed
    FROM gp_toolkit.__gp_aocsseg(ao_oid) GROUP BY segment_id, column_num LOOP
        segment := ao_rec.segment_id;
        attnum := ao_rec.column_num + 1; -- user attributes start at attnum=1
        size := ao_rec.size;
        size_uncompressed := ao_rec.size_uncompressed;
        compression_ratio := round(size_uncompressed::numeric / size::numeric, 2);
        RETURN NEXT;
    END LOOP;
    RETURN;
END;
$$
LANGUAGE plpgsql;

-- Intentionally no GRANT here.  CREATE OR REPLACE FUNCTION keeps the existing
-- ACL, so a fresh install still carries the PUBLIC EXECUTE granted in
-- gp_toolkit--1.3.sql, while an upgrade preserves whatever the administrator
-- has configured.  Re-granting to PUBLIC here would silently undo a prior
-- REVOKE EXECUTE ... FROM PUBLIC on an existing installation.
