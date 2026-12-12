"""Syntax check for the SQL Server scripts without a SQL Server.

sqlglot cannot parse a whole procedure body (TRY/CATCH, IF/ELSE), so this
script removes the control-flow lines and parses every remaining statement
with the T-SQL grammar. It catches typos and wrong syntax in the queries.
It does not prove the procedures run: for that, run tests/run_tests_sqlserver.sql
on a real SQL Server.
"""
import re
import sys
import sqlglot
from sqlglot.errors import ParseError

CONTROL = re.compile(r"^\s*(BEGIN TRY|END TRY|BEGIN CATCH|END CATCH|BEGIN|END|ELSE|AS|SET NOCOUNT ON|SET XACT_ABORT ON|"
                     r"IF @@TRANCOUNT.*|THROW.*|BEGIN TRANSACTION|COMMIT TRANSACTION|ROLLBACK TRANSACTION|"
                     r"CREATE OR ALTER PROCEDURE.*|CREATE OR ALTER FUNCTION.*|RETURNS \w+(\(\d+\))?|@\w+ [A-Z]+(\(\d+(,\d+)?\))?,?|IF @dry_run = 1|IF @rate IS NULL|"
                     r"END;)\s*$", re.I)

failed = 0
checked = 0
for path in sys.argv[1:]:
    text = open(path).read()
    text = re.sub(r"--[^\n]*", "", text)
    for batch in re.split(r"^GO\s*$", text, flags=re.M):
        # a removed THROW still ends a statement, so leave its semicolon behind
        batch = re.sub(r"^\s*THROW[^\n]*$", ";", batch, flags=re.M)
        lines = [l for l in batch.splitlines() if not CONTROL.match(l)]
        body = "\n".join(lines)
        for stmt in body.split(";"):
            s = stmt.strip()
            if not s or s.upper().startswith(("USE ", "DECLARE ")):
                continue
            parts = []
            if s.upper().startswith("IF EXISTS ("):
                # IF EXISTS (SELECT ...) <statement>: check the inner query and the statement
                depth, i = 0, len("IF EXISTS ")
                for j in range(i, len(s)):
                    depth += {"(": 1, ")": -1}.get(s[j], 0)
                    if depth == 0:
                        parts = [s[i + 1:j], s[j + 1:]]
                        break
            elif s.upper().startswith("IF "):
                parts = [s.split("\n", 1)[1] if "\n" in s else ""]   # drop the condition line
            elif s.upper().startswith("RETURN "):
                parts = ["SELECT " + s[len("RETURN "):]]   # check the returned expression
            else:
                parts = [s]
            for part in parts:
                part = part.strip()
                if not part:
                    continue
                checked += 1
                try:
                    sqlglot.parse_one(part, read="tsql", error_level=sqlglot.ErrorLevel.RAISE)
                except ParseError as e:
                    failed += 1
                    print(f"{path}: {part[:70]!r}\n   {str(e)[:160]}")
print(f"{checked} statements checked, {failed} failed")
sys.exit(1 if failed else 0)
