/*-------------------------------------------------------------------------
 * slot_xlog.h
 *	  WAL records that carry logical replication slot state to physical
 *	  standbys (WHPG mirrors), so a promoted mirror still has the slot.
 *
 * src/include/replication/slot_xlog.h
 *-------------------------------------------------------------------------
 */
#ifndef SLOT_XLOG_H
#define SLOT_XLOG_H

#include "access/xlogdefs.h"
#include "access/xlogreader.h"
#include "lib/stringinfo.h"

#define XLOG_REPLSLOT_UPSERT	0x00
#define XLOG_REPLSLOT_DROP		0x10
#define XLOG_REPLSLOT_SET		0x20

/* Mirrors ReplicationSlotPersistentData, kept frontend-safe for pg_waldump */
typedef struct xl_replslot_upsert
{
	NameData	name;
	Oid			database;
	int			persistency;
	TransactionId xmin;
	TransactionId catalog_xmin;
	XLogRecPtr	restart_lsn;
	XLogRecPtr	invalidated_at;
	XLogRecPtr	confirmed_flush;
	NameData	plugin;
} xl_replslot_upsert;

typedef struct xl_replslot_drop
{
	NameData	name;
} xl_replslot_drop;

/*
 * The names of all persistent logical slots, logged after a full re-log.
 * A standby drops slots it holds that are not listed and that no record
 * has mentioned since it started (stale copies from before a rejoin).
 */
typedef struct xl_replslot_set
{
	int			nslots;
	NameData	names[FLEXIBLE_ARRAY_MEMBER];
} xl_replslot_set;

#define SizeOfReplSlotSet(n) (offsetof(xl_replslot_set, names) + (n) * sizeof(NameData))

extern void replslot_redo(XLogReaderState *record);
extern void replslot_desc(StringInfo buf, XLogReaderState *record);
extern const char *replslot_identify(uint8 info);

#endif							/* SLOT_XLOG_H */
