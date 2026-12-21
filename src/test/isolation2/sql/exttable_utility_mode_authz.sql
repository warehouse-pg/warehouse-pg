-- The external-table privilege checks apply in utility mode as they do in a
-- normal session: a role that is not a superuser cannot create an EXECUTE
-- external web table or an external table with a "file" location, and needs
-- the matching CREATEEXTTABLE attribute for http and gpfdist locations, or
-- a privilege on the protocol for a custom protocol.
-- gp_session_role is a setting the client chooses, so it must not decide
-- whether the checks run.
--
-- A utility connection as an arbitrary role needs a pg_hba.conf entry, so
-- the utility sessions below connect as the test superuser and SET ROLE to
-- the unprivileged role; the checks look at the current role.

CREATE ROLE exttab_um_role CREATEEXTTABLE(protocol='http', type='readable');
CREATE ROLE exttab_um_norole;

-- A custom protocol for the privilege check. Its function is never called,
-- because no table that uses the protocol is read.
CREATE FUNCTION exttab_um_read() RETURNS integer AS 'SELECT 1' LANGUAGE SQL STABLE;
CREATE TRUSTED PROTOCOL exttab_um_prot (readfunc = 'exttab_um_read');
GRANT SELECT ON PROTOCOL exttab_um_prot TO exttab_um_role;

-- an EXECUTE external web table is refused, on the master and on all segments
-1U: SET ROLE exttab_um_norole;
-1U: CREATE EXTERNAL WEB TABLE exttab_um_exec (a text) EXECUTE 'echo 1' ON MASTER FORMAT 'text';
-1U: CREATE EXTERNAL WEB TABLE exttab_um_exec_all (a text) EXECUTE 'echo 1' FORMAT 'text';

-- a file location is refused
-1U: CREATE EXTERNAL TABLE exttab_um_file (a text) LOCATION ('file://localhost/tmp/exttab_um_target') FORMAT 'text';

-- http and gpfdist locations are refused for a role without the attribute
-1U: CREATE EXTERNAL WEB TABLE exttab_um_http (a text) LOCATION ('http://host.invalid/f') FORMAT 'text';
-1U: CREATE EXTERNAL TABLE exttab_um_gpfdist (a text) LOCATION ('gpfdist://host.invalid:8080/f') FORMAT 'text';
-1U: CREATE WRITABLE EXTERNAL TABLE exttab_um_wgpfdist (a text) LOCATION ('gpfdist://host.invalid:8080/f') FORMAT 'text';

-- a custom protocol is refused for a role without a privilege on it
-1U: CREATE EXTERNAL TABLE exttab_um_custom (a text) LOCATION ('exttab_um_prot://host.invalid/f') FORMAT 'text';
-1U: RESET ROLE;

-- a role with the http attribute and a privilege on the custom protocol may
-- create tables of those two kinds, and nothing more
-1U: SET ROLE exttab_um_role;
-1U: CREATE EXTERNAL WEB TABLE exttab_um_http_ok (a text) LOCATION ('http://host.invalid/f') FORMAT 'text';
-1U: CREATE EXTERNAL TABLE exttab_um_custom_ok (a text) LOCATION ('exttab_um_prot://host.invalid/f') FORMAT 'text';
-1U: CREATE EXTERNAL WEB TABLE exttab_um_exec (a text) EXECUTE 'echo 1' ON MASTER FORMAT 'text';
-1U: CREATE EXTERNAL TABLE exttab_um_file (a text) LOCATION ('file://localhost/tmp/exttab_um_target') FORMAT 'text';
-1U: RESET ROLE;
-1U: DROP EXTERNAL TABLE exttab_um_http_ok;
-1U: DROP EXTERNAL TABLE exttab_um_custom_ok;

-- none of the refused tables exists
-1U: SELECT relname FROM pg_class WHERE relname LIKE 'exttab_um_%' ORDER BY 1;

-- a superuser is unaffected
-1U: CREATE EXTERNAL WEB TABLE exttab_um_su_exec (a text) EXECUTE 'echo 1' ON MASTER FORMAT 'text';
-1U: CREATE EXTERNAL TABLE exttab_um_su_file (a text) LOCATION ('file://localhost/tmp/exttab_um_target') FORMAT 'text';
-1U: DROP EXTERNAL TABLE exttab_um_su_exec;
-1U: DROP EXTERNAL TABLE exttab_um_su_file;
-1Uq:

-- the same holds in a utility session on a segment
0U: SET ROLE exttab_um_norole;
0U: CREATE EXTERNAL WEB TABLE exttab_um_exec (a text) EXECUTE 'echo 1' FORMAT 'text';
0U: CREATE EXTERNAL TABLE exttab_um_file (a text) LOCATION ('file://localhost/tmp/exttab_um_target') FORMAT 'text';
0U: CREATE EXTERNAL WEB TABLE exttab_um_http (a text) LOCATION ('http://host.invalid/f') FORMAT 'text';
0U: CREATE EXTERNAL TABLE exttab_um_custom (a text) LOCATION ('exttab_um_prot://host.invalid/f') FORMAT 'text';
0U: RESET ROLE;
0U: SELECT relname FROM pg_class WHERE relname LIKE 'exttab_um_%' ORDER BY 1;
0Uq:

DROP PROTOCOL exttab_um_prot;
DROP FUNCTION exttab_um_read();
DROP ROLE exttab_um_role;
DROP ROLE exttab_um_norole;
