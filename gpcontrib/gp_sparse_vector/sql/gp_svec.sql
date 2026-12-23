CREATE EXTENSION gp_sparse_vector;

SET search_path TO sparse_vector;

DROP TABLE if exists test;
CREATE TABLE test (a int, b svec) DISTRIBUTED BY (a);

INSERT INTO test (SELECT 1,gp_extract_feature_histogram('{"one","two","three","four","five","six"}','{"twe","four","five","six","one","three","two","one"}'));
INSERT INTO test (SELECT 2,gp_extract_feature_histogram('{"one","two","three","four","five","six"}','{"the","brown","cat","ran","across","three","dogs"}'));
INSERT INTO test (SELECT 3,gp_extract_feature_histogram('{"one","two","three","four","five","six"}','{"two","four","five","six","one","three","two","one"}'));

-- Test the equals operator (should be only 3 rows)
SELECT a,b::float8[] cross_product_equals FROM (SELECT a,b FROM test) foo WHERE b = foo.b ORDER BY a;

DROP TABLE IF EXISTS test2;
CREATE TABLE test2 AS SELECT * FROM test DISTRIBUTED BY (a);
-- Test the plus operator (should be 9 rows)
SELECT (t1.b+t2.b)::float8[] cross_product_sum FROM test t1, test2 t2 ORDER BY 1;

-- Test ORDER BY
SELECT (t1.b+t2.b)::float8[] cross_product_sum, l2norm(t1.b+t2.b) l2norm, (t1.b+t2.b) sparse_vector FROM test t1, test2 t2 ORDER BY 3;

SELECT (sum(t1.b))::float8[] AS features_sum FROM test t1;
-- Test the div operator
SELECT (t1.b/(SELECT sum(b) FROM test))::float8[] AS weights FROM test t1 ORDER BY a;
-- Test the * operator
SELECT t1.b %*% (t1.b/(SELECT sum(b) FROM test)) AS raw_score FROM test t1 ORDER BY a;
-- Test the * and l2norm operators
SELECT (t1.b %*% (t1.b/(SELECT sum(b) FROM test))) / (l2norm(t1.b) * l2norm((SELECT sum(b) FROM test))) AS norm_score FROM test t1 ORDER BY a;
-- Test the ^ and l1norm operators
SELECT ('{1,2}:{20.,10.}'::svec)^('{1}:{3.}'::svec);
SELECT (t1.b %*% (t1.b/(SELECT sum(b) FROM test))) / (l1norm(t1.b) * l1norm((SELECT sum(b) FROM test))) AS norm_score FROM test t1 ORDER BY a;

-- Test the multi-concatenation and show sizes compared with a normal array
DROP TABLE IF EXISTS corpus_proj;
DROP TABLE IF EXISTS corpus_proj_array;
CREATE TABLE corpus_proj AS (SELECT 10000 *|| ('{45,2,35,4,15,1}:{0,1,0,1,0,2}'::svec) result ) distributed randomly;
CREATE TABLE corpus_proj_array AS (SELECT result::float8[] FROM corpus_proj) distributed randomly;
-- Calculate on-disk size of sparse vector
SELECT pg_size_pretty(pg_total_relation_size('corpus_proj'));
-- Calculate on-disk size of normal array
SELECT pg_size_pretty(pg_total_relation_size('corpus_proj_array'));

-- Calculate L1 norm from sparse vector
SELECT l1norm(result) FROM corpus_proj;
-- Calculate L1 norm from float8[]
SELECT l1norm(result) FROM corpus_proj_array;
-- Calculate L2 norm from sparse vector
SELECT l2norm(result) FROM corpus_proj;
-- Calculate L2 norm from float8[]
SELECT l2norm(result) FROM corpus_proj_array;


DROP TABLE corpus_proj;
DROP TABLE corpus_proj_array;
DROP TABLE test;
DROP TABLE test2;

-- Test operators between svec and float8[]
SELECT ('{1,2,3,4}:{3,4,5,6}'::svec)           %*% ('{1,2,3,4}:{3,4,5,6}'::svec)::float8[];
SELECT ('{1,2,3,4}:{3,4,5,6}'::svec)::float8[] %*% ('{1,2,3,4}:{3,4,5,6}'::svec);
SELECT ('{1,2,3,4}:{3,4,5,6}'::svec)            /  ('{1,2,3,4}:{3,4,5,6}'::svec)::float8[];
SELECT ('{1,2,3,4}:{3,4,5,6}'::svec)::float8[]  /  ('{1,2,3,4}:{3,4,5,6}'::svec);
SELECT ('{1,2,3,4}:{3,4,5,6}'::svec)            *  ('{1,2,3,4}:{3,4,5,6}'::svec)::float8[];
SELECT ('{1,2,3,4}:{3,4,5,6}'::svec)::float8[]  *  ('{1,2,3,4}:{3,4,5,6}'::svec);
SELECT ('{1,2,3,4}:{3,4,5,6}'::svec)            +  ('{1,2,3,4}:{3,4,5,6}'::svec)::float8[];
SELECT ('{1,2,3,4}:{3,4,5,6}'::svec)::float8[]  +  ('{1,2,3,4}:{3,4,5,6}'::svec);
SELECT ('{1,2,3,4}:{3,4,5,6}'::svec)            -  ('{1,2,3,4}:{3,4,5,6}'::svec)::float8[];
SELECT ('{1,2,3,4}:{3,4,5,6}'::svec)::float8[]  -  ('{1,2,3,4}:{3,4,5,6}'::svec);

-- Test the pivot operator in the presence of NULL values
DROP TABLE IF EXISTS pivot_test;
CREATE TABLE pivot_test(a float8) distributed randomly;
INSERT INTO pivot_test VALUES (0),(1),(NULL),(2),(3);
SELECT l1norm(array_agg(a)) FROM pivot_test;
DROP TABLE IF EXISTS pivot_test;
-- Answer should be 5
SELECT vec_median(array_agg(a)) FROM (SELECT generate_series(1,9) a) foo;
-- Answer should be a 10-wide vector
SELECT array_agg(a) FROM (SELECT trunc(7) a,generate_series(1,100000) ORDER BY a) foo;
-- Average is 4.50034, median is 5
SELECT vec_median('{9960,9926,10053,9993,10080,10050,9938,9941,10030,10029}:{1,9,8,7,6,5,4,3,2,0}'::svec);
SELECT vec_median('{9960,9926,10053,9993,10080,10050,9938,9941,10030,10029}:{1,9,8,7,6,5,4,3,2,0}'::svec::float8[]);

-- Test operator == as a joining condition when this column could be null. (See issue #12986)
SELECT DISTINCT a.table_name, a.character_maximum_length
FROM information_schema.columns a INNER JOIN information_schema.columns b ON a.table_name=b.table_name AND a.column_name=b.column_name 
WHERE a.character_maximum_length == b.character_maximum_length ORDER BY a.table_name;

-- == and <> compare the L2 norms and negate each other, = is exact equality
SELECT a == b AS l2_eq, a <> b AS l2_ne, a = b AS eq
FROM (VALUES ('{1,2}'::float8[]::svec, '{2,1}'::float8[]::svec),
             ('{1,2}'::float8[]::svec, '{1,3}'::float8[]::svec),
             ('{1,2}'::float8[]::svec, '{1,2}'::float8[]::svec)) v(a, b);

-- The run lengths of an svec are positive, and they add up to a number of
-- elements that fits an int
SELECT '{4294967298}:{1}'::svec;
SELECT '{2147483647,2147483647,3}:{1,2,3}'::svec;
SELECT '{3,0,2}:{1,2,3}'::svec;
SELECT '{-127}:{1}'::svec;
SELECT dimension('{2147483646,1}:{0,1}'::svec);
-- Both halves of an svec are plain lists, with a value for each run length
SELECT '{}:{}'::svec;
SELECT '{1,NULL}:{1,2}'::svec;
SELECT '{1,2}:{1,NULL}'::svec;
SELECT '{{1,2},{3,4}}:{{1,2},{3,4}}'::svec;
SELECT '{1,2}:{1}'::svec;

-- The binary input function checks what it is sent.  A bytea goes out in
-- binary as it is, so a file written from a bytea and read back as an svec
-- hands these bytes to the binary input function.
CREATE TABLE svec_binary (v svec) DISTRIBUTED RANDOMLY;
-- two values with the run lengths 2 and 3
COPY (SELECT '\x000002bd0000000200000005000000100000000200000000000000000000000000000000fefd'::bytea) TO PROGRAM 'cat > /tmp/gp_svec_binary.data' (FORMAT binary);
COPY svec_binary FROM PROGRAM 'cat /tmp/gp_svec_binary.data' (FORMAT binary);
-- two values without run lengths, each of them is an element
COPY (SELECT '\x000002bd0000000200000002000000100000000000000000000000000000000000000000'::bytea) TO PROGRAM 'cat > /tmp/gp_svec_binary.data' (FORMAT binary);
COPY svec_binary FROM PROGRAM 'cat /tmp/gp_svec_binary.data' (FORMAT binary);
SELECT v, dimension(v), v::float8[] FROM svec_binary ORDER BY 2;
-- more elements than the run lengths add up to
COPY (SELECT '\x000002bd00000001000186a000000008000000010000000000000000ff'::bytea) TO PROGRAM 'cat > /tmp/gp_svec_binary.data' (FORMAT binary);
COPY svec_binary FROM PROGRAM 'cat /tmp/gp_svec_binary.data' (FORMAT binary);
-- more elements than values, without run lengths
COPY (SELECT '\x000002bd0000000200000005000000100000000000000000000000000000000000000000'::bytea) TO PROGRAM 'cat > /tmp/gp_svec_binary.data' (FORMAT binary);
COPY svec_binary FROM PROGRAM 'cat /tmp/gp_svec_binary.data' (FORMAT binary);
-- more values than there are bytes for
COPY (SELECT '\x000002bd000003e8000003e800000008000000010000000000000000ff'::bytea) TO PROGRAM 'cat > /tmp/gp_svec_binary.data' (FORMAT binary);
COPY svec_binary FROM PROGRAM 'cat /tmp/gp_svec_binary.data' (FORMAT binary);
-- a run length of zero
COPY (SELECT '\x000002bd00000001000000000000000800000001000000000000000000'::bytea) TO PROGRAM 'cat > /tmp/gp_svec_binary.data' (FORMAT binary);
COPY svec_binary FROM PROGRAM 'cat /tmp/gp_svec_binary.data' (FORMAT binary);
-- a run length that is cut short
COPY (SELECT '\x000002bd000000010000012c00000008000000020000000000000000022c'::bytea) TO PROGRAM 'cat > /tmp/gp_svec_binary.data' (FORMAT binary);
COPY svec_binary FROM PROGRAM 'cat /tmp/gp_svec_binary.data' (FORMAT binary);
-- values of another type
COPY (SELECT '\x0000001700000001000000010000000800000001000000000000000000ff'::bytea) TO PROGRAM 'cat > /tmp/gp_svec_binary.data' (FORMAT binary);
COPY svec_binary FROM PROGRAM 'cat /tmp/gp_svec_binary.data' (FORMAT binary);
SELECT count(*) FROM svec_binary;
\! rm -f /tmp/gp_svec_binary.data
DROP TABLE svec_binary;

-- The functions that are not declared strict return null for a null argument
CREATE TABLE svec_nulls (a int, v svec, f float8[]) DISTRIBUTED BY (a);
INSERT INTO svec_nulls VALUES (1, NULL, NULL);
SELECT dimension(v), v::float8[], 2 *|| v, NULL::int4 *|| '{1}:{1}'::svec, l2norm(f), f = f FROM svec_nulls;
SELECT f - f, f - v, v - f, f + f, f + v, v + f FROM svec_nulls;
SELECT f * f, f * v, v * f, f / f, f / v, v / f FROM svec_nulls;
SELECT gp_extract_feature_histogram('{one,two}', f::text[]) FROM svec_nulls;
SELECT count(*) FROM (SELECT unnest(v) FROM svec_nulls) u;
SELECT unnest('{2,1}:{5,6}'::svec);
DROP TABLE svec_nulls;

-- The copies of an svec are counted before they are made, and so are the
-- elements of two svecs put together
SELECT 536870913 *|| '{1}:{1}'::svec;
SELECT 2 *|| '{1073741824}:{1}'::svec;
SELECT 0 *|| '{1}:{1}'::svec;
SELECT -1 *|| '{1}:{1}'::svec;
SELECT 3 *|| '{2,1}:{5,6}'::svec;
SELECT '{2147483647}:{1}'::svec || '{1}:{2}'::svec;
-- An svec without run lengths gets them when it is put together with one
-- that has them
SELECT ('{5}'::float8[] + '{1,2,3}'::float8[]) || '{2}:{7}'::svec;
SELECT ('{2}:{7}'::svec || ('{5}'::float8[] + '{1,2,3}'::float8[]))::float8[];

-- The null elements of a float8[] count as zeros
SELECT vec_sum('{1,NULL,3}'::float8[]), l1norm('{1,NULL,3}'::float8[]), l2norm('{NULL,3,NULL,4}'::float8[]);
SELECT '{1,NULL,3}'::float8[] + '{1,1,1}'::float8[], dot('{1,NULL,3}'::float8[], '{2,2,2}'::float8[]);
SELECT vec_median('{NULL,5,NULL,7,9}'::float8[]);
SELECT l1norm(array_fill(NULL::float8, ARRAY[100000]));
-- There is no svec without elements
SELECT dot('{}'::float8[], '{}'::float8[]);
SELECT '{}'::float8[] + '{5}'::float8[];
SELECT vec_median('{}'::float8[]);
SELECT gp_extract_feature_histogram('{}', '{one}');

-- The median leaves the stored values the way they are
CREATE TABLE svec_stored (a int, v svec, f float8[]) DISTRIBUTED BY (a);
INSERT INTO svec_stored VALUES (1, '{1,2,3,4,5,6,7,8,9,10}:{9,1,5,3,8,2,7,4,6,0}',
	'{39,38,37,36,35,34,33,32,31,30,29,28,27,26,25,24,23,22,21,20}');
SELECT vec_median(v), vec_median(f) FROM svec_stored;
SELECT v, f FROM svec_stored;
-- and so does vec_pivot() outside of an aggregate
SELECT vec_pivot(v, 0), vec_pivot(v, 1) FROM svec_stored;
SELECT v FROM svec_stored;
DROP TABLE svec_stored;
-- vec_pivot() appends behind the last run length of a vector it did not
-- build itself, also when that vector has no run lengths
SELECT vec_pivot('{3,2}:{5,6}'::svec, 6), vec_pivot('{3,2}:{5,6}'::svec, 7);
SELECT vec_pivot('{127,1,1}:{5,6,5}'::svec, 5), vec_sum(vec_pivot('{127,1,1}:{5,6,5}'::svec, 5));
SELECT vec_pivot('{5}'::float8[] + '{1,2,3}'::float8[], 8), vec_pivot('{5}'::float8[] + '{1,2,3}'::float8[], 9);
CREATE AGGREGATE svec_append (float8) (SFUNC = vec_pivot, STYPE = svec, INITCOND = '{127,1,1}:{5,6,5}');
SELECT svec_append(a) FROM (VALUES (5::float8), (5), (6)) t(a);
DROP AGGREGATE svec_append (float8);

DROP EXTENSION gp_sparse_vector;
RESET search_path;
