-- =========================================================
-- drop_all.sql
-- Drops every table and routine (function/procedure) in schema
-- public that is owned by the current user, so the database can
-- be rebuilt from scratch by scripts/reset_db.bat.
--
-- Objects are discovered from the system catalogs, so tables and
-- procedures added by new migrations are dropped automatically.
-- Objects owned by other users (e.g. extensions installed as
-- postgres, like pageinspect or pg_buffercache) are not touched.
--
-- WARNING: deletes all data.
-- =========================================================

DO $$
DECLARE
    r RECORD;
BEGIN
    -- Tables (CASCADE also removes foreign keys pointing to them;
    -- identity sequences and indexes are dropped with their tables)
    FOR r IN
        SELECT tablename
        FROM pg_tables
        WHERE schemaname = 'public'
          AND tableowner = current_user
    LOOP
        EXECUTE format('DROP TABLE IF EXISTS public.%I CASCADE', r.tablename);
        RAISE NOTICE 'Dropped table %', r.tablename;
    END LOOP;

    -- Functions and procedures (regprocedure gives the full signature,
    -- e.g. pay_order(integer,numeric), needed to drop overloaded routines)
    FOR r IN
        SELECT p.oid::regprocedure AS signature
        FROM pg_proc AS p
        JOIN pg_namespace AS n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proowner = (SELECT oid FROM pg_roles WHERE rolname = current_user)
    LOOP
        EXECUTE format('DROP ROUTINE IF EXISTS %s CASCADE', r.signature);
        RAISE NOTICE 'Dropped routine %', r.signature;
    END LOOP;
END $$;
