#!/usr/bin/env bash

# src/bin/pg_upgrade/test_gpdb.sh
#
# Test driver for upgrading a Greenplum cluster with pg_upgrade.
# The upgraded cluster will be a newly created gpdemo
# cluster created by this script.  This test assumes that all pre-upgrade 
# clusters, whether for 5 or 6, have been created as standard gpdemo clusters.
# This test is independent of the user data contents of the pre-upgrade 
# database, though of course you can run ICW into the gpdemo cluster before
# upgrading to get some coverage of object types.
#
# The test first performs a pg_dumpall, then initializes a new
# gpdemo cluster and upgrades the pre-upgrade cluster into it. After the 
# upgrade it performs another pg_dumpall, if the two dumps match then the 
# upgrade created a new identical copy of the cluster.

# Here are two example runs, one for a 6 cluster and then one for a 5 cluster:
# bash test_gpdb.sh -b /usr/local/gpdb/bin -o ~/workspace/gpdb/gpAux/gpdemo/datadirs
# bash test_gpdb.sh -b /usr/local/gpdb/bin -o ~/workspace/gpdb5/gpAux/gpdemo/datadirs
#                   -B /usr/local/gpdb5/bin
#
# Keep in mind this script is relatively fragile since it depends on specific
# paths and locations relative to the standard gpdemo cluster.
#
# It has been tested on demo clusters transitioning from (6 to 6)
# or from (5 to 6; on a private branch).

OLD_BINDIR=
OLD_DATADIR=
NEW_BINDIR=
NEW_DATADIR=

DEMOCLUSTER_OPTS=
PGUPGRADE_OPTS=

# Use a fixed \restrict key so that the before- and after-upgrade dumps are
# byte-comparable; pg_dumpall otherwise generates a random one per run.
DUMP_OPTS='--restrict-key=test'

# The normal ICW run has a gpcheckcat call, so allow this testrunner to skip
# running it in case it was just executed to save time.
gpcheckcat=1

# This is a regression test; we may want to disable it in the future but
#  still keep it around.
run_check_vacuum_worked=1

# gpdemo can create a cluster without mirrors, and if such a cluster should be
# upgraded then mirror upgrading must be turned off as it otherwise will report
# a failure.
mirrors=0

# Smoketesting pg_upgrade is done by just upgrading the QD and checking the
# resulting schema. This is *NOT* a test of whether pg_upgrade can successfully
# upgrade a cluster but a test intended to catch when objects aren't properly
# handled in pg_dump/pg_upgrade wrt Oid synchronization
smoketest=0

# For debugging purposes it can be handy to keep the temporary directory around
# after the test. If set to 1 the directory isn't removed when the testscript
# exits
retain_tempdir=0

# For performance testing, we want to skip everything other than what we need
# to upgrade to the new cluster.  This tests the nominal production use case.
# GPDB_UPGRADE_FIXME: what about the pg_upgrade precheck for upgrade?
perf_test=0

# Set when the old cluster has the objects of
# test_gpdb_pre_attribute_versions.sql, whose attribute versions and stored
# composite values are checked after the upgrade.
attribute_versions=0

# Set when the old cluster has the tables of test_gpdb_pre_blkdir.sql, whose
# block directories are checked after the upgrade.
block_directories=0

# Not all platforms have a realpath binary in PATH, most notably macOS doesn't,
# so provide an alternative implementation. Returns an absolute path in the
# variable reference passed as the first parameter.  Code inspired by:
# http://stackoverflow.com/questions/3572030/bash-script-absolute-path-with-osx
realpath()
{
	local __ret=$1
	local path

	if [[ $2 = /* ]]; then
		path="$2"
	else
		path="$PWD/${2#./}"
	fi

	eval $__ret="'$path'"
}

restore_cluster()
{
	local status=$?

	pushd $base_dir
	# Reset the pg_control files from the old cluster which were renamed
	# .old by pg_upgrade to avoid booting up an upgraded cluster.
	find ${OLD_DATADIR} -type f -name 'pg_control.old' |
	while read control_file; do
		mv "${control_file}" "${control_file%.old}"
	done

	# Remove the copied lalshell unless we're running in the gpdemo
	# directory where it's version controlled
	if ! git ls-files lalshell --error-unmatch >/dev/null 2>&1; then
		rm -f lalshell
	fi

	# Remove the temporary cluster, and associated files. Keep things around if
	# there was a failure, or if -r is passed.
	if (( ! $retain_tempdir && ! $status )) ; then
		# If we are asked to blow away the temp root, echo any potential error
		# files to the output channel to aid debugging
		find ${temp_root} -type f -name "*.txt" | grep -v share |
		while read error_file; do
			cat ${error_file}
		done
		# Remove configuration files created by setting up the new cluster
		rm -f "clusterConfigPostgresAddonsFile"
		rm -f "clusterConfigFile"
		rm -f "gpdemo-env.sh"
		rm -f "hostfile"
		# Remove temporary cluster
		rm -rf "$temp_root"
	fi
}

# Test for a nasty regression -- if VACUUM FREEZE doesn't work correctly during
# upgrade, things fail later in mysterious ways. As a litmus test, check to make
# sure that catalog tables have been frozen. (We use gp_segment_configuration
# because the upgrade shouldn't have touched it after the freeze.)
check_vacuum_worked()
{
	local datadir=$1

	if (( !$run_check_vacuum_worked )) ; then
        return 0;
    fi

	# GPDB_UPGRADE_FIXME: This test doesn't work in 9.4 anymore, because
	# freezing no longer resets 'xmin', it just sets a new flag in the
	# tuple header to indicate that the row is frozen. See upstream commit
	# 37484ad2aa. Need to find a new way to verify this.
	return 0;

	echo "Verifying VACUUM FREEZE using gp_segment_configuration xmins..."

	# Start the instance using the same pg_ctl invocation used by pg_upgrade.
	"${NEW_BINDIR}/pg_ctl" -w -l /dev/null -D "${datadir}" \
		-o "-p 18432 --xid_warn_limit=10000000 -b" \
		start

	# Query for the xmin ages.
	local xmin_ages=$( \
		PGOPTIONS='-c gp_role=utility' \
		"${NEW_BINDIR}/psql" -c 'SELECT age(xmin) FROM pg_catalog.gp_segment_configuration GROUP BY age(xmin);' \
			 -p 18432 -t -A template1 \
	)

	# Stop the instance.
	"${NEW_BINDIR}/pg_ctl" -l /dev/null -D "${datadir}" stop

	# Check to make sure all the xmins are frozen (maximum age).
	while read age; do
		if [ "$age" -ne "2147483647" ]; then
			echo "ERROR: gp_segment_configuration has an entry of age $age"
			return 1
		fi
	done <<< "$xmin_ages"

	return 0
}

upgrade_qd()
{
	mkdir -p $1

	# Run pg_upgrade
	pushd $1
	time ${NEW_BINDIR}/pg_upgrade --mode=dispatcher --progress --old-bindir=${OLD_BINDIR} --old-datadir=$2 --new-bindir=${NEW_BINDIR} --new-datadir=$3 ${PGUPGRADE_OPTS}
	if (( $? )) ; then
		echo "ERROR: Failure encountered in upgrading qd node"
		exit 1
	fi
	popd

	if ! check_vacuum_worked "$3"; then
		echo "ERROR: VACUUM FREEZE appears to have failed during QD upgrade"
		exit 1
	fi

	# Remember where we were when we upgraded the QD node. pg_upgrade generates
	# some files there that we need to copy to QE nodes.
	qddir=$1
}

upgrade_segment()
{
	mkdir -p $1

	# Run pg_upgrade
	pushd $1
	time ${NEW_BINDIR}/pg_upgrade --mode=segment --old-bindir=${OLD_BINDIR} --old-datadir=$2 --new-bindir=${NEW_BINDIR} --new-datadir=$3 ${PGUPGRADE_OPTS}
	if (( $? )) ; then
		echo "ERROR: Failure encountered in upgrading node"
		exit 1
	fi
	popd

	# GPDB_UPGRADE_FIXME: run check_vacuum_worked on each segment, too, once we have a good
	# candidate catalog table (gp_segment_configuration doesn't exist on
	# segments).
}

usage()
{
	local appname=`basename $0`
	echo "usage: $appname -o <dir> -b <dir> [options]"
	echo " -o <dir>     old cluster data directory"
	echo " -b <dir>     new cluster executable directory"
	echo " -B <dir>     old cluster executable directory (defaults to new binaries)"
	echo " -s           Run smoketest only"
	echo " -C           Skip gpcheckcat test"
	echo " -m           Upgrade mirrors"
	echo " -r           Retain temporary installation after test, even on success"
	echo " -p           pg_upgrade performance checking only"
	exit 0
}

# Ensures that each segment in the system has a unique DB system ID.
check_distinct_system_ids()
{
	local datadirs[0]="${NEW_DATADIR}/qddir/demoDataDir-1/"

	for i in 1 2 3; do
		j=$(($i-1))
		datadirs[$i]="${NEW_DATADIR}/dbfast$i/demoDataDir$j/"
	done

	local idfile="$temp_root/sysids"
	for datadir in "${datadirs[@]}"; do
		"${NEW_BINDIR}/pg_controldata" "$datadir" | grep 'Database system identifier'
	done > "$idfile"

	if [ "$(sort -u "$idfile" | wc -l)" -ne "4" ]; then
		echo 'ERROR: segment identifiers are not all unique:'
		cat "$idfile"
		exit 1
	fi
}

# The old cluster can run test_gpdb_pre_attribute_versions.sql if its
# regression database has the helper functions of the regress library, which
# only a build with attribute versioning creates.
has_attribute_versions()
{
	local nfuncs=$(${OLD_BINDIR}/psql -X -At -c "SELECT count(*) FROM pg_proc WHERE proname IN ('make_tuple_unversioned', 'clear_attribute_versions')" regression 2>/dev/null)

	[ "$nfuncs" = "2" ]
}

# Queries the upgraded cluster for the attribute version checks. The cluster
# has to be running; $1 is the PGOPTIONS to connect with.
collect_attribute_versions()
{
	PGOPTIONS="$1" ${NEW_BINDIR}/psql -X -At -f test_gpdb_attribute_versions.sql regression > "$temp_root/attver2.out"

	# Versions assigned after the upgrade have to exceed all restored ones.
	PGOPTIONS="$1" ${NEW_BINDIR}/psql -X -At regression > "$temp_root/attver_precede.out" <<-EOF
		SELECT max(substr(o, length('pg_attver=') + 1)::numeric) <
		       pg_current_wal_insert_lsn() - '0/0'::pg_lsn
		FROM pg_attribute a, unnest(a.attoptions) o
		WHERE a.attrelid >= 16384 AND o LIKE 'pg_attver=%';
	EOF

	# The scripts are read from stdin: with -f, psql prefixes every message
	# with the script's name and the line number.
	PGOPTIONS="$1" ${NEW_BINDIR}/psql -X -a regression < test_gpdb_post_attribute_versions_coordinator.sql > "$temp_root/attver_post_coordinator.out" 2>&1

	# Reading the stored values needs the segments.
	if (( ! $smoketest )); then
		${NEW_BINDIR}/psql -X -a regression < test_gpdb_post_attribute_versions.sql > "$temp_root/attver_post.out" 2>&1
	fi
}

# The old cluster can run test_gpdb_pre_blkdir.sql if its version has the
# blockdirectory storage option.
has_blockdirectory_option()
{
	${OLD_BINDIR}/psql -X -q -v ON_ERROR_STOP=1 -c "CREATE TEMP TABLE blockdirectory_probe (a int) WITH (appendonly=true, blockdirectory=true) DISTRIBUTED BY (a)" postgres >/dev/null 2>&1
}

# Writes the output of test_gpdb_blkdir.sql, run against the cluster of the
# environment, to the file given.
record_block_directories()
{
	${NEW_BINDIR}/psql -X -q -At -v ON_ERROR_STOP=1 -f "${base_dir}/test_gpdb_blkdir.sql" postgres > "$1"
}

# Compares what was recorded after the upgrade for the tables of
# test_gpdb_pre_blkdir.sql with the state before it.
check_block_directories()
{
	if ! diff -u "$temp_root/blkdir1.out" "$temp_root/blkdir2.out"; then
		echo "Error: block directories before and after the upgrade differ"
		exit 1
	fi

	echo "Block directories preserved: $(grep -c 'block directory' "$temp_root/blkdir2.out")"
}

# Compares what collect_attribute_versions() gathered with the state before
# the upgrade and with the expected output.
check_attribute_versions()
{
	if ! diff "$temp_root/attver1.out" "$temp_root/attver2.out" > "$temp_root/attver.diffs"; then
		head -50 "$temp_root/attver.diffs"
		echo "Error: attribute versions before and after the upgrade differ"
		exit 1
	fi

	if [ "$(cat "$temp_root/attver_precede.out")" != "t" ]; then
		echo "Error: restored attribute versions do not precede new versions"
		exit 1
	fi

	if ! diff -u test_gpdb_post_attribute_versions_coordinator.out "$temp_root/attver_post_coordinator.out"; then
		echo "Error: unexpected state of the attribute version test objects after the upgrade"
		exit 1
	fi

	if (( ! $smoketest )); then
		if ! diff -u test_gpdb_post_attribute_versions.out "$temp_root/attver_post.out"; then
			echo "Error: composite values read differently after the upgrade"
			exit 1
		fi
	fi

	echo "Attribute versions preserved: $(wc -l < "$temp_root/attver2.out") attributes"
}

# Diffs the dump1.sql and dump2.sql files in the $temp_root, and exits
# accordingly (exit code 1 if they differ, 0 otherwise).
diff_and_exit() {
	local args=
	local pgopts=

	if (( $smoketest )) ; then
		# After a smoke test, we only have the master available to query.
		args='-m'
		pgopts='-c gp_role=utility'
	fi

	# Start the new cluster, dump it and stop it again when done. We need to bump
	# the exports to the new cluster for starting it but reset back to the old
	# when done. Set the same variables as gpdemo-env.sh exports. Since creation
	# of that file can collide between the gpdemo clusters, perform it manually
	export PGPORT=17432
	export COORDINATOR_DATA_DIRECTORY="${NEW_DATADIR}/qddir/demoDataDir-1"
	${NEW_BINDIR}/gpstart -a ${args}

	echo -n 'Dumping database schema after upgrade... '
	if ! PGOPTIONS="${pgopts}" ${NEW_BINDIR}/pg_dumpall ${DUMP_OPTS} -f "$temp_root/dump2.sql"; then
		echo "ERROR: pg_dumpall failed after the upgrade"
		exit 1
	fi
	echo done

	if (( $attribute_versions )) ; then
		collect_attribute_versions "${pgopts}"
	fi

	if (( $block_directories )) ; then
		if ! record_block_directories "$temp_root/blkdir2.out" ; then
			echo "ERROR: unable to read the block directories of the upgraded cluster"
			${NEW_BINDIR}/gpstop -a ${args}
			exit 1
		fi

		# Writes to the upgraded cluster, so it goes after the dump and the
		# recording above.
		if ! ${NEW_BINDIR}/psql -X -q -v ON_ERROR_STOP=1 -f "${base_dir}/test_gpdb_post_blkdir.sql" postgres ; then
			echo "Error: rows from before the upgrade are missing from an index created after it"
			${NEW_BINDIR}/gpstop -a ${args}
			exit 1
		fi
	fi

	${NEW_BINDIR}/gpstop -a ${args}
	COORDINATOR_DATA_DIRECTORY=""; unset COORDINATOR_DATA_DIRECTORY
	PGPORT=""; unset PGPORT
	
	# Since we've used the same pg_dumpall binary to create both dumps, whitespace
	# shouldn't be a cause of difference in the files but it is. Partitioning info
	# is generated via backend functionality in the cluster being dumped, and not
	# in pg_dump, so whitespace changes can trip up the diff.
	# GPDB_UPGRADE_FIXME: Maybe we should not use '-w' in the future since it is too aggressive.
	if ! diff -w "$temp_root/dump1.sql" "$temp_root/dump2.sql" >/dev/null; then
		# To aid debugging in pipelines, print the diff to stdout. Ignore
		# whitespace, as above, to avoid misdirecting the troubleshooter.
		diff -wdu "$temp_root/dump1.sql" "$temp_root/dump2.sql" | tee regression.diffs
		echo "Error: before and after dumps differ"
		exit 1
	fi

	# Final sanity checks.
	if (( $attribute_versions )) ; then
		check_attribute_versions
	fi

	if (( $block_directories )) ; then
		check_block_directories
	fi

	if (( ! $smoketest )); then
		check_distinct_system_ids
	fi

	rm -f regression.diffs
	echo "Passed"
	exit 0
}

print_delta_seconds()
{
	local start_seconds=$1
	local context_string=$2
	local end_seconds=`date +%s`
	local delta_seconds=`expr $end_seconds - $start_seconds`

	echo "$context_string: $delta_seconds"
}

main() {

	########################## START: script setup

	local temp_root=`pwd`/tmp_check
	local base_dir=`pwd`
	
	while getopts ":o:b:B:sCkKmrp" opt; do
		case ${opt} in
			o )
				realpath OLD_DATADIR "${OPTARG}"
				;;
			b )
				realpath NEW_BINDIR "${OPTARG}"
				;;
			B )
				realpath OLD_BINDIR "${OPTARG}"
				;;
			s )
				smoketest=1
				DUMP_OPTS+=' --schema-only'
				;;
			C )
				gpcheckcat=0
				;;
			m )
				mirrors=1
				;;
			r )
				retain_tempdir=1
				PGUPGRADE_OPTS+=' --retain '
				;;
			p )
				perf_test=1
				gpcheckcat=0
				run_check_vacuum_worked=0
				;;
			* )
				usage
				;;
		esac
	done
	
	OLD_BINDIR=${OLD_BINDIR:-$NEW_BINDIR}
	NEW_DATADIR="${temp_root}/datadirs"
	
	if [ -z "${OLD_DATADIR}" ] || [ -z "${NEW_BINDIR}" ]; then
		usage
	fi
	
	rm -rf "$temp_root"
	mkdir -p "$temp_root"
	if [ ! -d "$temp_root" ]; then
		echo "ERROR: unable to create workdir: $temp_root"
		exit 1
	fi
	
	trap restore_cluster EXIT
	
	########################## END: script setup
	
	########################## START: OLD cluster checks
	
	. ${OLD_BINDIR}/../greenplum_path.sh

	# The cluster should be running by now, but in case it isn't, issue a restart.
	# Since we expect the testcluster to be a stock standard gpdemo, we test for
	# the presence of it. Worst case we powercycle once for no reason, but it's
	# better than failing due to not having a cluster to work with.
	if [ -f "/tmp/.s.PGSQL.${PGPORT}.lock" ]; then
		ps aux | grep  `head -1 /tmp/.s.PGSQL.${PGPORT}.lock` | grep -q postgres
		if (( $? )) ; then
			${OLD_BINDIR}/gpstart -a
		fi
	else
		${OLD_BINDIR}/gpstart -a
	fi
	
	# Run any pre-upgrade tasks to prep the cluster
	if [ -f "test_gpdb_pre.sql" ]; then
		if ! ${OLD_BINDIR}/psql -f test_gpdb_pre.sql -v ON_ERROR_STOP=1 postgres; then
			echo "ERROR: unable to execute pre-upgrade cleanup"
			exit 1
		fi
	fi

	# Create composite values with attribute versions of all kinds, and
	# remember the versions of every relation with a row type, to verify
	# that the upgrade preserves them. A plain dump does not contain them.
	if (( !$perf_test )) ; then
		if has_attribute_versions; then
			attribute_versions=1
			if ! ${OLD_BINDIR}/psql -X -q -f test_gpdb_pre_attribute_versions.sql -v ON_ERROR_STOP=1 regression >/dev/null; then
				echo "ERROR: unable to create the attribute version test objects"
				exit 1
			fi
			${OLD_BINDIR}/psql -X -At -f test_gpdb_attribute_versions.sql regression > "$temp_root/attver1.out"
		else
			echo "Skipping the attribute version checks: the regression database of the old cluster lacks the helper functions"
		fi
	fi
	
	# Create append-optimized tables whose block directories have to survive
	# the upgrade, with and without an index. Reading a block directory on
	# every segment needs more than the coordinator a smoke test upgrades.
	if (( !$perf_test && !$smoketest )) ; then
		if has_blockdirectory_option; then
			block_directories=1
			if ! ${OLD_BINDIR}/psql -X -q -f test_gpdb_pre_blkdir.sql -v ON_ERROR_STOP=1 postgres; then
				echo "ERROR: unable to create the block directory test tables"
				exit 1
			fi
		else
			echo "Skipping the block directory checks: the old cluster lacks the blockdirectory storage option"
		fi
	fi

	# Ensure that the catalog is sane before attempting an upgrade. While there is
	# (limited) catalog checking inside pg_upgrade, it won't catch all issues, and
	# upgrading a faulty catalog won't work.
	if (( $gpcheckcat )) ; then
		${OLD_BINDIR}/gpcheckcat
		if (( $? )) ; then
			echo "ERROR: gpcheckcat reported catalog issues, fix before upgrading"
			exit 1
		fi
	fi
	
	# yes, use pg_dumpall from NEW_BINDIR
	if (( !$perf_test )) ; then
		echo -n 'Dumping database schema before upgrade... '
		if ! ${NEW_BINDIR}/pg_dumpall ${DUMP_OPTS} -f "$temp_root/dump1.sql"; then
			echo "ERROR: pg_dumpall failed before the upgrade"
			exit 1
		fi
		echo done
	fi

	if (( $block_directories )) ; then
		if ! record_block_directories "$temp_root/blkdir1.out" ; then
			echo "ERROR: unable to read the block directories of the old cluster"
			exit 1
		fi
	fi
	
	${OLD_BINDIR}/gpstop -a
	
	COORDINATOR_DATA_DIRECTORY=""; unset COORDINATOR_DATA_DIRECTORY
	PGPORT=""; unset PGPORT
	
	########################## END: OLD cluster checks
	
	########################## START: NEW cluster creation
	
	echo "Switching to gpdb-6 env..."
	. ${NEW_BINDIR}/../greenplum_path.sh
	
	# Create a new gpdemo cluster in the NEW_DATADIR. Using the new datadir for the
	# path to demo_cluster.sh is a bit of a hack, but since this test relies on
	# using a demo cluster anyway, this is acceptable.
	export DEMO_PORT_BASE=17432
	export NUM_PRIMARY_MIRROR_PAIRS=3
	export COORDINATOR_DATADIR=${temp_root}
	cp ${OLD_DATADIR}/../lalshell .
	
	LANG=en_US.utf8 BLDWRAP_POSTGRES_CONF_ADDONS=fsync=off ${temp_root}/../../../../gpAux/gpdemo/demo_cluster.sh ${DEMOCLUSTER_OPTS}

	export COORDINATOR_DATA_DIRECTORY="${NEW_DATADIR}/qddir/demoDataDir-1"
	export PGPORT=17432
	
	${NEW_BINDIR}/gpstop -a
	
	COORDINATOR_DATA_DIRECTORY=""; unset COORDINATOR_DATA_DIRECTORY
	PGPORT=""; unset PGPORT
	PGOPTIONS=""; unset PGOPTIONS

	########################## END: NEW cluster creation	
	
	########################## START: The actual upgrade process
	
	local epoch_for_perf_start=`date +%s`
	
	# Start by upgrading the master
	upgrade_qd "${temp_root}/upgrade/qd" "${OLD_DATADIR}/qddir/demoDataDir-1/" "${NEW_DATADIR}/qddir/demoDataDir-1/"
	print_delta_seconds $epoch_for_perf_start 'number_of_seconds_for_upgrade_qd'
	
	# If this is a minimal smoketest to ensure that we are handling all objects
	# properly, then check that the upgraded schema is identical and exit.
	if (( $smoketest )) ; then
		diff_and_exit
	fi
	
	# Upgrade all the segments and mirrors. In a production setup the segments
	# would be upgraded first and then the mirrors once the segments are verified.
	# In this scenario we can cut corners since we don't have any important data
	# in the test cluster and we only concern ourselves with 100% success rate.
	for i in 1 2 3
	do
		j=$(($i-1))
		k=$(($i+1))
	
		# Replace the QE datadir with a copy of the QD datadir, in order to
		# bootstrap the QE upgrade so that we don't need to dump/restore
		mv "${NEW_DATADIR}/dbfast$i/demoDataDir$j/" "${NEW_DATADIR}/dbfast$i/demoDataDir$j.old/"
		cp -rp "${NEW_DATADIR}/qddir/demoDataDir-1/" "${NEW_DATADIR}/dbfast$i/demoDataDir$j/"
		# Retain the segment configuration
		cp "${NEW_DATADIR}/dbfast$i/demoDataDir$j.old/postgresql.conf" "${NEW_DATADIR}/dbfast$i/demoDataDir$j/postgresql.conf"
		cp "${NEW_DATADIR}/dbfast$i/demoDataDir$j.old/pg_hba.conf" "${NEW_DATADIR}/dbfast$i/demoDataDir$j/pg_hba.conf"
		cp "${NEW_DATADIR}/dbfast$i/demoDataDir$j.old/postmaster.opts" "${NEW_DATADIR}/dbfast$i/demoDataDir$j/postmaster.opts"
		cp "${NEW_DATADIR}/dbfast$i/demoDataDir$j.old/postgresql.auto.conf" "${NEW_DATADIR}/dbfast$i/demoDataDir$j/postgresql.auto.conf"
		cp "${NEW_DATADIR}/dbfast$i/demoDataDir$j.old/internal.auto.conf" "${NEW_DATADIR}/dbfast$i/demoDataDir$j/internal.auto.conf"
		# Remove QD only files
		rm -f "${NEW_DATADIR}/dbfast$i/demoDataDir$j/gpssh.conf"
		# Upgrade the segment data files without dump/restore of the schema
	
		local epoch_for_perf_QEstart=`date +%s`
		upgrade_segment "${temp_root}/upgrade/dbfast$i" "${OLD_DATADIR}/dbfast$i/demoDataDir$j/" "${NEW_DATADIR}/dbfast$i/demoDataDir$j/"
		print_delta_seconds $epoch_for_perf_QEstart 'number_of_seconds_for_upgrade_qe'
	
		if (( $mirrors )) ; then
			epoch_for_perf_QEMstart=`date +%s`
			upgrade_segment "${temp_root}/upgrade/dbfast_mirror$i" "${OLD_DATADIR}/dbfast_mirror$i/demoDataDir$j/" "${NEW_DATADIR}/dbfast_mirror$i/demoDataDir$j/"
			print_delta_seconds $epoch_for_perf_QEMstart 'number_of_seconds_for_upgrade_qdm'
		fi
	done
	
	print_delta_seconds $epoch_for_perf_start 'number_of_seconds_for_upgrade'
	
	. ${NEW_BINDIR}/../greenplum_path.sh
	
	if (( !$perf_test )) ; then
		diff_and_exit
	fi

	########################## END: The actual upgrade process
}

main "$@"
