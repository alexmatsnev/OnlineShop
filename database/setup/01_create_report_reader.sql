-- =========================================================
-- 01_create_report_reader.sql
-- Purpose: Creates the user with read only rights for the report service.
--          One-time server-wide setup.
-- Depends: Run after initial setup by 00_create_user_and_database.sql.
-- Notes:   The real password for the report_reader role is set after running
--          the script, with \password report_reader in psql.
--          Reverse: connect to online_shop as postgres, remove the roles'
--          privileges, then the roles (dropping a role that still holds
--          privileges fails), and optionally restore EXECUTE for PUBLIC:
--            1. Remove everything granted to the two roles (in this database)
--               DROP OWNED BY report_reader, reporting;
--            2. Drop the roles (membership and ALTER ROLE settings go with them)
--               DROP ROLE report_reader, reporting;
--            3. Optional, run as alex_mav (so only alex_mav's routines are
--               affected, not extension functions owned by postgres):
--               ALTER DEFAULT PRIVILEGES FOR ROLE alex_mav GRANT EXECUTE ON ROUTINES TO PUBLIC;
--               GRANT EXECUTE ON ALL ROUTINES IN SCHEMA public TO PUBLIC;
--
-- Run as the postgres superuser connected to the online_shop database:
--   psql -U postgres -d online_shop -v ON_ERROR_STOP=1 -f setup/01_create_report_reader.sql
-- =========================================================

-- Show messages in English (avoids encoding errors with localized messages)
SET lc_messages TO 'C';

-- Check if the script was run under the online_shop database and
-- roles with names "reporting" and "report_reader" already exist
DO $$
BEGIN
    IF current_database() <> 'online_shop' THEN
        RAISE EXCEPTION 'Run this script connected to online_shop, not %',
                        current_database();
    END IF;
    
    IF EXISTS (
        SELECT 1
        FROM pg_roles
        WHERE rolname = 'reporting'
    ) THEN
        RAISE EXCEPTION 'Script failed: the role with the name '
                        '''reporting'' already exists';
    END IF;
    
    IF EXISTS (
        SELECT 1
        FROM pg_roles
        WHERE rolname = 'report_reader'
    ) THEN
        RAISE EXCEPTION 'Script failed: the role with the name '
                        '''report_reader'' already exists';
    END IF;
END $$;

-- Wrap creating roles and privileges inside transaction in order
-- to force atomicity on all roles and privileges creation
BEGIN;
    -- Report reader role that has privileges to read all tables in
    -- public schema but can't connect as a "user"
    CREATE ROLE reporting NOLOGIN;
    
    -- Grant database and schema level access
    GRANT CONNECT ON DATABASE online_shop TO reporting;
    GRANT USAGE ON SCHEMA public TO reporting; 
    
    -- Grant reading privileges for all existing tables
    -- in public schema of online_shop database
    GRANT SELECT ON ALL TABLES IN SCHEMA public TO reporting;
    
    -- Grant reading privileges on any new table
    -- created by alex_mav in the public schema
    ALTER DEFAULT PRIVILEGES
        FOR ROLE alex_mav
        IN SCHEMA public
        GRANT SELECT
        ON TABLES
        TO reporting;
    
    -- Role ("user") that can connect as the report reader
    CREATE ROLE report_reader LOGIN PASSWORD 'change_me';
    
    -- Report_reader inherits the privileges, but never become reporting
    -- since its purpose is only to pass privileges along
    GRANT reporting TO report_reader WITH SET FALSE;
    
    -- Safety net: every transaction of report_reader starts read-only.
    -- A session can override it (SET default_transaction_read_only = off,
    -- or BEGIN READ WRITE), so the real protection is the missing privileges.
    ALTER ROLE report_reader SET default_transaction_read_only = on;
    
    -- Future routines created by alex_mav: no EXECUTE for PUBLIC
    ALTER DEFAULT PRIVILEGES
        FOR ROLE alex_mav
        REVOKE EXECUTE ON ROUTINES FROM PUBLIC;
    
    -- Routines that already exist (also works when there are none)
    REVOKE EXECUTE ON ALL ROUTINES IN SCHEMA public FROM PUBLIC;

COMMIT;