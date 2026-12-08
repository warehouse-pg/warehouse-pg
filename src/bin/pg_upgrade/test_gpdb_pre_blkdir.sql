-- Append-optimized tables for test_gpdb.sh to follow through an upgrade: see
-- test_gpdb_blkdir.sql.  Like test_gpdb_pre.sql, this runs against the
-- postgres database of the old cluster, and the schema stays behind there.
--
-- Every table has a block directory.  bd_idx has it from an index built after
-- the load.  The others have it from the blockdirectory option and have no
-- index, so that nothing but the option tells pg_upgrade that the directory
-- matters: a column-oriented table, a row-oriented one, and a partitioned
-- table whose two leaves take the option from the parent.
-- test_gpdb_post_blkdir.sql gives them their first index after the upgrade.
-- The small block size gives every table several blocks on each segment.

SET client_min_messages = warning;

DROP SCHEMA IF EXISTS upgrade_blkdir CASCADE;
CREATE SCHEMA upgrade_blkdir;
SET search_path = upgrade_blkdir;

CREATE TABLE bd_idx (id bigint, k int, t text)
	USING ao_column WITH (blocksize=8192) DISTRIBUTED BY (id);
CREATE TABLE bd_noidx (id bigint, k int, t text)
	USING ao_column WITH (blocksize=8192, blockdirectory=true) DISTRIBUTED BY (id);
CREATE TABLE bd_noidx_row (id bigint, k int, t text)
	USING ao_row WITH (blocksize=8192, blockdirectory=true) DISTRIBUTED BY (id);
CREATE TABLE bd_noidx_part (id bigint, k int, t text)
	USING ao_column WITH (blocksize=8192, blockdirectory=true) DISTRIBUTED BY (id)
	PARTITION BY RANGE (k) (START (1) END (70001) EVERY (35000));

INSERT INTO bd_idx
SELECT i, i, 'k' || lpad(i::text, 8, '0') FROM generate_series(1, 60000) i;
INSERT INTO bd_noidx SELECT * FROM bd_idx;
INSERT INTO bd_noidx_row SELECT * FROM bd_idx;
INSERT INTO bd_noidx_part SELECT * FROM bd_idx;

CREATE INDEX bd_idx_k ON bd_idx (k);
