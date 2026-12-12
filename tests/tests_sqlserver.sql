-- Tests for the SQL Server procedures. Run on a freshly loaded database:
--   01_schema.sql, 02_seed.sql, 03_procedures.sql, legacy/sqlserver_legacy.sql, then this file.
-- Every row of the final result should say PASS.

USE support_desk;
GO
SET NOCOUNT ON;

DROP TABLE IF EXISTS dbo.test_results;
CREATE TABLE dbo.test_results (test_no INT IDENTITY(1,1) PRIMARY KEY, test VARCHAR(120), result VARCHAR(4), detail VARCHAR(120));

-- 1. A dry run of every procedure changes nothing
EXEC dbo.usp_merge_duplicate_customers 'SUP-1', 1;
EXEC dbo.usp_recalculate_invoice_totals 'SUP-2', 1;
EXEC dbo.usp_import_customers 'SUP-4', 2, 1;
EXEC dbo.usp_close_paid_invoices 'SUP-5', 1;
EXEC dbo.usp_reassign_inactive_tech_jobs 'SUP-6', 1;
EXEC dbo.usp_queue_duplicate_payments 'SUP-8', 5, 1;
EXEC dbo.usp_fix_tax_rate 'SUP-9', 2, 1;
EXEC dbo.usp_trim_customer_names 'SUP-10', 1;

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'dry runs change nothing',
       CASE WHEN (SELECT COUNT(*) FROM corrections_log) = 0 AND (SELECT COUNT(*) FROM refund_queue) = 0
                 AND (SELECT COUNT(*) FROM customers) = 527 THEN 'PASS' ELSE 'FAIL' END,
       CONCAT((SELECT COUNT(*) FROM corrections_log), ' log rows');

-- 2. Real runs, in ticket order
EXEC dbo.usp_merge_duplicate_customers 'SUP-1', 0;
EXEC dbo.usp_recalculate_invoice_totals 'SUP-2', 0;
EXEC dbo.usp_import_customers 'SUP-4', 2, 0;
EXEC dbo.usp_close_paid_invoices 'SUP-5', 0;
EXEC dbo.usp_reassign_inactive_tech_jobs 'SUP-6', 0;
EXEC dbo.usp_queue_duplicate_payments 'SUP-8', 5, 0;
EXEC dbo.usp_fix_tax_rate 'SUP-9', 2, 0;
EXEC dbo.usp_trim_customer_names 'SUP-10', 0;

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'SUP-1 no active duplicate emails left',
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END, CONCAT(COUNT(*), ' left')
FROM (SELECT LOWER(TRIM(email)) AS e FROM customers WHERE status = 'active'
      GROUP BY LOWER(TRIM(email)) HAVING COUNT(*) > 1) x;

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'SUP-1 John Davis has all 3 invoices on 1047',
       CASE WHEN COUNT(*) = 3 THEN 'PASS' ELSE 'FAIL' END, CONCAT(COUNT(*), ' invoices')
FROM invoices WHERE customer_id = 1047;

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'SUP-2 every invoice header matches its lines',
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END, CONCAT(COUNT(*), ' mismatches')
FROM (SELECT i.invoice_id FROM invoices i JOIN invoice_lines l ON l.invoice_id = i.invoice_id
      GROUP BY i.invoice_id, i.subtotal HAVING ABS(i.subtotal - SUM(l.line_total)) > 0.005) x;

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'SUP-4 51 rows loaded, 9 sent back',
       CASE WHEN SUM(CASE WHEN customer_id IS NOT NULL THEN 1 ELSE 0 END) = 51
             AND SUM(CASE WHEN result LIKE 'reject%' THEN 1 ELSE 0 END) = 9 THEN 'PASS' ELSE 'FAIL' END,
       CONCAT(SUM(CASE WHEN customer_id IS NOT NULL THEN 1 ELSE 0 END), ' loaded, ',
              SUM(CASE WHEN result LIKE 'reject%' THEN 1 ELSE 0 END), ' rejected')
FROM import_results;

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'SUP-5 no open invoice is paid in full',
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END, CONCAT(COUNT(*), ' left')
FROM (SELECT i.invoice_id FROM invoices i JOIN payments p ON p.invoice_id = i.invoice_id
      WHERE i.status = 'open' GROUP BY i.invoice_id, i.total HAVING SUM(p.amount) >= i.total) x;

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'SUP-6 no scheduled job on an inactive tech',
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END, CONCAT(COUNT(*), ' left')
FROM appointments a JOIN technicians t ON t.tech_id = a.tech_id
WHERE t.status = 'inactive' AND a.status = 'scheduled';

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'SUP-8 5 duplicate payments queued, 932.51',
       CASE WHEN COUNT(*) = 5 AND SUM(amount) = 932.51 THEN 'PASS' ELSE 'FAIL' END,
       CONCAT(COUNT(*), ' / ', SUM(amount))
FROM refund_queue;

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'SUP-9 no tax rate above 1',
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END, CONCAT(COUNT(*), ' left')
FROM invoices WHERE tax_rate > 1;

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'SUP-10 no names with extra spaces',
       CASE WHEN COUNT(*) = 0 THEN 'PASS' ELSE 'FAIL' END, CONCAT(COUNT(*), ' left')
FROM customers
WHERE DATALENGTH(first_name) <> DATALENGTH(TRIM(first_name))
   OR DATALENGTH(last_name) <> DATALENGTH(TRIM(last_name));

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'same totals as the DuckDB casebook (254 logged changes)',
       CASE WHEN COUNT(*) = 254 THEN 'PASS' ELSE 'FAIL' END, CONCAT(COUNT(*), ' log rows')
FROM corrections_log;

-- 3. Running everything again changes nothing
EXEC dbo.usp_merge_duplicate_customers 'SUP-1', 0;
EXEC dbo.usp_recalculate_invoice_totals 'SUP-2', 0;
EXEC dbo.usp_import_customers 'SUP-4', 2, 0;
EXEC dbo.usp_close_paid_invoices 'SUP-5', 0;
EXEC dbo.usp_reassign_inactive_tech_jobs 'SUP-6', 0;
EXEC dbo.usp_queue_duplicate_payments 'SUP-8', 5, 0;
EXEC dbo.usp_fix_tax_rate 'SUP-9', 2, 0;
EXEC dbo.usp_trim_customer_names 'SUP-10', 0;

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'second run changes nothing',
       CASE WHEN (SELECT COUNT(*) FROM corrections_log) = 254 AND (SELECT COUNT(*) FROM customers) = 578
            THEN 'PASS' ELSE 'FAIL' END,
       CONCAT((SELECT COUNT(*) FROM corrections_log), ' log rows');

-- 4. Legacy payment procedure: reproduce the bug, then check the fix
DECLARE @inv INT, @tot DECIMAL(10,2), @inv2 INT, @tot2 DECIMAL(10,2);

SELECT @inv = MIN(i.invoice_id) FROM invoices i
WHERE i.status = 'open' AND NOT EXISTS (SELECT 1 FROM payments p WHERE p.invoice_id = i.invoice_id);
SELECT @tot = total FROM invoices WHERE invoice_id = @inv;
EXEC dbo.usp_apply_payment @inv, @tot, 'card';

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'legacy: full payment leaves the invoice open (bug reproduced)',
       CASE WHEN status = 'open' THEN 'PASS' ELSE 'FAIL' END, CONCAT('invoice ', @inv, ' is ', status)
FROM invoices WHERE invoice_id = @inv;

EXEC dbo.usp_apply_payment @inv, @tot, 'card';
INSERT INTO dbo.test_results (test, result, detail)
SELECT 'legacy: a double click saves a second payment (bug reproduced)',
       CASE WHEN COUNT(*) = 2 THEN 'PASS' ELSE 'FAIL' END, CONCAT(COUNT(*), ' payments')
FROM payments WHERE invoice_id = @inv;

SELECT @inv2 = MIN(i.invoice_id) FROM invoices i
WHERE i.status = 'open' AND NOT EXISTS (SELECT 1 FROM payments p WHERE p.invoice_id = i.invoice_id);
SELECT @tot2 = total FROM invoices WHERE invoice_id = @inv2;
EXEC dbo.usp_apply_payment_v2 @inv2, @tot2, 'card';

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'fixed: full payment closes the invoice',
       CASE WHEN status = 'paid' THEN 'PASS' ELSE 'FAIL' END, CONCAT('invoice ', @inv2, ' is ', status)
FROM invoices WHERE invoice_id = @inv2;

-- 5. UTC-date filter vs local-date filter, San Diego, 15 Dec 2026
INSERT INTO dbo.test_results (test, result, detail)
SELECT 'UTC-date and local-date filters give different San Diego routes',
       CASE WHEN legacy_jobs <> fixed_jobs THEN 'PASS' ELSE 'FAIL' END,
       CONCAT(legacy_jobs, ' vs ', fixed_jobs, ' jobs')
FROM (SELECT
        (SELECT COUNT(*) FROM appointments a JOIN customers c ON c.customer_id = a.customer_id
         WHERE c.branch_id = 3 AND CAST(a.scheduled_at_utc AS DATE) = '2026-12-15' AND a.status <> 'cancelled') AS legacy_jobs,
        (SELECT COUNT(*) FROM appointments a JOIN customers c ON c.customer_id = a.customer_id
         WHERE c.branch_id = 3 AND a.scheduled_at_utc >= '2026-12-15 08:00:00'
           AND a.scheduled_at_utc < '2026-12-16 08:00:00' AND a.status <> 'cancelled') AS fixed_jobs) x;

-- 6. Daylight saving: San Diego moves its clocks, Phoenix does not
INSERT INTO dbo.test_results (test, result, detail)
SELECT 'San Diego midnight is 07:00 UTC in July, 08:00 UTC in December',
       CASE WHEN s = '2026-07-15 07:00:00' AND w = '2026-12-15 08:00:00' THEN 'PASS' ELSE 'FAIL' END,
       CONCAT(CONVERT(VARCHAR(19), s, 120), ' / ', CONVERT(VARCHAR(19), w, 120))
FROM (SELECT dbo.fn_local_to_utc(3, '2026-07-15 00:00:00') AS s, dbo.fn_local_to_utc(3, '2026-12-15 00:00:00') AS w) x;

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'Phoenix midnight is 07:00 UTC all year',
       CASE WHEN s = '2026-07-15 07:00:00' AND w = '2026-12-15 07:00:00' THEN 'PASS' ELSE 'FAIL' END,
       CONCAT(CONVERT(VARCHAR(19), s, 120), ' / ', CONVERT(VARCHAR(19), w, 120))
FROM (SELECT dbo.fn_local_to_utc(1, '2026-07-15 00:00:00') AS s, dbo.fn_local_to_utc(1, '2026-12-15 00:00:00') AS w) x;

INSERT INTO dbo.test_results (test, result, detail)
SELECT 'route day when the clocks go back (1 Nov 2026) is 25 hours in Dallas',
       CASE WHEN h = 25 THEN 'PASS' ELSE 'FAIL' END, CONCAT(h, ' hours')
FROM (SELECT DATEDIFF(HOUR, dbo.fn_local_to_utc(2, '2026-11-01 00:00:00'),
                            dbo.fn_local_to_utc(2, '2026-11-02 00:00:00')) AS h) x;

SELECT test_no, test, result, detail FROM dbo.test_results ORDER BY test_no;
GO
