"""Rebuilds the MySQL database from scratch, runs every script and the tests.
Usage: python tests/run_mysql.py [mysql client options], e.g. -uroot or -u dev -pdevpass
"""
import subprocess
import sys

FILES = ["mysql/01_schema.sql", "mysql/02_seed.sql", "mysql/03_procedures.sql",
         "legacy/mysql_time_zones.sql", "legacy/mysql_legacy.sql", "tests/tests_mysql.sql"]
opts = sys.argv[1:] or ["-uroot"]

output = ""
for f in FILES:
    with open(f) as fh:
        run = subprocess.run(["mysql", *opts, "--table"], stdin=fh, capture_output=True, text=True)
    if run.returncode != 0:
        print(f"{f} failed:\n{run.stderr}")
        sys.exit(1)
    output = run.stdout

# print only the final results table
start = output.rfind("| test_no")
top = output.rfind("\n", 0, output.rfind("\n", 0, start)) + 1 if start > 0 else 0
print(output[top:])
fails = output.count("| FAIL |")
print("ALL TESTS PASSED" if fails == 0 else f"{fails} TEST(S) FAILED")
sys.exit(1 if fails else 0)
