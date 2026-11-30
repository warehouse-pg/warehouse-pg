/*
 * guc_restore_extended_query.c
 *
 * This program tests that a GUC restore queued on the coordinator while an
 * extended-protocol query is being bound does not end the client's implicit
 * transaction early.
 *
 * Calling a function that has a SET clause (or, e.g., postgres_fdw deparsing
 * a WHERE clause) changes and then restores a synced GUC, which queues it on
 * gp_guc_restore_list.  When the query is planned at Bind, the restore used to
 * run before the next protocol message and commit the implicit transaction,
 * which dropped the unnamed portal: the following Describe failed with
 * 'portal "" does not exist'.  The restore now waits until the transaction
 * is finished, and it must still reach the segments.
 *
 * PQexecParams() sends Parse, Bind, Describe, Execute and Sync, the same
 * message sequence that JDBC uses for a PreparedStatement in autocommit mode.
 *
 * The functions used here are created by the guc_gp test.
 */

#include <stdio.h>
#include <stdlib.h>
#include "libpq-fe.h"


static void
exit_nicely(PGconn *conn)
{
	PQfinish(conn);
	exit(1);
}

static void
print_result(const char *label, PGresult *res)
{
	printf("%s: ", label);
	if (PQresultStatus(res) == PGRES_TUPLES_OK)
	{
		int			i;

		for (i = 0; i < PQntuples(res); i++)
			printf("%s%s", i > 0 ? ", " : "", PQgetvalue(res, i, 0));
		printf("\n");
	}
	else
		printf("%s", PQresultErrorMessage(res));
	PQclear(res);
}

/*
 * Run one query with the extended query protocol and print its result rows,
 * or the error.
 */
static void
run_extended(PGconn *conn, const char *label, const char *query,
			 int nParams, const char *const *paramValues)
{
	print_result(label, PQexecParams(conn, query, nParams, NULL, paramValues,
									 NULL, NULL, 0));
}

int
main(int argc, char **argv)
{
	const char *conninfo;
	PGconn	   *conn;
	const char *paramValues[1];

	if (argc > 1)
		conninfo = argv[1];
	else
		conninfo = "dbname = postgres";

	conn = PQconnectdb(conninfo);
	if (PQstatus(conn) != CONNECTION_OK)
	{
		fprintf(stderr, "Connection to database failed: %s",
				PQerrorMessage(conn));
		exit_nicely(conn);
	}

	/*
	 * The query is planned at Bind, where the function is folded.  The new
	 * session has no gangs yet, so the QEs that the function dispatches to
	 * start with its DateStyle and are cached afterwards.
	 */
	run_extended(conn, "dispatching function folded at Bind",
				 "SELECT guc_xq_dispatch(1)", 0, NULL);

	/*
	 * Check that the restore reached those cached QEs.  Use the simple query
	 * protocol: an extended query only gets reader QEs, which might not be
	 * the ones the function used.
	 */
	print_result("coordinator DateStyle",
				 PQexec(conn, "SELECT current_setting('DateStyle')"));
	print_result("segment DateStyle",
				 PQexec(conn, "SELECT DISTINCT guc_xq_seg_setting('DateStyle') FROM gp_dist_random('gp_id')"));

	run_extended(conn, "function folded at Bind",
				 "SELECT guc_xq_imm(2)", 0, NULL);

	paramValues[0] = "3";
	run_extended(conn, "function folded at Bind with a parameter",
				 "SELECT guc_xq_imm($1::int)", 1, paramValues);

	PQfinish(conn);
	return 0;
}
