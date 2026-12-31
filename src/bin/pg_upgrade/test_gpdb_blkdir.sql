-- What test_gpdb.sh compares before and after an upgrade for the tables of
-- test_gpdb_pre_blkdir.sql.  The dumps cannot show a difference here: they
-- read the tables sequentially, and a block directory serves fetches through
-- an index.
--
-- Per table: the block directory (the number of its rows and a digest over
-- every row on every segment; for the partitioned table, of each leaf) and
-- all rows.  For bd_idx, also all rows fetched through the index.  The other
-- tables have no index; test_gpdb_post_blkdir.sql creates one after the
-- upgrade.

SET client_min_messages = warning;
SET search_path = upgrade_blkdir;
SET optimizer = off;

CREATE FUNCTION pg_temp.block_directory(tab regclass) RETURNS text AS $$
DECLARE
	dir oid;
	result text;
BEGIN
	SELECT blkdirrelid INTO dir FROM pg_catalog.pg_appendonly WHERE relid = tab;
	EXECUTE format(
		'SELECT count(*) || '' rows, '' || '
		'coalesce(md5(string_agg(gp_segment_id || ''/'' || segno || ''/'' || columngroup_no || ''/'' || '
		'first_row_no || ''/'' || md5(minipage), '','' '
		'ORDER BY gp_segment_id, segno, columngroup_no, first_row_no)), ''empty'') '
		'FROM gp_dist_random(%L)',
		dir::regclass::text) INTO result;
	RETURN result;
END
$$ LANGUAGE plpgsql;

SELECT 'bd_idx block directory: ' || pg_temp.block_directory('bd_idx');
SELECT 'bd_noidx block directory: ' || pg_temp.block_directory('bd_noidx');
SELECT 'bd_noidx_row block directory: ' || pg_temp.block_directory('bd_noidx_row');
SELECT 'bd_noidx_part leaf 1 block directory: ' || pg_temp.block_directory('bd_noidx_part_1_prt_1');
SELECT 'bd_noidx_part leaf 2 block directory: ' || pg_temp.block_directory('bd_noidx_part_1_prt_2');

SELECT 'bd_idx all rows: ' || count(*) || ' ' || md5(string_agg(concat_ws('/', id, k, t), ',' ORDER BY id))
FROM bd_idx;
SELECT 'bd_noidx all rows: ' || count(*) || ' ' || md5(string_agg(concat_ws('/', id, k, t), ',' ORDER BY id))
FROM bd_noidx;
SELECT 'bd_noidx_row all rows: ' || count(*) || ' ' || md5(string_agg(concat_ws('/', id, k, t), ',' ORDER BY id))
FROM bd_noidx_row;
SELECT 'bd_noidx_part all rows: ' || count(*) || ' ' || md5(string_agg(concat_ws('/', id, k, t), ',' ORDER BY id))
FROM bd_noidx_part;

SET enable_seqscan = off;

SELECT 'bd_idx through the index: ' || count(*) || ' rows, sum(id) ' || sum(id) FROM bd_idx WHERE k > 0;
