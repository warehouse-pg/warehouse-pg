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

		Size		extra = XLogRecGetDataLen(record) - sizeof(xl_replslot_upsert);

		appendStringInfo(buf, "slot %s: restart_lsn %X/%X, confirmed_flush %X/%X, catalog_xmin %u",
						 NameStr(xlrec->name),
						 (uint32) (xlrec->restart_lsn >> 32), (uint32) xlrec->restart_lsn,
						 (uint32) (xlrec->confirmed_flush >> 32), (uint32) xlrec->confirmed_flush,
						 xlrec->catalog_xmin);
		if (extra > 0)
			appendStringInfo(buf, ", snapshot %zu bytes", extra);
	}
	else if (info == XLOG_REPLSLOT_DROP)
	{
		xl_replslot_drop *xlrec = (xl_replslot_drop *) rec;

		appendStringInfo(buf, "drop slot %s", NameStr(xlrec->name));
	}
	else if (info == XLOG_REPLSLOT_SET)
	{
		xl_replslot_set *xlrec = (xl_replslot_set *) rec;

		appendStringInfo(buf, "slot set: %d slots", xlrec->nslots);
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
		case XLOG_REPLSLOT_SET:
			return "REPLSLOT_SET";
	}
	return NULL;
}
