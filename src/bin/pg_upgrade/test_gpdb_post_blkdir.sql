-- Run by test_gpdb.sh against the upgraded cluster, after everything that is
-- compared with the old cluster has been recorded: this file writes.
--
-- bd_noidx, bd_noidx_row and bd_noidx_part (test_gpdb_pre_blkdir.sql) have a
-- block directory and no index.  Here each is written to and then gets its
-- first index.  An index build fills in the block directory only when it
-- finds it empty, so the rows loaded before the upgrade can be fetched
-- through the new index only if their directory entries came through with
-- the table.  The rows for bd_noidx_part go to both of its leaves.

SET client_min_messages = warning;
SET search_path = upgrade_blkdir;
SET optimizer = off;

INSERT INTO bd_noidx
SELECT i, i, 'k' || lpad(i::text, 8, '0') FROM generate_series(60001, 61000) i;
INSERT INTO bd_noidx_row
SELECT i, i, 'k' || lpad(i::text, 8, '0') FROM generate_series(60001, 61000) i;
INSERT INTO bd_noidx_part
SELECT i, (i - 60000) * 60, 'k' || lpad(i::text, 8, '0') FROM generate_series(60001, 61000) i;

CREATE INDEX bd_noidx_k ON bd_noidx (k);
CREATE INDEX bd_noidx_row_k ON bd_noidx_row (k);
CREATE INDEX bd_noidx_part_k ON bd_noidx_part (k);

DO $$
DECLARE
	tab text;
	sequential bigint;
	through_index bigint;
BEGIN
	FOREACH tab IN ARRAY ARRAY['bd_noidx', 'bd_noidx_row', 'bd_noidx_part'] LOOP
		PERFORM set_config('enable_seqscan', 'on', false);
		PERFORM set_config('enable_indexscan', 'off', false);
		PERFORM set_config('enable_indexonlyscan', 'off', false);
		PERFORM set_config('enable_bitmapscan', 'off', false);
		EXECUTE format('SELECT count(*) FROM %I', tab) INTO sequential;

		PERFORM set_config('enable_seqscan', 'off', false);
		PERFORM set_config('enable_indexscan', 'on', false);
		PERFORM set_config('enable_indexonlyscan', 'on', false);
		PERFORM set_config('enable_bitmapscan', 'on', false);
		EXECUTE format('SELECT count(*) FROM %I WHERE k > 0', tab) INTO through_index;

		IF sequential <> 61000 OR through_index <> sequential THEN
			RAISE EXCEPTION '%: % rows by a sequential scan, % through the index created after the upgrade, 61000 expected',
				tab, sequential, through_index;
		END IF;
	END LOOP;
END
$$;
