-- A BRIN bitmap index scan on the inner side of a nested loop is rescanned
-- once per outer row.  Each scan must release the memory it allocates when
-- it ends; otherwise the backend grows by several kB per outer row until the
-- query ends.
--
-- The checks run in a utility-mode session on one segment: a cursor keeps
-- the query running between rescans, and pg_backend_memory_contexts of that
-- backend shows what the finished scans left behind:
--   * no "brin dtuple" context, which every scan creates for its deformed
--     tuple, survives the scan;
--   * the memory under the cursor's portal grows by less than 512 kB over
--     150 more rescans.  A scan that keeps its allocations adds about 8 kB,
--     1.2 MB over 150 rescans; the bound leaves room for the executor
--     context taking a new block, which a Bitmap Heap Scan over a btree
--     index also does now and then.
--
-- The heap, AO row and AO column tables use the default minmax opclass.

CREATE TABLE brin_rescan_outer (lo int) DISTRIBUTED REPLICATED;
INSERT INTO brin_rescan_outer SELECT g * 40 FROM generate_series(1, 200) g;

CREATE TABLE brin_rescan_heap (ordered int, pad text) DISTRIBUTED REPLICATED;
INSERT INTO brin_rescan_heap SELECT g, 'x' FROM generate_series(1, 10000) g;
CREATE INDEX ON brin_rescan_heap USING brin (ordered) WITH (pages_per_range = 1);

CREATE TABLE brin_rescan_ao (ordered int, pad text) WITH (appendonly = true) DISTRIBUTED REPLICATED;
INSERT INTO brin_rescan_ao SELECT g, 'x' FROM generate_series(1, 10000) g;
CREATE INDEX ON brin_rescan_ao USING brin (ordered) WITH (pages_per_range = 1);

CREATE TABLE brin_rescan_aoco (ordered int, pad text) WITH (appendonly = true, orientation = column) DISTRIBUTED REPLICATED;
INSERT INTO brin_rescan_aoco SELECT g, 'x' FROM generate_series(1, 10000) g;
CREATE INDEX ON brin_rescan_aoco USING brin (ordered) WITH (pages_per_range = 1);

ANALYZE brin_rescan_outer;
ANALYZE brin_rescan_heap;
ANALYZE brin_rescan_ao;
ANALYZE brin_rescan_aoco;

-- Total size of the memory contexts under the portal of cursor c.
-- pg_get_backend_memory_contexts() lists every context before its children,
-- so the portal's subtree is the portal's row and the rows after it up to the
-- next one that is not deeper.
CREATE FUNCTION brin_rescan_cursor_bytes() RETURNS bigint LANGUAGE sql AS $$
  WITH ctx AS (SELECT * FROM pg_get_backend_memory_contexts() WITH ORDINALITY AS c(name, ident, parent, level, total_bytes, total_nblocks, free_bytes, free_chunks, used_bytes, ord)),
       portal AS (SELECT ord, level FROM ctx
                  WHERE name = 'PortalContext' AND ident = 'c'),
       stop AS (SELECT coalesce(min(ctx.ord), 9223372036854775807) AS ord FROM ctx, portal
                WHERE ctx.ord > portal.ord AND ctx.level <= portal.level)
  SELECT sum(ctx.total_bytes)::bigint FROM ctx, portal, stop
  WHERE ctx.ord >= portal.ord AND ctx.ord < stop.ord
$$;

0U: SET enable_seqscan = off;
0U: SET enable_hashjoin = off;
0U: SET enable_mergejoin = off;
0U: SET enable_material = off;
0U: CREATE TEMP TABLE brin_rescan_bytes (bytes bigint);

-- heap
0U: EXPLAIN (COSTS OFF) SELECT o.lo, t.ordered FROM brin_rescan_outer o JOIN brin_rescan_heap t ON t.ordered BETWEEN o.lo AND o.lo + 9;
0U: BEGIN;
0U: DECLARE c CURSOR FOR SELECT o.lo, t.ordered FROM brin_rescan_outer o JOIN brin_rescan_heap t ON t.ordered BETWEEN o.lo AND o.lo + 9;
-- 5 outer rows of 10 matches each
0U: MOVE 50 IN c;
0U: INSERT INTO brin_rescan_bytes SELECT brin_rescan_cursor_bytes();
-- 150 more outer rows
0U: MOVE 1500 IN c;
0U: SELECT count(*) AS leftover_brin_contexts FROM pg_backend_memory_contexts WHERE name = 'brin dtuple';
-- 150 leaked scans are about 1.2 MB
0U: SELECT brin_rescan_cursor_bytes() - bytes < 524288 AS no_growth FROM brin_rescan_bytes;
0U: CLOSE c;
0U: END;
0U: TRUNCATE brin_rescan_bytes;

-- append-optimized, row-oriented
0U: EXPLAIN (COSTS OFF) SELECT o.lo, t.ordered FROM brin_rescan_outer o JOIN brin_rescan_ao t ON t.ordered BETWEEN o.lo AND o.lo + 9;
0U: BEGIN;
0U: DECLARE c CURSOR FOR SELECT o.lo, t.ordered FROM brin_rescan_outer o JOIN brin_rescan_ao t ON t.ordered BETWEEN o.lo AND o.lo + 9;
0U: MOVE 50 IN c;
0U: INSERT INTO brin_rescan_bytes SELECT brin_rescan_cursor_bytes();
0U: MOVE 1500 IN c;
0U: SELECT count(*) AS leftover_brin_contexts FROM pg_backend_memory_contexts WHERE name = 'brin dtuple';
0U: SELECT brin_rescan_cursor_bytes() - bytes < 524288 AS no_growth FROM brin_rescan_bytes;
0U: CLOSE c;
0U: END;
0U: TRUNCATE brin_rescan_bytes;

-- append-optimized, column-oriented
0U: EXPLAIN (COSTS OFF) SELECT o.lo, t.ordered FROM brin_rescan_outer o JOIN brin_rescan_aoco t ON t.ordered BETWEEN o.lo AND o.lo + 9;
0U: BEGIN;
0U: DECLARE c CURSOR FOR SELECT o.lo, t.ordered FROM brin_rescan_outer o JOIN brin_rescan_aoco t ON t.ordered BETWEEN o.lo AND o.lo + 9;
0U: MOVE 50 IN c;
0U: INSERT INTO brin_rescan_bytes SELECT brin_rescan_cursor_bytes();
0U: MOVE 1500 IN c;
0U: SELECT count(*) AS leftover_brin_contexts FROM pg_backend_memory_contexts WHERE name = 'brin dtuple';
0U: SELECT brin_rescan_cursor_bytes() - bytes < 524288 AS no_growth FROM brin_rescan_bytes;
0U: CLOSE c;
0U: END;

0Uq:

DROP FUNCTION brin_rescan_cursor_bytes();
DROP TABLE brin_rescan_outer;
DROP TABLE brin_rescan_heap;
DROP TABLE brin_rescan_ao;
DROP TABLE brin_rescan_aoco;
