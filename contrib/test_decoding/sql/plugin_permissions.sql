-- Only explicitly trusted libraries may be used for logical decoding.
CREATE ROLE regress_output_plugin_rep REPLICATION;
SET output_plugin_libraries = pgoutput;
SET ROLE regress_output_plugin_rep;
SELECT 'init' FROM pg_create_logical_replication_slot('regress_plugin_slot', 'pgoutput');
RESET ROLE;
SELECT pg_drop_replication_slot('regress_plugin_slot');

-- A replication role cannot load an installed but untrusted output plugin.
SET ROLE regress_output_plugin_rep;
SELECT 'init' FROM pg_create_logical_replication_slot('regress_plugin_denied', 'test_decoding');
RESET ROLE;

-- The restriction applies to superusers, too.
SELECT 'init' FROM pg_create_logical_replication_slot('regress_plugin_denied', 'test_decoding');
RESET output_plugin_libraries;
DROP ROLE regress_output_plugin_rep;
