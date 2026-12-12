# Support Stored Procedures

Support engineers on field-service software are expected to read and write stored procedures, often on two databases at once: one product on SQL Server, another on MySQL. My [support-desk-casebook](https://github.com/mysteriousaper/support-desk-casebook) fixed ten support tickets with one-off SQL scripts. Here I took the same database and the same problems and turned the fixes into proper stored procedures, written for both MySQL and SQL Server.

I also wanted to practise the other half of the job: opening a procedure somebody else wrote and working out why it keeps producing bad data. That part is in [`legacy/`](legacy/).

## The procedures

| Procedure | Ticket | What it fixes | Records on the sample data |
|---|---|---|---|
| `usp_merge_duplicate_customers` | SUP-1 | Same customer saved twice. Keeps the older record and moves appointments and invoices to it | 7 customers |
| `usp_recalculate_invoice_totals` | SUP-2 | Invoice header no longer matches its lines. Recalculates from the lines and notes the refund due | 9 invoices |
| `usp_import_customers` | SUP-4 | Checks an office's customer list row by row, loads the good rows, keeps a reason for every rejected one | 51 loaded, 9 rejected |
| `usp_close_paid_invoices` | SUP-5 | Paid in full but still open | 7 invoices |
| `usp_reassign_inactive_tech_jobs` | SUP-6 | Upcoming jobs still on a technician who left. Shares them among the office's active technicians | 14 jobs |
| `usp_queue_duplicate_payments` | SUP-8 | Same card payment saved twice. Sends the second one to a refund queue, never deletes a payment | 5 payments, $932.51 |
| `usp_fix_tax_rate` | SUP-9 | Tax rate typed as 8.25 instead of 0.0825. Takes the correct rate from the office settings | 137 invoices |
| `usp_trim_customer_names` | SUP-10 | Spaces before or after a name that break exact search | 11 customers |

Every procedure works the same way:

- **Dry run first.** With the dry-run flag set, it only shows what it would change.
- **Log, then change.** Every changed value goes to `corrections_log` with the old value, the new value and the ticket number.
- **All or nothing.** The changes happen in one transaction. Any error rolls the whole fix back.
- **Safe to run twice.** A second run finds nothing to fix and changes nothing.

The totals match the DuckDB version of the casebook exactly: 254 logged changes across the eight procedures.

## Reading legacy code

[`legacy/README.md`](legacy/README.md) walks through two procedures as I found them:

- **`usp_apply_payment`** works out what the customer had already paid *before* saving the new payment, then compares with `>` instead of `>=`. A customer who pays exactly what they owe is left with an open invoice and gets a late notice. It also lets a double click save the same payment twice.
- **`usp_daily_route`** filters on the UTC date of the appointment, so evening jobs in San Diego land on the next day's route sheet. My first fix used a fixed UTC offset per office, which breaks when the clocks change, so the final version uses named time zones and handles daylight saving.

Both have a fixed `_v2` version, and the tests reproduce each bug before checking the fix.

## Tests

`tests/tests_mysql.sql` runs on a freshly loaded database and checks that:

- dry runs change nothing
- each fix leaves no problem behind
- a second run changes nothing
- the legacy bugs happen and the `_v2` versions fix them
- the route window follows daylight saving (San Diego and Dallas change clocks, Phoenix doesn't)

Result on MySQL 8.0 and 8.4, 19 of 19:

```
| dry runs change nothing                                         | PASS | 0 log rows            |
| SUP-1 no active duplicate emails left                           | PASS | 0 left                |
| SUP-1 John Davis has all 3 invoices on 1047                     | PASS | 3 invoices            |
| SUP-2 every invoice header matches its lines                    | PASS | 0 mismatches          |
| SUP-4 51 rows loaded, 9 sent back                               | PASS | 51 loaded, 9 rejected |
| SUP-5 no open invoice is paid in full                           | PASS | 0 left                |
| SUP-6 no scheduled job on an inactive tech                      | PASS | 0 left                |
| SUP-8 5 duplicate payments queued, 932.51                       | PASS | 5 / 932.51            |
| SUP-9 no tax rate above 1                                       | PASS | 0 left                |
| SUP-10 no names with extra spaces                               | PASS | 0 left                |
| same totals as the DuckDB casebook (254 logged changes)         | PASS | 254 log rows          |
| second run changes nothing                                      | PASS | 254 log rows          |
| legacy: full payment leaves the invoice open (bug reproduced)   | PASS | invoice 70053 is open |
| legacy: a double click saves a second payment (bug reproduced)  | PASS | 2 payments            |
| fixed: full payment closes the invoice                          | PASS | invoice 70067 is paid |
| UTC-date and local-date filters give different San Diego routes | PASS | 3 vs 4 jobs           |
| San Diego midnight is 07:00 UTC in July, 08:00 UTC in December  | PASS | 07:00 / 08:00         |
| Phoenix midnight is 07:00 UTC all year                          | PASS | 07:00 / 07:00         |
| route day when the clocks go back (1 Nov 2026) is 25 hours      | PASS | 25 hours              |
```

`tests/tests_sqlserver.sql` is the same suite in T-SQL. I ran the first 16 tests on SQL Server Express on my Windows PC with `tests\run_sqlserver.bat`, and they all passed there too. The three daylight-saving tests are new and still need a run on SQL Server. `tests/check_tsql.py` also parses every statement in the SQL Server scripts with a T-SQL grammar, which catches syntax mistakes before you even open a server.

## MySQL vs SQL Server

Writing everything twice turned up a few traps. The biggest: in SQL Server, `'Thompson ' = 'Thompson'` is true and `LEN()` ignores trailing spaces, so the obvious check for extra spaces finds nothing. My notes are in [`docs/mysql_vs_sqlserver.md`](docs/mysql_vs_sqlserver.md).

## Running it

**MySQL 8:**

```
mysql -u root -p < mysql/01_schema.sql
mysql -u root -p < mysql/02_seed.sql
mysql -u root -p < mysql/03_procedures.sql
mysql -u root -p < legacy/mysql_time_zones.sql
mysql -u root -p < legacy/mysql_legacy.sql
mysql -u root -p --table < tests/tests_mysql.sql
```

Or rebuild and test everything at once with `python tests/run_mysql.py -u root -pYOURPASSWORD` (needs Python and the mysql client).

**SQL Server 2017 or later (the free Express edition works):** run `tests\run_sqlserver.bat` from the project folder. Or open the files in SQL Server Management Studio in this order: `sqlserver\01_schema.sql`, `02_seed.sql`, `03_procedures.sql`, `legacy\sqlserver_legacy.sql`, `tests\tests_sqlserver.sql`.

Try a procedure on its own, dry run first:

```sql
CALL usp_fix_tax_rate('SUP-9', 2, 1);           -- MySQL: shows the 137 invoices
EXEC dbo.usp_fix_tax_rate 'SUP-9', 2, 1;        -- SQL Server: same
```

## What's in here

```
mysql/       schema, data and procedures for MySQL 8
sqlserver/   the same for SQL Server
legacy/      the two procedures as found, their fixed versions, and the walkthrough
tests/       test suites for both databases, the runners, and the T-SQL syntax check
docs/        notes on MySQL vs SQL Server
data/        the CSV files both seed scripts are built from (tests/make_seed.py)
```
