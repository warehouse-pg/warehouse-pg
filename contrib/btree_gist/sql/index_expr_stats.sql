--
-- WHPG: ANALYZE of an expression column in a btree_gist index.  The index
-- column's pg_attribute type is the opclass's storage type (gbtreekey8 for
-- float4, gbtreekey16 for float8, neither by-value), but the sampled values
-- are of the expression's type.  The HyperLogLog ndistinct estimate used to
-- hash the values with the storage type's length and by-value flag, which
-- dereferenced a by-value float as a pointer and crashed the segment.
--
CREATE TABLE index_expr_stats_f4 (a float4) DISTRIBUTED BY (a);
INSERT INTO index_expr_stats_f4 SELECT i FROM generate_series(1, 1000) i;
CREATE INDEX index_expr_stats_f4_idx ON index_expr_stats_f4 USING gist (a, abs(a));
ANALYZE index_expr_stats_f4;
SELECT staattnum, stadistinct FROM pg_statistic
  WHERE starelid = 'index_expr_stats_f4_idx'::regclass;

CREATE TABLE index_expr_stats_f8 (a float8) DISTRIBUTED BY (a);
INSERT INTO index_expr_stats_f8 SELECT i FROM generate_series(1, 1000) i;
CREATE INDEX index_expr_stats_f8_idx ON index_expr_stats_f8 USING gist (a, abs(a));
ANALYZE index_expr_stats_f8;
SELECT staattnum, stadistinct FROM pg_statistic
  WHERE starelid = 'index_expr_stats_f8_idx'::regclass;

DROP TABLE index_expr_stats_f4, index_expr_stats_f8;
