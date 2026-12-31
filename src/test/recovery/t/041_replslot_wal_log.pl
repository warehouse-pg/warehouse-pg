# Logical slot state is WAL-logged, so a physical standby (mirror) holds the
# slots of its primary and keeps them across a failover.
use strict;
use warnings;
use PostgreSQL::Test::Cluster;
use PostgreSQL::Test::Utils;
use File::Path ();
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
# SQL-emitted look-alikes carry a real dbId and must not touch standby slots.
# The upserts are what LogSlotState() would write for a live slot (a
# restart_lsn the standby has WAL for), so redo would act on them if it
# took them.
sub lsn_int
{
	my ($hi, $lo) = split m{/}, shift;
	return (hex($hi) << 32) | hex($lo);
}

# Emit op code + record body, and wait until the standby has replayed it.
# Sent from another database: slot "s" belongs to "postgres" and would hand
# these binary payloads to test_decoding, which fails the encoding assertion
# of an assert-enabled build.
sub forge
{
	my ($op, $body) = @_;
	my $lsn = $primary->safe_psql('template1',
		"select pg_logical_emit_message(false, 'whpg.replslot', decode('"
		  . unpack('H*', chr($op) . $body) . "', 'hex'))");
	$primary->wait_for_catchup($standby, 'replay', $lsn);
}

# xl_replslot_upsert: name, database, persistency, xmin, catalog_xmin,
# restart_lsn, invalidated_at, confirmed_flush, plugin
sub upsert_body
{
	my ($name, $dboid, $catalog_xmin, $restart_lsn, $confirmed_flush) = @_;
	return pack('a64 L l L L Q Q Q a64',
		$name, $dboid, 0, 0, $catalog_xmin,
		lsn_int($restart_lsn), 0, lsn_int($confirmed_flush),
		'test_decoding');
}

my $slots_q =
  "select string_agg(slot_name, ',' order by slot_name) from pg_replication_slots";
my $dboid = $primary->safe_psql('postgres',
	"select oid from pg_database where datname = 'postgres'");
my ($restart, $flush, $cxmin) = split /\|/,
  $primary->safe_psql('postgres',
	"select restart_lsn, confirmed_flush_lsn, catalog_xmin "
	  . "from pg_replication_slots where slot_name = 's'");
my $now = $primary->safe_psql('postgres', "select pg_current_wal_lsn()");

# a slot the primary does not have
forge(0x00, upsert_body('fake', $dboid, $cxmin, $restart, $flush));
is($standby->safe_psql('postgres', $slots_q),
	's', 'forged upsert does not create a slot');

# a slot name that leaves pg_replslot
forge(0x00, upsert_body('../../x', $dboid, $cxmin, $restart, $flush));
ok(!-e $standby->data_dir . '/../x',
	'forged name does not create a directory');

# the real slot moved forward, which would lose changes after a failover
forge(0x00, upsert_body('s', $dboid, $cxmin, $now, $now));
is( $standby->safe_psql('postgres', $slot_q),
	$primary->safe_psql('postgres', $slot_q),
	'forged upsert does not move the slot');

# the real slot dropped
forge(0x10, pack('a64', 's'));
is($standby->safe_psql('postgres', $slots_q),
	's', 'forged drop does not drop the slot');
slot_synced('forged messages');
is($standby->safe_psql('postgres',
		"select string_agg(slot_name, ',' order by slot_name) from pg_replication_slots"),
	's', 'forged slot messages do not change standby slots');
ok(!-e $standby->data_dir . '/../x', 'forged name did not create a directory');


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
		'pg_waldump', '-r', 'LogicalMessage',
		'-p', $primary->data_dir . '/pg_wal',
		'-s', $wal_start, '-e', $wal_end
	],
	qr/prefix "whpg.replslot".*\n.*prefix "whpg.replslot"/s,
	'pg_waldump decodes slot records');

# Crash recovery of a primary leaves its slot files alone: replaying our own
# slot records must not change them.
$primary->safe_psql('postgres',
	"insert into t select g, 'c' from generate_series(1, 4) g");
is(changes($primary, 'pg_logical_slot_get_changes'), 4, 'consume before crash');
$primary->safe_psql('postgres', "checkpoint");
my $before_crash = $primary->safe_psql('postgres', $slot_q);
$primary->stop('immediate');
$primary->start;
is($primary->safe_psql('postgres', $slot_q),
	$before_crash, 'slot unchanged by primary crash recovery');
$primary->wait_for_catchup($standby);
slot_synced('after primary crash');

# A slot copy that the primary no longer has (e.g. a drop missed across a
# rejoin) is dropped by the next full re-log.
my $slots = $standby->data_dir . '/pg_replslot';
my $saved = PostgreSQL::Test::Utils::tempdir;
$primary->safe_psql('postgres',
	"select pg_create_logical_replication_slot('sx', 'test_decoding')");
$primary->wait_for_catchup($standby);
$standby->stop;
PostgreSQL::Test::Utils::system_or_bail('cp', '-R', "$slots/sx", $saved);
$standby->start;
$primary->safe_psql('postgres', "select pg_drop_replication_slot('sx')");
$primary->wait_for_catchup($standby);
$standby->stop;
PostgreSQL::Test::Utils::system_or_bail('cp', '-R', "$saved/sx", $slots);
my $logpos = -s $standby->logfile;
$standby->start;
$primary->safe_psql('postgres', "checkpoint");
$primary->wait_for_catchup($standby);
ok( $standby->poll_query_until(
		'postgres',
		"select count(*) from pg_replication_slots where slot_name = 'sx'",
		'0'),
	'stale slot dropped by re-log');
ok( $standby->log_contains(qr/dropping stale replication slot "sx"/, $logpos),
	'drop came from the slot set record');
slot_synced('after stale cleanup');

# A standby that connects makes the primary log all slots at once (no
# checkpoint needed), so a rebuilt or rejoined mirror need not wait for one.
$primary->backup('bkp2');
my $standby2 = PostgreSQL::Test::Cluster->new('standby2');
$standby2->init_from_backup($primary, 'bkp2', has_streaming => 1);
my $conn_start =
  $primary->safe_psql('postgres', "select pg_current_wal_lsn()");
$standby2->start;
$primary->wait_for_catchup($standby2);
my $conn_end = $primary->safe_psql('postgres', "select pg_current_wal_lsn()");
command_like(
	[
		'pg_waldump', '-r', 'LogicalMessage',
		'-p', $primary->data_dir . '/pg_wal',
		'-s', $conn_start, '-e', $conn_end
	],
	qr/prefix "whpg.replslot".*\n.*prefix "whpg.replslot"/s,
	'walsender connect logs slot state and the slot set');
$standby2->stop;

# A standby with fewer slots than the primary reports it and carries on
$primary->backup('bkp3');
my $small = PostgreSQL::Test::Cluster->new('standby_small');
$small->init_from_backup($primary, 'bkp3', has_streaming => 1);
$small->append_conf('postgresql.conf', "max_replication_slots = 1\n");
$small->start;
$primary->safe_psql('postgres',
	"select pg_create_logical_replication_slot('f1', 'test_decoding')");
$primary->safe_psql('postgres',
	"select pg_create_logical_replication_slot('f2', 'test_decoding')");
$primary->wait_for_catchup($small);
$small->wait_for_log(qr/cannot create slot "f2" on standby/);
is( $small->safe_psql('postgres',
		"select count(*) from pg_replication_slots where slot_name = 'f1'"),
	'1',
	'first slot created on small standby');
$small->stop;
$primary->safe_psql('postgres', "select pg_drop_replication_slot('f1')");
$primary->safe_psql('postgres', "select pg_drop_replication_slot('f2')");

# A failure to apply a record must not stop replay
my $strayslot = "$slots/s3";
mkdir $strayslot;
PostgreSQL::Test::Utils::append_to_file("$strayslot/junk", "x");
$primary->safe_psql('postgres',
	"select pg_create_logical_replication_slot('s3', 'test_decoding')");
$primary->wait_for_catchup($standby);
ok( $standby->log_contains(qr/could not apply replication slot record/),
	'failure to create the slot on standby is reported');
is($standby->safe_psql('postgres', "select 1"), '1', 'standby still running');
$primary->safe_psql('postgres', "select pg_drop_replication_slot('s3')");
$primary->wait_for_catchup($standby);
File::Path::rmtree($strayslot);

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

# A standby rebuilt from a base backup lacks the WAL a stale slot needs: the
# slot must not be created, while a slot with WAL available is.
my $p2 = PostgreSQL::Test::Cluster->new('primary2');
$p2->init(allows_streaming => 1, extra => [ '--wal-segsize', '1' ]);
$p2->append_conf('postgresql.conf', "wal_level = logical\n");
$p2->start;
$p2->safe_psql('postgres',
	"select pg_create_logical_replication_slot('old', 'test_decoding')");
for my $i (1 .. 4)
{
	$p2->safe_psql('postgres',
		"create table w$i as select g from generate_series(1, 20000) g");
	$p2->safe_psql('postgres', "select pg_switch_wal()");
}
$p2->backup('b2');
my $s2 = PostgreSQL::Test::Cluster->new('standby3');
$s2->init_from_backup($p2, 'b2', has_streaming => 1);
$s2->start;
$p2->wait_for_catchup($s2);
$s2->wait_for_log(qr/not creating replication slot "old" on standby/);
is( $s2->safe_psql('postgres',
		"select count(*) from pg_replication_slots where slot_name = 'old'"),
	'0',
	'slot whose WAL the standby lacks is not created');
$p2->safe_psql('postgres',
	"select pg_create_logical_replication_slot('new', 'test_decoding')");
$p2->wait_for_catchup($s2);
ok( $s2->poll_query_until(
		'postgres',
		"select count(*) from pg_replication_slots where slot_name = 'new'",
		'1'),
	'slot with available WAL is created');

# With no logical slots ever created, no slot records are written at all, so
# an older binary can still replay this WAL.
my $p3 = PostgreSQL::Test::Cluster->new('primary3');
$p3->init(allows_streaming => 1);
$p3->append_conf('postgresql.conf', "wal_level = logical\n");
$p3->start;
my $quiet_start = $p3->safe_psql('postgres', "select pg_current_wal_lsn()");
$p3->backup('b3');
my $s3 = PostgreSQL::Test::Cluster->new('standby4');
$s3->init_from_backup($p3, 'b3', has_streaming => 1);
$s3->start;
$p3->safe_psql('postgres', "checkpoint");
$p3->wait_for_catchup($s3);
my $quiet_end = $p3->safe_psql('postgres', "select pg_current_wal_lsn()");
# pg_waldump over the segments covering [from, to] (a range may straddle the
# segment switch made by a base backup)
sub dump_wal
{
	my ($node, $from, $to) = @_;
	my ($f1, $f2) = map { $node->safe_psql('postgres', "select pg_walfile_name('$_')") } ($from, $to);
	my ($out) = run_command(
		[ 'pg_waldump', '-p', $node->data_dir . '/pg_wal', $f1, $f2 ]);
	return $out;
}

my $dump_out = dump_wal($p3, $quiet_start, $quiet_end);
like($dump_out, qr/rmgr: Standby/, 'waldump reads the quiet range');
unlike($dump_out, qr/prefix "whpg.replslot"/,
	'no slot records without logical slots');
# ...until a slot is created and dropped: one empty set clears the mirror
$p3->safe_psql('postgres',
	"select pg_create_logical_replication_slot('t', 'test_decoding')");
$p3->safe_psql('postgres', "select pg_drop_replication_slot('t')");
$p3->safe_psql('postgres', "checkpoint");
$p3->wait_for_catchup($s3);
my $after_end = $p3->safe_psql('postgres', "select pg_current_wal_lsn()");
$dump_out = dump_wal($p3, $quiet_end, $after_end);
like($dump_out, qr/prefix "whpg.replslot"/, 'slot set written once slots existed');

# A running transaction at restart_lsn means decoding cannot become consistent
# from scratch, so the promoted standby needs the primary's snapshot file.
my $p4 = PostgreSQL::Test::Cluster->new('primary4');
$p4->init(allows_streaming => 1);
$p4->append_conf('postgresql.conf', "wal_level = logical\n");
$p4->start;
$p4->safe_psql('postgres', "create table t(a int)");
$p4->safe_psql('postgres',
	"select pg_create_logical_replication_slot('s', 'test_decoding')");
$p4->backup('b4');
my $s4 = PostgreSQL::Test::Cluster->new('standby5');
$s4->init_from_backup($p4, 'b4', has_streaming => 1);
$s4->start;
my $hold = $p4->background_psql('postgres');
$hold->query_safe("begin; select txid_current();");
for my $i (1 .. 3)
{
	$p4->safe_psql('postgres', "insert into t values ($i)");
	$p4->safe_psql('postgres', "checkpoint");
	$p4->safe_psql('postgres',
		"select count(*) from pg_logical_slot_get_changes('s', NULL, NULL)");
}
$p4->safe_psql('postgres', "insert into t values (100)");
$p4->safe_psql('postgres', "checkpoint");
$p4->wait_for_catchup($s4);
my $want = $p4->safe_psql('postgres',
	"select count(*) from pg_logical_slot_peek_changes('s', NULL, NULL) "
	  . "where data like '%INSERT:%'");
# slot state messages never reach output plugins; other messages still do
$p4->safe_psql('postgres',
	"select pg_logical_emit_message(false, 'mine', 'hello')");
is($p4->safe_psql('postgres',
	"select count(*) from pg_logical_slot_peek_changes('s', NULL, NULL) "
	  . "where data like '%whpg.replslot%'"),
	'0', 'slot state messages are not decoded');
is($p4->safe_psql('postgres',
	"select count(*) from pg_logical_slot_peek_changes('s', NULL, NULL) "
	  . "where data like '%mine%'"),
	'1', 'other logical messages are still decoded');
$p4->stop('immediate');
eval { $hold->quit };
$s4->promote;
$s4->poll_query_until('postgres', "select not pg_is_in_recovery()");
my @snaps = glob($s4->data_dir . '/pg_logical/snapshots/*.snap');
ok(scalar(@snaps) > 0, 'snapshot file reached the standby');
is( $s4->safe_psql(
		'postgres',
		"select count(*) from pg_logical_slot_peek_changes('s', NULL, NULL) "
		  . "where data like '%INSERT:%'"),
	$want,
	'promoted standby decodes what the primary would have');

done_testing();
