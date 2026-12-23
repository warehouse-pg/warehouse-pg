-- A session that is idle between two client commands takes no resource
-- group slot for the transactions it runs on its own: the one that catches
-- up on shared invalidation messages, and the ones that send and deliver
-- notifications.  With the only slot of its group taken, such a session
-- still answers its client.
DROP ROLE IF EXISTS role_idle_session_test;
-- start_ignore
DROP RESOURCE GROUP rg_idle_session_test;
-- end_ignore

CREATE RESOURCE GROUP rg_idle_session_test WITH (concurrency=1, cpu_max_percent=20);
CREATE ROLE role_idle_session_test RESOURCE GROUP rg_idle_session_test;

1:SET ROLE role_idle_session_test;
1:SET gp_resource_group_queuing_timeout = '1s';
1:LISTEN idle_session_channel;

-- session 2 takes the only slot
2:SET ROLE role_idle_session_test;
2:BEGIN;

-- Leave session 1 far behind on shared invalidation messages, so that it is
-- asked to catch up.
DO $$ BEGIN FOR i IN 1..300 LOOP EXECUTE 'CREATE TABLE idle_session_churn (a int) DISTRIBUTED BY (a)'; EXECUTE 'DROP TABLE idle_session_churn'; END LOOP; END $$;
DO $$ BEGIN FOR i IN 1..300 LOOP EXECUTE 'CREATE TABLE idle_session_churn (a int) DISTRIBUTED BY (a)'; EXECUTE 'DROP TABLE idle_session_churn'; END LOOP; END $$;
1:SHOW gp_resource_group_queuing_timeout;

NOTIFY idle_session_channel;
1:SHOW gp_resource_group_queuing_timeout;

-- a command of session 1 that needs a slot still waits for one
1:BEGIN;
2:END;
1:BEGIN;
1:END;

-- A session that sent a notification signals the listeners in a transaction
-- of its own after the command.  That must not wait for a slot: session 2
-- takes the only slot when session 1 commits.
1:BEGIN;
1:NOTIFY idle_session_channel;
2&:BEGIN;
1:END;
2<:
1:SHOW gp_resource_group_queuing_timeout;
2:END;

-- A session that lost its segment processes drops its old temporary tables
-- on its own before it reads the next command.  That must not wait for a
-- slot either: session 2 takes the only slot when session 1 rolls back.
1:CREATE TEMP TABLE idle_session_temp (a int) DISTRIBUTED BY (a);
1:BEGIN;
1:INSERT INTO idle_session_temp VALUES (1);
2&:BEGIN;
SELECT count(*) > 0 AS terminated FROM
  (SELECT pg_terminate_backend(pid) FROM gp_dist_random('pg_stat_activity')
   WHERE sess_id = (SELECT sess_id FROM pg_stat_activity
                    WHERE query LIKE 'INSERT INTO idle_session_temp%' AND pid <> pg_backend_pid())) t;
1:ROLLBACK;
2<:
1:SHOW gp_resource_group_queuing_timeout;
SELECT count(*) FROM pg_class WHERE relname = 'idle_session_temp';
2:END;

1q:
2q:
DROP ROLE role_idle_session_test;
DROP RESOURCE GROUP rg_idle_session_test;
