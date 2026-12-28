-- ALTER TABLE ADD COLUMN and ALTER COLUMN TYPE on a column-oriented
-- append-optimized table, in a REPEATABLE READ transaction, after another
-- session changed the table.  The transaction snapshot would see the old and
-- the new pg_aocsseg row of a segment file, and scans would return its rows
-- twice.  The ALTER must fail with a serialization error instead.

CREATE TABLE aoco_alter_rr (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
-- one segment holds all rows
INSERT INTO aoco_alter_rr SELECT 1, i FROM generate_series(1, 10) i;
DELETE FROM aoco_alter_rr WHERE b > 5;

-- INSERT, then ADD COLUMN
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM aoco_alter_rr;
2: INSERT INTO aoco_alter_rr VALUES (1, 6);
1: ALTER TABLE aoco_alter_rr ADD COLUMN c int DEFAULT 7;
1: ROLLBACK;

-- INSERT, then ALTER COLUMN TYPE
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM aoco_alter_rr;
2: INSERT INTO aoco_alter_rr VALUES (1, 6);
1: ALTER TABLE aoco_alter_rr ALTER COLUMN b TYPE bigint;
1: ROLLBACK;

-- DELETE, then ADD COLUMN
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM aoco_alter_rr;
2: DELETE FROM aoco_alter_rr WHERE b = 5;
1: ALTER TABLE aoco_alter_rr ADD COLUMN c int DEFAULT 7;
1: ROLLBACK;

-- DELETE, then ALTER COLUMN TYPE
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM aoco_alter_rr;
2: DELETE FROM aoco_alter_rr WHERE b = 4;
1: ALTER TABLE aoco_alter_rr ALTER COLUMN b TYPE bigint;
1: ROLLBACK;

-- VACUUM, then ADD COLUMN
-- (dead rows, so that VACUUM moves the live ones to another segment file)
INSERT INTO aoco_alter_rr SELECT 1, i FROM generate_series(11, 20) i;
DELETE FROM aoco_alter_rr WHERE b > 10;
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM aoco_alter_rr;
2: VACUUM aoco_alter_rr;
1: ALTER TABLE aoco_alter_rr ADD COLUMN c int DEFAULT 7;
1: ROLLBACK;

-- VACUUM, then ALTER COLUMN TYPE
-- (dead rows, so that VACUUM moves the live ones to another segment file)
INSERT INTO aoco_alter_rr SELECT 1, i FROM generate_series(11, 20) i;
DELETE FROM aoco_alter_rr WHERE b > 10;
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM aoco_alter_rr;
2: VACUUM aoco_alter_rr;
1: ALTER TABLE aoco_alter_rr ALTER COLUMN b TYPE bigint;
1: ROLLBACK;

-- A retry has a new snapshot.  The transaction's own writes, before the ALTER
-- and by the ALTER itself, are no conflict.
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM aoco_alter_rr;
1: INSERT INTO aoco_alter_rr VALUES (1, 100);
1: ALTER TABLE aoco_alter_rr ADD COLUMN c int DEFAULT 7;
1: ALTER TABLE aoco_alter_rr ADD COLUMN d int DEFAULT 8, ALTER COLUMN b TYPE bigint;
1: SELECT * FROM aoco_alter_rr ORDER BY b;
1: SELECT count(*) FROM aoco_alter_rr;
1: COMMIT;

-- A concurrent change is no conflict in a READ COMMITTED transaction.
1: BEGIN;
1: SELECT count(*) FROM aoco_alter_rr;
2: INSERT INTO aoco_alter_rr VALUES (1, 101, 7, 8);
1: ALTER TABLE aoco_alter_rr ADD COLUMN e int DEFAULT 9, ALTER COLUMN c TYPE bigint;
1: SELECT * FROM aoco_alter_rr ORDER BY b;
1: COMMIT;

-- The ALTER is the first statement and waits for the table lock: its
-- snapshot is older than the change it waited for.
2: BEGIN;
2: INSERT INTO aoco_alter_rr VALUES (1, 102, 7, 8, 9);
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1&: ALTER TABLE aoco_alter_rr ADD COLUMN f int DEFAULT 10;
2: COMMIT;
1<:
1: ROLLBACK;

2: SELECT * FROM aoco_alter_rr ORDER BY b;
1q:
2q:
DROP TABLE aoco_alter_rr;
