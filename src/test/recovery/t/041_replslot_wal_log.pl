# Logical slot state is WAL-logged, so a physical standby (mirror) holds the
# slots of its primary and keeps them across a failover.
use strict;
use warnings;
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use Test::More;

my $primary = PostgreSQL::Test::Cluster->new('primary');
$primary->init(allows_streaming => 1);
$primary->append_conf('postgresql.conf', "wal_level = logical\n");
$primary->start;

$primary->backup('bkp');
my $standby = PostgreSQL::Test::Cluster->new('standby');
$standby->init_from_backup($primary, 'bkp', has_streaming => 1);
$standby->start;

my $slot_q =
  "select restart_lsn, confirmed_flush_lsn, catalog_xmin, plugin, database "
  . "from pg_replication_slots where slot_name = 's'";

# Wait until the standby shows the same slot state as the primary
sub slot_synced
{
	my ($name) = @_;
	my $want = $primary->safe_psql('postgres', $slot_q);
	ok( $standby->poll_query_until('postgres', "$slot_q", $want),
		"$name: standby slot matches primary ($want)");
}

sub changes
{
	my ($node, $fn) = @_;
	return $node->safe_psql('postgres',
		"select count(*) from $fn('s', NULL, NULL, 'skip-empty-xacts', '1') "
		  . "where data like '%INSERT:%'");
}

$primary->safe_psql('postgres', "create table t(a int, b text)");

# creation
$primary->safe_psql('postgres',
	"select pg_create_logical_replication_slot('s', 'test_decoding')");
$primary->wait_for_catchup($standby);
slot_synced('create');

# advance: a checkpoint between two consumes lets restart_lsn/catalog_xmin
# move, which is what gets saved (and so shipped) immediately
$primary->safe_psql('postgres',
	"insert into t select g, 'x' from generate_series(1, 10) g");
is(changes($primary, 'pg_logical_slot_get_changes'),
	10, 'consume on primary');
$primary->safe_psql('postgres', "checkpoint");
$primary->safe_psql('postgres',
	"insert into t select g, 'x' from generate_series(1, 3) g");
is(changes($primary, 'pg_logical_slot_get_changes'), 3, 'second consume');
$primary->wait_for_catchup($standby);
slot_synced('advance');

# a standby that lost its copy gets it back from the next online checkpoint
$standby->safe_psql('postgres', "select pg_drop_replication_slot('s')");
is($standby->safe_psql('postgres', $slot_q),
	'', 'slot removed on standby by hand');
$primary->safe_psql('postgres', "checkpoint");
$primary->wait_for_catchup($standby);
slot_synced('re-logged at checkpoint');

# the slot survives a standby restart
$standby->restart;
slot_synced('standby restart');

# temporary slots are not shipped
my $tmp = $primary->background_psql('postgres');
$tmp->query_safe(
	"select pg_create_logical_replication_slot('tmp', 'test_decoding', true)");
$primary->wait_for_catchup($standby);
is( $standby->safe_psql('postgres',
		"select count(*) from pg_replication_slots where slot_name = 'tmp'"),
	'0',
	'temporary slot not on standby');
$tmp->quit;

# drop propagates
my $wal_start = $primary->safe_psql('postgres', "select pg_current_wal_lsn()");
$primary->safe_psql('postgres',
	"select pg_create_logical_replication_slot('s2', 'test_decoding')");
$primary->wait_for_catchup($standby);
is( $standby->safe_psql('postgres',
		"select count(*) from pg_replication_slots where slot_name = 's2'"),
	'1',
	's2 created on standby');
$primary->safe_psql('postgres', "select pg_drop_replication_slot('s2')");
$primary->wait_for_catchup($standby);
is( $standby->safe_psql('postgres',
		"select count(*) from pg_replication_slots where slot_name = 's2'"),
	'0',
	'drop propagated to standby');

# the records are visible to pg_waldump
my $wal_end = $primary->safe_psql('postgres', "select pg_current_wal_lsn()");
command_like(
	[
		'pg_waldump', '-r', 'ReplicationSlot',
		'-p', $primary->data_dir . '/pg_wal',
		'-s', $wal_start, '-e', $wal_end
	],
	qr/REPLSLOT_UPSERT.*\n.*REPLSLOT_DROP/s,
	'pg_waldump decodes slot records');

# Failover with the standby lagging behind in replay: the unconsumed window
# includes a rewrite and catalog vacuums that need old catalog rows.
$primary->safe_psql('postgres',
	"insert into t select g, 'y' from generate_series(1, 7) g");
is(changes($primary, 'pg_logical_slot_get_changes'), 7, 'final consume');
$primary->wait_for_catchup($standby);
slot_synced('before window');

$standby->safe_psql('postgres', "select pg_wal_replay_pause()");

$primary->safe_psql('postgres',
	"insert into t select g, 'A' from generate_series(1, 5) g");
$primary->safe_psql('postgres', "alter table t add column k int");
$primary->safe_psql('postgres',
	"insert into t(a, b, k) select g, 'B', 1 from generate_series(1, 5) g");
$primary->safe_psql('postgres', "alter table t alter column k type bigint");
$primary->safe_psql('postgres',
	"insert into t(a, b, k) select g, 'C', 2 from generate_series(1, 5) g");
$primary->safe_psql('postgres', "alter table t drop column b");
$primary->safe_psql('postgres',
	"insert into t(a, k) select g, 3 from generate_series(1, 5) g");
# the slot's catalog_xmin must keep the old rows alive
$primary->safe_psql('postgres',
	"vacuum pg_class; vacuum pg_attribute; vacuum pg_type; vacuum pg_depend");
$primary->safe_psql('postgres', "checkpoint");

my $lsn = $primary->safe_psql('postgres', "select pg_current_wal_lsn()");
ok( $standby->poll_query_until(
		'postgres', "select pg_last_wal_receive_lsn() >= '$lsn'::pg_lsn"),
	'standby received the window while replay is paused');

$primary->stop('immediate');
$standby->safe_psql('postgres', "select pg_wal_replay_resume()");
$standby->promote;

is( $standby->safe_psql('postgres',
		"select count(*) from pg_replication_slots where slot_name = 's'"),
	'1',
	'slot present on promoted standby');
is(changes($standby, 'pg_logical_slot_peek_changes'),
	20, 'promoted standby decodes exactly the unconsumed window');

done_testing();
