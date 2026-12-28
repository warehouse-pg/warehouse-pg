-- ALTER TABLE commands that move the rows of a table to new storage must copy
-- every committed row, also in a REPEATABLE READ transaction whose snapshot is
-- older than the change of another session.  The other statements of the
-- transaction keep that snapshot.

CREATE TABLE alter_move_other (x int) DISTRIBUTED BY (x);

CREATE TABLE alter_move_heap (a int, b int) DISTRIBUTED BY (a);
INSERT INTO alter_move_heap SELECT i, i FROM generate_series(1, 10) i;

-- SET DISTRIBUTED BY
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_heap;
2: DELETE FROM alter_move_heap WHERE b = 1;
2: INSERT INTO alter_move_heap SELECT i, i FROM generate_series(111, 113) i;
2: INSERT INTO alter_move_other SELECT generate_series(1, 10);
1: INSERT INTO alter_move_heap VALUES (114, 114);
1: ALTER TABLE alter_move_heap SET DISTRIBUTED BY (b);
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_heap;
1: COMMIT;
2: SELECT * FROM alter_move_heap ORDER BY b;
2: TRUNCATE alter_move_other;

-- reorganize
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_heap;
2: DELETE FROM alter_move_heap WHERE b = 2;
2: INSERT INTO alter_move_heap SELECT i, i FROM generate_series(121, 123) i;
2: INSERT INTO alter_move_other SELECT generate_series(1, 10);
1: INSERT INTO alter_move_heap VALUES (124, 124);
1: ALTER TABLE alter_move_heap SET WITH (reorganize=true);
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_heap;
1: COMMIT;
2: SELECT * FROM alter_move_heap ORDER BY b;
2: TRUNCATE alter_move_other;

-- SET DISTRIBUTED REPLICATED
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_heap;
2: DELETE FROM alter_move_heap WHERE b = 3;
2: INSERT INTO alter_move_heap SELECT i, i FROM generate_series(131, 133) i;
2: INSERT INTO alter_move_other SELECT generate_series(1, 10);
1: INSERT INTO alter_move_heap VALUES (134, 134);
1: ALTER TABLE alter_move_heap SET DISTRIBUTED REPLICATED;
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_heap;
1: COMMIT;
2: SELECT * FROM alter_move_heap ORDER BY b;
2: TRUNCATE alter_move_other;

2: DROP TABLE alter_move_heap;

-- SPLIT PARTITION
CREATE TABLE alter_move_heap_part (a int, b int) DISTRIBUTED BY (a) PARTITION BY RANGE (b) (START (0) END (200) EVERY (200));
INSERT INTO alter_move_heap_part SELECT i, i FROM generate_series(1, 5) i;
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM alter_move_heap_part;
2: DELETE FROM alter_move_heap_part WHERE b = 1;
2: INSERT INTO alter_move_heap_part SELECT i, i FROM generate_series(101, 103) i;
1: INSERT INTO alter_move_heap_part VALUES (104, 104);
1: ALTER TABLE alter_move_heap_part SPLIT PARTITION FOR (5) AT (100);
1: COMMIT;
2: SELECT * FROM alter_move_heap_part ORDER BY b;
2: DROP TABLE alter_move_heap_part;

CREATE TABLE alter_move_row (a int, b int) WITH (appendonly=true, orientation=row) DISTRIBUTED BY (a);
INSERT INTO alter_move_row SELECT i, i FROM generate_series(1, 10) i;

-- SET DISTRIBUTED BY
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_row;
2: DELETE FROM alter_move_row WHERE b = 1;
2: INSERT INTO alter_move_row SELECT i, i FROM generate_series(111, 113) i;
2: INSERT INTO alter_move_other SELECT generate_series(1, 10);
1: INSERT INTO alter_move_row VALUES (114, 114);
1: ALTER TABLE alter_move_row SET DISTRIBUTED BY (b);
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_row;
1: COMMIT;
2: SELECT * FROM alter_move_row ORDER BY b;
2: TRUNCATE alter_move_other;

-- reorganize
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_row;
2: DELETE FROM alter_move_row WHERE b = 2;
2: INSERT INTO alter_move_row SELECT i, i FROM generate_series(121, 123) i;
2: INSERT INTO alter_move_other SELECT generate_series(1, 10);
1: INSERT INTO alter_move_row VALUES (124, 124);
1: ALTER TABLE alter_move_row SET WITH (reorganize=true);
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_row;
1: COMMIT;
2: SELECT * FROM alter_move_row ORDER BY b;
2: TRUNCATE alter_move_other;

-- SET DISTRIBUTED REPLICATED
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_row;
2: DELETE FROM alter_move_row WHERE b = 3;
2: INSERT INTO alter_move_row SELECT i, i FROM generate_series(131, 133) i;
2: INSERT INTO alter_move_other SELECT generate_series(1, 10);
1: INSERT INTO alter_move_row VALUES (134, 134);
1: ALTER TABLE alter_move_row SET DISTRIBUTED REPLICATED;
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_row;
1: COMMIT;
2: SELECT * FROM alter_move_row ORDER BY b;
2: TRUNCATE alter_move_other;

2: DROP TABLE alter_move_row;

-- SPLIT PARTITION
CREATE TABLE alter_move_row_part (a int, b int) WITH (appendonly=true, orientation=row) DISTRIBUTED BY (a) PARTITION BY RANGE (b) (START (0) END (200) EVERY (200));
INSERT INTO alter_move_row_part SELECT i, i FROM generate_series(1, 5) i;
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM alter_move_row_part;
2: DELETE FROM alter_move_row_part WHERE b = 1;
2: INSERT INTO alter_move_row_part SELECT i, i FROM generate_series(101, 103) i;
1: INSERT INTO alter_move_row_part VALUES (104, 104);
1: ALTER TABLE alter_move_row_part SPLIT PARTITION FOR (5) AT (100);
1: COMMIT;
2: SELECT * FROM alter_move_row_part ORDER BY b;
2: DROP TABLE alter_move_row_part;

CREATE TABLE alter_move_col (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
INSERT INTO alter_move_col SELECT i, i FROM generate_series(1, 10) i;

-- SET DISTRIBUTED BY
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_col;
2: DELETE FROM alter_move_col WHERE b = 1;
2: INSERT INTO alter_move_col SELECT i, i FROM generate_series(111, 113) i;
2: INSERT INTO alter_move_other SELECT generate_series(1, 10);
1: INSERT INTO alter_move_col VALUES (114, 114);
1: ALTER TABLE alter_move_col SET DISTRIBUTED BY (b);
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_col;
1: COMMIT;
2: SELECT * FROM alter_move_col ORDER BY b;
2: TRUNCATE alter_move_other;

-- reorganize
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_col;
2: DELETE FROM alter_move_col WHERE b = 2;
2: INSERT INTO alter_move_col SELECT i, i FROM generate_series(121, 123) i;
2: INSERT INTO alter_move_other SELECT generate_series(1, 10);
1: INSERT INTO alter_move_col VALUES (124, 124);
1: ALTER TABLE alter_move_col SET WITH (reorganize=true);
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_col;
1: COMMIT;
2: SELECT * FROM alter_move_col ORDER BY b;
2: TRUNCATE alter_move_other;

-- SET DISTRIBUTED REPLICATED
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_col;
2: DELETE FROM alter_move_col WHERE b = 3;
2: INSERT INTO alter_move_col SELECT i, i FROM generate_series(131, 133) i;
2: INSERT INTO alter_move_other SELECT generate_series(1, 10);
1: INSERT INTO alter_move_col VALUES (134, 134);
1: ALTER TABLE alter_move_col SET DISTRIBUTED REPLICATED;
1: SELECT count(*) FROM alter_move_other;
1: SELECT count(*) FROM alter_move_col;
1: COMMIT;
2: SELECT * FROM alter_move_col ORDER BY b;
2: TRUNCATE alter_move_other;

2: DROP TABLE alter_move_col;

-- SPLIT PARTITION
CREATE TABLE alter_move_col_part (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a) PARTITION BY RANGE (b) (START (0) END (200) EVERY (200));
INSERT INTO alter_move_col_part SELECT i, i FROM generate_series(1, 5) i;
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM alter_move_col_part;
2: DELETE FROM alter_move_col_part WHERE b = 1;
2: INSERT INTO alter_move_col_part SELECT i, i FROM generate_series(101, 103) i;
1: INSERT INTO alter_move_col_part VALUES (104, 104);
1: ALTER TABLE alter_move_col_part SPLIT PARTITION FOR (5) AT (100);
1: COMMIT;
2: SELECT * FROM alter_move_col_part ORDER BY b;
2: DROP TABLE alter_move_col_part;

2: DROP TABLE alter_move_other;

1q:
2q:
