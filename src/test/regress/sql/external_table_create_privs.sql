--
-- test CREATE EXTERNAL TABLE privileges
--
CREATE ROLE exttab1_su SUPERUSER; -- SU with no privs in pg_auth
CREATE ROLE exttab1_u1 CREATEEXTTABLE(protocol='gpfdist', type='readable'); 
CREATE ROLE exttab1_u2 CREATEEXTTABLE(protocol='gpfdist', type='writable'); 
CREATE ROLE exttab1_u3 CREATEEXTTABLE(protocol='gpfdist') NOCREATEEXTTABLE(protocol='gpfdist', type='readable'); -- fail due to conflict


SET SESSION AUTHORIZATION exttab1_su;
create readable external table auth_ext_test1(a int) location ('gpfdist://host.invalid:8000/file') format 'text';

SET SESSION AUTHORIZATION exttab1_u1;
create readable external table auth_ext_test2(a int) location ('gpfdist://host.invalid:8000/file') format 'text';
create writable external table auth_ext_test3(a int) location ('gpfdist://host.invalid:8000/file') format 'text'; -- fail

SET SESSION AUTHORIZATION exttab1_u2;
create writable external table auth_ext_test3(a int) location ('gpfdist://host.invalid:8000/file') format 'text';
create readable external table auth_ext_test3b(a int) location ('gpfdist://host.invalid:8000/file') format 'text'; -- fail

RESET SESSION AUTHORIZATION;
ALTER ROLE exttab1_u2 NOCREATEEXTTABLE(protocol='gpfdist', type='writable');
SET SESSION AUTHORIZATION exttab1_u2;
create writable external table auth_ext_test4(a int) location ('gpfdist://host.invalid:8000/file') format 'text'; -- fail
RESET SESSION AUTHORIZATION;


drop external table auth_ext_test1;
drop external table auth_ext_test2;
drop external table auth_ext_test3;
drop external table auth_ext_test5;
drop external table auth_ext_test7;

DROP ROLE exttab1_su;
DROP ROLE exttab1_u1;
DROP ROLE exttab1_u2;

--
-- Role to create RET http
--
CREATE ROLE ext_u3 CREATEEXTTABLE(protocol='http', type='readable');
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u3';
--
SET SESSION AUTHORIZATION ext_u3;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';

drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;

--
-- Role to create RET gpfdist and create RET gpfdist
--
CREATE ROLE ext_u19 CREATEEXTTABLE(protocol='gpfdist') CREATEEXTTABLE(protocol='gpfdist', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u19';
--
SET SESSION AUTHORIZATION ext_u19;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail

drop external table priv_ext_test1;
RESET SESSION AUTHORIZATION;
--
--
--
CREATE ROLE ext_u22 CREATEEXTTABLE(type='readable') CREATEEXTTABLE(protocol='gpfdist', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u22';
--
SET SESSION AUTHORIZATION ext_u22;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail

drop external table priv_ext_test1;
RESET SESSION AUTHORIZATION;
--
-- 
--
CREATE ROLE ext_u25 CREATEEXTTABLE(protocol='gpfdist',type='readable') CREATEEXTTABLE(protocol='gpfdist', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u25';
--
SET SESSION AUTHORIZATION ext_u25;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail

drop external table priv_ext_test1;
RESET SESSION AUTHORIZATION;

--
-- Role to create RET gpfdist and create RET http
--
CREATE ROLE ext_u23 CREATEEXTTABLE(type='readable') CREATEEXTTABLE(protocol='http', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u23';
--
SET SESSION AUTHORIZATION ext_u23;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';

drop external table priv_ext_test1;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;

--
-- Role to create RET gpfdist and create RET http
--
CREATE ROLE ext_u29 CREATEEXTTABLE(protocol='gpfdist',type='readable') CREATEEXTTABLE(protocol='http', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u29';
--
SET SESSION AUTHORIZATION ext_u29;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';

drop external table priv_ext_test1;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;
--
-- 
--
CREATE ROLE ext_u32 CREATEEXTTABLE(protocol='http',type='readable') CREATEEXTTABLE(protocol='gpfdist', type='readable');
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u32';
--
SET SESSION AUTHORIZATION ext_u32;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; 

drop external table priv_ext_test1;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;

--
-- Role to create RET gpfdist and create WET gpfdist
--
CREATE ROLE ext_u21 CREATEEXTTABLE(protocol='gpfdist') CREATEEXTTABLE(protocol='gpfdist', type='writable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u21';
--
SET SESSION AUTHORIZATION ext_u21;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/wet_file') format 'text'; 
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail

drop external table priv_ext_test1;
drop external table priv_ext_test2;
RESET SESSION AUTHORIZATION;
--
--
--
CREATE ROLE ext_u28 CREATEEXTTABLE(protocol='gpfdist',type='readable') CREATEEXTTABLE(protocol='gpfdist', type='writable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u28';
--
SET SESSION AUTHORIZATION ext_u28;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/wet_file') format 'text'; 
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail

drop external table priv_ext_test1;
drop external table priv_ext_test2;
RESET SESSION AUTHORIZATION;

--
-- 
--
CREATE ROLE ext_u30 CREATEEXTTABLE(protocol='gpfdist',type='writable') CREATEEXTTABLE(protocol='gpfdist', type='readable');
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u30';
--
SET SESSION AUTHORIZATION ext_u30;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/wet_file') format 'text'; 
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail

drop external table priv_ext_test1;
drop external table priv_ext_test2;
RESET SESSION AUTHORIZATION;

--
-- Role to create RET gpfdist and NO create RET gpfdist
--

CREATE ROLE ext_u4 CREATEEXTTABLE(protocol='gpfdist') NOCREATEEXTTABLE(protocol='gpfdist', type='readable'); -- fail due to conflict
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u4';

CREATE ROLE ext_u7 CREATEEXTTABLE(type='readable') NOCREATEEXTTABLE(protocol='gpfdist', type='readable'); -- fail due to conflict
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u7';

CREATE ROLE ext_u10 CREATEEXTTABLE(protocol='gpfdist',type='readable') NOCREATEEXTTABLE(protocol='gpfdist', type='readable'); -- fail due to conflict
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u10';


--
-- Role to create RET gpfdist and NO create RET http
--
CREATE ROLE ext_u8 CREATEEXTTABLE(type='readable') NOCREATEEXTTABLE(protocol='http', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u8';
--
SET SESSION AUTHORIZATION ext_u8;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail

drop external table priv_ext_test1;
RESET SESSION AUTHORIZATION;
--
-- 
--
CREATE ROLE ext_u14 CREATEEXTTABLE(protocol='gpfdist',type='readable') NOCREATEEXTTABLE(protocol='http', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u14';
--
SET SESSION AUTHORIZATION ext_u14;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail

drop external table priv_ext_test1;
RESET SESSION AUTHORIZATION;

--
-- Role to create RET gpfdist and NO create WET gpfdist
--
CREATE ROLE ext_u6 CREATEEXTTABLE(protocol='gpfdist') NOCREATEEXTTABLE(protocol='gpfdist', type='writable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u6';
--
SET SESSION AUTHORIZATION ext_u6;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail

drop external table priv_ext_test1;
RESET SESSION AUTHORIZATION;
--
-- 
--
CREATE ROLE ext_u13 CREATEEXTTABLE(protocol='gpfdist',type='readable') NOCREATEEXTTABLE(protocol='gpfdist', type='writable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u13';
--
SET SESSION AUTHORIZATION ext_u13;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail

drop external table priv_ext_test1;
RESET SESSION AUTHORIZATION;

--
-- Role to create RET http and  create RET http
--
CREATE ROLE ext_u20 CREATEEXTTABLE(protocol='http') CREATEEXTTABLE(protocol='http', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u20';
--
SET SESSION AUTHORIZATION ext_u20;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';

drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;

--
-- 
--
CREATE ROLE ext_u27 CREATEEXTTABLE(protocol='http',type='readable') CREATEEXTTABLE(protocol='http', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u27';
--
SET SESSION AUTHORIZATION ext_u27;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';

drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;

--
-- Role to create RET http and NO create RET gpfdist
--
CREATE ROLE ext_u17 CREATEEXTTABLE(protocol='http',type='readable') NOCREATEEXTTABLE(protocol='gpfdist', type='readable');
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u17';
--
SET SESSION AUTHORIZATION ext_u17;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';

drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;



--
-- Role to create RET http and NO create RET http
--
CREATE ROLE ext_u5 CREATEEXTTABLE(protocol='http') NOCREATEEXTTABLE(protocol='http', type='readable'); -- fail due to conflict
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u5';
--
-- 
--
CREATE ROLE ext_u12 CREATEEXTTABLE(protocol='http',type='readable') NOCREATEEXTTABLE(protocol='http', type='readable'); -- fail due to conflict
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u12';


--
-- Role to create RET http and NO create WET gpfdist
--
CREATE ROLE ext_u18 CREATEEXTTABLE(protocol='http',type='readable') NOCREATEEXTTABLE(protocol='gpfdist', type='writable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u18';
--
SET SESSION AUTHORIZATION ext_u18;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';

drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;

--
-- Role to create WET gpfdist and create RET http
--
CREATE ROLE ext_u31 CREATEEXTTABLE(protocol='gpfdist',type='writable') CREATEEXTTABLE(protocol='http', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u31';
--
SET SESSION AUTHORIZATION ext_u31;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/wet_file') format 'text';
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; 

drop external table priv_ext_test2;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;

--
-- 
--
CREATE ROLE ext_u33 CREATEEXTTABLE(protocol='http',type='readable') CREATEEXTTABLE(protocol='gpfdist', type='writable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u33';
--
SET SESSION AUTHORIZATION ext_u33;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/wet_file') format 'text';
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail 

drop external table priv_ext_test2;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;



--
-- Role to create WET gpfdist and create WET gpfdist
--
CREATE ROLE ext_u24 CREATEEXTTABLE(type='writable') CREATEEXTTABLE(protocol='gpfdist', type='writable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u24';
--
SET SESSION AUTHORIZATION ext_u24;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/wet_file') format 'text';
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail

drop external table priv_ext_test2;
RESET SESSION AUTHORIZATION;

--
-- 
--
CREATE ROLE ext_u26 CREATEEXTTABLE(protocol='gpfdist',type='writable') CREATEEXTTABLE(protocol='gpfdist', type='writable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u26';
--
SET SESSION AUTHORIZATION ext_u26;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/wet_file') format 'text';
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail

drop external table priv_ext_test2;
RESET SESSION AUTHORIZATION;


--
-- Role to create WET gpfdist and NO create RET gpfdist
--
CREATE ROLE ext_u15 CREATEEXTTABLE(protocol='gpfdist',type='writable') NOCREATEEXTTABLE(protocol='gpfdist', type='readable');
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u15';
--
SET SESSION AUTHORIZATION ext_u15;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/wet_file') format 'text';
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail

drop external table priv_ext_test2;
RESET SESSION AUTHORIZATION;


--
-- Role to create WET gpfdist and NO create RET http
--
CREATE ROLE ext_u16 CREATEEXTTABLE(protocol='gpfdist',type='writable') NOCREATEEXTTABLE(protocol='http', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u16';
--
SET SESSION AUTHORIZATION ext_u16;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  -- fail
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/wet_file') format 'text';
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail

drop external table priv_ext_test2;
RESET SESSION AUTHORIZATION;



--
-- Role to create WET gpfdist and NO create WET gpfdist
--
CREATE ROLE ext_u9 CREATEEXTTABLE(type='writable') NOCREATEEXTTABLE(protocol='gpfdist', type='writable'); -- fail due to conflict
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u9';
--
-- 
--
CREATE ROLE ext_u11 CREATEEXTTABLE(protocol='gpfdist',type='writable') NOCREATEEXTTABLE(protocol='gpfdist', type='writable'); -- fail due to conflict
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u11';
--
--
-- Role to NO create RET gpfdist and NO create RET gpfdist
--
CREATE ROLE ext_u34 NOCREATEEXTTABLE(protocol='gpfdist') NOCREATEEXTTABLE(protocol='gpfdist', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u34';
--
SET SESSION AUTHORIZATION ext_u34;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail 
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; --fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail

drop external table priv_ext_test1;
drop external table priv_ext_test2;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;


--
CREATE ROLE ext_u40 NOCREATEEXTTABLE(protocol='gpfdist',type='readable') NOCREATEEXTTABLE(protocol='gpfdist', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u40';
--
SET SESSION AUTHORIZATION ext_u40;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail 
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; --fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail

drop external table priv_ext_test1;
drop external table priv_ext_test2;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;
--
CREATE ROLE ext_u37 NOCREATEEXTTABLE(type='readable') NOCREATEEXTTABLE(protocol='gpfdist', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u37';
--
SET SESSION AUTHORIZATION ext_u37;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail 
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail

drop external table priv_ext_test1;
drop external table priv_ext_test2;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;


--
-- Role to NO create RET gpfdist and NO create RET http
--
CREATE ROLE ext_u38 NOCREATEEXTTABLE(type='readable') NOCREATEEXTTABLE(protocol='http', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u38';
--
SET SESSION AUTHORIZATION ext_u38;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail 
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; --fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail

drop external table priv_ext_test1;
drop external table priv_ext_test2;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;
--
CREATE ROLE ext_u44 NOCREATEEXTTABLE(protocol='gpfdist',type='readable') NOCREATEEXTTABLE(protocol='http', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u44';
--
--
SET SESSION AUTHORIZATION ext_u44;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail 
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; --fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; --fail 

drop external table priv_ext_test1;
drop external table priv_ext_test2;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;


--
-- Role to NO create RET gpfdist and NO create WET gpfdist
--
CREATE ROLE ext_u36 NOCREATEEXTTABLE(protocol='gpfdist') NOCREATEEXTTABLE(protocol='gpfdist', type='writable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u36';
--
SET SESSION AUTHORIZATION ext_u36;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail 
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; --fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail

drop external table priv_ext_test1;
drop external table priv_ext_test2;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;
--
CREATE ROLE ext_u41 NOCREATEEXTTABLE(protocol='gpfdist',type='writable') NOCREATEEXTTABLE(protocol='gpfdist', type='writable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u41';
--
SET SESSION AUTHORIZATION ext_u41;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail 
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; --fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail

drop external table priv_ext_test1;
drop external table priv_ext_test2;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;
--
CREATE ROLE ext_u43 NOCREATEEXTTABLE(protocol='gpfdist',type='readable') NOCREATEEXTTABLE(protocol='gpfdist', type='writable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u43';
--
SET SESSION AUTHORIZATION ext_u43;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail 
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; --fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail

drop external table priv_ext_test1;
drop external table priv_ext_test2;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;
--
CREATE ROLE ext_u45 NOCREATEEXTTABLE(protocol='gpfdist',type='writable') NOCREATEEXTTABLE(protocol='gpfdist', type='readable');
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u45';

--
SET SESSION AUTHORIZATION ext_u45;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail 
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; --fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail

drop external table priv_ext_test1;
drop external table priv_ext_test2;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;

--
-- Role to NO create RET http and NO create RET http
--
CREATE ROLE ext_u35 NOCREATEEXTTABLE(protocol='http') NOCREATEEXTTABLE(protocol='http', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u35';
--
SET SESSION AUTHORIZATION ext_u35;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail 
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; --fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail

drop external table priv_ext_test1;
drop external table priv_ext_test2;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;
--
CREATE ROLE ext_u42 NOCREATEEXTTABLE(protocol='http',type='readable') NOCREATEEXTTABLE(protocol='http', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u42';

--
SET SESSION AUTHORIZATION ext_u42;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail 
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; --fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail

drop external table priv_ext_test1;
drop external table priv_ext_test2;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;


--
-- Role to NO create WET gpfdist and NO create RET http
--
CREATE ROLE ext_u46 NOCREATEEXTTABLE(protocol='gpfdist',type='writable') NOCREATEEXTTABLE(protocol='http', type='readable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u46';
--
SET SESSION AUTHORIZATION ext_u46;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text';   --fail
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; --fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';  --fail

drop external table priv_ext_test1;
drop external table priv_ext_test2;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;

--
-- Role to NO create WET gpfdist and NO create WET gpfdist
--
CREATE ROLE ext_u39 NOCREATEEXTTABLE(type='writable') NOCREATEEXTTABLE(protocol='gpfdist', type='writable'); 
select rolname, rolcreaterextgpfd,rolcreaterexthttp,rolcreatewextgpfd from pg_authid where rolname='ext_u39';

--
SET SESSION AUTHORIZATION ext_u39;
create readable external table priv_ext_test1(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/writable_ext_tbl/file') format 'text';  --fail 
create writable external table priv_ext_test2(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/writable_ext_tbl/wet_file') format 'text'; --fail
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/writable_ext_tbl/file') format 'text';  --fail

drop external table priv_ext_test1;
drop external table priv_ext_test2;
drop external table priv_ext_test3;
RESET SESSION AUTHORIZATION;

--
-- Test ALTER ROLE
--
SET SESSION AUTHORIZATION ext_u34;
create readable external table priv_ext_test3(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail
RESET SESSION AUTHORIZATION;
ALTER ROLE ext_u34 CREATEEXTTABLE(protocol='gpfdist', type='readable');
SET SESSION AUTHORIZATION ext_u34;
create readable external table priv_ext_test4(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; 
RESET SESSION AUTHORIZATION;

drop external table priv_ext_test4;
SET SESSION AUTHORIZATION ext_u35;
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail
RESET SESSION AUTHORIZATION;
ALTER ROLE ext_u35 CREATEEXTTABLE(protocol='http', type='readable');
SET SESSION AUTHORIZATION ext_u35;
create readable external web table priv_ext_test4(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; 
RESET SESSION AUTHORIZATION;

drop external table priv_ext_test4;
SET SESSION AUTHORIZATION ext_u39;
create writable external table priv_ext_test3(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail
RESET SESSION AUTHORIZATION;
ALTER ROLE ext_u39 CREATEEXTTABLE(protocol='gpfdist', type='writable');
SET SESSION AUTHORIZATION ext_u39;
create writable external table priv_ext_test4(a int) location ('gpfdist://host.invalid:8000/writable_ext_tbl/wet_file') format 'text'; 
RESET SESSION AUTHORIZATION;

drop external table priv_ext_test4;
SET SESSION AUTHORIZATION ext_u3;
create readable external web table priv_ext_test3(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text';
RESET SESSION AUTHORIZATION;
ALTER ROLE ext_u3 NOCREATEEXTTABLE(protocol='http', type='readable');
SET SESSION AUTHORIZATION ext_u3;
create readable external web table priv_ext_test4(a int) location ('http://host.invalid:8000/writable_ext_tbl/file') format 'text'; -- fail
RESET SESSION AUTHORIZATION;

drop external table priv_ext_test3;


--
-- Clean up
--
DROP ROLE ext_u3;
DROP ROLE ext_u6;
DROP ROLE ext_u8;
DROP ROLE ext_u13;
DROP ROLE ext_u14;
DROP ROLE ext_u15;
DROP ROLE ext_u16;
DROP ROLE ext_u17;
DROP ROLE ext_u18;
DROP ROLE ext_u19;
DROP ROLE ext_u20;
DROP ROLE ext_u21;
DROP ROLE ext_u22;
DROP ROLE ext_u23;
DROP ROLE ext_u24;
DROP ROLE ext_u25;
DROP ROLE ext_u26;
DROP ROLE ext_u27;
DROP ROLE ext_u28;
DROP ROLE ext_u29;
DROP ROLE ext_u30;
DROP ROLE ext_u31;
DROP ROLE ext_u32;
DROP ROLE ext_u33;
DROP ROLE ext_u34;
DROP ROLE ext_u35;
DROP ROLE ext_u36;
DROP ROLE ext_u37;
DROP ROLE ext_u38;
DROP ROLE ext_u39;
DROP ROLE ext_u40;
DROP ROLE ext_u41;
DROP ROLE ext_u42;
DROP ROLE ext_u43;
DROP ROLE ext_u44;
DROP ROLE ext_u45;
DROP ROLE ext_u46;

--
-- An empty location_uris, and the FOREIGN SERVER and USER MAPPING options
-- that carry no URIs, must not reach the URI privilege check with an empty
-- list.
--
CREATE ROLE extsec_u0 CREATEEXTTABLE(protocol='http', type='readable');
GRANT USAGE ON FOREIGN SERVER gp_exttable_server TO extsec_u0;
GRANT USAGE ON FOREIGN DATA WRAPPER gp_exttable_fdw TO extsec_u0;
SET SESSION AUTHORIZATION extsec_u0;
CREATE USER MAPPING FOR extsec_u0 SERVER gp_exttable_server;
DROP USER MAPPING FOR extsec_u0 SERVER gp_exttable_server;
CREATE SERVER extsec_srv FOREIGN DATA WRAPPER gp_exttable_fdw;
DROP SERVER extsec_srv;
CREATE FOREIGN TABLE extsec_empty (a text) SERVER gp_exttable_server
  OPTIONS (format 'text', location_uris ''); -- fail
CREATE EXTERNAL WEB TABLE extsec_web0 (a text) LOCATION ('http://host.invalid:8000/f') FORMAT 'text';
ALTER FOREIGN TABLE extsec_web0 OPTIONS (SET location_uris ''); -- fail
DROP EXTERNAL TABLE extsec_web0;
RESET SESSION AUTHORIZATION;
-- an empty list is rejected for a superuser as well
CREATE FOREIGN TABLE extsec_empty (a text) SERVER gp_exttable_server
  OPTIONS (format 'text', location_uris ''); -- fail
-- a table stored with an empty list by an older version fails cleanly
CREATE EXTERNAL WEB TABLE extsec_web1 (a text) LOCATION ('http://host.invalid:8000/f') FORMAT 'text';
SET allow_system_table_mods = on;
UPDATE pg_foreign_table
   SET ftoptions = array_replace(ftoptions, 'location_uris=http://host.invalid:8000/f', 'location_uris=')
 WHERE ftrelid = 'extsec_web1'::regclass;
RESET allow_system_table_mods;
SELECT * FROM extsec_web1; -- fail
DROP EXTERNAL TABLE extsec_web1;
-- the same for writable tables: inserting fails cleanly, and an ON COORDINATOR
-- one can be opened and dropped.  Inserts run on the segments, so their
-- catalogs get the empty list as well.
CREATE WRITABLE EXTERNAL TABLE extsec_w1 (a text) LOCATION ('gpfdist://host.invalid:8000/f') FORMAT 'text';
CREATE FOREIGN TABLE extsec_w2 (a text) SERVER gp_exttable_server
  OPTIONS (format 'text', location_uris 'gpfdist://host.invalid:8000/f', is_writable 'true', execute_on 'COORDINATOR_ONLY');
SET allow_system_table_mods = on;
UPDATE pg_foreign_table
   SET ftoptions = array_replace(ftoptions, 'location_uris=gpfdist://host.invalid:8000/f', 'location_uris=')
 WHERE ftrelid IN ('extsec_w1'::regclass, 'extsec_w2'::regclass);
RESET allow_system_table_mods;
\! for p in $(psql -X -At -d regression -h "$PGHOST" -p $PGPORT -c "SELECT port FROM gp_segment_configuration WHERE content >= 0 AND role = 'p'"); do PGOPTIONS='-c gp_role=utility -c allow_system_table_mods=on' psql -X -q -d regression -h "$PGHOST" -p $p -c "UPDATE pg_foreign_table SET ftoptions = array_replace(ftoptions, 'location_uris=gpfdist://host.invalid:8000/f', 'location_uris=') WHERE ftrelid IN ('extsec_w1'::regclass, 'extsec_w2'::regclass)"; done
-- a new session, so the relation cache is built from the changed catalog
\c
INSERT INTO extsec_w1 VALUES ('x'); -- fail
DROP EXTERNAL TABLE extsec_w1;
DROP FOREIGN TABLE extsec_w2;
REVOKE USAGE ON FOREIGN SERVER gp_exttable_server FROM extsec_u0;
REVOKE USAGE ON FOREIGN DATA WRAPPER gp_exttable_fdw FROM extsec_u0;
DROP ROLE extsec_u0;

-- The FDW option path (CREATE / ALTER FOREIGN TABLE) must authorize every URI
-- of an external table, not just the first.  Otherwise a non-superuser could
-- pass a URI it is allowed to use first and smuggle an unauthorized one (for
-- example a 'file' URI, read with the privilege of the segment OS account) in a
-- later element.
--
CREATE ROLE extsec_u1 CREATEEXTTABLE(protocol='http', type='readable');
GRANT USAGE ON FOREIGN SERVER gp_exttable_server TO extsec_u1;
SET SESSION AUTHORIZATION extsec_u1;
-- http first, file second: the file URI is not authorized -> rejected
CREATE FOREIGN TABLE extsec_ft1 (a text) SERVER gp_exttable_server
  OPTIONS (format 'text', location_uris 'http://host.invalid:8000/f|file://host.invalid/etc/passwd'); -- fail
-- file first, http second: rejected (order does not matter)
CREATE FOREIGN TABLE extsec_ft2 (a text) SERVER gp_exttable_server
  OPTIONS (format 'text', location_uris 'file://host.invalid/etc/passwd|http://host.invalid:8000/f'); -- fail
-- a legitimately created http web table ...
CREATE EXTERNAL WEB TABLE extsec_web1 (a text) LOCATION ('http://host.invalid:8000/f') FORMAT 'text';
-- ... cannot have a file URI added by ALTER either
ALTER FOREIGN TABLE extsec_web1 OPTIONS (SET location_uris 'http://host.invalid:8000/f|file://host.invalid/etc/passwd'); -- fail
-- but a same-protocol multi-URI list is still allowed
ALTER FOREIGN TABLE extsec_web1 OPTIONS (SET location_uris 'http://host.invalid:8000/f|http://host.invalid:8000/g');
DROP EXTERNAL TABLE extsec_web1;
RESET SESSION AUTHORIZATION;
REVOKE USAGE ON FOREIGN SERVER gp_exttable_server FROM extsec_u1;
DROP ROLE extsec_u1;
--
-- Every user, superusers included, must use one protocol for all URIs: the
-- executor assigns URIs to segments by the rules of the first URI's protocol.
--
CREATE ROLE extsec_u2 CREATEEXTTABLE(protocol='http', type='readable')
                      CREATEEXTTABLE(protocol='gpfdist', type='readable');
GRANT USAGE ON FOREIGN SERVER gp_exttable_server TO extsec_u2;
SET SESSION AUTHORIZATION extsec_u2;
-- authorized for both protocols, but they may not be mixed
CREATE FOREIGN TABLE extsec_ft3 (a text) SERVER gp_exttable_server
  OPTIONS (format 'text', location_uris 'http://host.invalid:8000/f|gpfdist://host.invalid:8000/g'); -- fail
RESET SESSION AUTHORIZATION;
REVOKE USAGE ON FOREIGN SERVER gp_exttable_server FROM extsec_u2;
DROP ROLE extsec_u2;
-- superuser
CREATE FOREIGN TABLE extsec_ft4 (a text) SERVER gp_exttable_server
  OPTIONS (format 'text', location_uris 'http://host.invalid:8000/f|gpfdist://host.invalid:8000/g'); -- fail
CREATE FOREIGN TABLE extsec_ft5 (a text) SERVER gp_exttable_server
  OPTIONS (format 'text', location_uris 'file://host.invalid/tmp/f|http://host.invalid:8000/g'); -- fail
CREATE FOREIGN TABLE extsec_ft6 (a text) SERVER gp_exttable_server
  OPTIONS (format 'text', location_uris 'file://host.invalid/tmp/f|file://host.invalid/tmp/g');
ALTER FOREIGN TABLE extsec_ft6 OPTIONS (SET location_uris 'file://host.invalid/tmp/f|http://host.invalid:8000/g'); -- fail
DROP FOREIGN TABLE extsec_ft6;
-- custom protocols with different names are different protocols, on both paths
CREATE FUNCTION extsec_reader() RETURNS integer LANGUAGE sql STABLE AS 'SELECT 0';
CREATE TRUSTED PROTOCOL extsec_p1 (readfunc = 'extsec_reader');
CREATE TRUSTED PROTOCOL extsec_p2 (readfunc = 'extsec_reader');
CREATE FOREIGN TABLE extsec_ft7 (a text) SERVER gp_exttable_server
  OPTIONS (format 'text', location_uris 'extsec_p1://host.invalid/a|extsec_p2://host.invalid/b'); -- fail
CREATE EXTERNAL TABLE extsec_ext7 (a text)
  LOCATION ('extsec_p1://host.invalid/a', 'extsec_p2://host.invalid/b') FORMAT 'text'; -- fail
CREATE FOREIGN TABLE extsec_ft8 (a text) SERVER gp_exttable_server
  OPTIONS (format 'text', location_uris 'extsec_p1://host.invalid/a|extsec_p1://host.invalid/b');
DROP FOREIGN TABLE extsec_ft8;
DROP PROTOCOL extsec_p1;
DROP PROTOCOL extsec_p2;
DROP FUNCTION extsec_reader();
