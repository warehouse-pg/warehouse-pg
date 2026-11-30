-- Test to validate bitmap index is fine after crash recovery in-case
-- meta-page buffer eviction happens. There used to be bug if the
-- metapage is not present in shared buffers, it will not be fetched
-- from disk. Instead, a zeroed out page will be returned. A
-- subsequent flush of the metapage will lead to an inadvertent
-- overwrite.
1:CREATE EXTENSION IF NOT EXISTS gp_inject_fault;
-- skip FTS probes for this test to avoid segment being marked down on restart
1:SELECT gp_inject_fault_infinite('fts_probe', 'skip', dbid)
    FROM gp_segment_configuration WHERE role='p' AND content=-1;
1:SELECT gp_request_fts_probe_scan();
1:SELECT gp_wait_until_triggered_fault('fts_probe', 1, dbid)
    FROM gp_segment_configuration WHERE role='p' AND content=-1;

-- test setup
1:CREATE TABLE bm(a int);
1:CREATE INDEX ON bm USING bitmap (a);
-- pause checkpoint to make sure CRASH RECOVERY happens for bitmap index replay
1:SELECT gp_inject_fault_infinite('checkpoint', 'skip', dbid) FROM gp_segment_configuration WHERE role='p';
1:CHECKPOINT;

-- this insert's WAL we wish to replay
1:insert into bm select generate_series(1, 5000);
1U:select pg_relation_size(oid)/current_setting('block_size')::bigint from pg_class where relname = 'bm_a_idx';

-- set small shared_buffers to make sure META_PAGE of bitmap index evicts out
1U: ALTER SYSTEM set shared_buffers to 20;
1:SELECT pg_ctl(datadir, 'restart') from gp_segment_configuration where role = 'p' and content = 1;

-- force index scan and make sure the index is fine
2:SET enable_seqscan to off;
2:SELECT * FROM bm WHERE a < 10;

-- teardown cleanup for the test
1Uq:
1U:ALTER SYSTEM reset shared_buffers;
1Uq:
2:SELECT pg_ctl(datadir, 'restart') from gp_segment_configuration where role = 'p' and content = 1;
3:SELECT gp_inject_fault_infinite('checkpoint', 'reset', dbid) FROM gp_segment_configuration WHERE role='p';

3:SELECT gp_inject_fault('fts_probe', 'reset', dbid) FROM gp_segment_configuration WHERE role='p' AND content=-1;

-- Replaying an insert must leave the last bitmap page of a batch
-- without a next page.  The first insert after the checkpoint is replayed
-- from full-page images, so it takes a second one to replay the bitmap
-- words themselves.
4:SELECT gp_inject_fault_infinite('fts_probe', 'skip', dbid)
    FROM gp_segment_configuration WHERE role='p' AND content=-1;
4:SELECT gp_request_fts_probe_scan();
4:SELECT gp_wait_until_triggered_fault('fts_probe', 1, dbid)
    FROM gp_segment_configuration WHERE role='p' AND content=-1;
4:CREATE TABLE bm_next(a int, b int) DISTRIBUTED BY (a);
4:CREATE INDEX ON bm_next USING bitmap (b);
4:SELECT gp_inject_fault_infinite('checkpoint', 'skip', dbid) FROM gp_segment_configuration WHERE role='p';
4:CHECKPOINT;
4:INSERT INTO bm_next SELECT i, i % 10 FROM generate_series(1, 20000) i;
4:INSERT INTO bm_next SELECT i, i % 10 FROM generate_series(1, 2000) i;
4:SELECT pg_ctl(datadir, 'restart') from gp_segment_configuration where role = 'p' and content = 1;
5:SET enable_seqscan to off;
5:SET optimizer to off;
5:SET statement_timeout to '60s';
5:SELECT count(*) FROM bm_next WHERE b = 3;
5:INSERT INTO bm_next SELECT i, i % 10 FROM generate_series(1, 2000) i;
5:SELECT count(*) FROM bm_next WHERE b = 3;
5:DROP TABLE bm_next;
5:SELECT gp_inject_fault_infinite('checkpoint', 'reset', dbid) FROM gp_segment_configuration WHERE role='p';
5:SELECT gp_inject_fault('fts_probe', 'reset', dbid) FROM gp_segment_configuration WHERE role='p' AND content=-1;
4q:
5q:

-- Test bitmap index replay XLog after crash
-- More details could be found at https://github.com/greenplum-db/gpdb/issues/13517
drop table if exists test_bitmap;
create table test_bitmap(
    id int, type int
) distributed by (id);
insert into test_bitmap (id, type)
select 1, g % 1000 from generate_series(1, 3000000) g;
create index on test_bitmap using bitmap(type);
select count(*) from test_bitmap where type = 520;

-- start_ignore
! gpstop -rai;
-- end_ignore

0: select count(*) from test_bitmap where type = 520;
0: drop table test_bitmap;


-- Replaying a batch of bitmap words that spans several pages must set the
-- LOV item's tail to the last page of the batch, also when the pages are
-- restored from full-page images.  The index build writes each value's
-- words in one batch of a few new pages, which are logged as full-page
-- images, and the checkpoint fault keeps the restart replaying them.  With
-- the tail left at the first page, the insert after recovery appended to
-- the wrong page and the scan lost rows.  All rows are on one segment, the
-- one that is restarted.
6:SELECT gp_inject_fault_infinite('fts_probe', 'skip', dbid)
    FROM gp_segment_configuration WHERE role='p' AND content=-1;
6:SELECT gp_request_fts_probe_scan();
6:SELECT gp_wait_until_triggered_fault('fts_probe', 1, dbid)
    FROM gp_segment_configuration WHERE role='p' AND content=-1;
6:CREATE TABLE bm_tail(a int, b int) DISTRIBUTED BY (a);
6:INSERT INTO bm_tail SELECT 1, i % 2 FROM generate_series(1, 600000) i;
6:SELECT gp_inject_fault_infinite('checkpoint', 'skip', dbid) FROM gp_segment_configuration WHERE role='p';
6:CHECKPOINT;
6:CREATE INDEX ON bm_tail USING bitmap (b);
6:SELECT pg_ctl(datadir, 'restart') FROM gp_segment_configuration
    WHERE role = 'p' AND content = (SELECT gp_segment_id FROM bm_tail LIMIT 1);
-- Check the replayed tails before anything is inserted, as the insert path
-- would follow a stale tail to the last page and hide it: a tail page has
-- no next page.  With three segments, a = 1 is on content 1.
-- start_ignore
7:CREATE EXTENSION IF NOT EXISTS pageinspect;
-- end_ignore
1U:SELECT l.itemoffset, h.next_blkno
    FROM bm_lov_page_items('bm_tail_b_idx', 1) l,
         bm_bitmap_page_header('bm_tail_b_idx', l.lov_tail_blkno::int4) h
    WHERE l.lov_tail_blkno <> 4294967295 AND h.next_blkno <> 4294967295;
1Uq:
7:SET enable_seqscan to off;
7:SET optimizer to off;
7:SET statement_timeout to '60s';
7:INSERT INTO bm_tail SELECT 1, i % 2 FROM generate_series(1, 1000) i;
7:SELECT count(*) FROM bm_tail WHERE b = 1;
7:DROP TABLE bm_tail;
7:SELECT gp_inject_fault_infinite('checkpoint', 'reset', dbid) FROM gp_segment_configuration WHERE role='p';
7:SELECT gp_inject_fault('fts_probe', 'reset', dbid) FROM gp_segment_configuration WHERE role='p' AND content=-1;
6q:
7q:
