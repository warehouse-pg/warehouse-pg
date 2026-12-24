/*-------------------------------------------------------------------------
 *
 * cdbfts.c
 *	  Provides fault tolerance service routines for mpp.
 *
 * Portions Copyright (c) 2003-2008, Greenplum inc
 * Portions Copyright (c) 2012-Present VMware, Inc. or its affiliates.
 *
 *
 * IDENTIFICATION
 *	    src/backend/cdb/cdbfts.c
 *
 *-------------------------------------------------------------------------
 */

#include "postgres.h"

#include <signal.h>

#include "miscadmin.h"
#include "libpq-fe.h"
#include "libpq-int.h"
#include "utils/memutils.h"
#include "cdb/cdbvars.h"
#include "cdb/cdbconn.h"
#include "cdb/cdbutil.h"
#include "cdb/cdbdisp_query.h"
#include "access/xact.h"
#include "cdb/cdbfts.h"
#include "cdb/cdbtm.h"
#include "libpq/libpq-be.h"
#include "commands/dbcommands.h"
#include "storage/pmsignal.h"
#include "storage/proc.h"

#include "executor/spi.h"

#include "postmaster/fts.h"

#include "utils/fmgroids.h"
#include "catalog/pg_authid.h"

/* segment id for the master */
#define COORDINATOR_SEGMENT_ID -1

volatile FtsProbeInfo *ftsProbeInfo = NULL;	/* Probe process updates this structure */

extern volatile pid_t *shmFtsProbePID;

/*
 * get fts share memory size
 */
int
FtsShmemSize(void)
{
	return MAXALIGN(sizeof(FtsControlBlock));
}

void
FtsShmemInit(void)
{
	bool		found;
	FtsControlBlock *shared;

	shared = (FtsControlBlock *) ShmemInitStruct("Fault Tolerance manager", sizeof(FtsControlBlock), &found);
	if (!shared)
		elog(FATAL, "FTS: could not initialize fault tolerance manager share memory");

	/* Initialize shared memory area */
	ftsProbeInfo = &shared->fts_probe_info;
	shmFtsProbePID = &shared->fts_probe_pid;
	*shmFtsProbePID = 0;

	if (!IsUnderPostmaster)
		shared->fts_probe_info.status_version = 0;
}

/*
 * Has the FTS probe process exited while this backend is asked to exit?
 *
 * A fast shutdown stops both.  The probe process then leaves its pid
 * published and the postmaster starts no other, so no probe completes any
 * more and no failed segment is replaced by its mirror.  This matters to a
 * backend that cannot act on the request to exit yet: one that holds off
 * interrupts, or that finishes a prepared transaction.
 */
bool
FtsProberGoneForShutdown(void)
{
	pid_t		pid = FtsProbePID();

	return ProcDiePending && pid != 0 && kill(pid, 0) != 0 && errno == ESRCH;
}

/*
 * FtsNotifyProber() gives up for this reason.
 */
static bool
FtsNotifyProberShutdown(void)
{
	if (!FtsProberGoneForShutdown())
		return false;

	ereport(LOG,
			(errmsg("not waiting for the FTS probe: the probe process exited and this backend is asked to exit")));
	return true;
}

/*
 * see src/backend/fts/README
 *
 * Returns without a completed probe when the server shuts down and the
 * caller could not exit yet, see FtsProberGoneForShutdown().
 */
void
FtsNotifyProber(void)
{
	Assert(Gp_role == GP_ROLE_DISPATCH);
	int32			initial_started;
	int32			started;
	int32			done;

	/* Ignore if we don't have a FTS probe process, like a standby QD in a mirrored cluster. */
	if (FtsProbePID() == 0)
		return;

	if (am_ftsprobe)
		return;

	SpinLockAcquire(&ftsProbeInfo->lock);
	initial_started = ftsProbeInfo->start_count;
	SpinLockRelease(&ftsProbeInfo->lock);

	SendPostmasterSignal(PMSIGNAL_WAKEN_FTS);

	SIMPLE_FAULT_INJECTOR("ftsNotify_before");

	/* Wait for a new fts probe to start. */
	for (;;)
	{
		SpinLockAcquire(&ftsProbeInfo->lock);
		started = ftsProbeInfo->start_count;
		SpinLockRelease(&ftsProbeInfo->lock);

		if (started != initial_started)
			break;

		CHECK_FOR_INTERRUPTS();
		if (FtsNotifyProberShutdown())
			return;
		pg_usleep(50000);
	}

	/* Wait until current probe in progress is completed */
	for (;;)
	{
		SpinLockAcquire(&ftsProbeInfo->lock);
		done = ftsProbeInfo->done_count;
		SpinLockRelease(&ftsProbeInfo->lock);

		if (done - started >= 0)
			break;

		CHECK_FOR_INTERRUPTS();
		if (FtsNotifyProberShutdown())
			return;
		pg_usleep(50000);
	}

}

/*
 * Test-Connection: This is called from the threaded context inside the
 * dispatcher: ONLY CALL THREADSAFE FUNCTIONS -- elog() is NOT threadsafe.
 */
bool
FtsIsSegmentDown(CdbComponentDatabaseInfo *dBInfo)
{
	/* coordinator is always reported as alive */
	if (dBInfo->config->segindex == COORDINATOR_SEGMENT_ID)
		return false;

	/*
	 * Rows of a topology-built component table carry the file's dbids,
	 * while ftsProbeInfo->status[] is keyed by catalog dbids — indexing
	 * the array with a file dbid would read some other segment's slot.
	 * Since topology tables can only be built on a hot-standby dispatcher
	 * (applyDispatchTopology refuses elsewhere), this branch is normally
	 * inert: no FTS probe runs in recovery, and after a promotion FTS
	 * stays dormant for as long as the GUC is set
	 * (dispatch_topology_bgworker_gated), so the array stays zeroed.  Its
	 * remaining purpose is the window after the GUC is cleared: a session's
	 * existing topology table outliving the reload, until its next
	 * transaction start rebuilds it, while the woken FTS begins filling the
	 * array under catalog dbids.  Threadsafe: reads only memory owned by
	 * the component table.
	 */
	if (dBInfo->cdbs != NULL &&
		dBInfo->cdbs->topology_signature != NULL &&
		dBInfo->cdbs->topology_signature[0] != '\0')
		return false;

	return FTS_STATUS_IS_DOWN(ftsProbeInfo->status[dBInfo->config->dbid]);
}

/*
 * Check if any segment DB is down.
 *
 * returns true if any segment DB is down.
 */
bool
FtsTestSegmentDBIsDown(SegmentDatabaseDescriptor **segdbDesc, int size)
{
	int			i = 0;

	for (i = 0; i < size; i++)
	{
		CdbComponentDatabaseInfo *segInfo = segdbDesc[i]->segment_database_info;

		elog(DEBUG2, "FtsTestSegmentDBIsDown: looking for real fault on segment dbid %d", (int) segInfo->config->dbid);

		if (FtsIsSegmentDown(segInfo))
		{
			ereport(WARNING, (errmsg_internal("FTS: found fault with segment dbid %d. "
										  "Reconfiguration is in progress", (int) segInfo->config->dbid)));
			return true;
		}
	}

	return false;
}

uint8
getFtsVersion(void)
{
	return ftsProbeInfo->status_version;
}
