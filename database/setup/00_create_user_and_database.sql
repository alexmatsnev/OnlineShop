-- =========================================================
-- 00_create_user_and_database.sql
-- Purpose: Create the online_shop database and its owner user alex_mav.
--          Set the message language to English and timezone to Asia/Almaty
--          for all new sessions connected to the online_shop. 
--          One-time server-wide setup.
-- Depends: Nothing.
-- Notes:   Must be run with psql: \gexec is a psql meta-command that
--          other clients (e.g. pgAdmin's Query Tool) don't understand.
--          The script is safe to rerun: existing objects are skipped,
--          and the settings are reapplied.
--          If the online_shop database already exists then
--          'SELECT 'CREATE DATABASE online_shop OWNER alex_mav' WHERE...'
--          returns no rows and \gexec command does nothing. Otherwise \gexec
--          will execute command 'CREATE DATABASE online_shop OWNER alex_mav'.
--
-- Run as the postgres superuser:
--   psql -U postgres -v ON_ERROR_STOP=1 -f setup/00_create_user_and_database.sql
-- =========================================================

-- Show messages in English (avoids encoding errors with localized messages)
SET lc_messages TO 'C';

-- Application user, created only if it doesn't exist yet.
-- The real password is set afterward with \password command in psql.
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'alex_mav') THEN
        RAISE NOTICE 'Role alex_mav already exists, skipping';
    ELSE
        CREATE ROLE alex_mav LOGIN PASSWORD 'change_me';
    END IF;
END $$;

-- CREATE DATABASE has no IF NOT EXISTS and can't run inside a DO block,
-- so SELECT + \gexec runs it only when the database is missing.
SELECT 'CREATE DATABASE online_shop OWNER alex_mav'
WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = 'online_shop')
\gexec

-- Sets a default message language (English) for every new session in online_shop.
-- A role-specific setting overrides it.
ALTER DATABASE online_shop SET lc_messages TO 'C';

-- Kazakhstan local time for every session in online_shop
ALTER DATABASE online_shop SET timezone TO 'Asia/Almaty';