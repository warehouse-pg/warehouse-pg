/*-------------------------------------------------------------------------
 *
 * replslotdesc.c
 *	  rmgr descriptor routines for replication/slot.c slot state records
 *
 * IDENTIFICATION
 *	  src/backend/access/rmgrdesc/replslotdesc.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "replication/slot_xlog.h"

void
replslot_desc(StringInfo buf, XLogReaderState *record)
{
	char	   *rec = XLogRecGetData(record);
	uint8		info = XLogRecGetInfo(record) & ~XLR_INFO_MASK;

	if (info == XLOG_REPLSLOT_UPSERT)
	{
		xl_replslot_upsert *xlrec = (xl_replslot_upsert *) rec;

		appendStringInfo(buf, "slot %s: restart_lsn %X/%X, confirmed_flush %X/%X, catalog_xmin %u",
						 NameStr(xlrec->name),
						 (uint32) (xlrec->restart_lsn >> 32), (uint32) xlrec->restart_lsn,
						 (uint32) (xlrec->confirmed_flush >> 32), (uint32) xlrec->confirmed_flush,
						 xlrec->catalog_xmin);
	}
	else if (info == XLOG_REPLSLOT_DROP)
	{
		xl_replslot_drop *xlrec = (xl_replslot_drop *) rec;

		appendStringInfo(buf, "drop slot %s", NameStr(xlrec->name));
	}
}

const char *
replslot_identify(uint8 info)
{
	switch (info & ~XLR_INFO_MASK)
	{
		case XLOG_REPLSLOT_UPSERT:
			return "REPLSLOT_UPSERT";
		case XLOG_REPLSLOT_DROP:
			return "REPLSLOT_DROP";
	}
	return NULL;
}
