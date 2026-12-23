-- A write in a transaction that wrote the table's pg_class row goes to the
-- reserved segfile 0.  If the table was not created in this transaction,
-- segfile 0 may be awaiting drop after a VACUUM (after GRANT, ADD COLUMN or
-- SET TABLESPACE), or its pg_aoseg row may be locked or updated by a VACUUM;
-- the write must then pick another segfile, not fail.

CREATE EXTENSION IF NOT EXISTS gp_inject_fault;

-- Row and column tables, created and loaded in one transaction, so their
-- rows land in segfile 0.
1: BEGIN;
1: CREATE TABLE ao_reserved_row (a int, b int) WITH (appendonly=true) DISTRIBUTED BY (a);
1: INSERT INTO ao_reserved_row SELECT 1, i FROM generate_series(1, 10) i;
1: CREATE TABLE ao_reserved_col (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
1: INSERT INTO ao_reserved_col SELECT 1, i FROM generate_series(1, 10) i;
1: COMMIT;
1: DELETE FROM ao_reserved_row;
1: DELETE FROM ao_reserved_col;

-- VACUUM compacts segfile 0 but cannot drop it while session 2 holds a lock,
-- so segfile 0 is left awaiting drop (state 2).
2: BEGIN;
2: SELECT count(*) FROM ao_reserved_row;
2: SELECT count(*) FROM ao_reserved_col;
1: VACUUM ao_reserved_row;
1: VACUUM ao_reserved_col;
2: END;
1: SELECT segment_id, segno, state FROM gp_toolkit.__gp_aoseg('ao_reserved_row') WHERE segno = 0;
1: SELECT segment_id, segno, column_num, state FROM gp_toolkit.__gp_aocsseg('ao_reserved_col') WHERE segno = 0;

-- GRANT, then write, in one transaction.
1: BEGIN;
1: GRANT SELECT ON ao_reserved_row TO public;
1: INSERT INTO ao_reserved_row VALUES (1, 100);
1: UPDATE ao_reserved_row SET b = b + 1 WHERE a = 1;
1: COMMIT;

-- ADD COLUMN (no rewrite), then write, in one transaction.
1: BEGIN;
1: ALTER TABLE ao_reserved_row ADD COLUMN c int;
1: INSERT INTO ao_reserved_row VALUES (1, 200, 2);
1: DELETE FROM ao_reserved_row WHERE b = 200;
1: COMMIT;
1: BEGIN;
1: ALTER TABLE ao_reserved_col ADD COLUMN c int;
1: INSERT INTO ao_reserved_col VALUES (1, 300, 3);
1: COMMIT;

-- The writes went to a new segfile; segfile 0 is still awaiting drop.
1: SELECT * FROM ao_reserved_row;
1: SELECT * FROM ao_reserved_col;
1: SELECT segment_id, segno, tupcount > 0 AS has_rows, state FROM gp_toolkit.__gp_aoseg('ao_reserved_row') ORDER BY segment_id, segno;
1: SELECT segment_id, segno, column_num, tupcount > 0 AS has_rows, state FROM gp_toolkit.__gp_aocsseg('ao_reserved_col') ORDER BY segment_id, segno, column_num;

-- SET TABLESPACE gives the table a new relfilenode but copies segfile 0 as it
-- is, still awaiting drop: the write in the same transaction picks another
-- segfile.
!\retcode rm -rf /tmp/ao_reserved_segno_tblspace;
!\retcode mkdir -p /tmp/ao_reserved_segno_tblspace;
1: CREATE TABLESPACE ao_reserved_segno_tblspace LOCATION '/tmp/ao_reserved_segno_tblspace';
1: BEGIN;
1: ALTER TABLE ao_reserved_row SET TABLESPACE ao_reserved_segno_tblspace;
1: INSERT INTO ao_reserved_row VALUES (1, 210, 21);
1: COMMIT;
1: BEGIN;
1: ALTER TABLE ao_reserved_col SET TABLESPACE ao_reserved_segno_tblspace;
1: INSERT INTO ao_reserved_col VALUES (1, 310, 31);
1: COMMIT;
1: SELECT * FROM ao_reserved_row ORDER BY b;
1: SELECT * FROM ao_reserved_col ORDER BY b;
1: SELECT segment_id, segno, tupcount > 0 AS has_rows, state FROM gp_toolkit.__gp_aoseg('ao_reserved_row') ORDER BY segment_id, segno;
1: SELECT segment_id, segno, column_num, tupcount > 0 AS has_rows, state FROM gp_toolkit.__gp_aocsseg('ao_reserved_col') ORDER BY segment_id, segno, column_num;

-- Writes that follow new storage in the same transaction still use segfile 0.
1: BEGIN;
1: TRUNCATE ao_reserved_row;
1: INSERT INTO ao_reserved_row VALUES (1, 400, 4);
1: COMMIT;
1: SELECT segment_id, segno, tupcount > 0 AS has_rows, state FROM gp_toolkit.__gp_aoseg('ao_reserved_row') ORDER BY segment_id, segno;
1: BEGIN;
1: CREATE TABLE ao_reserved_ctas WITH (appendonly=true) AS SELECT * FROM ao_reserved_row DISTRIBUTED BY (a);
1: INSERT INTO ao_reserved_ctas VALUES (1, 500, 5);
1: COMMIT;
1: SELECT segment_id, segno, tupcount, state FROM gp_toolkit.__gp_aoseg('ao_reserved_ctas') ORDER BY segment_id, segno;

-- Segfile 0 can also look usable while a VACUUM that is compacting it holds
-- the lock on its pg_aoseg row.
1: BEGIN;
1: CREATE TABLE ao_reserved_busy_row (a int, b int) WITH (appendonly=true) DISTRIBUTED BY (a);
1: INSERT INTO ao_reserved_busy_row SELECT 1, i FROM generate_series(1, 10) i;
1: CREATE TABLE ao_reserved_busy_col (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
1: INSERT INTO ao_reserved_busy_col SELECT 1, i FROM generate_series(1, 10) i;
1: COMMIT;
1: DELETE FROM ao_reserved_busy_row;
1: DELETE FROM ao_reserved_busy_col;
1: SELECT gp_inject_fault('vacuum_ao_after_compact', 'suspend', dbid) FROM gp_segment_configuration WHERE role = 'p' AND content = 1;
2&: VACUUM ao_reserved_busy_row;
1: SELECT gp_wait_until_triggered_fault('vacuum_ao_after_compact', 1, dbid) FROM gp_segment_configuration WHERE role = 'p' AND content = 1;
1: BEGIN;
1: GRANT SELECT ON ao_reserved_busy_row TO public;
1: INSERT INTO ao_reserved_busy_row VALUES (1, 100);
1: COMMIT;
1: SELECT gp_inject_fault('vacuum_ao_after_compact', 'reset', dbid) FROM gp_segment_configuration WHERE role = 'p' AND content = 1;
2<:
1: SELECT gp_inject_fault('vacuum_ao_after_compact', 'suspend', dbid) FROM gp_segment_configuration WHERE role = 'p' AND content = 1;
2&: VACUUM ao_reserved_busy_col;
1: SELECT gp_wait_until_triggered_fault('vacuum_ao_after_compact', 1, dbid) FROM gp_segment_configuration WHERE role = 'p' AND content = 1;
1: BEGIN;
1: GRANT SELECT ON ao_reserved_busy_col TO public;
1: INSERT INTO ao_reserved_busy_col VALUES (1, 100);
1: COMMIT;
1: SELECT gp_inject_fault('vacuum_ao_after_compact', 'reset', dbid) FROM gp_segment_configuration WHERE role = 'p' AND content = 1;
2<:
1: SELECT * FROM ao_reserved_busy_row;
1: SELECT * FROM ao_reserved_busy_col;
1: SELECT segment_id, segno, tupcount > 0 AS has_rows, state FROM gp_toolkit.__gp_aoseg('ao_reserved_busy_row') ORDER BY segment_id, segno;
1: SELECT segment_id, segno, column_num, tupcount > 0 AS has_rows, state FROM gp_toolkit.__gp_aocsseg('ao_reserved_busy_col') ORDER BY segment_id, segno, column_num;

-- A REPEATABLE READ transaction still sees the pg_aoseg row that segfile 0
-- had before a later VACUUM updated it.
1: BEGIN;
1: CREATE TABLE ao_reserved_snap_row (a int, b int) WITH (appendonly=true) DISTRIBUTED BY (a);
1: INSERT INTO ao_reserved_snap_row SELECT 1, i FROM generate_series(1, 10) i;
1: CREATE TABLE ao_reserved_snap_col (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
1: INSERT INTO ao_reserved_snap_col SELECT 1, i FROM generate_series(1, 10) i;
1: COMMIT;
1: DELETE FROM ao_reserved_snap_row;
1: DELETE FROM ao_reserved_snap_col;
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM ao_reserved_snap_row;
1: SELECT count(*) FROM ao_reserved_snap_col;
2: VACUUM ao_reserved_snap_row;
2: VACUUM ao_reserved_snap_col;
1: GRANT SELECT ON ao_reserved_snap_row TO public;
1: INSERT INTO ao_reserved_snap_row VALUES (1, 200);
1: GRANT SELECT ON ao_reserved_snap_col TO public;
1: INSERT INTO ao_reserved_snap_col VALUES (1, 200);
1: COMMIT;
1: SELECT * FROM ao_reserved_snap_row;
1: SELECT * FROM ao_reserved_snap_col;
1: SELECT segment_id, segno, tupcount > 0 AS has_rows, state FROM gp_toolkit.__gp_aoseg('ao_reserved_snap_row') ORDER BY segment_id, segno;
1: SELECT segment_id, segno, column_num, tupcount > 0 AS has_rows, state FROM gp_toolkit.__gp_aocsseg('ao_reserved_snap_col') ORDER BY segment_id, segno, column_num;

1: DROP TABLE ao_reserved_row;
1: DROP TABLE ao_reserved_col;
1: DROP TABLE ao_reserved_ctas;
1: DROP TABLE ao_reserved_busy_row;
1: DROP TABLE ao_reserved_busy_col;
1: DROP TABLE ao_reserved_snap_row;
1: DROP TABLE ao_reserved_snap_col;
-- Keep the (now empty) directory: a mirror that replays the CREATE TABLESPACE
-- again after a restart needs it.
1: DROP TABLESPACE ao_reserved_segno_tblspace;
