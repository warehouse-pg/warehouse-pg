-- A utility statement that runs a query, and that waits for a transaction which
-- rewrites a table of that query, must read the rows of the rewritten table.

-- the rows that the top node of a plan returned
CREATE FUNCTION utility_wait_rows(q text) RETURNS text AS $$
DECLARE
    l text; /* in func */
BEGIN
    EXECUTE 'EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF) ' || q INTO l; /* in func */
    RETURN substring(l from 'actual rows=[0-9]+'); /* in func */
END; /* in func */
$$ LANGUAGE plpgsql;

-- heap table
CREATE TABLE utility_wait_heap (a int, b int) DISTRIBUTED BY (a);
CREATE INDEX utility_wait_heap_b ON utility_wait_heap (b);
INSERT INTO utility_wait_heap SELECT i, i FROM generate_series(1, 5) i;
CREATE MATERIALIZED VIEW utility_wait_heap_mv AS SELECT a, b FROM utility_wait_heap DISTRIBUTED BY (a);
CREATE UNIQUE INDEX utility_wait_heap_mv_a ON utility_wait_heap_mv (a);
2: PREPARE p_heap AS SELECT count(b) FROM utility_wait_heap;
2: PREPARE q_heap AS SELECT a, b FROM utility_wait_heap;

1: BEGIN;
1: ALTER TABLE utility_wait_heap SET DISTRIBUTED BY (b);
2&: REFRESH MATERIALIZED VIEW utility_wait_heap_mv;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_heap_mv;

1: BEGIN;
1: ALTER TABLE utility_wait_heap SET DISTRIBUTED BY (a);
2&: REFRESH MATERIALIZED VIEW CONCURRENTLY utility_wait_heap_mv;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_heap_mv;

1: BEGIN;
1: CLUSTER utility_wait_heap USING utility_wait_heap_b;
2&: REFRESH MATERIALIZED VIEW utility_wait_heap_mv;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_heap_mv;

1: BEGIN;
1: ALTER TABLE utility_wait_heap SET DISTRIBUTED BY (b);
2&: EXECUTE p_heap;
1: COMMIT;
2<:

1: BEGIN;
1: CLUSTER utility_wait_heap USING utility_wait_heap_b;
2&: EXECUTE p_heap;
1: COMMIT;
2<:

1: BEGIN;
1: ALTER TABLE utility_wait_heap SET DISTRIBUTED BY (a);
2&: CREATE TABLE utility_wait_heap_ctas AS EXECUTE q_heap;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_heap_ctas;
2: DROP TABLE utility_wait_heap_ctas;
2: DROP TABLE utility_wait_heap CASCADE;

-- only a partition is rewritten; it is locked when the query is planned
CREATE TABLE utility_wait_heap (a int, b int) DISTRIBUTED BY (a) PARTITION BY RANGE (b) (START (0) END (10) EVERY (5));
INSERT INTO utility_wait_heap SELECT i, i FROM generate_series(1, 8) i;

1: BEGIN;
1: ALTER TABLE utility_wait_heap_1_prt_1 SET WITH (reorganize=true);
2&: CREATE TABLE utility_wait_heap_ctas AS SELECT a, b FROM utility_wait_heap;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_heap_ctas;
2: DROP TABLE utility_wait_heap_ctas;

1: BEGIN;
1: ALTER TABLE utility_wait_heap_1_prt_1 SET WITH (reorganize=true);
2&: CREATE MATERIALIZED VIEW utility_wait_heap_mv AS SELECT a, b FROM utility_wait_heap;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_heap_mv;

2: BEGIN;
1: BEGIN;
1: ALTER TABLE utility_wait_heap_1_prt_1 SET WITH (reorganize=true);
2&: DECLARE c CURSOR FOR SELECT count(b) FROM utility_wait_heap;
1: COMMIT;
2<:
2: FETCH c;
2: COMMIT;

1: BEGIN;
1: ALTER TABLE utility_wait_heap_1_prt_1 SET WITH (reorganize=true);
2&: SELECT utility_wait_rows('SELECT a, b FROM utility_wait_heap');
1: COMMIT;
2<:
2: DROP TABLE utility_wait_heap CASCADE;

-- row-oriented append-optimized table
CREATE TABLE utility_wait_row (a int, b int) WITH (appendonly=true, orientation=row) DISTRIBUTED BY (a);
CREATE INDEX utility_wait_row_b ON utility_wait_row (b);
INSERT INTO utility_wait_row SELECT i, i FROM generate_series(1, 5) i;
CREATE MATERIALIZED VIEW utility_wait_row_mv AS SELECT a, b FROM utility_wait_row DISTRIBUTED BY (a);
CREATE UNIQUE INDEX utility_wait_row_mv_a ON utility_wait_row_mv (a);
2: PREPARE p_row AS SELECT count(b) FROM utility_wait_row;
2: PREPARE q_row AS SELECT a, b FROM utility_wait_row;

1: BEGIN;
1: ALTER TABLE utility_wait_row SET DISTRIBUTED BY (b);
2&: REFRESH MATERIALIZED VIEW utility_wait_row_mv;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_row_mv;

1: BEGIN;
1: ALTER TABLE utility_wait_row SET DISTRIBUTED BY (a);
2&: REFRESH MATERIALIZED VIEW CONCURRENTLY utility_wait_row_mv;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_row_mv;

1: BEGIN;
1: CLUSTER utility_wait_row USING utility_wait_row_b;
2&: REFRESH MATERIALIZED VIEW utility_wait_row_mv;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_row_mv;

1: BEGIN;
1: ALTER TABLE utility_wait_row SET DISTRIBUTED BY (b);
2&: EXECUTE p_row;
1: COMMIT;
2<:

1: BEGIN;
1: CLUSTER utility_wait_row USING utility_wait_row_b;
2&: EXECUTE p_row;
1: COMMIT;
2<:

1: BEGIN;
1: ALTER TABLE utility_wait_row SET DISTRIBUTED BY (a);
2&: CREATE TABLE utility_wait_row_ctas AS EXECUTE q_row;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_row_ctas;
2: DROP TABLE utility_wait_row_ctas;
2: DROP TABLE utility_wait_row CASCADE;

-- only a partition is rewritten; it is locked when the query is planned
CREATE TABLE utility_wait_row (a int, b int) WITH (appendonly=true, orientation=row) DISTRIBUTED BY (a) PARTITION BY RANGE (b) (START (0) END (10) EVERY (5));
INSERT INTO utility_wait_row SELECT i, i FROM generate_series(1, 8) i;

1: BEGIN;
1: ALTER TABLE utility_wait_row_1_prt_1 SET WITH (reorganize=true);
2&: CREATE TABLE utility_wait_row_ctas AS SELECT a, b FROM utility_wait_row;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_row_ctas;
2: DROP TABLE utility_wait_row_ctas;

1: BEGIN;
1: ALTER TABLE utility_wait_row_1_prt_1 SET WITH (reorganize=true);
2&: CREATE MATERIALIZED VIEW utility_wait_row_mv AS SELECT a, b FROM utility_wait_row;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_row_mv;

2: BEGIN;
1: BEGIN;
1: ALTER TABLE utility_wait_row_1_prt_1 SET WITH (reorganize=true);
2&: DECLARE c CURSOR FOR SELECT count(b) FROM utility_wait_row;
1: COMMIT;
2<:
2: FETCH c;
2: COMMIT;

1: BEGIN;
1: ALTER TABLE utility_wait_row_1_prt_1 SET WITH (reorganize=true);
2&: SELECT utility_wait_rows('SELECT a, b FROM utility_wait_row');
1: COMMIT;
2<:
2: DROP TABLE utility_wait_row CASCADE;

-- column-oriented append-optimized table
CREATE TABLE utility_wait_col (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
CREATE INDEX utility_wait_col_b ON utility_wait_col (b);
INSERT INTO utility_wait_col SELECT i, i FROM generate_series(1, 5) i;
CREATE MATERIALIZED VIEW utility_wait_col_mv AS SELECT a, b FROM utility_wait_col DISTRIBUTED BY (a);
CREATE UNIQUE INDEX utility_wait_col_mv_a ON utility_wait_col_mv (a);
2: PREPARE p_col AS SELECT count(b) FROM utility_wait_col;
2: PREPARE q_col AS SELECT a, b FROM utility_wait_col;

1: BEGIN;
1: ALTER TABLE utility_wait_col SET DISTRIBUTED BY (b);
2&: REFRESH MATERIALIZED VIEW utility_wait_col_mv;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_col_mv;

1: BEGIN;
1: ALTER TABLE utility_wait_col SET DISTRIBUTED BY (a);
2&: REFRESH MATERIALIZED VIEW CONCURRENTLY utility_wait_col_mv;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_col_mv;

1: BEGIN;
1: CLUSTER utility_wait_col USING utility_wait_col_b;
2&: REFRESH MATERIALIZED VIEW utility_wait_col_mv;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_col_mv;

1: BEGIN;
1: ALTER TABLE utility_wait_col SET DISTRIBUTED BY (b);
2&: EXECUTE p_col;
1: COMMIT;
2<:

1: BEGIN;
1: CLUSTER utility_wait_col USING utility_wait_col_b;
2&: EXECUTE p_col;
1: COMMIT;
2<:

1: BEGIN;
1: ALTER TABLE utility_wait_col SET DISTRIBUTED BY (a);
2&: CREATE TABLE utility_wait_col_ctas AS EXECUTE q_col;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_col_ctas;
2: DROP TABLE utility_wait_col_ctas;
2: DROP TABLE utility_wait_col CASCADE;

-- only a partition is rewritten; it is locked when the query is planned
CREATE TABLE utility_wait_col (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a) PARTITION BY RANGE (b) (START (0) END (10) EVERY (5));
INSERT INTO utility_wait_col SELECT i, i FROM generate_series(1, 8) i;

1: BEGIN;
1: ALTER TABLE utility_wait_col_1_prt_1 SET WITH (reorganize=true);
2&: CREATE TABLE utility_wait_col_ctas AS SELECT a, b FROM utility_wait_col;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_col_ctas;
2: DROP TABLE utility_wait_col_ctas;

1: BEGIN;
1: ALTER TABLE utility_wait_col_1_prt_1 SET WITH (reorganize=true);
2&: CREATE MATERIALIZED VIEW utility_wait_col_mv AS SELECT a, b FROM utility_wait_col;
1: COMMIT;
2<:
2: SELECT count(*) FROM utility_wait_col_mv;

2: BEGIN;
1: BEGIN;
1: ALTER TABLE utility_wait_col_1_prt_1 SET WITH (reorganize=true);
2&: DECLARE c CURSOR FOR SELECT count(b) FROM utility_wait_col;
1: COMMIT;
2<:
2: FETCH c;
2: COMMIT;

1: BEGIN;
1: ALTER TABLE utility_wait_col_1_prt_1 SET WITH (reorganize=true);
2&: SELECT utility_wait_rows('SELECT a, b FROM utility_wait_col');
1: COMMIT;
2<:
2: DROP TABLE utility_wait_col CASCADE;

-- Only a partition is rewritten, and the scan of GPORCA has no range table
-- entry for it.  The coordinator must lock the partition before it takes the
-- snapshot: when it reuses a plan, and for a bitmap scan.
2: SET optimizer = on;
2: SET plan_cache_mode = force_generic_plan;
CREATE TABLE utility_wait_orca_heap (a int, b int) DISTRIBUTED BY (a) PARTITION BY RANGE (a) (START (1) END (9) EVERY (4));
CREATE INDEX utility_wait_orca_heap_b ON utility_wait_orca_heap USING brin (b);
INSERT INTO utility_wait_orca_heap SELECT i, i FROM generate_series(1, 8) i;
ANALYZE utility_wait_orca_heap;
2: SET optimizer_enable_dynamictablescan = off;
2: EXPLAIN (COSTS OFF) SELECT count(b) FROM utility_wait_orca_heap WHERE b > 0;
1: BEGIN;
1: ALTER TABLE utility_wait_orca_heap_1_prt_1 SET WITH (reorganize=true);
2&: SELECT count(b) FROM utility_wait_orca_heap WHERE b > 0;
1: COMMIT;
2<:
2: RESET optimizer_enable_dynamictablescan;
2: PREPARE p_orca_heap AS SELECT count(b) FROM utility_wait_orca_heap;
2: EXPLAIN (COSTS OFF) EXECUTE p_orca_heap;
2: EXECUTE p_orca_heap;
1: BEGIN;
1: ALTER TABLE utility_wait_orca_heap_1_prt_1 SET WITH (reorganize=true);
2&: EXECUTE p_orca_heap;
1: COMMIT;
2<:
2: DROP TABLE utility_wait_orca_heap;
CREATE TABLE utility_wait_orca_col (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a) PARTITION BY RANGE (a) (START (1) END (9) EVERY (4));
CREATE INDEX utility_wait_orca_col_b ON utility_wait_orca_col USING brin (b);
INSERT INTO utility_wait_orca_col SELECT i, i FROM generate_series(1, 8) i;
ANALYZE utility_wait_orca_col;
2: SET optimizer_enable_dynamictablescan = off;
2: EXPLAIN (COSTS OFF) SELECT count(b) FROM utility_wait_orca_col WHERE b > 0;
1: BEGIN;
1: ALTER TABLE utility_wait_orca_col_1_prt_1 SET WITH (reorganize=true);
2&: SELECT count(b) FROM utility_wait_orca_col WHERE b > 0;
1: COMMIT;
2<:
2: RESET optimizer_enable_dynamictablescan;
2: PREPARE p_orca_col AS SELECT count(b) FROM utility_wait_orca_col;
2: EXPLAIN (COSTS OFF) EXECUTE p_orca_col;
2: EXECUTE p_orca_col;
1: BEGIN;
1: ALTER TABLE utility_wait_orca_col_1_prt_1 SET WITH (reorganize=true);
2&: EXECUTE p_orca_col;
1: COMMIT;
2<:
2: DROP TABLE utility_wait_orca_col;
2: RESET plan_cache_mode;
2: RESET optimizer;

-- a REPEATABLE READ transaction keeps its snapshot
CREATE TABLE utility_wait_rr (a int, b int) DISTRIBUTED BY (a);
INSERT INTO utility_wait_rr SELECT i, i FROM generate_series(1, 5) i;
2: PREPARE p_rr AS SELECT count(b) FROM utility_wait_rr;
2: BEGIN ISOLATION LEVEL REPEATABLE READ;
2: SELECT count(*) FROM utility_wait_rr;
1: INSERT INTO utility_wait_rr VALUES (6, 6);
2: EXECUTE p_rr;
2: DECLARE c CURSOR FOR SELECT count(b) FROM utility_wait_rr;
2: FETCH c;
2: CREATE TABLE utility_wait_rr_ctas AS SELECT * FROM utility_wait_rr;
2: SELECT count(*) FROM utility_wait_rr_ctas;
2: SELECT utility_wait_rows('SELECT a, b FROM utility_wait_rr');
2: COMMIT;
2: EXECUTE p_rr;
2: DROP TABLE utility_wait_rr, utility_wait_rr_ctas;
2: DROP FUNCTION utility_wait_rows(text);

1q:
2q:
