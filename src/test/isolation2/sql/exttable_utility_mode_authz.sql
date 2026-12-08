-- The external-table privilege check applies in utility mode as it does in a
-- normal session: a role that is not a superuser cannot give an external
-- table a "file" location, and needs the matching CREATEEXTTABLE attribute
-- for http and gpfdist locations.  gp_role is a setting the client chooses,
-- so it must not decide whether the check runs.
--
-- A utility connection as an arbitrary role needs a pg_hba.conf entry, so
-- the utility sessions below connect as the test superuser and SET ROLE to
-- the unprivileged role; the check looks at the current role.

CREATE ROLE exttab_um_role CREATEEXTTABLE(protocol='http', type='readable');
CREATE ROLE exttab_um_norole;
GRANT USAGE ON FOREIGN SERVER gp_exttable_server TO exttab_um_role;

-- an http external table owned by the role that may create one
1: SET ROLE exttab_um_role;
1: CREATE EXTERNAL WEB TABLE exttab_um_t (a text) LOCATION ('http://host.invalid/f') FORMAT 'text';
1: RESET ROLE;
1q:

-- its location cannot be changed to a file URI, and stays as it was
-1U: SET ROLE exttab_um_role;
-1U: ALTER FOREIGN TABLE exttab_um_t OPTIONS (SET location_uris 'file:///tmp/exttab_um_target');
-1U: SELECT opt FROM pg_foreign_table f JOIN pg_class c ON c.oid = f.ftrelid, unnest(f.ftoptions) opt WHERE c.relname = 'exttab_um_t' AND opt LIKE 'location_uris=%';

-- a file location is refused for a new table, through CREATE EXTERNAL TABLE
-- and through CREATE FOREIGN TABLE
-1U: CREATE EXTERNAL TABLE exttab_um_file (a text) LOCATION ('file:///tmp/exttab_um_target') FORMAT 'text';
-1U: CREATE FOREIGN TABLE exttab_um_ffile (a text) SERVER gp_exttable_server OPTIONS (location_uris 'file:///tmp/exttab_um_target', format 'text');

-- an http location is refused for a role without the attribute
-1U: SET ROLE exttab_um_norole;
-1U: CREATE EXTERNAL WEB TABLE exttab_um_http2 (a text) LOCATION ('http://host.invalid/f') FORMAT 'text';
-1U: RESET ROLE;

-- a superuser may still use a file location
-1U: CREATE EXTERNAL TABLE exttab_um_su (a text) LOCATION ('file:///tmp/exttab_um_target') FORMAT 'text';
-1U: DROP EXTERNAL TABLE exttab_um_su;
-1Uq:

DROP EXTERNAL TABLE exttab_um_t;
REVOKE USAGE ON FOREIGN SERVER gp_exttable_server FROM exttab_um_role;
DROP ROLE exttab_um_role;
DROP ROLE exttab_um_norole;
