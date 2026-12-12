# Reading two legacy procedures

Two tickets from my support desk practice project kept pointing at the same place. Customers got late notices for invoices they had paid (SUP-5), and some were charged twice (SUP-8). A third ticket said evening jobs showed up on the next day's route (SUP-3). Fixing the data is only half the job. The other half is finding the code that keeps creating the bad data, so here I read the two procedures behind those tickets the way I'd read them on a real codebase: top to bottom, asking what each line assumes.

Both procedures are in `mysql_legacy.sql` and `sqlserver_legacy.sql`, as found and fixed. The tests in `tests/` reproduce each bug before checking the fix.

## usp_apply_payment

This is what runs when a cashier records a payment.

```sql
1   SELECT total INTO v_total FROM invoices WHERE invoice_id = p_invoice_id;
2   SELECT IFNULL(SUM(amount), 0) INTO v_paid FROM payments WHERE invoice_id = p_invoice_id;
3   SELECT MAX(payment_id) + 1 INTO v_new_id FROM payments;
4
5   INSERT INTO payments (payment_id, invoice_id, amount, method, paid_at)
6   VALUES (v_new_id, p_invoice_id, p_amount, p_method, NOW());
7
8   IF v_paid > v_total THEN
9       UPDATE invoices SET status = 'paid' WHERE invoice_id = p_invoice_id;
10  END IF;
```

What I noticed, in the order I noticed it:

1. **Line 2 runs before line 5.** `v_paid` is what the customer had paid *before* this payment. The payment that settles the invoice is never counted when the status is decided. That alone explains SUP-5: the customer pays in full, the invoice stays open, and the reminder job sends a late notice.
2. **Line 8 uses `>` instead of `>=`.** Even if line 2 came after the insert, paying the exact amount would still leave the invoice open, because 139.00 > 139.00 is false. Most people pay the exact amount, so this hits almost everyone.
3. **Put together, even a double charge doesn't close the invoice.** In one test run, a $139 invoice paid twice ($278) is still open, because the second call sees 139 already paid, and 139 is not more than 139.
4. **Nothing stops the same payment twice.** There's no check for an identical amount and method on the same invoice a few seconds earlier, so a double click or a retry after a slow response saves two payments. That's SUP-8.
5. **Line 3 can hand out the same id twice.** If two cashiers record payments at the same moment, both read the same `MAX(payment_id)`, and one of the inserts fails on the primary key. The right fix is an `AUTO_INCREMENT` / `IDENTITY` column. The fixed procedure locks the top of the range until that change is made.
6. **No transaction and no checks.** A zero or negative amount, a void invoice or an invoice that doesn't exist all go straight through.

`usp_apply_payment_v2` fixes all six. It checks the amount, locks the invoice row (`FOR UPDATE` in MySQL, `WITH (UPDLOCK, HOLDLOCK)` in SQL Server), refuses an identical payment within 5 minutes, inserts, *then* adds up the payments, compares with `>=`, and commits everything together. The tests show the old version leaving a fully paid invoice open and saving a double click, and the new one closing the invoice.

## usp_daily_route

This is the morning route sheet for one office.

```sql
WHERE c.branch_id = p_branch_id
  AND DATE(a.scheduled_at_utc) = p_route_date
  AND a.status <> 'cancelled'
```

The column name gives it away: appointments are stored in UTC, but the office asks for a route by its own local date. San Diego is 8 hours behind UTC, so a 4:30 PM job on 26 December is 00:30 on 27 December in UTC, and `DATE()` puts it on the next day's sheet. Phoenix (UTC-7) and Dallas (UTC-6) have the same problem from 5 PM and 6 PM.

Two ways to fix it:

- Convert every appointment to local time and then take the date. That's correct, but it wraps the column in a function, so an index on `scheduled_at_utc` can't be used.
- Turn the local day into a UTC range once, then compare the raw column with it. Local midnight on 15 Dec in San Diego is 08:00 UTC, so the filter becomes `>= '2026-12-15 08:00' AND < '2026-12-16 08:00'`.

`usp_daily_route_v2` does the second one and also shows the local time on the sheet. For San Diego on 15 December, the old version lists 3 jobs and the fixed one 4.

My first version of the fix used a fixed offset per office (-8 for San Diego and so on). That is only right in winter. San Diego and Dallas move their clocks forward in March, so from March to November San Diego is 7 hours behind UTC, not 8, and the route window was off by an hour for half the year. Phoenix is the exception: Arizona doesn't change its clocks.

So each office now has a named time zone, and both ends of the day are converted separately:

- MySQL: `CONVERT_TZ()` with `America/Los_Angeles`, `America/Chicago` and `America/Phoenix`. MySQL on Windows has no time zone data by default, so `legacy/mysql_time_zones.sql` loads just these zones (made with `mysql_tzinfo_to_sql`). Without it the procedure stops with a clear error instead of quietly returning nothing.
- SQL Server: `AT TIME ZONE` with the Windows names `Pacific Standard Time`, `Central Standard Time` and `US Mountain Standard Time` (the Arizona one, no daylight saving).

Converting both ends also gets the change-over days right: on 1 November 2026, when the clocks go back, the Dallas route day is 25 hours long. Three tests check this: San Diego midnight is 07:00 UTC in July and 08:00 in December, Phoenix midnight is 07:00 UTC all year, and the 1 November day is 25 hours.
