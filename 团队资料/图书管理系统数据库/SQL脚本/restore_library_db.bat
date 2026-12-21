@echo off
setlocal DisableDelayedExpansion
if "%~1"=="" (
  echo Usage: restore_library_db.bat backup.sql [mysql_login_path]
  exit /b 2
)
if not exist "%~1" (
  echo Backup file does not exist.
  exit /b 2
)
set "LOGIN_PATH=%~2"
if not defined LOGIN_PATH set "LOGIN_PATH=library_restore"
echo WARNING: This executes the SQL file and may DROP the existing library_db.
set /p "CONFIRM=Type RESTORE to continue: "
if not "%CONFIRM%"=="RESTORE" (
  echo Restore cancelled.
  exit /b 2
)
mysql --login-path="%LOGIN_PATH%" --default-character-set=utf8mb4 < "%~1"
if errorlevel 1 (
  echo Restore failed. Inspect the mysql error output before retrying.
  exit /b 1
)
echo Restore command completed. Verify data and objects before use.
exit /b 0
