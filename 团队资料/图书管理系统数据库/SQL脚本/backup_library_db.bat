@echo off
setlocal DisableDelayedExpansion
if "%~1"=="" (
  echo Usage: backup_library_db.bat output.sql [mysql_login_path]
  exit /b 2
)
if exist "%~1" (
  echo Output file already exists. Choose another file.
  exit /b 2
)
set "LOGIN_PATH=%~2"
if not defined LOGIN_PATH set "LOGIN_PATH=library_backup"
echo Creating a full backup including routines, triggers and events.
mysqldump --login-path="%LOGIN_PATH%" --default-character-set=utf8mb4 --single-transaction --no-tablespaces --routines --triggers --events --databases --add-drop-database library_db > "%~1"
if errorlevel 1 (
  del /q "%~1" 2>nul
  echo Backup failed. Check login path, privileges and output directory.
  exit /b 1
)
echo Backup completed: %~1
exit /b 0
