@echo off
setlocal

rem =========================================================
rem reset_db.bat
rem Rebuilds the online_shop database from scratch:
rem   1. drop all tables and routines of the user (drop_all.sql)
rem   2. baseline schema (schema/01_tables.sql, 02_indexes.sql)
rem   3. seed data (sample, plus generated data in "full" mode)
rem   4. all migrations in migrations/, in file name order
rem Stops at the first error.
rem
rem Usage (from the project folder):
rem   scripts\reset_db.bat           full rebuild with generated data
rem   scripts\reset_db.bat sample    only the hand-written sample data
rem In PowerShell, prefix with .\  e.g.  .\scripts\reset_db.bat
rem
rem Passwords come from %APPDATA%\postgresql\pgpass.conf.
rem =========================================================

rem psql reads these environment variables as default user and database
set "PGUSER=alex_mav"
set "PGDATABASE=online_shop"

rem Project root = the folder above this script, wherever it is called from
set "ROOT=%~dp0.."

rem Mode: full (default) or sample
set "MODE=%~1"
if "%MODE%"=="" set "MODE=full"
if /i not "%MODE%"=="full" if /i not "%MODE%"=="sample" (
    echo Unknown mode "%MODE%". Use: full or sample
    exit /b 1
)

rem Confirmation, since everything is deleted
echo This will DELETE all tables, data and procedures of %PGUSER% in database %PGDATABASE%.
set "CONFIRM="
set /p "CONFIRM=Continue? (y/n) "
if /i not "%CONFIRM%"=="y" (
    echo Cancelled.
    exit /b 0
)

call :run "%ROOT%\scripts\drop_all.sql"     || goto :failed
call :run "%ROOT%\schema\01_tables.sql"     || goto :failed
call :run "%ROOT%\schema\02_indexes.sql"    || goto :failed
call :run "%ROOT%\seed\01_sample_data.sql"  || goto :failed

if /i "%MODE%"=="full" (
    call :run "%ROOT%\seed\02_generated_data.sql" || goto :failed
)

rem All migrations, sorted by name (000, 001, ... thanks to zero padding)
for /f "delims=" %%F in ('dir /b /on "%ROOT%\migrations\*.sql"') do (
    call :run "%ROOT%\migrations\%%F" || goto :failed
)

echo.
echo Reset complete (mode: %MODE%). Applied migrations:
psql -X -q -c "SELECT version, description, applied_at FROM schema_migrations ORDER BY version;"
exit /b 0


rem ---------------------------------------------------------
rem :run <file>  runs one SQL file, returns psql's exit code
rem   -X  ignore any personal psqlrc settings
rem   -q  quiet: no command tags (NOTICE messages still appear)
rem ---------------------------------------------------------
:run
echo.
echo === %~nx1 ===
psql -X -q -v ON_ERROR_STOP=1 -f "%~1"
exit /b %errorlevel%


:failed
echo.
echo *** Reset FAILED. Fix the error above and run the script again. ***
exit /b 1
