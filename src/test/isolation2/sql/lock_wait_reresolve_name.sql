-- A statement that waits for a lock on a table it names must go on with the
-- table that has the name once the lock is granted.  Here session 1 replaces
-- table "rr" by name (renames or drops the old one, renames a new one into
-- place) while session 2 waits; session 2 must act on the new table.

CREATE OR REPLACE FUNCTION rr_reset(ao bool) RETURNS void AS $$
BEGIN
  DROP TABLE IF EXISTS rr, rr_old CASCADE; /* in func */
  IF ao THEN
    CREATE TABLE rr (id int PRIMARY KEY, v text) WITH (appendonly=true) DISTRIBUTED BY (id); /* in func */
  ELSE
    CREATE TABLE rr (id int PRIMARY KEY, v text) DISTRIBUTED BY (id); /* in func */
  END IF; /* in func */
  INSERT INTO rr VALUES (1, 'old'); /* in func */
END $$ LANGUAGE plpgsql;

-- Rename (or drop) "rr" away and rename a new table to "rr".  Call it in an
-- open transaction, so that the other session waits until it commits.
-- Session 3, outside that transaction, still sees the old "rr" and checks
-- that session 2 waits for its lock.
CREATE OR REPLACE FUNCTION rr_swap(drop_old bool) RETURNS void AS $$
BEGIN
  CREATE TABLE rr_new (id int PRIMARY KEY, v text) DISTRIBUTED BY (id); /* in func */
  INSERT INTO rr_new VALUES (1, 'new'); /* in func */
  IF drop_old THEN
    DROP TABLE rr; /* in func */
  ELSE
    ALTER TABLE rr RENAME TO rr_old; /* in func */
  END IF; /* in func */
  ALTER TABLE rr_new RENAME TO rr; /* in func */
END $$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION rr_contents() RETURNS TABLE (t text, v text) AS $$
BEGIN
  RETURN QUERY SELECT 'rr', rr.v FROM rr; /* in func */
  IF to_regclass('rr_old') IS NOT NULL THEN
    RETURN QUERY EXECUTE 'SELECT ''rr_old'', v FROM rr_old'; /* in func */
  END IF; /* in func */
END $$ LANGUAGE plpgsql;

-- UPDATE: changes the new table; the renamed old one keeps its row.
1: SELECT rr_reset(false);
1: BEGIN;
1: SELECT rr_swap(false);
2&: UPDATE rr SET v = 'changed';
3: SELECT wait_until_waiting_for_required_lock('rr', 'RowExclusiveLock', -1);
1: COMMIT;
2<:
1: SELECT * FROM rr_contents() ORDER BY 1, 2;

-- UPDATE of an append-optimized table, whose lock is upgraded.
1: SELECT rr_reset(true);
1: BEGIN;
1: SELECT rr_swap(false);
2&: UPDATE rr SET v = 'changed';
3: SELECT wait_until_waiting_for_required_lock('rr', 'RowExclusiveLock', -1);
1: COMMIT;
2<:
1: SELECT * FROM rr_contents() ORDER BY 1, 2;

-- DELETE
1: SELECT rr_reset(false);
1: BEGIN;
1: SELECT rr_swap(false);
2&: DELETE FROM rr;
3: SELECT wait_until_waiting_for_required_lock('rr', 'RowExclusiveLock', -1);
1: COMMIT;
2<:
1: SELECT * FROM rr_contents() ORDER BY 1, 2;

-- INSERT ... ON CONFLICT DO UPDATE
1: SELECT rr_reset(false);
1: BEGIN;
1: SELECT rr_swap(false);
2&: INSERT INTO rr VALUES (1, 'ins') ON CONFLICT (id) DO UPDATE SET v = 'upserted';
3: SELECT wait_until_waiting_for_required_lock('rr', 'RowExclusiveLock', -1);
1: COMMIT;
2<:
1: SELECT * FROM rr_contents() ORDER BY 1, 2;

-- SELECT
1: SELECT rr_reset(false);
1: BEGIN;
1: SELECT rr_swap(false);
2&: SELECT v FROM rr;
3: SELECT wait_until_waiting_for_required_lock('rr', 'AccessShareLock', -1);
1: COMMIT;
2<:

-- CREATE VIEW
1: SELECT rr_reset(false);
1: BEGIN;
1: SELECT rr_swap(false);
2&: CREATE VIEW rr_view AS SELECT v FROM rr;
3: SELECT wait_until_waiting_for_required_lock('rr', 'AccessShareLock', -1);
1: COMMIT;
2<:
2: SELECT * FROM rr_view;
2: DROP VIEW rr_view;

-- CREATE TABLE AS
1: SELECT rr_reset(false);
1: BEGIN;
1: SELECT rr_swap(false);
2&: CREATE TABLE rr_ctas AS SELECT v FROM rr DISTRIBUTED RANDOMLY;
3: SELECT wait_until_waiting_for_required_lock('rr', 'AccessShareLock', -1);
1: COMMIT;
2<:
2: SELECT * FROM rr_ctas;
2: DROP TABLE rr_ctas;

-- The old table is dropped instead of renamed: the statements find the new
-- table rather than failing with "does not exist".
1: SELECT rr_reset(false);
1: BEGIN;
1: SELECT rr_swap(true);
2&: SELECT v FROM rr;
3: SELECT wait_until_waiting_for_required_lock('rr', 'AccessShareLock', -1);
1: COMMIT;
2<:

1: SELECT rr_reset(false);
1: BEGIN;
1: SELECT rr_swap(true);
2&: UPDATE rr SET v = 'changed';
3: SELECT wait_until_waiting_for_required_lock('rr', 'RowExclusiveLock', -1);
1: COMMIT;
2<:
1: SELECT * FROM rr_contents() ORDER BY 1, 2;

-- The old table is dropped and nothing takes its name: "does not exist".
1: SELECT rr_reset(false);
1: BEGIN;
1: DROP TABLE rr;
2&: SELECT v FROM rr;
3: SELECT wait_until_waiting_for_required_lock('rr', 'AccessShareLock', -1);
1: COMMIT;
2<:

-- A name that did not exist earlier in the transaction is found once another
-- session has created a table with it.
2: BEGIN;
2: SAVEPOINT s;
2: SELECT v FROM rr_late;
2: ROLLBACK TO s;
2: UPDATE rr_late SET v = 'changed';
2: ROLLBACK TO s;
1: CREATE TABLE rr_late (k int, v text) DISTRIBUTED BY (k);
1: INSERT INTO rr_late VALUES (1, 'late');
2: SELECT v FROM rr_late;
2: UPDATE rr_late SET v = 'changed';
2: COMMIT;
1: SELECT * FROM rr_late;
1: DROP TABLE rr_late;

1: DROP TABLE IF EXISTS rr, rr_old;
1: DROP FUNCTION rr_reset(bool);
1: DROP FUNCTION rr_swap(bool);
1: DROP FUNCTION rr_contents();
