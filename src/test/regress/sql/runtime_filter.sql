-- Runtime filters for hash joins.
--
-- Once a hash join has built its hash table, it hands the probe side's scan a
-- Bloom filter over the join keys (an exec Param read by a probe clause the
-- planner put in the scan's qual), and the scan drops the rows that
-- cannot have a match before it assembles them. On an AOCO table the clause
-- leads a Staged Scan, so those rows' other columns are never decompressed.
-- Only joins whose probe side is a scan in the same slice get one: no Motion
-- in between, and only join types that drop unmatched probe rows.
--
-- Part 1 is the Postgres planner, Part 2 GPORCA. Two helpers keep the matrix
-- legible: rf_planned(q) says whether EXPLAIN shows a Runtime Filter line,
-- rf_same(q) whether q (yielding one text value) answers the same with the
-- feature on and off.

CREATE SCHEMA runtime_filter;
SET search_path = runtime_filter;

CREATE FUNCTION rf_planned(q text) RETURNS bool LANGUAGE plpgsql AS $$
DECLARE
	l text;
	found bool := false;
BEGIN
	FOR l IN EXECUTE 'EXPLAIN (COSTS OFF) ' || q LOOP
		IF l LIKE '%Runtime Filter:%' THEN
			found := true;
		END IF;
	END LOOP;
	RETURN found;
END $$;

CREATE FUNCTION rf_same(q text) RETURNS bool LANGUAGE plpgsql AS $$
DECLARE
	a text;
	b text;
BEGIN
	SET LOCAL whpg_enable_runtime_filter = on;
	EXECUTE q INTO a;
	SET LOCAL whpg_enable_runtime_filter = off;
	EXECUTE q INTO b;
	RETURN a IS NOT NULL AND a = b;
END $$;

-- rf_fault_hits(fault, q): how many times the segments hit a fault point of
-- the executor's while q ran with the filter on.
CREATE FUNCTION rf_fault_hits(fault text, q text) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
	hits bigint;
BEGIN
	SET LOCAL whpg_enable_runtime_filter = on;
	PERFORM public.gp_inject_fault_infinite(fault, 'skip', dbid)
	   FROM gp_segment_configuration WHERE content > -1 AND role = 'p';
	EXECUTE q;
	SELECT sum(substring(public.gp_inject_fault(fault, 'status', dbid)
						 from 'num times hit:''(\d+)''')::bigint)
	  INTO hits
	  FROM gp_segment_configuration WHERE content > -1 AND role = 'p';
	PERFORM public.gp_inject_fault(fault, 'reset', dbid)
	   FROM gp_segment_configuration WHERE content > -1 AND role = 'p';
	RETURN hits;
END $$;

-- rf_removed(q) reads EXPLAIN ANALYZE's "Rows Removed by Runtime Filter",
-- the rows a scan's filters removed, summed over the segments.
CREATE FUNCTION rf_removed(q text) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
	l text;
	n bigint := 0;
BEGIN
	FOR l IN EXECUTE 'EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF) ' || q LOOP
		IF l LIKE '%Rows Removed by Runtime Filter:%' THEN
			n := n + substring(l from 'Rows Removed by Runtime Filter: (\d+)')::bigint;
		END IF;
	END LOOP;
	RETURN n;
END $$;

-- rf_declined(q) reads the reason EXPLAIN (VERBOSE) gives under a hash join
-- that got no filter.
CREATE FUNCTION rf_declined(q text) RETURNS SETOF text LANGUAGE plpgsql AS $$
DECLARE
	l text;
BEGIN
	FOR l IN EXECUTE 'EXPLAIN (VERBOSE, COSTS OFF) ' || q LOOP
		IF l LIKE '%Runtime Filter: declined:%' THEN
			RETURN NEXT trim(l);
		END IF;
	END LOOP;
END $$;

-- The dimension: 5000 keys, a flag that keeps 2% of them, a bigint copy of
-- the key and a text one for cross-type and text joins.
CREATE TABLE rf_dim(k int, flag int, kb bigint, name text) DISTRIBUTED BY (k);
INSERT INTO rf_dim SELECT i, i % 50, i, 'name_' || i FROM generate_series(1, 5000) i;

-- The fact tables: 200000 rows, keys over 1..6000 so that some never match,
-- one key in a thousand NULL; one table per access method.
CREATE TABLE rf_fact_heap(id int, k int, amt int, tag text, pad text) DISTRIBUTED BY (id);
INSERT INTO rf_fact_heap
	SELECT i,
		   CASE WHEN i % 997 = 0 THEN NULL ELSE (i * 7919) % 6000 + 1 END,
		   i % 1000,
		   'name_' || ((i * 7919) % 6000 + 1),
		   repeat('x', 20)
	  FROM generate_series(1, 200000) i;
CREATE TABLE rf_fact_ao(LIKE rf_fact_heap) USING ao_row DISTRIBUTED BY (id);
CREATE TABLE rf_fact_aoco(LIKE rf_fact_heap)
	USING ao_column WITH (compresstype = zstd, compresslevel = 1) DISTRIBUTED BY (id);
INSERT INTO rf_fact_ao SELECT * FROM rf_fact_heap;
INSERT INTO rf_fact_aoco SELECT * FROM rf_fact_heap;
ANALYZE rf_dim;
ANALYZE rf_fact_heap;
ANALYZE rf_fact_ao;
ANALYZE rf_fact_aoco;

----------------------------------------------------------------------
-- Part 1: the Postgres planner
----------------------------------------------------------------------
SET optimizer = off;

-- An AOCO fact: the filter clause leads a Staged Scan on the join key.
EXPLAIN (COSTS OFF)
SELECT count(*), sum(f.amt) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT count(*), sum(f.amt) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$);

-- Heap and AO row: the clause runs as an ordinary qual.
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$);
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_ao f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_ao f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$);

-- A predicate of the fact's own as well. The scan keeps its own staged read
-- of amt and the filter is left out: the Staged Scan model takes a
-- two-column predicate at its pessimistic estimate (see the star join
-- below). amt < 50 keeps 5% of the rows; 10% would sit on the model's
-- threshold and flip with the sample ANALYZE takes.
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3 AND f.amt < 50;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3 AND f.amt < 50$$);

-- The fact's columns in the output: the filter column is not among them.
SELECT rf_same($$SELECT md5(string_agg(f.id::text || f.amt::text || f.pad, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$);

-- Join types: only those that drop unmatched probe rows.
SELECT rf_planned($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS inner_join;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_aoco f LEFT JOIN rf_dim d ON f.k = d.k AND d.flag = 3$$) AS left_join;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_aoco f WHERE EXISTS (SELECT 1 FROM rf_dim d WHERE d.k = f.k AND d.flag = 3)$$) AS semi_join;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_aoco f WHERE NOT EXISTS (SELECT 1 FROM rf_dim d WHERE d.k = f.k AND d.flag = 3)$$) AS anti_join;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_aoco f WHERE f.k NOT IN (SELECT d.k FROM rf_dim d WHERE d.flag = 3)$$) AS not_in;
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_aoco f LEFT JOIN rf_dim d ON f.k = d.k AND d.flag = 3$$) AS left_join;
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_aoco f WHERE EXISTS (SELECT 1 FROM rf_dim d WHERE d.k = f.k AND d.flag = 3)$$) AS semi_join;
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_aoco f WHERE NOT EXISTS (SELECT 1 FROM rf_dim d WHERE d.k = f.k AND d.flag = 3)$$) AS anti_join;
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_aoco f WHERE f.k NOT IN (SELECT d.k FROM rf_dim d WHERE d.flag = 3)$$) AS not_in;

-- The filter's form. Over an integer-like key the join knows the keys'
-- range once the table is built; a bitmap over the range, exact and
-- hash-free, takes the Bloom filter's place when it is no larger: the
-- hundred keys of one flag span 5000 values, a bitmap of 5000 bits. Keys
-- spread over billions keep the Bloom filter, tagged with their range so
-- that a key outside it is rejected without a hash. A date key is an
-- integer key.
SELECT rf_fault_hits('runtime_filter_bitmap', $$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS bitmap_one_per_segment;
-- The build read straight from a heap scan in the join's own slice, every
-- column of it (a colocated one-column dimension): the pass over the table
-- that finds the keys' range and sets the bitmap reads the keys from the
-- tuples the table stores, handed over in a slot of another kind than the
-- scan's.
CREATE TABLE rf_dim_k(k int) DISTRIBUTED BY (k);
INSERT INTO rf_dim_k SELECT i FROM generate_series(1, 6000, 7) i;
CREATE TABLE rf_fact_heap_k(LIKE rf_fact_heap) DISTRIBUTED BY (k);
INSERT INTO rf_fact_heap_k SELECT * FROM rf_fact_heap;
ANALYZE rf_dim_k;
ANALYZE rf_fact_heap_k;
SELECT rf_fault_hits('runtime_filter_bitmap', $$SELECT count(*) FROM rf_fact_heap_k f JOIN rf_dim_k d ON f.k = d.k$$) AS colocated_heap_build_bitmap;
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_heap_k f JOIN rf_dim_k d ON f.k = d.k$$) AS colocated_heap_build;
CREATE TABLE rf_dim_wide(k bigint, flag int) DISTRIBUTED BY (k);
INSERT INTO rf_dim_wide SELECT i::bigint * 1000000, i % 50 FROM generate_series(1, 5000) i;
CREATE TABLE rf_fact_wide(id int, k bigint) USING ao_column DISTRIBUTED BY (id);
INSERT INTO rf_fact_wide SELECT id, k::bigint * 1000000 FROM rf_fact_heap;
CREATE TABLE rf_fact_wide_k(LIKE rf_fact_wide) USING ao_column DISTRIBUTED BY (k);
INSERT INTO rf_fact_wide_k SELECT * FROM rf_fact_wide;
ANALYZE rf_dim_wide;
ANALYZE rf_fact_wide;
ANALYZE rf_fact_wide_k;
SELECT rf_fault_hits('runtime_filter_bitmap', $$SELECT count(*) FROM rf_fact_wide f JOIN rf_dim_wide d ON f.k = d.k WHERE d.flag = 3$$) AS wide_keys_no_bitmap;
SELECT rf_fault_hits('runtime_filter_published', $$SELECT count(*) FROM rf_fact_wide f JOIN rf_dim_wide d ON f.k = d.k WHERE d.flag = 3$$) AS wide_keys_bloom_published;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_wide f JOIN rf_dim_wide d ON f.k = d.k WHERE d.flag = 3$$) AS wide_keys;
CREATE TABLE rf_dim_date(d date, flag int) DISTRIBUTED BY (d);
INSERT INTO rf_dim_date SELECT date '2020-01-01' + i, i % 50 FROM generate_series(0, 729) i;
CREATE TABLE rf_fact_date(id int, d date) USING ao_column DISTRIBUTED BY (id);
INSERT INTO rf_fact_date SELECT id, date '2020-01-01' + (k % 730) FROM rf_fact_heap WHERE k IS NOT NULL;
ANALYZE rf_dim_date;
ANALYZE rf_fact_date;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_date f JOIN rf_dim_date d ON f.d = d.d WHERE d.flag = 3;
SELECT rf_fault_hits('runtime_filter_bitmap', $$SELECT count(*) FROM rf_fact_date f JOIN rf_dim_date d ON f.d = d.d WHERE d.flag = 3$$) AS date_bitmap_one_per_segment;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_date f JOIN rf_dim_date d ON f.d = d.d WHERE d.flag = 3$$) AS date_key;
-- So is a timestamp key, and a timestamptz one: their hash function hashes
-- the value as an int8, a count of microseconds. The fifteen keys of one
-- flag lie within 730 microseconds, a bitmap of 730 bits.
CREATE TABLE rf_dim_ts(ts timestamp, tz timestamptz, flag int) DISTRIBUTED BY (ts);
INSERT INTO rf_dim_ts SELECT timestamp '2020-01-01' + i * interval '1 microsecond',
							 timestamptz '2020-01-01 00:00+00' + i * interval '1 microsecond', i % 50
  FROM generate_series(0, 729) i;
CREATE TABLE rf_fact_ts(id int, ts timestamp, tz timestamptz) USING ao_column DISTRIBUTED BY (id);
INSERT INTO rf_fact_ts SELECT id, timestamp '2020-01-01' + (k % 2000) * interval '1 microsecond',
							  timestamptz '2020-01-01 00:00+00' + (k % 2000) * interval '1 microsecond'
  FROM rf_fact_heap WHERE k IS NOT NULL;
ANALYZE rf_dim_ts;
ANALYZE rf_fact_ts;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_ts f JOIN rf_dim_ts d ON f.ts = d.ts WHERE d.flag = 3$$) AS timestamp_planned;
SELECT rf_fault_hits('runtime_filter_bitmap', $$SELECT count(*) FROM rf_fact_ts f JOIN rf_dim_ts d ON f.ts = d.ts WHERE d.flag = 3$$) AS timestamp_bitmap_one_per_segment;
SELECT rf_fault_hits('runtime_filter_bitmap', $$SELECT count(*) FROM rf_fact_ts f JOIN rf_dim_ts d ON f.tz = d.tz WHERE d.flag = 3$$) AS timestamptz_bitmap_one_per_segment;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_ts f JOIN rf_dim_ts d ON f.ts = d.ts WHERE d.flag = 3$$) AS timestamp_key;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_ts f JOIN rf_dim_ts d ON f.tz = d.tz WHERE d.flag = 3$$) AS timestamptz_key;

-- Cross-type (int4 = int8) and text keys: the probe hashes with its own
-- type's function, which the hash opfamily keeps consistent with the inner's.
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.kb WHERE d.flag = 3;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.kb WHERE d.flag = 3$$);
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.tag = d.name WHERE d.flag = 3;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim d ON f.tag = d.name WHERE d.flag = 3$$);

-- An array key. The key is hashed by the column's own type (its elements'
-- hash function), so the clause carries that type, not the polymorphic
-- anyarray GPORCA relabels the key to; the planner tests the key's type as
-- the probe function will, so the two cannot disagree.
CREATE TABLE rf_dim_arr(k int, karr int[], flag int) DISTRIBUTED BY (k);
INSERT INTO rf_dim_arr SELECT i, ARRAY[i, i % 7], i % 50 FROM generate_series(1, 5000) i;
CREATE TABLE rf_fact_arr(id int, karr int[]) DISTRIBUTED BY (id);
INSERT INTO rf_fact_arr
	SELECT i, ARRAY[(i * 7919) % 6000 + 1, ((i * 7919) % 6000 + 1) % 7]
	  FROM generate_series(1, 60000) i;
ANALYZE rf_dim_arr;
ANALYZE rf_fact_arr;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_arr f JOIN rf_dim_arr d ON f.karr = d.karr WHERE d.flag = 3;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_arr f JOIN rf_dim_arr d ON f.karr = d.karr WHERE d.flag = 3$$) AS array_key;

-- A probe under a Motion gets no filter: both sides large, the fact is
-- redistributed to the other table's key.
SELECT rf_planned($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_fact_heap g ON f.k = g.id$$) AS probe_under_motion;
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_aoco f JOIN rf_fact_heap g ON f.k = g.id$$) AS probe_under_motion;

-- The two gates on the planner's estimates, one case on each side of each.
-- A probe estimated under 10000 rows a segment gets no filter: 9000 rows a
-- segment against 11000.
CREATE TABLE rf_probe_9k(id int, k int) DISTRIBUTED BY (id);
INSERT INTO rf_probe_9k SELECT i, (i * 7919) % 6000 + 1 FROM generate_series(1, 27000) i;
CREATE TABLE rf_probe_11k(id int, k int) DISTRIBUTED BY (id);
INSERT INTO rf_probe_11k SELECT i, (i * 7919) % 6000 + 1 FROM generate_series(1, 33000) i;
ANALYZE rf_probe_9k;
ANALYZE rf_probe_11k;
SELECT rf_planned($$SELECT count(*) FROM rf_probe_9k f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS probe_9000_rows,
	   rf_planned($$SELECT count(*) FROM rf_probe_11k f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS probe_11000_rows;
SELECT rf_declined($$SELECT count(*) FROM rf_probe_9k f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$);
-- A join expected to keep more than half of the probe rows gets none: the
-- fact's keys are spread over 1..6000, and a dimension holding 2400 of them
-- keeps 40% of the rows, one holding 3600 keeps 60%.
CREATE TABLE rf_dim_40(k int) DISTRIBUTED BY (k);
INSERT INTO rf_dim_40 SELECT i FROM generate_series(1, 2400) i;
CREATE TABLE rf_dim_60(k int) DISTRIBUTED BY (k);
INSERT INTO rf_dim_60 SELECT i FROM generate_series(1, 3600) i;
ANALYZE rf_dim_40;
ANALYZE rf_dim_60;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim_40 d ON f.k = d.k$$) AS keeps_40_percent,
	   rf_planned($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim_60 d ON f.k = d.k$$) AS keeps_60_percent;
SELECT rf_declined($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim_60 d ON f.k = d.k$$);
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_aoco f JOIN rf_dim_40 d ON f.k = d.k$$) AS keeps_40_percent;

-- whpg_runtime_filter_force, a developer option for tests and diagnosis,
-- leaves both gates out: a filter is planned wherever the shape allows one,
-- and the rows that arrive decide what becomes of it.
SET whpg_runtime_filter_force = on;
SELECT rf_planned($$SELECT count(*) FROM rf_probe_9k f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS forced_small_probe,
	   rf_planned($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim_60 d ON f.k = d.k$$) AS forced_unselective;
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_aoco f JOIN rf_dim_60 d ON f.k = d.k$$) AS forced_unselective;

-- A filter that turns out useless is rested as the scan runs. The dimension
-- holds every key of the fact, so all its rows but those with a NULL key
-- pass the filter, more than the nine in ten a filter may let through of
-- the 65536 rows it is judged over; forced, so that one is planned at all.
-- The answer is the same.
CREATE TABLE rf_dim_all(k int) DISTRIBUTED REPLICATED;
INSERT INTO rf_dim_all SELECT i FROM generate_series(1, 6000) i;
ANALYZE rf_dim_all;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_heap f JOIN rf_dim_all d ON f.k = d.k$$) AS forced;
SELECT rf_fault_hits('runtime_filter_rested', $$SELECT count(*) FROM rf_fact_heap f JOIN rf_dim_all d ON f.k = d.k$$) > 0 AS useless_filter_rested;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_heap f JOIN rf_dim_all d ON f.k = d.k$$) AS useless_filter_heap;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim_all d ON f.k = d.k$$) AS useless_filter_aoco;
RESET whpg_runtime_filter_force;

-- The rest is not for good. A table loaded in key order has the matching
-- rows together: here the first 80000 rows a segment all have a match and
-- the 120000 after them none. The filter passes every one of the first
-- 65536 rows it is judged over and is rested; the rows go by unprobed for a
-- while, then one window of them is probed as a sample, which by then has
-- no match in it, and the filter is back at work for the rest of the scan.
-- The fault points count the rests and the wake-ups, one of each a segment,
-- and the filter removes most of the rows that have no match. On the heap
-- table the scan drops the clause from its qual while the filter rests and
-- counts the rows itself; on the AOCO table the filter leads a Staged Scan,
-- whose fast path counts them a block at a time. (The planner expects the
-- filter to keep about one row in eight, which is at the Staged Scan gate;
-- the gate is raised so that the sample ANALYZE took does not decide.)
CREATE TABLE rf_run_heap(id int, k int, amt int) DISTRIBUTED BY (id);
INSERT INTO rf_run_heap SELECT i, CASE WHEN i <= 240000 THEN i % 5000 + 1 ELSE 100000 + i % 60000 END, i % 7
  FROM generate_series(1, 600000) i;
CREATE TABLE rf_run_aoco(id int, k int, amt int) USING ao_column DISTRIBUTED BY (id);
INSERT INTO rf_run_aoco SELECT * FROM rf_run_heap;
ANALYZE rf_run_heap;
ANALYZE rf_run_aoco;
SELECT rf_planned($$SELECT count(*) FROM rf_run_heap f JOIN rf_dim d ON f.k = d.k$$) AS run_heap_planned;
SELECT rf_fault_hits('runtime_filter_rested', $$SELECT count(*) FROM rf_run_heap f JOIN rf_dim d ON f.k = d.k$$) AS heap_rested,
	   rf_fault_hits('runtime_filter_woken', $$SELECT count(*) FROM rf_run_heap f JOIN rf_dim d ON f.k = d.k$$) AS heap_woken;
SELECT rf_removed($$SELECT count(*) FROM rf_run_heap f JOIN rf_dim d ON f.k = d.k$$) BETWEEN 150000 AND 360000 AS heap_removed_after_waking;
SELECT rf_same($$SELECT count(*) || ':' || sum(f.amt) FROM rf_run_heap f JOIN rf_dim d ON f.k = d.k$$) AS run_heap;
SET whpg_staged_scan_min_selectivity = 0.5;
EXPLAIN (COSTS OFF)
SELECT count(*), sum(f.amt) FROM rf_run_aoco f JOIN rf_dim d ON f.k = d.k;
SELECT rf_fault_hits('runtime_filter_rested', $$SELECT count(*), sum(f.amt) FROM rf_run_aoco f JOIN rf_dim d ON f.k = d.k$$) AS aoco_rested,
	   rf_fault_hits('runtime_filter_woken', $$SELECT count(*), sum(f.amt) FROM rf_run_aoco f JOIN rf_dim d ON f.k = d.k$$) AS aoco_woken;
SELECT rf_removed($$SELECT count(*), sum(f.amt) FROM rf_run_aoco f JOIN rf_dim d ON f.k = d.k$$) BETWEEN 150000 AND 360000 AS aoco_removed_after_waking;
SELECT rf_same($$SELECT count(*) || ':' || sum(f.amt) FROM rf_run_aoco f JOIN rf_dim d ON f.k = d.k$$) AS run_aoco;
RESET whpg_staged_scan_min_selectivity;

-- EXPLAIN ANALYZE counts what the filter removed on a line of its own, and
-- "Rows Removed by Filter" stays the scan's own predicate's: absent when the
-- scan has none, on a heap scan and on a Staged Scan alike. (The counts are
-- checked in Part 2; here N stands for each.)
CREATE FUNCTION rf_removed_lines(q text) RETURNS text LANGUAGE plpgsql AS $$
DECLARE
	l text;
	inscan bool := false;
	r text := '';
BEGIN
	FOR l IN EXECUTE 'EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF) ' || q LOOP
		IF l LIKE '%Scan on rf_fact_%' THEN
			inscan := true;
		ELSIF l LIKE '%->%' THEN
			inscan := false;
		END IF;
		IF inscan AND l ~ 'Filter: |Rows Removed by Runtime Filter' THEN
			r := r || ' | ' || regexp_replace(trim(l), '[0-9]+', 'N', 'g');
		END IF;
	END LOOP;
	RETURN r;
END $$;
SELECT rf_removed_lines($$SELECT count(*) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS heap_no_predicate;
SELECT rf_removed_lines($$SELECT count(*) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3 AND f.amt >= 500$$) AS heap_with_predicate;
SELECT rf_removed_lines($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS staged_no_predicate;

-- The switch.
SET whpg_enable_runtime_filter = off;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
RESET whpg_enable_runtime_filter;
-- It is the planner's, and the executor reads it too: a plan made while it
-- was on -- a prepared statement's generic plan here -- keeps its clause, but
-- with the switch off no join builds a filter for it, EXPLAIN shows none and
-- the scan removes nothing; switched on again, the same plan filters.
SET plan_cache_mode = force_generic_plan;
PREPARE rf_prep AS SELECT count(*) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT rf_planned('EXECUTE rf_prep') AS cached_plan_filter;
SELECT rf_removed('EXECUTE rf_prep') > 0 AS cached_plan_removes;
EXECUTE rf_prep;
SET whpg_enable_runtime_filter = off;
SELECT rf_planned('EXECUTE rf_prep') AS cached_plan_filter_switched_off;
SELECT rf_removed('EXECUTE rf_prep') AS cached_plan_removed_switched_off;
EXECUTE rf_prep;
SET whpg_enable_runtime_filter = on;
SELECT rf_removed('EXECUTE rf_prep') > 0 AS cached_plan_removes_again;
DEALLOCATE rf_prep;
RESET plan_cache_mode;

-- Statistics far off on the build side. The keys are spread a million
-- apart, so these are Bloom filters (dense keys would get a bitmap, sized
-- by their range and never too full). Planned on 10 rows, the filter gets
-- 200000 keys at run time, far too many for the 64 kB allowed, and is
-- dropped; the join still answers right.
CREATE TABLE rf_stale(k bigint) DISTRIBUTED BY (k);
INSERT INTO rf_stale SELECT i::bigint * 1000000 FROM generate_series(1, 10) i;
ANALYZE rf_stale;
INSERT INTO rf_stale SELECT i::bigint * 1000000 FROM generate_series(11, 200000) i;
SET whpg_runtime_filter_max_size = 64;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_wide f JOIN rf_stale s ON f.k = s.k$$) AS planned_on_stale_stats;
SELECT rf_fault_hits('runtime_filter_published', $$SELECT count(*) FROM rf_fact_wide f JOIN rf_stale s ON f.k = s.k$$) AS dropped_none_published;
SELECT count(*) FROM rf_fact_wide f JOIN rf_stale s ON f.k = s.k;
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_wide f JOIN rf_stale s ON f.k = s.k$$);
RESET whpg_runtime_filter_max_size;

-- Statistics far off, within the limit: planned on 10 rows, the filter gets
-- 20010 keys (the small side is broadcast), too many for the 8 kB it was
-- sized at, and is built again from the hash table at the 64 kB they call
-- for, once per segment; the probe's 66000 rows a segment are far more than
-- those keys, so it is published.
CREATE TABLE rf_stale_small(k bigint) DISTRIBUTED BY (k);
INSERT INTO rf_stale_small SELECT i::bigint * 1000000 FROM generate_series(1, 10) i;
ANALYZE rf_stale_small;
INSERT INTO rf_stale_small SELECT i::bigint * 1000000 FROM generate_series(11, 20010) i;
SELECT rf_fault_hits('runtime_filter_rebuilt', $$SELECT count(*) FROM rf_fact_wide f JOIN rf_stale_small s ON f.k = s.k$$) AS rebuilt_one_per_segment;
SELECT rf_fault_hits('runtime_filter_published', $$SELECT count(*) FROM rf_fact_wide f JOIN rf_stale_small s ON f.k = s.k$$) AS published_one_per_segment;
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_wide f JOIN rf_stale_small s ON f.k = s.k$$) AS rebuilt;

-- The same build against a small probe, both distributed on the key: a
-- segment's 6700 keys against the dimension's 1700 rows. How many keys the
-- filter holds against how many rows the probe has says nothing of what it
-- would remove, so it is published all the same and the probe's own tally
-- decides: every row of rf_dim_wide has a match and none is removed; of a
-- probe whose rows mostly have none, nearly all are.
SET whpg_runtime_filter_force = on;	-- the probes are under 10000 rows
SELECT rf_fault_hits('runtime_filter_published', $$SELECT count(*) FROM rf_dim_wide d JOIN rf_stale_small s ON d.k = s.k$$) AS more_keys_than_rows_published;
SELECT rf_removed($$SELECT count(*) FROM rf_dim_wide d JOIN rf_stale_small s ON d.k = s.k$$) AS more_keys_than_rows_removed;
SELECT rf_same($$SELECT count(*)::text FROM rf_dim_wide d JOIN rf_stale_small s ON d.k = s.k$$) AS more_keys_than_rows;
CREATE TABLE rf_dim_miss(k bigint) DISTRIBUTED BY (k);
INSERT INTO rf_dim_miss SELECT i::bigint * 1000000 + CASE WHEN i % 100 = 0 THEN 0 ELSE 1 END FROM generate_series(1, 5000) i;
ANALYZE rf_dim_miss;
SELECT rf_removed($$SELECT count(*) FROM rf_dim_miss d JOIN rf_stale_small s ON d.k = s.k$$) > 4800 AS more_keys_than_rows_mostly_removed;
SELECT rf_same($$SELECT count(*)::text FROM rf_dim_miss d JOIN rf_stale_small s ON d.k = s.k$$) AS more_keys_than_rows_miss;
RESET whpg_runtime_filter_force;

-- Statistics far above the rows: analyzed at 200000 keys, a hundred are
-- left, and the 128 kB filter sized for the 33000 a segment the planner
-- expects is folded down to the 8 kB the twenty keys a segment need, once
-- per segment. (The predicate is on another column, so it does not carry
-- over to the fact through the join; both sides are distributed on the
-- key, so neither moves.)
CREATE TABLE rf_shrunk(k bigint, grp int) DISTRIBUTED BY (k);
INSERT INTO rf_shrunk SELECT i::bigint * 1000000, i % 2 FROM generate_series(1, 200000) i;
ANALYZE rf_shrunk;
DELETE FROM rf_shrunk WHERE k > 100 * 1000000;
SET whpg_runtime_filter_force = on;	-- the planner expects every probe row to match
SELECT rf_fault_hits('runtime_filter_folded', $$SELECT count(*) FROM rf_fact_wide_k f JOIN rf_shrunk s ON f.k = s.k WHERE s.grp = 0$$) AS folded_one_per_segment;
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_wide_k f JOIN rf_shrunk s ON f.k = s.k WHERE s.grp = 0$$) AS folded;
RESET whpg_runtime_filter_force;

-- Rescans. A hash join on the inner side of a nested loop runs again for
-- every outer row; it keeps its hash table across those runs when its own
-- inner side takes nothing from the outer row (ExecReScanHashJoin()), and
-- the filter with it, so the probe scan is read again through the same
-- filter. The dimension is replicated so that the join runs on the
-- segments with no Motion inside it (a Motion under a rescanned node is
-- materialized, and the join would run once); Material is off and the join
-- above is an inequality, so the three-row side stays outer. The fault
-- point runtime_filter_published fires once per filter built, and
-- rf_filters_built(q) sums it over the segments: one per segment here,
-- not one per outer row.
CREATE TABLE rf_dim_rep (LIKE rf_dim) DISTRIBUTED REPLICATED;
INSERT INTO rf_dim_rep SELECT * FROM rf_dim;
ANALYZE rf_dim_rep;
CREATE FUNCTION rf_filters_built(q text) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
	hits bigint;
BEGIN
	PERFORM public.gp_inject_fault_infinite('runtime_filter_published', 'skip', dbid)
	   FROM gp_segment_configuration WHERE content > -1 AND role = 'p';
	EXECUTE q;
	SELECT sum(substring(public.gp_inject_fault('runtime_filter_published', 'status', dbid)
						 from 'num times hit:''(\d+)''')::bigint)
	  INTO hits
	  FROM gp_segment_configuration WHERE content > -1 AND role = 'p';
	PERFORM public.gp_inject_fault('runtime_filter_published', 'reset', dbid)
	   FROM gp_segment_configuration WHERE content > -1 AND role = 'p';
	RETURN hits;
END $$;
SET enable_material = off;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM (SELECT DISTINCT flag FROM rf_dim_rep WHERE flag < 3) v
	JOIN (SELECT f.id FROM rf_fact_aoco f JOIN rf_dim_rep d ON f.k = d.k WHERE d.flag = 3) q ON q.id % 100 >= v.flag * 30;
SELECT rf_filters_built($$SELECT count(*) FROM (SELECT DISTINCT flag FROM rf_dim_rep WHERE flag < 3) v JOIN (SELECT f.id FROM rf_fact_aoco f JOIN rf_dim_rep d ON f.k = d.k WHERE d.flag = 3) q ON q.id % 100 >= v.flag * 30$$) AS filters_built_one_per_segment;
SELECT rf_same($$SELECT count(*)::text FROM (SELECT DISTINCT flag FROM rf_dim_rep WHERE flag < 3) v JOIN (SELECT f.id FROM rf_fact_aoco f JOIN rf_dim_rep d ON f.k = d.k WHERE d.flag = 3) q ON q.id % 100 >= v.flag * 30$$) AS rescan;
RESET enable_material;

-- A cursor fetched in pieces: the filter is in place before the first row.
BEGIN;
DECLARE rf_cur CURSOR FOR SELECT f.id FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3 ORDER BY f.id;
FETCH 3 FROM rf_cur;
FETCH 3 FROM rf_cur;
CLOSE rf_cur;
COMMIT;

-- A hash join over a non-strict hash operator matches NULL keys (it hashes
-- them as 0, ExecHashGetHashValue()), which the filter would reject: such a
-- join gets no filter. The operator is IS NOT DISTINCT FROM in disguise, in
-- plpgsql so that the planner cannot inline it back into one; nested loops
-- are off so that the hash join is chosen. 200 fact rows have a NULL key.
CREATE FUNCTION rf_nseq(int, int) RETURNS bool LANGUAGE plpgsql IMMUTABLE CALLED ON NULL INPUT AS
$$ BEGIN RETURN $1 IS NOT DISTINCT FROM $2; END $$;
CREATE OPERATOR === (LEFTARG = int, RIGHTARG = int, FUNCTION = rf_nseq, COMMUTATOR = ===, HASHES, RESTRICT = eqsel, JOIN = eqjoinsel);
CREATE OPERATOR FAMILY rf_nsfam USING hash;
CREATE OPERATOR CLASS rf_nsop FOR TYPE int USING hash FAMILY rf_nsfam AS OPERATOR 1 ===, FUNCTION 1 hashint4(int);
CREATE TABLE rf_dim_null(k int) DISTRIBUTED RANDOMLY;
INSERT INTO rf_dim_null VALUES (NULL), (17);
ANALYZE rf_dim_null;
SET enable_nestloop = off;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_heap f JOIN rf_dim_null d ON f.k === d.k;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_heap f JOIN rf_dim_null d ON f.k === d.k$$) AS non_strict_operator;
SELECT count(*) FILTER (WHERE f.k IS NULL) AS null_matches, count(*) FILTER (WHERE f.k = 17) AS key_matches
  FROM rf_fact_heap f JOIN rf_dim_null d ON f.k === d.k;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_heap f JOIN rf_dim_null d ON f.k = d.k$$) AS strict_operator;
RESET enable_nestloop;

-- The Staged Scan's fast path. A NULL-free block of the join key column in
-- the original datum layout is tested on its raw datum array: each value is
-- hashed and looked up in the filter directly, no tuple formed, no
-- ExecQual(); the fault point StagedScan_PhaseA_FastBlock fires once per
-- block so tested. The keys the dimension holds are clustered so that Phase
-- A finds its survivors in a few blocks and runs to the end of the file. The
-- fault functions live outside this schema.
SET search_path = runtime_filter, public;
CREATE TABLE rf_fast(k int, k8 bigint, dt date, pay text)
	USING ao_column WITH (compresstype = zstd, compresslevel = 1) DISTRIBUTED BY (k);
INSERT INTO rf_fast
	SELECT i, i, date '2020-01-01' + i, 'p' || i FROM generate_series(1, 400000) i;
CREATE TABLE rf_fast_dim(k int, k8 bigint, dt date) DISTRIBUTED BY (k);
INSERT INTO rf_fast_dim SELECT i, i, date '2020-01-01' + i FROM generate_series(1, 4000) i;
ANALYZE rf_fast;
ANALYZE rf_fast_dim;
CREATE FUNCTION rf_fast_blocks(q text) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE
	hits bigint;
BEGIN
	PERFORM gp_inject_fault('StagedScan_PhaseA_FastBlock', 'skip', '', '', 'rf_fast', 1, -1, 0, dbid)
	   FROM gp_segment_configuration WHERE content > -1 AND role = 'p';
	EXECUTE q;
	SELECT sum(substring(gp_inject_fault('StagedScan_PhaseA_FastBlock', 'status', dbid)
						 from 'num times hit:''(\d+)''')::bigint)
	  INTO hits
	  FROM gp_segment_configuration WHERE content > -1 AND role = 'p';
	PERFORM gp_inject_fault('StagedScan_PhaseA_FastBlock', 'reset', dbid)
	   FROM gp_segment_configuration WHERE content > -1 AND role = 'p';
	RETURN hits;
END $$;
EXPLAIN (COSTS OFF)
SELECT count(f.pay) FROM rf_fast f JOIN rf_fast_dim d ON f.k = d.k;
-- an int4 key, hashed inline; the same join without a filter stages nothing
SELECT rf_fast_blocks($$SELECT count(f.pay) FROM rf_fast f JOIN rf_fast_dim d ON f.k = d.k$$) > 0 AS fast_int4;
SELECT rf_same($$SELECT md5(string_agg(f.k::text, ',' ORDER BY f.k)) FROM rf_fast f JOIN rf_fast_dim d ON f.k = d.k$$) AS fast_int4;
SET whpg_enable_runtime_filter = off;
SELECT rf_fast_blocks($$SELECT count(f.pay) FROM rf_fast f JOIN rf_fast_dim d ON f.k = d.k$$) AS no_filter_no_fast_blocks;
RESET whpg_enable_runtime_filter;
-- an int8 key, hashed inline
SELECT rf_fast_blocks($$SELECT count(f.pay) FROM rf_fast f JOIN rf_fast_dim d ON f.k8 = d.k8$$) > 0 AS fast_int8;
SELECT rf_same($$SELECT md5(string_agg(f.k::text, ',' ORDER BY f.k)) FROM rf_fast f JOIN rf_fast_dim d ON f.k8 = d.k8$$) AS fast_int8;
-- a date key, hashed through the operator's hash function
SELECT rf_fast_blocks($$SELECT count(f.pay) FROM rf_fast f JOIN rf_fast_dim d ON f.dt = d.dt$$) > 0 AS fast_date;
SELECT rf_same($$SELECT md5(string_agg(f.k::text, ',' ORDER BY f.k)) FROM rf_fast f JOIN rf_fast_dim d ON f.dt = d.dt$$) AS fast_date;
-- a clause of the scan's own on the key column beside the filter: both on
-- the fast path
SELECT rf_fast_blocks($$SELECT count(f.pay) FROM rf_fast f JOIN rf_fast_dim d ON f.k = d.k WHERE f.k < 3000$$) > 0 AS fast_with_range;
SELECT rf_same($$SELECT md5(string_agg(f.k::text, ',' ORDER BY f.k)) FROM rf_fast f JOIN rf_fast_dim d ON f.k = d.k WHERE f.k < 3000$$) AS fast_with_range;
SET search_path = runtime_filter;

-- A star join: the fact joined to two dimensions, each selective, is a
-- chain of hash joins over one scan. The upper join's key is a column of the
-- fact too, so its filter is tested at the scan as well: two Runtime Filter
-- lines on the heap fact, the more selective one first. On the AOCO fact the
-- first filter leads a Staged Scan, and a second filter column would cost it
-- that (the Staged Scan model takes a multi-column predicate at its
-- pessimistic estimate), so the second filter is left out and the scan
-- keeps its staged read of the first key. Through a LEFT join (fact outer)
-- the upper filter still reaches the scan, while the LEFT join itself gets
-- none; a key taken from a lower join's inner side gets none. (The upper
-- join's probe is the lower join's output, a thousand rows a segment and
-- under the gate on the probe's size: the two-filter case is planned
-- by force.)
CREATE FUNCTION rf_filters(q text) RETURNS int LANGUAGE plpgsql AS $$
DECLARE
	l text;
	n int := 0;
BEGIN
	FOR l IN EXECUTE 'EXPLAIN (COSTS OFF) ' || q LOOP
		IF l LIKE '%Runtime Filter:%' THEN
			n := n + 1;
		END IF;
	END LOOP;
	RETURN n;
END $$;
CREATE TABLE rf_dim_amt(amt int, flag int) DISTRIBUTED REPLICATED;
INSERT INTO rf_dim_amt SELECT i, i % 20 FROM generate_series(0, 999) i;
ANALYZE rf_dim_amt;
-- (k and amt are both derived from the row number, so only amt values 8 and
-- 18 modulo 20 occur among the rows whose k has flag 3: flag 8 keeps half
-- of them, flags 0-7 none)
SET whpg_runtime_filter_force = on;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k JOIN rf_dim_amt a ON f.amt = a.amt WHERE d.flag = 3 AND a.flag = 8;
SELECT count(*) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k JOIN rf_dim_amt a ON f.amt = a.amt WHERE d.flag = 3 AND a.flag = 8;
SELECT rf_filters($$SELECT count(*) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k JOIN rf_dim_amt a ON f.amt = a.amt WHERE d.flag = 3 AND a.flag = 8$$) AS star_two_filters_heap;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k JOIN rf_dim_amt a ON f.amt = a.amt WHERE d.flag = 3 AND a.flag = 8$$) AS star_two_filters_heap;
RESET whpg_runtime_filter_force;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k JOIN rf_dim_amt a ON f.amt = a.amt WHERE d.flag = 3 AND a.flag = 8;
SELECT rf_filters($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k JOIN rf_dim_amt a ON f.amt = a.amt WHERE d.flag = 3 AND a.flag = 8$$) AS star_keeps_staged_scan;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k JOIN rf_dim_amt a ON f.amt = a.amt WHERE d.flag = 3 AND a.flag = 8$$) AS star_keeps_staged_scan;
SELECT rf_filters($$SELECT count(*) FROM rf_fact_aoco f LEFT JOIN rf_dim d ON f.k = d.k AND d.flag = 3 JOIN rf_dim_amt a ON f.amt = a.amt WHERE a.flag = 1$$) AS through_left_join;
SELECT rf_same($$SELECT md5(string_agg(f.id::text || coalesce(d.k::text, 'x'), ',' ORDER BY f.id)) FROM rf_fact_aoco f LEFT JOIN rf_dim d ON f.k = d.k AND d.flag = 3 JOIN rf_dim_amt a ON f.amt = a.amt WHERE a.flag = 1$$) AS through_left_join;
SELECT rf_filters($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k JOIN rf_dim_amt a ON d.flag = a.amt WHERE d.flag < 3 AND a.flag = 1$$) AS key_from_inner_side;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k JOIN rf_dim_amt a ON d.flag = a.amt WHERE d.flag < 3 AND a.flag = 1$$) AS key_from_inner_side;

-- A join on several keys takes a filter over one of them: the key whose
-- values the inner side covers the smallest share of, by the statistics (the
-- inner side's distinct values of the key over the probe column's). rf_dim_mk
-- has every k of the fact, so a filter over k would pass every row, and 20 of
-- the fact's 1000 amt values, so the filter is over amt -- on whichever side
-- of the AND it stands. rf_dim_mk_k is the other way round: 60 k values
-- (every hundredth) with 100 amt values each, so its filter is over k, a
-- column with NULLs on both sides, which the filter rejects as the join does.
CREATE TABLE rf_dim_mk(k int, amt int) DISTRIBUTED REPLICATED;
INSERT INTO rf_dim_mk
	SELECT i, CASE WHEN i % 300 = 0 THEN NULL ELSE (i % 20) * 50 END
	  FROM generate_series(1, 6000) i;
CREATE TABLE rf_dim_mk_k(k int, amt int) DISTRIBUTED REPLICATED;
INSERT INTO rf_dim_mk_k
	SELECT j * 100 + 1, a FROM generate_series(0, 59) j CROSS JOIN generate_series(0, 99) a
	UNION ALL SELECT NULL, i FROM generate_series(0, 9) i;
ANALYZE rf_dim_mk;
ANALYZE rf_dim_mk_k;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_heap f JOIN rf_dim_mk d ON f.k = d.k AND f.amt = d.amt;
SELECT count(*) FROM rf_fact_heap f JOIN rf_dim_mk d ON f.k = d.k AND f.amt = d.amt;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_heap f JOIN rf_dim_mk d ON f.k = d.k AND f.amt = d.amt$$) AS two_keys_second_chosen;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim_mk d ON f.amt = d.amt AND f.k = d.k;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim_mk d ON f.amt = d.amt AND f.k = d.k$$) AS two_keys_first_chosen;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim_mk_k d ON f.amt = d.amt AND f.k = d.k;
SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim_mk_k d ON f.amt = d.amt AND f.k = d.k;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim_mk_k d ON f.amt = d.amt AND f.k = d.k$$) AS two_keys_nulls;

-- The filter's allocation failing, as an out-of-memory error would: the
-- error is the statement's, the session goes on, the next run is right.
SELECT public.gp_inject_fault('runtime_filter_create', 'error', dbid)
FROM gp_segment_configuration WHERE role = 'p' AND content >= 0;
SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT public.gp_inject_fault('runtime_filter_create', 'reset', dbid)
FROM gp_segment_configuration WHERE role = 'p' AND content >= 0;
SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;

-- Why a join got no filter: EXPLAIN (VERBOSE) says, under the join. The last
-- is a join on two keys where neither key alone would drop enough rows
-- (rf_dim's k and name cover 5000 of the fact's 6000). A join that got a
-- filter has no such line, and with the feature off there is none anywhere.
SELECT rf_declined($$SELECT count(*) FROM rf_fact_aoco f LEFT JOIN rf_dim d ON f.k = d.k AND d.flag = 3$$) AS left_join;
SELECT rf_declined($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k$$) AS unselective;
SELECT rf_declined($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_fact_heap g ON f.k = g.id$$) AS probe_under_motion;
SELECT rf_declined($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k AND f.tag = d.name$$) AS two_keys_neither_selective;
SELECT count(*) AS declined_lines_with_a_filter FROM rf_declined($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$);
SET whpg_enable_runtime_filter = off;
SELECT count(*) AS declined_lines_switched_off FROM rf_declined($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k$$);
RESET whpg_enable_runtime_filter;
EXPLAIN (VERBOSE, COSTS OFF)
SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k;

-- A probe whose key column has no statistics, a table never analyzed, is
-- not judged by the estimates: they are defaults, the same for a large
-- table and a small one. It gets its filter and the rows that arrive
-- decide. So does the small table, the join every probe row has a match
-- in (rf_dim_all), whose filter the scan then rests, and the join on two
-- keys, which takes the first eligible one for want of anything to choose
-- by. Once the table is analyzed the gates judge it again.
SET gp_autostats_mode = none;
CREATE TABLE rf_fact_nostats(LIKE rf_fact_heap) DISTRIBUTED BY (id);
INSERT INTO rf_fact_nostats SELECT * FROM rf_fact_heap;
CREATE TABLE rf_small_nostats(LIKE rf_fact_heap) DISTRIBUTED BY (id);
INSERT INTO rf_small_nostats SELECT * FROM rf_fact_heap WHERE id <= 3000;
RESET gp_autostats_mode;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_nostats f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS no_statistics,
	   rf_planned($$SELECT count(*) FROM rf_small_nostats f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS no_statistics_small,
	   rf_planned($$SELECT count(*) FROM rf_fact_nostats f JOIN rf_dim_all d ON f.k = d.k$$) AS no_statistics_every_row_matches;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_nostats f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS no_statistics,
	   rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_small_nostats f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS no_statistics_small;
SELECT rf_fault_hits('runtime_filter_rested', $$SELECT count(*) FROM rf_fact_nostats f JOIN rf_dim_all d ON f.k = d.k$$) > 0 AS no_statistics_useless_filter_rested;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_nostats f JOIN rf_dim_all d ON f.k = d.k$$) AS no_statistics_every_row_matches;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_nostats f JOIN rf_dim_mk d ON f.k = d.k AND f.amt = d.amt;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_nostats f JOIN rf_dim_mk d ON f.k = d.k AND f.amt = d.amt$$) AS no_statistics_two_keys;
ANALYZE rf_fact_nostats;
ANALYZE rf_small_nostats;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_nostats f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS analyzed,
	   rf_planned($$SELECT count(*) FROM rf_small_nostats f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS analyzed_small,
	   rf_planned($$SELECT count(*) FROM rf_fact_nostats f JOIN rf_dim_all d ON f.k = d.k$$) AS analyzed_every_row_matches;
SELECT rf_declined($$SELECT count(*) FROM rf_small_nostats f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS analyzed_small;
SELECT rf_declined($$SELECT count(*) FROM rf_fact_nostats f JOIN rf_dim_all d ON f.k = d.k$$) AS analyzed_every_row_matches;

-- A stage reorder rebuilds the staged quals, probe states included; the
-- filter's count must survive it, and the rebuild must not trip over the
-- probe list (the quals live in the stages' memory context). The planner
-- orders the stages by its estimates; d's statistics are planted so that
-- d = 1 looks like it keeps 5% of the rows where it keeps 99%, and the
-- executor swaps the d and e stages at the first window. The filter leads
-- Phase A (its 2% is the most selective estimate), so the join builds
-- first and the count is exact. (By the planted statistics the scan's own
-- predicate leaves a few hundred rows a segment, under the gate on the
-- probe's size: the filter is forced.)
CREATE FUNCTION rf_plant(rel regclass, att name, freqs real[]) RETURNS bool AS $$
    UPDATE pg_statistic
       SET stanullfrac = 0, stawidth = 4, stadistinct = 2,
           stakind1 = 1, staop1 = '=(int4,int4)'::regoperator, stacoll1 = 0,
           stanumbers1 = freqs, stavalues1 = '{0,1}'::int4[],
           stakind2 = 0, staop2 = 0, stacoll2 = 0, stanumbers2 = NULL, stavalues2 = NULL,
           stakind3 = 0, staop3 = 0, stacoll3 = 0, stanumbers3 = NULL, stavalues3 = NULL,
           stakind4 = 0, staop4 = 0, stacoll4 = 0, stanumbers4 = NULL, stavalues4 = NULL,
           stakind5 = 0, staop5 = 0, stacoll5 = 0, stanumbers5 = NULL, stavalues5 = NULL
     WHERE starelid = rel AND NOT stainherit
       AND staattnum = (SELECT attnum FROM pg_attribute
                         WHERE attrelid = rel AND attname = att)
    RETURNING true;
$$ LANGUAGE sql SET allow_system_table_mods = on;
CREATE TABLE rf_fact_reorder(id int, k int, d int, e int, pad text)
	USING ao_column WITH (compresstype = zstd, compresslevel = 1)
	DISTRIBUTED BY (id);
INSERT INTO rf_fact_reorder
	SELECT i, (i * 7919) % 6000 + 1, CASE WHEN i % 100 = 0 THEN 0 ELSE 1 END,
	       4 + i % 7, repeat('x', 20)
	  FROM generate_series(1, 200000) i;
ANALYZE rf_fact_reorder;
SELECT rf_plant('rf_fact_reorder', 'd', '{0.95, 0.05}');
SET whpg_runtime_filter_force = on;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_reorder f JOIN rf_dim dm ON f.k = dm.k
 WHERE dm.flag = 3 AND f.d = 1 AND f.e = 4;
SELECT count(*) AS unmatched_reorder FROM rf_fact_reorder
 WHERE k NOT IN (SELECT k FROM rf_dim WHERE flag = 3) \gset
SELECT rf_fault_hits('StagedScan_Stage_Reordered',
	$$SELECT count(*) FROM rf_fact_reorder f JOIN rf_dim dm ON f.k = dm.k WHERE dm.flag = 3 AND f.d = 1 AND f.e = 4$$) > 0
	AS reordered_under_filter;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_reorder f JOIN rf_dim dm ON f.k = dm.k WHERE dm.flag = 3 AND f.d = 1 AND f.e = 4$$)
	AS same_after_reorder;
SELECT rf_removed($$SELECT count(*) FROM rf_fact_reorder f JOIN rf_dim dm ON f.k = dm.k WHERE dm.flag = 3 AND f.d = 1 AND f.e = 4$$)
	= :unmatched_reorder AS removed_exact_after_reorder;
RESET whpg_runtime_filter_force;

-- A scan whose own qual has a SubPlan keeps the one qual it compiled. The
-- qual without the filter clauses, which a scan otherwise runs while none of
-- its filters is probed, would compile the SubPlan a second time: a second
-- state over the same subplan, which builds its hash table again, after a
-- rescan that the Motion in the subplan cannot take. The id lists are not
-- distributed by the column they are read for, so each hashed SubPlan reads
-- through a Broadcast Motion. The first join's filter removes rows. The
-- second is the rested and woken filter of rf_run_heap above, now with a
-- SubPlan in the scan's qual (every row passes it, by its other arm): the
-- clause stays in the qual and counts the rows off the rest itself.
CREATE TABLE rf_ids_a(y int, x int) DISTRIBUTED BY (y);
CREATE TABLE rf_ids_b(y int, x int) DISTRIBUTED BY (y);
INSERT INTO rf_ids_a SELECT i, i * 3 FROM generate_series(1, 20000) i;
INSERT INTO rf_ids_b SELECT i, i * 5 FROM generate_series(1, 20000) i;
ANALYZE rf_ids_a;
ANALYZE rf_ids_b;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k
 WHERE d.flag = 3 AND (f.id IN (SELECT x FROM rf_ids_a) OR f.id IN (SELECT x FROM rf_ids_b));
SELECT rf_same($$SELECT count(*) || ':' || sum(f.amt) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3 AND (f.id IN (SELECT x FROM rf_ids_a) OR f.id IN (SELECT x FROM rf_ids_b))$$)
	AS subplan_heap;
SELECT rf_removed($$SELECT count(*) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3 AND (f.id IN (SELECT x FROM rf_ids_a) OR f.id IN (SELECT x FROM rf_ids_b))$$) > 0
	AS subplan_heap_removed;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_run_heap f JOIN rf_dim d ON f.k = d.k
 WHERE f.id IN (SELECT x FROM rf_ids_a) OR f.amt < 7;
SELECT rf_fault_hits('runtime_filter_rested', $$SELECT count(*) FROM rf_run_heap f JOIN rf_dim d ON f.k = d.k WHERE f.id IN (SELECT x FROM rf_ids_a) OR f.amt < 7$$) AS subplan_rested,
	   rf_fault_hits('runtime_filter_woken', $$SELECT count(*) FROM rf_run_heap f JOIN rf_dim d ON f.k = d.k WHERE f.id IN (SELECT x FROM rf_ids_a) OR f.amt < 7$$) AS subplan_woken;
SELECT rf_removed($$SELECT count(*) FROM rf_run_heap f JOIN rf_dim d ON f.k = d.k WHERE f.id IN (SELECT x FROM rf_ids_a) OR f.amt < 7$$) BETWEEN 150000 AND 360000
	AS subplan_removed_after_waking;
SELECT rf_same($$SELECT count(*) || ':' || sum(f.amt) FROM rf_run_heap f JOIN rf_dim d ON f.k = d.k WHERE f.id IN (SELECT x FROM rf_ids_a) OR f.amt < 7$$)
	AS subplan_run_heap;

-- A partitioned fact. The Postgres planner reads it as an Append of the
-- partitions' scans, and every scan gets the clause, over the join's one
-- filter. The last partition is a heap table attached with its columns in
-- another order and a dropped column before them: its clause is over its
-- own column.
CREATE TABLE rf_fact_app(id int, k int, amt int, tag text)
	USING ao_column WITH (compresstype = zstd, compresslevel = 1)
	DISTRIBUTED BY (id)
	PARTITION BY RANGE (id) (START (1) END (150001) EVERY (50000));
CREATE TABLE rf_fact_app_odd(junk int, tag text, amt int, k int, id int) DISTRIBUTED BY (id);
ALTER TABLE rf_fact_app_odd DROP COLUMN junk;
ALTER TABLE rf_fact_app ATTACH PARTITION rf_fact_app_odd FOR VALUES FROM (150001) TO (200001);
INSERT INTO rf_fact_app SELECT id, k, amt, tag FROM rf_fact_heap;
ANALYZE rf_fact_app;
EXPLAIN (COSTS OFF)
SELECT count(*), sum(f.amt) FROM rf_fact_app f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT count(*), sum(f.amt) FROM rf_fact_app f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_app f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$)
	AS append_same;

-- The scans together remove every row without a match: what is left is what
-- the join returns.
SELECT count(*) AS unmatched FROM rf_fact_app f
 WHERE NOT EXISTS (SELECT 1 FROM rf_dim d WHERE d.k = f.k AND d.flag = 3) \gset
SELECT rf_removed($$SELECT count(*) FROM rf_fact_app f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$)
	= :unmatched AS append_removed;

-- A second join above the first: its key comes down the first join's outer
-- side to the Append, and each scan gets a clause for either join. (The
-- filters are forced: over heap partitions and with these sizes the second
-- one is not what the gates would plan.)
SET whpg_runtime_filter_force = on;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_app f JOIN rf_dim d ON f.k = d.k JOIN rf_dim_40 e ON f.amt = e.k WHERE d.flag = 3$$)
	AS append_chain_planned;
SELECT rf_same($$SELECT count(*) || ':' || sum(f.amt) FROM rf_fact_app f JOIN rf_dim d ON f.k = d.k JOIN rf_dim_40 e ON f.amt = e.k WHERE d.flag = 3$$)
	AS append_chain;
RESET whpg_runtime_filter_force;

-- Partitions pruned at plan time have no scan, and the rest keep theirs.
SELECT rf_same($$SELECT count(*) || ':' || sum(f.amt) FROM rf_fact_app f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3 AND f.id > 120000$$)
	AS append_pruned;

-- A semi join filters the Append's scans; an anti join and a left join,
-- which keep the rows without a match, do not.
SELECT rf_planned($$SELECT count(*) FROM rf_fact_app f WHERE f.k IN (SELECT k FROM rf_dim WHERE flag = 3)$$) AS append_semi,
	   rf_planned($$SELECT count(*) FROM rf_fact_app f WHERE NOT EXISTS (SELECT 1 FROM rf_dim d WHERE d.k = f.k AND d.flag = 3)$$) AS append_anti,
	   rf_planned($$SELECT count(*) FROM rf_fact_app f LEFT JOIN rf_dim d ON f.k = d.k AND d.flag = 3$$) AS append_left;
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_app f WHERE f.k IN (SELECT k FROM rf_dim WHERE flag = 3)$$)
	AS append_semi_same;

-- A UNION ALL is an Append too. A branch that is a scan with the key as a
-- column gets the clause; one that computes the column is passed over and
-- its rows reach the join unfiltered.
EXPLAIN (COSTS OFF)
SELECT count(*) FROM (SELECT k FROM rf_fact_heap UNION ALL SELECT k + 0 FROM rf_fact_ao) f
  JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT rf_same($$SELECT count(*)::text FROM (SELECT k FROM rf_fact_heap UNION ALL SELECT k + 0 FROM rf_fact_ao) f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$)
	AS union_all_same;

-- No branch a scan with the key as a column: no filter.
SELECT rf_declined($$SELECT count(*) FROM (SELECT k + 0 AS k FROM rf_fact_heap UNION ALL SELECT k + 0 FROM rf_fact_ao) f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$);

-- The partitions read without the table they belong to: a partition that
-- is itself partitioned, named in the query, and two leaves in a UNION ALL.
-- The query has no lock on the table above them, and the pass, which reads
-- a partitioned probe's statistics from an ancestor, takes them from one the
-- query has locked or from the scans themselves.
CREATE TABLE rf_fact_sub(id int, k int, amt int) DISTRIBUTED BY (id) PARTITION BY RANGE (id);
CREATE TABLE rf_fact_sub_a PARTITION OF rf_fact_sub FOR VALUES FROM (1) TO (100001) PARTITION BY RANGE (id);
CREATE TABLE rf_fact_sub_a1 PARTITION OF rf_fact_sub_a FOR VALUES FROM (1) TO (50001);
CREATE TABLE rf_fact_sub_a2 PARTITION OF rf_fact_sub_a FOR VALUES FROM (50001) TO (100001);
CREATE TABLE rf_fact_sub_b PARTITION OF rf_fact_sub FOR VALUES FROM (100001) TO (200001);
INSERT INTO rf_fact_sub SELECT id, k, amt FROM rf_fact_heap;
ANALYZE rf_fact_sub;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_sub_a f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS subpartition_planned,
	   rf_planned($$SELECT count(*) FROM (SELECT k FROM rf_fact_sub_a1 UNION ALL SELECT k FROM rf_fact_sub_a2) f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS leaves_planned;
SELECT rf_same($$SELECT count(*) || ':' || sum(f.amt) FROM rf_fact_sub_a f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS subpartition_same,
	   rf_same($$SELECT count(*)::text FROM (SELECT k FROM rf_fact_sub_a1 UNION ALL SELECT k FROM rf_fact_sub_a2) f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS leaves_same;

-- Two partitioned tables in a UNION ALL make one Append of the partitions of
-- both. Every scan gets the clause; the statistics the pass judges by are
-- those of the first table.
SELECT rf_planned($$SELECT count(*) FROM (SELECT k FROM rf_fact_app UNION ALL SELECT k FROM rf_fact_sub) f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS two_tables_planned,
	   rf_filters($$SELECT count(*) FROM (SELECT k FROM rf_fact_app UNION ALL SELECT k FROM rf_fact_sub) f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS two_tables_clauses;
SELECT rf_same($$SELECT count(*)::text FROM (SELECT k FROM rf_fact_app UNION ALL SELECT k FROM rf_fact_sub) f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS two_tables_same;
SELECT rf_planned($$SELECT count(*) FROM (SELECT amt, k FROM rf_fact_app UNION ALL SELECT amt, k FROM rf_fact_sub) f JOIN rf_dim d ON f.k = d.k AND f.amt = d.k + 0 WHERE d.flag = 3$$) AS two_tables_two_keys_planned;
SELECT rf_same($$SELECT count(*)::text FROM (SELECT amt, k FROM rf_fact_app UNION ALL SELECT amt, k FROM rf_fact_sub) f JOIN rf_dim d ON f.k = d.k AND f.amt = d.k + 0 WHERE d.flag = 3$$) AS two_tables_two_keys_same;

-- A join on the partition key prunes the Append through a Partition
-- Selector. What its filter still finds to remove in the partitions that are
-- read cannot be told at plan time, so the clause claims nothing: it is an
-- ordinary clause of each scan and never the leader of a Staged Scan. Here
-- the matching ids are a hundred of the first partition's 50000; pruning
-- leaves that partition and the filter removes the rest of it.
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_app f JOIN rf_dim d ON f.id = d.k WHERE d.flag = 3;
SELECT rf_removed($$SELECT count(*) FROM rf_fact_app f JOIN rf_dim d ON f.id = d.k WHERE d.flag = 3$$)
		 BETWEEN 49900 - 3 AND 49900 AS pruning_join_removed;
SELECT rf_same($$SELECT count(*) || ':' || sum(f.amt) FROM rf_fact_app f JOIN rf_dim d ON f.id = d.k WHERE d.flag = 3$$) AS pruning_join_same;

-- Keys scattered through every partition: the join prunes none of them, and
-- its filter drops the two rows in three that have no match.
CREATE TABLE rf_ids_third(x int) DISTRIBUTED BY (x);
INSERT INTO rf_ids_third SELECT i * 3 FROM generate_series(1, 66666) i;
ANALYZE rf_ids_third;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_app f JOIN rf_ids_third t ON f.id = t.x$$) AS scattered_keys_planned,
	   rf_removed($$SELECT count(*) FROM rf_fact_app f JOIN rf_ids_third t ON f.id = t.x$$)
		 BETWEEN 133334 - 3 AND 133334 AS scattered_keys_removed;
SELECT rf_same($$SELECT count(*) || ':' || sum(f.amt) FROM rf_fact_app f JOIN rf_ids_third t ON f.id = t.x$$) AS scattered_keys_same;

-- Such a clause is placed after every other join's, whichever join is the
-- lower, and may not cost a scan the Staged Scan another filter leads. With
-- the pruning join below the join on k, k's filter still leads the AOCO
-- partitions' scans and the id clause is left out of them; the heap
-- partition takes both.
SET join_collapse_limit = 1;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_app f JOIN rf_ids_third t ON f.id = t.x JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT rf_same($$SELECT count(*) || ':' || sum(f.amt) FROM rf_fact_app f JOIN rf_ids_third t ON f.id = t.x JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS pruning_join_below_same;
RESET join_collapse_limit;

-- A join on several keys takes one it does not prune by, where there is
-- one: that key's estimate is of the rows the scans read.
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_app f JOIN rf_dim d ON f.id = d.k AND f.k = d.kb WHERE d.flag = 3;
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_app f JOIN rf_dim d ON f.id = d.k AND f.k = d.kb WHERE d.flag = 3$$) AS pruning_join_two_keys_same;

-- A useless filter is rested across the partitions: the tally is the
-- filter's, so the rows of one partition's scan count on in the next.
SET whpg_runtime_filter_force = on;
SELECT rf_fault_hits('runtime_filter_rested', $$SELECT count(*) FROM rf_fact_app f JOIN rf_dim_all d ON f.k = d.k$$) > 0
	AS append_useless_rested;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_app f JOIN rf_dim_all d ON f.k = d.k$$)
	AS append_useless_same;
RESET whpg_runtime_filter_force;

----------------------------------------------------------------------
-- Part 2: GPORCA
----------------------------------------------------------------------
SET optimizer = on;

EXPLAIN (COSTS OFF)
SELECT count(*), sum(f.amt) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT count(*), sum(f.amt) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$);
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$);
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_ao f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$);
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3 AND f.amt < 50$$);

SELECT rf_planned($$SELECT count(*) FROM rf_fact_aoco f LEFT JOIN rf_dim d ON f.k = d.k AND d.flag = 3$$) AS left_join;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_aoco f WHERE EXISTS (SELECT 1 FROM rf_dim d WHERE d.k = f.k AND d.flag = 3)$$) AS semi_join;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_aoco f WHERE NOT EXISTS (SELECT 1 FROM rf_dim d WHERE d.k = f.k AND d.flag = 3)$$) AS anti_join;
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_aoco f LEFT JOIN rf_dim d ON f.k = d.k AND d.flag = 3$$) AS left_join;
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_aoco f WHERE EXISTS (SELECT 1 FROM rf_dim d WHERE d.k = f.k AND d.flag = 3)$$) AS semi_join;
SELECT rf_same($$SELECT count(*)::text FROM rf_fact_aoco f WHERE NOT EXISTS (SELECT 1 FROM rf_dim d WHERE d.k = f.k AND d.flag = 3)$$) AS anti_join;

SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.kb WHERE d.flag = 3$$) AS cross_type;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim d ON f.tag = d.name WHERE d.flag = 3$$) AS text_key;
-- The array key GPORCA relabels to anyarray: the filter is on the column,
-- hashed by its own type. GPORCA expects every probe row to match (it has
-- no statistics on an array column), so the filter is forced.
SET whpg_runtime_filter_force = on;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_arr f JOIN rf_dim_arr d ON f.karr = d.karr WHERE d.flag = 3;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_arr f JOIN rf_dim_arr d ON f.karr = d.karr WHERE d.flag = 3$$) AS array_key;
RESET whpg_runtime_filter_force;
SELECT rf_filters($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k JOIN rf_dim_amt a ON f.amt = a.amt WHERE d.flag = 3 AND a.flag = 8$$) AS star_keeps_staged_scan;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k JOIN rf_dim_amt a ON f.amt = a.amt WHERE d.flag = 3 AND a.flag = 8$$) AS star_keeps_staged_scan;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_fact_heap g ON f.k = g.id$$) AS probe_under_motion;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k$$) AS unselective;
-- Rescans: a correlated subquery runs again for every outer row. GPORCA
-- keeps the outer reference above the join, so the hash join inside keeps
-- its table and filter across the runs, and the probe scan is read again
-- through the filter. The fact is replicated so that the subquery runs on
-- one segment with no Motion. (The Postgres planner materializes every scan
-- of a correlated subplan and plans no filter there; its rescans are those
-- of a nested loop, Part 1.)
CREATE TABLE rf_fact_rep (LIKE rf_fact_heap)
	USING ao_column WITH (compresstype = zstd, compresslevel = 1) DISTRIBUTED REPLICATED;
INSERT INTO rf_fact_rep SELECT * FROM rf_fact_heap;
ANALYZE rf_fact_rep;
EXPLAIN (COSTS OFF)
SELECT v.flag, (SELECT count(*) FROM rf_fact_rep f JOIN rf_dim_rep d ON f.k = d.k WHERE d.flag = 3 AND f.amt > v.flag * 10)
FROM (SELECT DISTINCT flag FROM rf_dim_rep WHERE flag < 3) v ORDER BY 1;
SELECT rf_filters_built($$SELECT v.flag, (SELECT count(*) FROM rf_fact_rep f JOIN rf_dim_rep d ON f.k = d.k WHERE d.flag = 3 AND f.amt > v.flag * 10) FROM (SELECT DISTINCT flag FROM rf_dim_rep WHERE flag < 3) v ORDER BY 1$$) AS filters_built_once;
SELECT rf_same($$SELECT md5(string_agg(flag::text || ':' || c::text, ',' ORDER BY flag)) FROM (SELECT v.flag, (SELECT count(*) FROM rf_fact_rep f JOIN rf_dim_rep d ON f.k = d.k WHERE d.flag = 3 AND f.amt > v.flag * 10) c FROM (SELECT DISTINCT flag FROM rf_dim_rep WHERE flag < 3) v) s$$) AS rescan;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim_mk d ON f.k = d.k AND f.amt = d.amt;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_aoco f JOIN rf_dim_mk d ON f.k = d.k AND f.amt = d.amt$$) AS two_keys_second_chosen;
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_heap f JOIN rf_dim_mk_k d ON f.amt = d.amt AND f.k = d.k;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_heap f JOIN rf_dim_mk_k d ON f.amt = d.amt AND f.k = d.k$$) AS two_keys_nulls;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k AND f.tag = d.name$$) AS two_keys_neither_selective;

-- Two replicated tables: GPORCA joins them on one segment, and in that
-- slice its row estimates count a replicated table once per segment of the
-- cluster. The gates read the rows the one segment sees: a build side of
-- 50000 ids fits a 64 kB filter, which three times as many would not.
SET whpg_runtime_filter_max_size = '64kB';
EXPLAIN (COSTS OFF)
SELECT count(*) FROM rf_fact_rep f JOIN rf_fact_rep g ON f.id = g.id WHERE g.amt < 250;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_rep f JOIN rf_fact_rep g ON f.id = g.id WHERE g.amt < 250$$) AS replicated_build;
RESET whpg_runtime_filter_max_size;

-- A partitioned AOCO fact: the filter leads the dynamic scan's Staged Scan
-- in every partition.
CREATE TABLE rf_fact_part(id int, k int, amt int, tag text)
	USING ao_column WITH (compresstype = zstd, compresslevel = 1)
	DISTRIBUTED BY (id)
	PARTITION BY RANGE (id) (START (1) END (200001) EVERY (50000));
INSERT INTO rf_fact_part SELECT id, k, amt, tag FROM rf_fact_heap;
ANALYZE rf_fact_part;
EXPLAIN (COSTS OFF)
SELECT count(*), sum(f.amt) FROM rf_fact_part f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT count(*), sum(f.amt) FROM rf_fact_part f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_part f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS partitioned;

-- SubPlans in the probe's predicate (Part 1): GPORCA evaluates them in a
-- Result above the scan, not in the scan's qual, and the filter passes the
-- Result to the scan, here to every partition's.
SELECT rf_planned($$SELECT count(*) FROM rf_fact_part f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3 AND (f.id IN (SELECT x FROM rf_ids_a) OR f.id IN (SELECT x FROM rf_ids_b))$$)
	AS subplan_part_planned;
SELECT rf_same($$SELECT count(*) || ':' || sum(f.amt) FROM rf_fact_part f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3 AND (f.id IN (SELECT x FROM rf_ids_a) OR f.id IN (SELECT x FROM rf_ids_b))$$)
	AS subplan_part;

-- A UNION ALL under GPORCA is an Append too, of scans or of Results over
-- them. Whatever its branches get, the answer is the same.
EXPLAIN (COSTS OFF)
SELECT count(*) FROM (SELECT k FROM rf_fact_heap UNION ALL SELECT k FROM rf_fact_ao) f
  JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3;
SELECT rf_same($$SELECT count(*)::text FROM (SELECT k FROM rf_fact_heap UNION ALL SELECT k FROM rf_fact_ao) f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$)
	AS orca_union_all_same;
SELECT rf_same($$SELECT count(*)::text FROM (SELECT k FROM rf_fact_part UNION ALL SELECT amt FROM rf_fact_aoco) f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$)
	AS orca_union_all_part_same;

-- A useless filter on the partitioned fact is rested for every partition's
-- scan together: the tally is the filter's own, not each scan's, so the
-- partitions (50000 rows each, fewer than the 65536 a filter is judged over)
-- do not each start it over, and the filter is rested although no one
-- partition's scan reads enough rows to judge it. The dimension holds every
-- key of the fact (Part 1), and the filter is forced.
SET whpg_runtime_filter_force = on;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_part f JOIN rf_dim_all d ON f.k = d.k$$) AS forced_partitioned;
SELECT rf_fault_hits('runtime_filter_rested', $$SELECT count(*) FROM rf_fact_part f JOIN rf_dim_all d ON f.k = d.k$$) > 0 AS useless_filter_partitioned_rested;
SELECT rf_same($$SELECT md5(string_agg(f.id::text, ',' ORDER BY f.id)) FROM rf_fact_part f JOIN rf_dim_all d ON f.k = d.k$$) AS useless_filter_partitioned;
RESET whpg_runtime_filter_force;

-- EXPLAIN ANALYZE counts what a scan's filters removed, summed over the
-- segments ("Rows Removed by Runtime Filter"), apart from "Rows Removed by
-- Filter", the scan's own predicate's count on the segment EXPLAIN reports
-- (see Part 1). The heap probe may fall short of the
-- unmatched rows by one per segment: the join fetches one outer row before
-- it builds, and that row is never tested by the filter. The AOCO probes are
-- exact: the filter leads their Staged Scan, so the join builds first.
SELECT count(*) AS unmatched FROM rf_fact_heap
 WHERE k IS NULL OR k NOT IN (SELECT k FROM rf_dim WHERE flag = 3) \gset
SELECT rf_removed($$SELECT count(*) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$)
         BETWEEN :unmatched - 3 AND :unmatched AS removed_heap,
       rf_removed($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$)
         = :unmatched AS removed_aoco_fast_path,
       rf_removed($$SELECT count(*) FROM rf_fact_part f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$)
         = :unmatched AS removed_partitioned,
       rf_removed($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.tag = d.name WHERE d.flag = 3$$)
         BETWEEN :unmatched * 9 / 10 AND :unmatched AS removed_text_key_bloom;

-- A Staged Scan that falls back counts each row once. The dimension's
-- statistics are from when it held 50 keys; with 3000 the filter keeps half
-- of the fact's rows where the planner expected under one in a hundred, so
-- the filter leads a Staged Scan whose first batch hands every segment file
-- to the ordinary scan. That scan reads the file from its start and tests
-- the rows Phase A had rejected a second time; they are counted the once.
CREATE TABLE rf_dim_grown(k int) DISTRIBUTED BY (k);
INSERT INTO rf_dim_grown SELECT i FROM generate_series(1, 50) i;
ANALYZE rf_dim_grown;
INSERT INTO rf_dim_grown SELECT i FROM generate_series(51, 3000) i;
CREATE FUNCTION rf_fell_back(q text) RETURNS bool LANGUAGE plpgsql AS $$
DECLARE
	l text;
BEGIN
	FOR l IN EXECUTE 'EXPLAIN (ANALYZE, COSTS OFF, TIMING OFF, SUMMARY OFF) ' || q LOOP
		IF l LIKE '%Stage Fallback:%' THEN
			RETURN true;
		END IF;
	END LOOP;
	RETURN false;
END $$;
SELECT count(*) AS unmatched_grown FROM rf_fact_aoco
 WHERE k IS NULL OR k NOT IN (SELECT k FROM rf_dim_grown) \gset
SELECT rf_fell_back($$SELECT count(*), sum(f.amt) FROM rf_fact_aoco f JOIN rf_dim_grown d ON f.k = d.k$$) AS staged_scan_fell_back,
       rf_removed($$SELECT count(*), sum(f.amt) FROM rf_fact_aoco f JOIN rf_dim_grown d ON f.k = d.k$$)
         = :unmatched_grown AS removed_once_after_fallback;

-- The pass decides the Staged Scan of a probe it gives a filter again, heap or
-- AOCO, under either optimizer, on a PlannerInfo of its own. The RelOptInfo it
-- costs comes from build_simple_rel(), which runs get_relation_info_hook, and
-- an extension's hook may read the Query as planner() hands it over (one
-- re-checks partial-index predicates against jointree->quals); the hook
-- installed here errors out where such a hook would have crashed the
-- coordinator. It stays installed for the session, which ends here.
CREATE FUNCTION whpg_install_relation_info_root_check() RETURNS void
  AS '$libdir/regress.so' LANGUAGE C STRICT;
SELECT whpg_install_relation_info_root_check();
SELECT rf_planned($$SELECT count(*) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS hook_sees_jointree_heap_orca,
       rf_planned($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS hook_sees_jointree_aoco_orca;
SET optimizer = off;
SELECT rf_planned($$SELECT count(*) FROM rf_fact_heap f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS hook_sees_jointree_heap_planner,
       rf_planned($$SELECT count(*) FROM rf_fact_aoco f JOIN rf_dim d ON f.k = d.k WHERE d.flag = 3$$) AS hook_sees_jointree_aoco_planner;

RESET optimizer;
RESET search_path;
DROP SCHEMA runtime_filter CASCADE;
