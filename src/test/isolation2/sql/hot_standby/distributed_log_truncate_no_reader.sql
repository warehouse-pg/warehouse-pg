-- A hot standby mirror advances its distributed-log horizon only through the
-- snapshots dispatched to it, and it clips every truncate record it replays
-- at that horizon (see distributed_log_truncate).  A mirror that serves no
-- queries would therefore keep every segment file the primary removes.  The
-- horizon is not allowed to lag the oldest xid still present on the segment,
-- oldestXid, which the mirror has from the checkpoints it replays: no row
-- holds an older xid, so no reader can need those mappings.
--
-- No standby query runs until the check below, so the mirror's horizon stays
-- in the segment file that is current when the test starts, or an older one.
-- Content 0 is burnt past a segment-file boundary, every database on it is
-- frozen so that its oldestXid moves past that file, a checkpoint carries
-- the new oldestXid to the mirror, and content 0 is burnt past one more
-- boundary so that the primary writes another truncate record.  Replaying
-- it must leave the mirror with no segment file older than oldestXid's.
-- The xids are burnt as in distributed_log_truncate, and the inserts include
-- a row on content 0 for the same reason: under remote_apply the primary
-- then waits for the mirror to have replayed the truncate record.

1: create table hs_dlog_nr(a int) distributed by (a);
1: insert into hs_dlog_nr select generate_series(1, 30);

-- burn content 0 past the next segment-file boundary; the primary truncates
!\retcode port=$(psql -d postgres -Atc "select port from gp_segment_configuration where content = 0 and role = 'p'"); cur=$(PGOPTIONS='-c gp_role=utility' psql -p $port -d postgres -Atc 'select txid_current()'); need=$(( 131072 - cur % 131072 + 300 )); PGOPTIONS='-c gp_role=utility' psql -p $port -d postgres -q -v ON_ERROR_STOP=1 -c "create temp table hs_dlog_burn(a int); do \$\$ begin for i in 1..$need loop begin insert into hs_dlog_burn values (i); exception when others then raise; end; end loop; end \$\$;" > /dev/null;
1: select count(*) from hs_dlog_nr;
1: insert into hs_dlog_nr values (31), (32), (34);

-- freeze every database on content 0, template0 included, and checkpoint
!\retcode psql -d postgres -qc "alter database template0 allow_connections true" || exit 1; port=$(psql -d postgres -Atc "select port from gp_segment_configuration where content = 0 and role = 'p'"); rc=0; for db in $(PGOPTIONS='-c gp_role=utility' psql -p $port -d postgres -Atc "select datname from pg_database where datallowconn"); do PGOPTIONS='-c gp_role=utility' psql -p $port -d "$db" -qc "vacuum freeze" || rc=1; done; psql -d postgres -qc "alter database template0 allow_connections false" || rc=1; exit $rc;
1: checkpoint;

-- burn past one more boundary; this truncate record is replayed after the
-- checkpoint that carries the new oldestXid
!\retcode port=$(psql -d postgres -Atc "select port from gp_segment_configuration where content = 0 and role = 'p'"); cur=$(PGOPTIONS='-c gp_role=utility' psql -p $port -d postgres -Atc 'select txid_current()'); need=$(( 131072 - cur % 131072 + 300 )); PGOPTIONS='-c gp_role=utility' psql -p $port -d postgres -q -v ON_ERROR_STOP=1 -c "create temp table hs_dlog_burn(a int); do \$\$ begin for i in 1..$need loop begin insert into hs_dlog_burn values (i); exception when others then raise; end; end loop; end \$\$;" > /dev/null;
1: select count(*) from hs_dlog_nr;
1: insert into hs_dlog_nr values (31), (32), (34);

-- oldestXid has moved into the segment file before the current one (were it
-- still behind, the check below would pass without the floor as well), and
-- that file is the oldest one the mirror keeps
!\retcode port=$(psql -d postgres -Atc "select port from gp_segment_configuration where content = 0 and role = 'p'"); oldest=$(PGOPTIONS='-c gp_role=utility' psql -p $port -d postgres -Atc 'select min(datfrozenxid::text::bigint) from pg_database'); cur=$(PGOPTIONS='-c gp_role=utility' psql -p $port -d postgres -Atc 'select txid_current() % 4294967296'); floorseg=$(printf '%04X' $(( oldest / 131072 ))); prevseg=$(printf '%04X' $(( cur / 131072 - 1 ))); mdir=$(psql -d postgres -Atc "select datadir from gp_segment_configuration where content = 0 and role = 'm'"); first=$(ls "$mdir/pg_distributedlog" | sort | head -1); echo "first=$first floor=$floorseg prev=$prevseg"; [ "$floorseg" = "$prevseg" ] && [ "$first" = "$floorseg" ];

-- a standby reader still answers correctly
-1S: select count(*) from hs_dlog_nr;
-1S: select gp_segment_id, count(*) from hs_dlog_nr group by 1 order by 1;
-1Sq:

1: drop table hs_dlog_nr;
1q:
