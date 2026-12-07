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
-- the same for an append-optimized replicated matview with a column name
-- that needs quoting and two unique indexes, whose columns are all compared
CREATE MATERIALIZED VIEW mv_repq WITH (appendonly=true) AS
  SELECT a, b AS "odd Col", a + b AS c FROM base WHERE a > 2 DISTRIBUTED REPLICATED;
CREATE UNIQUE INDEX mv_repq_a_idx ON mv_repq (a);
CREATE UNIQUE INDEX mv_repq_c_idx ON mv_repq ("odd Col", c);
DELETE FROM base WHERE a = 3;
UPDATE base SET b = 400 WHERE a = 4;
INSERT INTO base VALUES (100, 1000);
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_repq;
SELECT a, "odd Col", c FROM mv_repq ORDER BY a;
SELECT gp_execution_segment() AS seg, count(*), sum(c) FROM gp_dist_random('mv_repq') GROUP BY 1 ORDER BY 1;
DROP MATERIALIZED VIEW mv_repq;
DELETE FROM base WHERE a = 100;
UPDATE base SET b = 40 WHERE a = 4;
INSERT INTO base VALUES (3, 30);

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

-- REFRESH CONCURRENTLY of a replicated matview analyzes the table with the
-- new rows.  The segments must know that table is replicated, so that only
-- one of them sends a sample: with a sample from each, the refresh failed
-- once the matview had more rows than the sample size.
CREATE TABLE base_big (a int, b int) DISTRIBUTED BY (a);
INSERT INTO base_big SELECT g, g FROM generate_series(1, 400) g;
CREATE MATERIALIZED VIEW mv_big AS SELECT a, b FROM base_big DISTRIBUTED REPLICATED;
CREATE UNIQUE INDEX mv_big_a_idx ON mv_big (a);
INSERT INTO base_big VALUES (401, 401);
SET default_statistics_target = 1;
REFRESH MATERIALIZED VIEW CONCURRENTLY mv_big;
RESET default_statistics_target;
SELECT gp_execution_segment() AS seg, count(*), sum(b) FROM gp_dist_random('mv_big') GROUP BY 1 ORDER BY 1;
DROP MATERIALIZED VIEW mv_big;
DROP TABLE base_big;

-- CREATE of a replicated table or matview whose query has a volatile
-- function and reads a distributed table: the planner broadcasts the rows by
-- itself, and one Broadcast Motion is enough.  CREATE asked for a second one
-- on top and failed with "cannot create a Motion directly on top of another
-- Motion".  With the same rows on all segments, there are as many distinct
-- rows as rows in one copy.
SELECT count(*) AS nsegs FROM gp_segment_configuration WHERE content >= 0 AND role = 'p' \gset
CREATE MATERIALIZED VIEW mv_vol_dist AS SELECT a, random() AS r FROM base DISTRIBUTED REPLICATED;
CREATE UNIQUE INDEX ON mv_vol_dist (a);
SELECT count(*) = :nsegs * count(DISTINCT (a, r)) AS same_on_all_segments FROM gp_dist_random('mv_vol_dist');
CREATE TABLE ctas_vol_dist AS SELECT b, count(*) AS c, random() AS r FROM base GROUP BY b DISTRIBUTED REPLICATED;
SELECT count(*) = :nsegs * count(DISTINCT (b, r)) AS same_on_all_segments FROM gp_dist_random('ctas_vol_dist');
DROP TABLE ctas_vol_dist;
DROP MATERIALIZED VIEW mv_vol_dist;

