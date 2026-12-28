-- CLUSTER and ALTER TABLE REPACK of an append-optimized table must copy the
-- rows that were committed while the command waited for the table lock, or
-- after the snapshot of a REPEATABLE READ transaction.

CREATE TABLE ao_cluster_row (a int, b int) WITH (appendonly=true, orientation=row) DISTRIBUTED BY (a);
CREATE INDEX ao_cluster_row_b ON ao_cluster_row (b);
INSERT INTO ao_cluster_row SELECT i, i FROM generate_series(1, 5) i;

-- CLUSTER waits for the lock of a transaction that inserts and deletes rows
1: BEGIN;
1: INSERT INTO ao_cluster_row SELECT i, i FROM generate_series(111, 113) i;
1: DELETE FROM ao_cluster_row WHERE b = 1;
2&: CLUSTER ao_cluster_row USING ao_cluster_row_b;
1: COMMIT;
2<:
2: SELECT * FROM ao_cluster_row ORDER BY b;

-- CLUSTER in a REPEATABLE READ transaction, which also wrote to the table
2: BEGIN ISOLATION LEVEL REPEATABLE READ;
2: SELECT count(*) FROM ao_cluster_row;
1: INSERT INTO ao_cluster_row VALUES (121, 121);
2: INSERT INTO ao_cluster_row VALUES (122, 122);
2: CLUSTER ao_cluster_row USING ao_cluster_row_b;
2: COMMIT;
2: SELECT * FROM ao_cluster_row ORDER BY b;

-- REPACK waits for the lock of a transaction that inserts and deletes rows
1: BEGIN;
1: INSERT INTO ao_cluster_row SELECT i, i FROM generate_series(131, 133) i;
1: DELETE FROM ao_cluster_row WHERE b = 2;
2&: ALTER TABLE ao_cluster_row REPACK BY COLUMNS (b);
1: COMMIT;
2<:
2: SELECT * FROM ao_cluster_row ORDER BY b;

-- REPACK in a REPEATABLE READ transaction, which also wrote to the table
2: BEGIN ISOLATION LEVEL REPEATABLE READ;
2: SELECT count(*) FROM ao_cluster_row;
1: INSERT INTO ao_cluster_row VALUES (141, 141);
2: INSERT INTO ao_cluster_row VALUES (142, 142);
2: ALTER TABLE ao_cluster_row REPACK BY COLUMNS (b);
2: COMMIT;
2: SELECT * FROM ao_cluster_row ORDER BY b;

2: DROP TABLE ao_cluster_row;

CREATE TABLE ao_cluster_col (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
CREATE INDEX ao_cluster_col_b ON ao_cluster_col (b);
INSERT INTO ao_cluster_col SELECT i, i FROM generate_series(1, 5) i;

-- CLUSTER waits for the lock of a transaction that inserts and deletes rows
1: BEGIN;
1: INSERT INTO ao_cluster_col SELECT i, i FROM generate_series(111, 113) i;
1: DELETE FROM ao_cluster_col WHERE b = 1;
2&: CLUSTER ao_cluster_col USING ao_cluster_col_b;
1: COMMIT;
2<:
2: SELECT * FROM ao_cluster_col ORDER BY b;

-- CLUSTER in a REPEATABLE READ transaction, which also wrote to the table
2: BEGIN ISOLATION LEVEL REPEATABLE READ;
2: SELECT count(*) FROM ao_cluster_col;
1: INSERT INTO ao_cluster_col VALUES (121, 121);
2: INSERT INTO ao_cluster_col VALUES (122, 122);
2: CLUSTER ao_cluster_col USING ao_cluster_col_b;
2: COMMIT;
2: SELECT * FROM ao_cluster_col ORDER BY b;

-- REPACK waits for the lock of a transaction that inserts and deletes rows
1: BEGIN;
1: INSERT INTO ao_cluster_col SELECT i, i FROM generate_series(131, 133) i;
1: DELETE FROM ao_cluster_col WHERE b = 2;
2&: ALTER TABLE ao_cluster_col REPACK BY COLUMNS (b);
1: COMMIT;
2<:
2: SELECT * FROM ao_cluster_col ORDER BY b;

-- REPACK in a REPEATABLE READ transaction, which also wrote to the table
2: BEGIN ISOLATION LEVEL REPEATABLE READ;
2: SELECT count(*) FROM ao_cluster_col;
1: INSERT INTO ao_cluster_col VALUES (141, 141);
2: INSERT INTO ao_cluster_col VALUES (142, 142);
2: ALTER TABLE ao_cluster_col REPACK BY COLUMNS (b);
2: COMMIT;
2: SELECT * FROM ao_cluster_col ORDER BY b;

2: DROP TABLE ao_cluster_col;

1q:
2q:
