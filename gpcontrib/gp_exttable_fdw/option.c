/*-------------------------------------------------------------------------
 *
 * option.c
 *		  FDW option handling for gp_exttable_fdw
 *
 * Portions Copyright (c) 2007-2008, Greenplum inc
 * Portions Copyright (c) 2012-Present VMware, Inc. or its affiliates.
 *
 * IDENTIFICATION
 *		  gpcontrib/gp_exttable_fdw/option.c
 *
 *-------------------------------------------------------------------------
 */
#include "postgres.h"

#include "cdb/cdbvars.h"
#include "utils/uri.h"
#include "utils/syscache.h"
#include "access/reloptions.h"
#include "catalog/pg_authid.h"
#include "catalog/pg_foreign_server.h"
#include "catalog/pg_foreign_table.h"
#include "catalog/pg_user_mapping.h"
#include "commands/defrem.h"
#include "access/external.h"
#include "catalog/pg_extprotocol.h"
#include "mb/pg_wchar.h"
/*
 * Describes the valid options for objects that this wrapper uses.
 */
typedef struct GpExttableFdwMustOption
{
	const char	*keyword;
	Oid		optcontext;		/* OID of catalog in which option may appear */
} GpExttableFdwMustOption;

/*
 * Valid options for gp_exttable_fdw.
 */
static const GpExttableFdwMustOption gp_exttable_fdw_must_options[] = {
	{"location_uris", ForeignTableRelationId},
	{"command", ForeignTableRelationId},
	{"format", ForeignTableRelationId},
	{NULL, InvalidOid}
};

/*
 * Helper functions
 */
static bool is_must_option(const char *keyword, Oid context);
static void is_valid_locationuris(List *location_list, bool is_writable);
static void is_valid_locationuri(Uri *uri, bool is_writable);
static void is_valid_locationuris_protocol(List *location_list);
static void is_valid_rejectlimit(const char *reject_limit_type, const int32 reject_limit);

/*
 * Validate the generic options given to a FOREIGN DATA WRAPPER, SERVER,
 * USER MAPPING or FOREIGN TABLE that uses gp_exttable_fdw.
 *
 * Raise an ERROR if the option or its value is considered invalid.
 */
PG_FUNCTION_INFO_V1(gp_exttable_permission_check);

/* FDW validator for external tables */
Datum
gp_exttable_permission_check(PG_FUNCTION_ARGS)
{
	List		*options_list = untransformRelOptions(PG_GETARG_DATUM(0));
	Oid			catalog = PG_GETARG_OID(1);
	ListCell	*cell;
	bool		is_writable = false;
	bool		is_superuser = superuser();
	List		*location_list = NIL;
	/* default reject_limit_type is rows */
	char		*reject_limit_type = "rows";
	int			reject_limit = -1;
	bool		format_found = false;
	bool		locationuris_found = false;
	bool		command_found = false;
	bool		rejectlimit_found = false;

	/*
	 * Check that only options supported by gp_exttable_fdw, and allowed for the
	 * current object type, are given.
	 */
	foreach(cell, options_list)
	{
		DefElem *def = (DefElem *)lfirst(cell);

		/*
		 * Validate option value, when we can do so without any context.
		 */
		if (pg_strcasecmp(def->defname, "is_writable") == 0)
		{
			/* these accept only boolean values */
			is_writable = defGetBoolean(def);
			continue;
		}

		if (pg_strcasecmp(def->defname, "command") == 0)
		{
			/* Never allow EXECUTE if not superuser. */
			if (!is_superuser)
				ereport(ERROR,
						(errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
						 errmsg("must be superuser to create an EXECUTE external web table")));
			command_found = true;
			continue;
		}

		if (pg_strcasecmp(def->defname, "location_uris") == 0)
		{
			location_list = TokenizeLocationUris(defGetString(def));
			if (location_list == NIL)
				ereport(ERROR,
						(errcode(ERRCODE_FDW_INVALID_ATTRIBUTE_VALUE),
						 errmsg("location_uris must contain at least one URI")));
			locationuris_found = true;
			continue;
		}

		if (pg_strcasecmp(def->defname, "format") == 0)
		{
			char *format = (char *)defGetString(def);
			if (pg_strcasecmp(format, "text") != 0 && pg_strcasecmp(format, "csv") != 0 && pg_strcasecmp(format, "custom") != 0)
			{
				ereport(ERROR,
						(errcode(ERRCODE_FDW_INVALID_ATTRIBUTE_VALUE),
						 errmsg("format must be [text | csv | custom]")));
			}

			format_found = true;
			continue;
		}

		if (pg_strcasecmp(def->defname, "reject_limit_type") == 0)
		{
			reject_limit_type = (char *)defGetString(def);
			/*
			 * rows and percentage are more precise, but external table
			 * syntax uses row and percent, be tolerant of them.
			 */
			if (pg_strcasecmp(reject_limit_type, "rows") != 0 &&
				pg_strcasecmp(reject_limit_type, "percentage") != 0 &&
				pg_strcasecmp(reject_limit_type, "row") != 0 &&
				pg_strcasecmp(reject_limit_type, "percent") != 0)
				ereport(ERROR,
						(errcode(ERRCODE_FDW_INVALID_ATTRIBUTE_VALUE),
						 errmsg("reject_limit_type must be \'rows\' or \'percentage\'")));
			continue;
		}

		if (pg_strcasecmp(def->defname, "reject_limit") == 0)
		{
			reject_limit = atoi((char *)defGetString(def));
			rejectlimit_found = true;
			continue;
		}

		if (pg_strcasecmp(def->defname, "encoding") == 0)
		{
			char *encoding = (char *)defGetString(def);
			if (pg_valid_client_encoding(encoding) < 0)
				ereport(ERROR,
						(errcode(ERRCODE_UNDEFINED_OBJECT),
						 errmsg("%s is not a valid encoding name", encoding)));
			continue;
		}
	}

	if (!format_found && is_must_option("format", catalog))
	{
		ereport(ERROR,
				(errcode(ERRCODE_UNDEFINED_OBJECT),
				 errmsg("must specify format option([text | csv | custom])")));
	}

	if (locationuris_found && command_found)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("location_uris and command options conflict with each other")));

	if (is_must_option("location_uris", catalog) && !locationuris_found && !command_found)
		ereport(ERROR,
				(errcode(ERRCODE_SYNTAX_ERROR),
				 errmsg("must specify one of location_uris and command option")));

	if (!is_superuser && Gp_role != GP_ROLE_EXECUTE)
	{
		/*----------
		 * check permissions to create this external table.
		 *
		 * - Never allow 'file' exttables if not superuser.
		 * - Allow http, gpfdist or gpfdists tables if pg_auth has the right
		 *	 permissions for this role and for this type of table
		 * - Nothing to check without URIs (FOREIGN SERVER, USER MAPPING).
		 *
		 * A utility-mode session reaches here too: gp_role is a GUC the
		 * client sets, not an authorization level, so the check must not
		 * depend on it.  Only an execution segment skips the check, relying
		 * on the one the coordinator already ran, so that a segment-local
		 * error cannot mask the coordinator's privilege error.
		 *----------
		 */
		if (location_list != NIL)
			is_valid_locationuris(location_list, is_writable);
	}

	/*
	 * All URIs must use the same protocol, for every user.  The CREATE
	 * EXTERNAL TABLE grammar enforces this in transformLocationUris(), but
	 * CREATE / ALTER FOREIGN TABLE ... OPTIONS reach only this validator, and
	 * the executor assigns URIs to segments by the rules of the first URI's
	 * protocol.  This runs after the privilege check, so that a non-superuser
	 * still gets the privilege error for a URI it may not use.  Segments get
	 * the statement from the coordinator, which runs this check; checking on a
	 * segment too could report the segment's error instead of the
	 * coordinator's privilege error.
	 */
	if (Gp_role != GP_ROLE_EXECUTE)
		is_valid_locationuris_protocol(location_list);

	if (rejectlimit_found)
	{
		if (is_writable)
			ereport(ERROR,
					(errcode(ERRCODE_SYNTAX_ERROR),
					 errmsg("single row error handling may not be used with a writable external table")));
		is_valid_rejectlimit(reject_limit_type, reject_limit);
	}

	PG_RETURN_VOID();
}

/*
 * Check whether the given option is a must for gp_exttable_fdw.
 * context is the Oid of the catalog holding the object the option is for.
 */
static bool
is_must_option(const char *keyword, Oid context)
{
	const GpExttableFdwMustOption *opt;

	for (opt = gp_exttable_fdw_must_options; opt->keyword; opt++)
	{
		if (context == opt->optcontext && strcmp(opt->keyword, keyword) == 0)
			return true;
	}
	return false;
}

static void
is_valid_locationuris(List *location_list, bool is_writable)
{
	ListCell	*cell;

	/*
	 * Authorize every URI in the list, not just the first one.  Otherwise a
	 * URI the role may use could let an unauthorized one through in a later
	 * element - for example a 'file' URI, which the executor opens with the
	 * privilege of the segment OS account.
	 */
	foreach(cell, location_list)
	{
		Value	*v = lfirst(cell);
		char	*uri_str = pstrdup(v->val.str);
		Uri	*uri = ParseExternalTableUri(uri_str);

		is_valid_locationuri(uri, is_writable);

		FreeExternalTableUri(uri);
		pfree(uri_str);
	}
}

/*
 * Check that the current role is allowed to create an external table that
 * uses this URI's protocol.  Raises an ERROR otherwise.
 */
static void
is_valid_locationuri(Uri *uri, bool is_writable)
{
	if (uri->protocol == URI_FILE)
	{
		ereport(ERROR,
		        (errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
		         errmsg("must be superuser to create an external table with a file protocol")));
	}
	else
	{
		/*
		 * Check if this role has the proper 'gpfdist', 'gpfdists' or
		 * 'http' permissions in pg_auth for creating this table.
		 */

		bool		isnull;
		HeapTuple	tuple;

		tuple = SearchSysCache1(AUTHOID, ObjectIdGetDatum(GetUserId()));
		if (!HeapTupleIsValid(tuple))
			ereport(ERROR,
			        (errcode(ERRCODE_UNDEFINED_OBJECT),
			         errmsg("role \"%s\" does not exist (in DefineExternalRelation)",
			                GetUserNameFromId(GetUserId(), false))));

		if ((uri->protocol == URI_GPFDIST || uri->protocol == URI_GPFDISTS) && is_writable)
		{
			Datum	 	d_wextgpfd;
			bool		createwextgpfd;

			d_wextgpfd = SysCacheGetAttr(AUTHOID, tuple,
			                             Anum_pg_authid_rolcreatewextgpfd,
			                             &isnull);
			createwextgpfd = (isnull ? false : DatumGetBool(d_wextgpfd));

			if (!createwextgpfd)
				ereport(ERROR,
				        (errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
				         errmsg("permission denied: no privilege to create a writable gpfdist(s) external table")));
		}
		else if ((uri->protocol == URI_GPFDIST || uri->protocol == URI_GPFDISTS) && !is_writable)
		{
			Datum		d_rextgpfd;
			bool		createrextgpfd;

			d_rextgpfd = SysCacheGetAttr(AUTHOID, tuple,
			                             Anum_pg_authid_rolcreaterextgpfd,
			                             &isnull);
			createrextgpfd = (isnull ? false : DatumGetBool(d_rextgpfd));

			if (!createrextgpfd)
				ereport(ERROR,
				        (errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
				         errmsg("permission denied: no privilege to create a readable gpfdist(s) external table")));
		}
		else if (uri->protocol == URI_HTTP && !is_writable)
		{
			Datum		d_exthttp;
			bool		createrexthttp;

			d_exthttp = SysCacheGetAttr(AUTHOID, tuple,
			                            Anum_pg_authid_rolcreaterexthttp,
			                            &isnull);
			createrexthttp = (isnull ? false : DatumGetBool(d_exthttp));

			if (!createrexthttp)
					ereport(ERROR,
					        (errcode(ERRCODE_INSUFFICIENT_PRIVILEGE),
					         errmsg("permission denied: no privilege to create an http external table")));
		}
		else if (uri->protocol == URI_CUSTOM)
		{
			Oid		ownerId = GetUserId();
			char		*protname = uri->customprotocol;
			Oid		ptcId = get_extprotocol_oid(protname, false);
			AclResult	aclresult;

			/* Check we have the right permissions on this protocol */
			if (!pg_extprotocol_ownercheck(ptcId, ownerId))
			{
				AclMode		mode = (is_writable ? ACL_INSERT : ACL_SELECT);

				aclresult = pg_extprotocol_aclcheck(ptcId, ownerId, mode);

				if (aclresult != ACLCHECK_OK)
					aclcheck_error(aclresult, OBJECT_EXTPROTOCOL, protname);
			}
		}
		else
			ereport(ERROR,
			        (errcode(ERRCODE_INTERNAL_ERROR),
			         errmsg("internal error in DefineExternalRelation"),
			         errdetail("Protocol is %d, writable is %d.",
			                   uri->protocol, is_writable)));

	 	ReleaseSysCache(tuple);
	}
}

/*
 * Check that all URIs in the list use the same protocol.  Custom protocols
 * with different names are different protocols: each URI is read by its own
 * protocol, and only one protocol's URL validator would see the list.
 */
static void
is_valid_locationuris_protocol(List *location_list)
{
	ListCell	*cell;
	UriProtocol	first_protocol = URI_FILE;	/* keep compiler quiet */
	char		*first_custom = NULL;
	bool		is_first = true;

	foreach(cell, location_list)
	{
		Value	*v = lfirst(cell);
		char	*uri_str = pstrdup(v->val.str);
		Uri	*uri = ParseExternalTableUri(uri_str);

		if (is_first)
		{
			first_protocol = uri->protocol;
			if (uri->protocol == URI_CUSTOM)
				first_custom = pstrdup(uri->customprotocol);
		}
		else if (uri->protocol != first_protocol)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("URI protocols must be the same for all data sources"),
					 errhint("Available protocols are 'http', 'file', 'gpfdist' and 'gpfdists'.")));
		else if (uri->protocol == URI_CUSTOM &&
				 strcmp(uri->customprotocol, first_custom) != 0)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("URI protocols must be the same for all data sources"),
					 errdetail("The URIs use the custom protocols \"%s\" and \"%s\".",
							   first_custom, uri->customprotocol)));
		is_first = false;

		FreeExternalTableUri(uri);
		pfree(uri_str);
	}
}

/* Don't reuse VerifyRejectLimit() because here it can't Assert() */
static void is_valid_rejectlimit(const char *reject_limit_type, const int32 reject_limit)
{
	/*
	 * rows and percentage are more precise, but external table syntax uses
	 * row and percent, be tolerant of them.
	 */
	if (pg_strcasecmp(reject_limit_type, "rows") == 0 || pg_strcasecmp(reject_limit_type, "row") == 0)
	{
		if (reject_limit < 2)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
					 errmsg("segment reject limit in ROWS must be 2 or larger (got %d)",
							reject_limit)));
	}
	else if (pg_strcasecmp(reject_limit_type, "percentage") == 0 || pg_strcasecmp(reject_limit_type, "percent") == 0)
	{
		if (reject_limit < 1 || reject_limit > 100)
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_TABLE_DEFINITION),
					 errmsg("segment reject limit in PERCENTAGE must be between 1 and 100 (got %d)",
							reject_limit)));
	}
	else
	{
		ereport(ERROR,
				(errcode(ERRCODE_FDW_INVALID_ATTRIBUTE_VALUE),
				 errmsg("reject_limit_type must be \'rows\' or \'percentage\'")));
	}
}
