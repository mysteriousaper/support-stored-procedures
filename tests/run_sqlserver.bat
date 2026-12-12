@echo off
rem Rebuilds the SQL Server database and runs the tests.
rem Default server is a local SQL Server Express; pass another one as the first argument.
set SERVER=%1
if "%SERVER%"=="" set SERVER=localhost\SQLEXPRESS

sqlcmd -S %SERVER% -E -b -i sqlserver\01_schema.sql || goto :fail
sqlcmd -S %SERVER% -E -b -i sqlserver\02_seed.sql || goto :fail
sqlcmd -S %SERVER% -E -b -i sqlserver\03_procedures.sql || goto :fail
sqlcmd -S %SERVER% -E -b -i legacy\sqlserver_legacy.sql || goto :fail
sqlcmd -S %SERVER% -E -b -W -i tests\tests_sqlserver.sql || goto :fail
echo.
echo Done. Every row above should say PASS.
exit /b 0
:fail
echo A script failed - see the message above.
exit /b 1
