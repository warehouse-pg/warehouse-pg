-- REFRESH MATERIALIZED VIEW CONCURRENTLY on a distributed cluster.

CREATE SCHEMA matview_gp;
SET search_path = matview_gp, public;

CREATE TABLE base (a int, b int) DISTRIBUTED BY (a);
INSERT INTO base SELECT g, g * 10 FROM generate_series(1, 6) g;

-- REFRESH CONCURRENTLY of a replicated matview.  A replicated table has no
-- ctid or gp_segment_id to identify a row with, so the refresh finds the
-- rows to delete and to insert by the unique index columns and the row
-- contents.  Every kind of change must reach every segment's copy: a
-- deleted row, a changed row, new rows, and rows with a NULL in the index
-- column, which never match and are replaced each time.
CREATE MATERIALIZED VIEW mv_repc AS SELECT a, b FROM base WHERE a > 2 OR a IS NULL DISTRIBUTED REPLICATED;
CREATE UNIQUE INDEX mv_repc_a_idx ON mv_repc (a);
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_repc;
SELECT a, b FROM mv_repc ORDER BY a, b;
DELETE FROM base WHERE a = 3;
UPDATE base SET b = 400 WHERE a = 4;
INSERT INTO base VALUES (100, 1000), (NULL, 1), (NULL, 1);
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_repc;
SELECT a, b FROM mv_repc ORDER BY a, b;
SELECT gp_execution_segment() AS seg, count(*), sum(b) FROM gp_dist_random('mv_repc') GROUP BY 1 ORDER BY 1;
-- nothing changed: the same rows remain
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_repc;
SELECT a, b FROM mv_repc ORDER BY a, b;
SELECT gp_execution_segment() AS seg, count(*), sum(b) FROM gp_dist_random('mv_repc') GROUP BY 1 ORDER BY 1;
-- two identical rows without a NULL are refused, as for any other matview,
-- and the matview keeps its contents
INSERT INTO base VALUES (100, 1000);
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_repc;
SELECT a, b FROM mv_repc ORDER BY a, b;
-- back to the starting rows
DELETE FROM base WHERE a IS NULL OR a = 100;
UPDATE base SET b = 40 WHERE a = 4;
INSERT INTO base VALUES (3, 30);
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_repc;
SELECT a, b FROM mv_repc ORDER BY a, b;
DROP MATERIALIZED VIEW mv_repc;

-- REFRESH CONCURRENTLY with a column name that needs quoting: the statement
-- that inserts the new rows must quote it
CREATE TABLE base_q (a int, "odd Col" int) DISTRIBUTED BY (a);
INSERT INTO base_q VALUES (1, 10);
CREATE MATERIALIZED VIEW mv_q AS SELECT a, "odd Col" FROM base_q DISTRIBUTED BY (a);
CREATE UNIQUE INDEX mv_q_a_idx ON mv_q (a);
INSERT INTO base_q VALUES (2, 20);
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_q;
SELECT a, "odd Col" FROM mv_q ORDER BY a;
DROP MATERIALIZED VIEW mv_q;
DROP TABLE base_q;
