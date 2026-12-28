-- A REPEATABLE READ transaction that reads a column-oriented append-optimized
-- table after another session added or rewrote a column: a query that reads the
-- column fails with a serialization error, any other query works.

CREATE TABLE aoco_read_rr (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
CREATE INDEX aoco_read_rr_a ON aoco_read_rr (a);
INSERT INTO aoco_read_rr SELECT i, i FROM generate_series(1, 5) i;

-- ADD COLUMN
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM pg_am WHERE amname = 'ao_column';
1: SELECT count(*) FROM gp_dist_random('pg_am') WHERE amname = 'ao_column';
2: ALTER TABLE aoco_read_rr ADD COLUMN c int DEFAULT 7;
1: SAVEPOINT s;
1: SELECT a, b FROM aoco_read_rr ORDER BY a;
1: ROLLBACK TO s;
1: SAVEPOINT s;
1: SELECT count(*) FROM aoco_read_rr;
1: ROLLBACK TO s;
1: SAVEPOINT s;
1: SELECT * FROM aoco_read_rr ORDER BY a;
1: ROLLBACK TO s;
1: ROLLBACK;
1: SELECT * FROM aoco_read_rr ORDER BY a;
1: DROP TABLE aoco_read_rr;

CREATE TABLE aoco_read_rr (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
CREATE INDEX aoco_read_rr_a ON aoco_read_rr (a);
INSERT INTO aoco_read_rr SELECT i, i FROM generate_series(1, 5) i;

-- ALTER COLUMN TYPE
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM pg_am WHERE amname = 'ao_column';
1: SELECT count(*) FROM gp_dist_random('pg_am') WHERE amname = 'ao_column';
2: ALTER TABLE aoco_read_rr ALTER COLUMN b TYPE bigint;
1: SAVEPOINT s;
1: SELECT a FROM aoco_read_rr ORDER BY a;
1: ROLLBACK TO s;
1: SAVEPOINT s;
1: SELECT b FROM aoco_read_rr ORDER BY b;
1: ROLLBACK TO s;
1: ROLLBACK;
1: SELECT * FROM aoco_read_rr ORDER BY a;
1: DROP TABLE aoco_read_rr;

CREATE TABLE aoco_read_rr (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
CREATE INDEX aoco_read_rr_a ON aoco_read_rr (a);
INSERT INTO aoco_read_rr SELECT i, i FROM generate_series(1, 5) i;

-- two rewrites, after which the column has its old file number again
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM pg_am WHERE amname = 'ao_column';
1: SELECT count(*) FROM gp_dist_random('pg_am') WHERE amname = 'ao_column';
2: ALTER TABLE aoco_read_rr ALTER COLUMN b TYPE bigint;
2: ALTER TABLE aoco_read_rr ALTER COLUMN b TYPE int;
1: SAVEPOINT s;
1: SELECT b FROM aoco_read_rr ORDER BY b;
1: ROLLBACK TO s;
1: ROLLBACK;
1: SELECT * FROM aoco_read_rr ORDER BY a;
1: DROP TABLE aoco_read_rr;

CREATE TABLE aoco_read_rr (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
CREATE INDEX aoco_read_rr_a ON aoco_read_rr (a);
INSERT INTO aoco_read_rr SELECT i, i FROM generate_series(1, 5) i;

-- index scan
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM pg_am WHERE amname = 'ao_column';
1: SELECT count(*) FROM gp_dist_random('pg_am') WHERE amname = 'ao_column';
2: ALTER TABLE aoco_read_rr ALTER COLUMN b TYPE bigint;
1: SAVEPOINT s;
1: SET LOCAL enable_seqscan = off;
1: SELECT a FROM aoco_read_rr WHERE a = 2;
1: SELECT b FROM aoco_read_rr WHERE a = 2;
1: ROLLBACK TO s;
1: ROLLBACK;
1: SELECT * FROM aoco_read_rr ORDER BY a;
1: DROP TABLE aoco_read_rr;

-- The rewrite of a column rebuilds its indexes, and they hold the new values.
-- A scan that uses an index would find the rows by values that the snapshot
-- does not see, and miss them by the values that it sees.  So it is refused,
-- also when it does not fetch the column or gets no row from the index.
CREATE TABLE aoco_read_rr (a int, b int, c int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
CREATE INDEX aoco_read_rr_b ON aoco_read_rr (b);
INSERT INTO aoco_read_rr SELECT i, i, i FROM generate_series(1, 5) i;
1: SET optimizer = off;

-- index scan on the rewritten column
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM pg_am WHERE amname = 'ao_column';
1: SELECT count(*) FROM gp_dist_random('pg_am') WHERE amname = 'ao_column';
2: ALTER TABLE aoco_read_rr ALTER COLUMN b TYPE int USING b + 100;
1: SAVEPOINT s;
1: SET LOCAL enable_seqscan = off;
1: SET LOCAL enable_bitmapscan = off;
1: SET LOCAL enable_indexonlyscan = off;
1: EXPLAIN (COSTS OFF) SELECT a FROM aoco_read_rr WHERE b > 100;
1: ROLLBACK TO s;
1: SET LOCAL enable_seqscan = off;
1: SET LOCAL enable_bitmapscan = off;
1: SET LOCAL enable_indexonlyscan = off;
1: SELECT a FROM aoco_read_rr WHERE b > 100;
1: ROLLBACK TO s;
1: SET LOCAL enable_seqscan = off;
1: SET LOCAL enable_bitmapscan = off;
1: SET LOCAL enable_indexonlyscan = off;
1: SELECT a FROM aoco_read_rr WHERE b <= 5;
1: ROLLBACK TO s;
1: ROLLBACK;

-- index-only scan on the rewritten column
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM pg_am WHERE amname = 'ao_column';
1: SELECT count(*) FROM gp_dist_random('pg_am') WHERE amname = 'ao_column';
2: ALTER TABLE aoco_read_rr ALTER COLUMN b TYPE int USING b + 100;
1: SAVEPOINT s;
1: SET LOCAL enable_seqscan = off;
1: SET LOCAL enable_bitmapscan = off;
1: EXPLAIN (COSTS OFF) SELECT b FROM aoco_read_rr WHERE b > 200;
1: ROLLBACK TO s;
1: SET LOCAL enable_seqscan = off;
1: SET LOCAL enable_bitmapscan = off;
1: SELECT b FROM aoco_read_rr WHERE b > 200;
1: ROLLBACK TO s;
1: SET LOCAL enable_seqscan = off;
1: SET LOCAL enable_bitmapscan = off;
1: SELECT b FROM aoco_read_rr WHERE b <= 105;
1: ROLLBACK TO s;
1: ROLLBACK;

-- bitmap scan on the rewritten column
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM pg_am WHERE amname = 'ao_column';
1: SELECT count(*) FROM gp_dist_random('pg_am') WHERE amname = 'ao_column';
2: ALTER TABLE aoco_read_rr ALTER COLUMN b TYPE int USING b + 100;
1: SAVEPOINT s;
1: SET LOCAL enable_seqscan = off;
1: SET LOCAL enable_indexscan = off;
1: EXPLAIN (COSTS OFF) SELECT a FROM aoco_read_rr WHERE b > 300;
1: ROLLBACK TO s;
1: SET LOCAL enable_seqscan = off;
1: SET LOCAL enable_indexscan = off;
1: SELECT a FROM aoco_read_rr WHERE b > 300;
1: ROLLBACK TO s;
1: SET LOCAL enable_seqscan = off;
1: SET LOCAL enable_indexscan = off;
1: SELECT a FROM aoco_read_rr WHERE b <= 205;
1: ROLLBACK TO s;
1: ROLLBACK;

-- the rewrite or the addition of a column without an index is no conflict
-- for a scan that does not fetch it
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM pg_am WHERE amname = 'ao_column';
1: SELECT count(*) FROM gp_dist_random('pg_am') WHERE amname = 'ao_column';
2: ALTER TABLE aoco_read_rr ALTER COLUMN c TYPE int USING c + 100, ADD COLUMN d int DEFAULT 7;
1: SAVEPOINT s;
1: SET LOCAL enable_seqscan = off;
1: SET LOCAL enable_bitmapscan = off;
1: SELECT a, b FROM aoco_read_rr WHERE b = 302;
1: ROLLBACK TO s;
1: SET LOCAL enable_seqscan = off;
1: SET LOCAL enable_bitmapscan = off;
1: SELECT c FROM aoco_read_rr WHERE b = 302;
1: ROLLBACK TO s;
1: SET LOCAL enable_seqscan = off;
1: SET LOCAL enable_bitmapscan = off;
1: SELECT d FROM aoco_read_rr WHERE b = 302;
1: ROLLBACK TO s;
1: ROLLBACK;
1: RESET optimizer;
1: SELECT * FROM aoco_read_rr ORDER BY a;
1: DROP TABLE aoco_read_rr;

-- a table that is newer than the snapshot, and changes of the transaction itself
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT count(*) FROM gp_dist_random('pg_am') WHERE amname = 'ao_column';
2: CREATE TABLE aoco_read_rr (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
2: INSERT INTO aoco_read_rr VALUES (1, 1);
1: SELECT * FROM aoco_read_rr;
1: INSERT INTO aoco_read_rr VALUES (2, 2);
1: SELECT * FROM aoco_read_rr;
1: COMMIT;
1: BEGIN ISOLATION LEVEL REPEATABLE READ;
1: SELECT * FROM aoco_read_rr ORDER BY a;
1: ALTER TABLE aoco_read_rr ADD COLUMN c int DEFAULT 7;
1: ALTER TABLE aoco_read_rr ALTER COLUMN b TYPE bigint;
1: SELECT * FROM aoco_read_rr ORDER BY a;
1: COMMIT;
2: DROP TABLE aoco_read_rr;

-- in READ COMMITTED a STABLE function reads with the snapshot of the calling
-- statement, which can be older than the change too
CREATE TABLE aoco_read_stable (a int, b int) WITH (appendonly=true, orientation=column) DISTRIBUTED BY (a);
INSERT INTO aoco_read_stable SELECT i, i FROM generate_series(1, 5) i;
CREATE FUNCTION aoco_read_stable_f(q text) RETURNS bigint AS $$
DECLARE
    n bigint; /* in func */
BEGIN
    PERFORM pg_advisory_xact_lock(4711); /* in func */
    EXECUTE q INTO n; /* in func */
    RETURN n; /* in func */
END; /* in func */
$$ LANGUAGE plpgsql STABLE;
2: BEGIN;
2: SELECT pg_advisory_xact_lock(4711);
1&: SELECT aoco_read_stable_f('SELECT sum(c) FROM aoco_read_stable');
2: ALTER TABLE aoco_read_stable ADD COLUMN c int DEFAULT 7;
2: COMMIT;
1<:
1: SELECT aoco_read_stable_f('SELECT sum(c) FROM aoco_read_stable');
2: BEGIN;
2: SELECT pg_advisory_xact_lock(4711);
1&: SELECT aoco_read_stable_f('SELECT sum(b) FROM aoco_read_stable');
2: ALTER TABLE aoco_read_stable ALTER COLUMN b TYPE bigint;
2: COMMIT;
1<:
1: SELECT aoco_read_stable_f('SELECT sum(b) FROM aoco_read_stable');
2: BEGIN;
2: SELECT pg_advisory_xact_lock(4711);
1&: SELECT aoco_read_stable_f('SELECT sum(a) FROM aoco_read_stable');
2: ALTER TABLE aoco_read_stable ALTER COLUMN b TYPE int;
2: COMMIT;
1<:
1: DROP TABLE aoco_read_stable;
1: DROP FUNCTION aoco_read_stable_f(text);

1q:
2q:
