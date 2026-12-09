-- This file contains test cases from gp_hyperloglog.

-- 1. Test estimating the cardinality of an given stream.
SELECT gp_hyperloglog_get_estimate(gp_hyperloglog_accum(i))
  FROM generate_series(1, 10000)i;

-- 2. Test merging two hloglog counter.
-- a) A ∩ B = {}, A ∪ B = {1, 2, ..., 20}
SELECT gp_hyperloglog_get_estimate(
    gp_hyperloglog_merge(gp_hyperloglog_accum(x), gp_hyperloglog_accum(y)))
  FROM generate_series(1, 10)x, generate_series(11, 20)y;

-- b) A ∩ B = {5, 6, 7, 8, 9, 10}, A ∪ B = {1, 2, ..., 20}
SELECT gp_hyperloglog_get_estimate(
    gp_hyperloglog_merge(gp_hyperloglog_accum(x), gp_hyperloglog_accum(y)))
  FROM generate_series(1, 10)x, generate_series(5, 20)y;

-- c) A ∩ B = A, A ∪ B = {1, 2, ..., 20}
SELECT gp_hyperloglog_get_estimate(
    gp_hyperloglog_merge(gp_hyperloglog_accum(x), gp_hyperloglog_accum(y)))
  FROM generate_series(1, 10)x, generate_series(1, 20)y;

-- 3. Test the gp_hyperloglog_add_item_agg_default() UDF.
-- a) The newly added item is out of the range of the original set.
SELECT gp_hyperloglog_get_estimate(
    gp_hyperloglog_add_item_agg_default(gp_hyperloglog_accum(i), 101))
  FROM generate_series(1, 100)i;

-- b) The newly added item is within the range of the original set.
SELECT gp_hyperloglog_get_estimate(
    gp_hyperloglog_add_item_agg_default(gp_hyperloglog_accum(i), 50))
  FROM generate_series(1, 100)i;

-- c) When the first argument of gp_hyperloglog_add_item_agg_default() is null,
-- it will create a new hloglog counter for us. The following test will create
-- 5 hloglog counters.
SELECT gp_hyperloglog_get_estimate(
    gp_hyperloglog_add_item_agg_default(null, 50))
  FROM generate_series(1, 5)i;

-- d) When the second argument of gp_hyperloglog_add_item_agg_default() is null,
-- hloglog counter will skip that value.
SELECT gp_hyperloglog_get_estimate(
    gp_hyperloglog_add_item_agg_default(gp_hyperloglog_accum(i), null::int))
  FROM generate_series(1, 100)i;

-- 3. Test printing out hloglog counter in base64.
SELECT gp_hyperloglog_accum(i) FROM generate_series(1, 100)i;

-- 4. Test convert a base64 string to hloglog counter.
-- a) Test convert a valid hloglog counter.
SELECT gp_hyperloglog_get_estimate('8gYCAP////8AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAegAPAWQGDyANDwH/DwH/DwECAdsPIA0PAQgDDyANDwEUAg8gDQ8BNe8P5ygPAXofLVUPARgEDyANDwH4H7t/9w8BFhjjBcQFDy4IDwH/DwEET48F/0+mWQ9rNG8ENA8Bxh/PWQ8BDx+qRQ/jev8PARpvuf8PAVUvMBJ/K3wv4mEfATNfm3T3H8xGLyRmD3hlBw/xZw8B/w8BLk9QKf8/03QPAUFfZGEGAc/NEw+hFj+mYR88H/+P+8g6IC9Uag8BEQ+fjQ8BFg/HtQ8B/98PAVJvz8cPAT0/ZH8fuYgHDyANDwH//yliL2g0L65/DwEdD8BSrydDH3mbD62b/w8Bas+fAR88Rx+VyA/ayA8B/w8B/w8Bif+vSTp/VEMPAf8fc0vPWIh/kg0PARltin8P9JQPATx/jicfLeIPASeP9P8PAR0E/w8gDQ8BQx+1/w8Bti9OHS8IHi84/w8BzP8f74MPlYMPAXFvSSCP6NbftPE/Nf8PAaX/P7N/L1lCL61gD3IFAhcPjjsP22BcBr9vJgAvU38PAf8PAbcv/gc/FxIDf8gA/z9OaQ8BsR8+FB9kdq/fIA8B/w8BB2MDHx/qHC8Ydg8BVUJ8fytbAAAAAA==');

-- b) Test convert an invalid hloglog counter.
SELECT gp_hyperloglog_get_estimate('blah');

-- c) gp_hyperloglog_in() must reject input that is not valid base64, or that
-- decodes to fewer bytes than the counter header. Invalid base64 used to
-- produce a value whose length word claimed 3 bytes; copying it truncated
-- that length word, so constant folding returned adjacent memory, and
-- forming a tuple from it shifted the following columns (an UPDATE read a
-- (0,0) ctid).
SELECT gp_hyperloglog_in(numerictypmodout(1::int4)::cstring);
SELECT gp_hyperloglog_get_estimate('');
CREATE TABLE hll_bad_input (id int, h gp_hyperloglog_estimator) DISTRIBUTED BY (id);
INSERT INTO hll_bad_input SELECT i, NULL FROM generate_series(1, 3) i;
UPDATE hll_bad_input SET h = gp_hyperloglog_in(numerictypmodout(id)::cstring);
DROP TABLE hll_bad_input;

-- d) gp_hyperloglog_in() must also reject a well-formed-looking counter whose
-- fixed header is out of range. The estimate path trusts b/binbits/format and
-- walks POW2(b) one-byte registers out of ->data (indexing alpham[]/threshold[]
-- with b), none of it bounds checked, so an out-of-range b -- or an in-range b
-- over a header-only payload -- used to drive an out-of-bounds read: adjacent
-- heap for a modest b, a coordinator crash once POW2(b) ran off the allocation.
-- Each value below is a valid-base64, version 2, format 0, 72-byte (header-only)
-- counter. b = 25 (above MAX_INDEX_BITS):
SELECT gp_hyperloglog_get_estimate('GQYCAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
-- b = 16 (in range) but no register payload past the header:
SELECT gp_hyperloglog_get_estimate('EAYCAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
-- binbits = 99 (above MAX_BINBITS):
SELECT gp_hyperloglog_get_estimate('BWMCAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
-- format = 42 (unknown):
SELECT gp_hyperloglog_get_estimate('BQYCKgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
-- b = 17, within MAX_INDEX_BITS but past the end of alpham[], which the
-- estimate indexes with b:
SELECT gp_hyperloglog_get_estimate('EQYCAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');

-- e) A compressed counter (b < 0) is always format 0 (PACKED). With an
-- unpacked format it was not decompressed, and the estimate computed
-- POW2(b) and indexed alpham[] with the negative b, crashing the coordinator.
-- The valid counter of 4a) with only its format changed to UNPACKED, and to
-- UNPACKED_UNPACKED:
SELECT gp_hyperloglog_get_estimate('8gYCAv////8AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAegAPAWQGDyANDwH/DwH/DwECAdsPIA0PAQgDDyANDwEUAg8gDQ8BNe8P5ygPAXofLVUPARgEDyANDwH4H7t/9w8BFhjjBcQFDy4IDwH/DwEET48F/0+mWQ9rNG8ENA8Bxh/PWQ8BDx+qRQ/jev8PARpvuf8PAVUvMBJ/K3wv4mEfATNfm3T3H8xGLyRmD3hlBw/xZw8B/w8BLk9QKf8/03QPAUFfZGEGAc/NEw+hFj+mYR88H/+P+8g6IC9Uag8BEQ+fjQ8BFg/HtQ8B/98PAVJvz8cPAT0/ZH8fuYgHDyANDwH//yliL2g0L65/DwEdD8BSrydDH3mbD62b/w8Bas+fAR88Rx+VyA/ayA8B/w8B/w8Bif+vSTp/VEMPAf8fc0vPWIh/kg0PARltin8P9JQPATx/jicfLeIPASeP9P8PAR0E/w8gDQ8BQx+1/w8Bti9OHS8IHi84/w8BzP8f74MPlYMPAXFvSSCP6NbftPE/Nf8PAaX/P7N/L1lCL61gD3IFAhcPjjsP22BcBr9vJgAvU38PAf8PAbcv/gc/FxIDf8gA/z9OaQ8BsR8+FB9kdq/fIA8B/w8BB2MDHx/qHC8Ydg8BVUJ8fytbAAAAAA==');
SELECT gp_hyperloglog_get_estimate('8gYCA/////8AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAegAPAWQGDyANDwH/DwH/DwECAdsPIA0PAQgDDyANDwEUAg8gDQ8BNe8P5ygPAXofLVUPARgEDyANDwH4H7t/9w8BFhjjBcQFDy4IDwH/DwEET48F/0+mWQ9rNG8ENA8Bxh/PWQ8BDx+qRQ/jev8PARpvuf8PAVUvMBJ/K3wv4mEfATNfm3T3H8xGLyRmD3hlBw/xZw8B/w8BLk9QKf8/03QPAUFfZGEGAc/NEw+hFj+mYR88H/+P+8g6IC9Uag8BEQ+fjQ8BFg/HtQ8B/98PAVJvz8cPAT0/ZH8fuYgHDyANDwH//yliL2g0L65/DwEdD8BSrydDH3mbD62b/w8Bas+fAR88Rx+VyA/ayA8B/w8B/w8Bif+vSTp/VEMPAf8fc0vPWIh/kg0PARltin8P9JQPATx/jicfLeIPASeP9P8PAR0E/w8gDQ8BQx+1/w8Bti9OHS8IHi84/w8BzP8f74MPlYMPAXFvSSCP6NbftPE/Nf8PAaX/P7N/L1lCL61gD3IFAhcPjjsP22BcBr9vJgAvU38PAf8PAbcv/gc/FxIDf8gA/z9OaQ8BsR8+FB9kdq/fIA8B/w8BB2MDHx/qHC8Ydg8BVUJ8fytbAAAAAA==');
-- The same with format UNPACKED and only the header, no compressed payload:
SELECT gp_hyperloglog_get_estimate('8gYCAv////8AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');

-- f) The compressed registers themselves must not reach outside the
-- decompression buffer. This counter decompresses to 16384 bytes, but its
-- first back-reference points 4095 bytes before the start of the output, so
-- the registers used to be copied from adjacent heap (an arbitrary estimate,
-- or a crash).
SELECT gp_hyperloglog_get_estimate('8gYCAP////8AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA/////w8B/w8B/w8B/w8B/w8B/w8B/w8B//8PAf8PAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B//8PAf8PAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B/x8PAf8PAf8PAf8PAf8BAQAAAAA=');

-- g) Large counters. gp_hyperloglog_out() and gp_hyperloglog_in() kept their
-- lengths in int16, so the text form of a counter with 2^15 or more registers
-- overflowed it: printing one gave an empty string (b = 15) or a truncated one
-- (b = 16), neither of which reads back. Compressed all-zero counters, merged
-- with themselves to get unpacked ones, must print and read back:
SELECT length(m::text), gp_hyperloglog_get_estimate(m::text::gp_hyperloglog_estimator)
  FROM (SELECT gp_hyperloglog_merge(c, c) AS m
          FROM (SELECT '8QYCAP////8AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA/gAPAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B//8PAf8PAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B//8PAf8PAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B//8PAf8PAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B//8PAf8PAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B/wMPAf8EAQAAAAA='::gp_hyperloglog_estimator AS c) s) t;
SELECT length(m::text), gp_hyperloglog_get_estimate(m::text::gp_hyperloglog_estimator)
  FROM (SELECT gp_hyperloglog_merge(c, c) AS m
          FROM (SELECT '8AYCAP////8AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA/gAPAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B//8PAf8PAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B//8PAf8PAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B//8PAf8PAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B//8PAf8PAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B//8PAf8PAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B//8PAf8PAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B//8PAf8PAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B//8PAf8PAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B//8PAf8PAf8PAf8PAf8PAf8PAf8PAf8PAf//DwH/DwH/DwH/DwH/DwH/DwH/DwH/DwH//w8B/w8B/w8B/w8B/w8B/w8B/w8B/w8B/wMPAf8MAQAAAAA='::gp_hyperloglog_estimator AS c) s) t;
-- An input longer than 32767 characters must get the normal input checks:
SELECT gp_hyperloglog_in(repeat('A', 65532)::cstring);
