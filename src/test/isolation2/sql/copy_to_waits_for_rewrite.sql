-- COPY TO that waits for a transaction which rewrites the table must copy the
-- rows of the rewritten table.

CREATE TABLE copy_to_wait_heap (a int, b int) DISTRIBUTED BY (a);
CREATE INDEX copy_to_wait_heap_b ON copy_to_wait_heap (b);
INSERT INTO copy_to_wait_heap SELECT i, i FROM generate_series(1, 5) i;

1: BEGIN;
1: ALTER TABLE copy_to_wait_heap ALTER COLUMN b TYPE bigint;
2&: COPY copy_to_wait_heap TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

1: BEGIN;
1: ALTER TABLE copy_to_wait_heap ALTER COLUMN b TYPE bigint;
2&: COPY (SELECT * FROM copy_to_wait_heap) TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

1: BEGIN;
1: ALTER TABLE copy_to_wait_heap SET DISTRIBUTED BY (b);
2&: COPY copy_to_wait_heap TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

1: BEGIN;
1: CLUSTER copy_to_wait_heap USING copy_to_wait_heap_b;
2&: COPY copy_to_wait_heap TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

1: BEGIN;
1: ALTER TABLE copy_to_wait_heap ADD COLUMN c int DEFAULT 7;
2&: COPY copy_to_wait_heap TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

1: BEGIN;
1: ALTER TABLE copy_to_wait_heap ADD COLUMN d int DEFAULT 7;
2&: COPY (SELECT * FROM copy_to_wait_heap) TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';
2: DROP TABLE copy_to_wait_heap;

CREATE TABLE copy_to_wait_row (a int, b int) WITH (appendonly=true, orientation=row) DISTRIBUTED BY (a);
CREATE INDEX copy_to_wait_row_b ON copy_to_wait_row (b);
INSERT INTO copy_to_wait_row SELECT i, i FROM generate_series(1, 5) i;

1: BEGIN;
1: ALTER TABLE copy_to_wait_row ALTER COLUMN b TYPE bigint;
2&: COPY copy_to_wait_row TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

1: BEGIN;
1: ALTER TABLE copy_to_wait_row ALTER COLUMN b TYPE bigint;
2&: COPY (SELECT * FROM copy_to_wait_row) TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

1: BEGIN;
1: ALTER TABLE copy_to_wait_row SET DISTRIBUTED BY (b);
2&: COPY copy_to_wait_row TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

1: BEGIN;
1: CLUSTER copy_to_wait_row USING copy_to_wait_row_b;
2&: COPY copy_to_wait_row TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

1: BEGIN;
1: ALTER TABLE copy_to_wait_row ADD COLUMN c int DEFAULT 7;
2&: COPY copy_to_wait_row TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

1: BEGIN;
1: ALTER TABLE copy_to_wait_row ADD COLUMN d int DEFAULT 7;
2&: COPY (SELECT * FROM copy_to_wait_row) TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';
2: DROP TABLE copy_to_wait_row;

CREATE TABLE copy_to_wait_col (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
CREATE INDEX copy_to_wait_col_b ON copy_to_wait_col (b);
INSERT INTO copy_to_wait_col SELECT i, i FROM generate_series(1, 5) i;

1: BEGIN;
1: ALTER TABLE copy_to_wait_col ALTER COLUMN b TYPE bigint;
2&: COPY copy_to_wait_col TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

1: BEGIN;
1: ALTER TABLE copy_to_wait_col ALTER COLUMN b TYPE bigint;
2&: COPY (SELECT * FROM copy_to_wait_col) TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

1: BEGIN;
1: ALTER TABLE copy_to_wait_col SET DISTRIBUTED BY (b);
2&: COPY copy_to_wait_col TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

1: BEGIN;
1: CLUSTER copy_to_wait_col USING copy_to_wait_col_b;
2&: COPY copy_to_wait_col TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

1: BEGIN;
1: ALTER TABLE copy_to_wait_col ADD COLUMN c int DEFAULT 7;
2&: COPY copy_to_wait_col TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

1: BEGIN;
1: ALTER TABLE copy_to_wait_col ADD COLUMN d int DEFAULT 7;
2&: COPY (SELECT * FROM copy_to_wait_col) TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';
2: DROP TABLE copy_to_wait_col;

-- a transaction that rewrites only one partition
CREATE TABLE copy_to_wait_part (a int, b int) DISTRIBUTED BY (a) PARTITION BY RANGE (a) (START (0) END (10) EVERY (5));
INSERT INTO copy_to_wait_part SELECT i, i FROM generate_series(1, 8) i;
1: BEGIN;
1: ALTER TABLE copy_to_wait_part_1_prt_1 SET WITH (reorganize=true);
2&: COPY copy_to_wait_part TO '/tmp/copy_to_wait.out';
1: COMMIT;
2<:
2: SELECT count(*) FROM regexp_split_to_table(rtrim(pg_read_file('/tmp/copy_to_wait.out'), E'\n'), E'\n') l WHERE l <> '';

2: DROP TABLE copy_to_wait_part;
!\retcode rm -f /tmp/copy_to_wait.out;

1q:
2q:
