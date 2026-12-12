-- Tests for the MySQL procedures. Run on a freshly loaded database:
--   01_schema.sql, 02_seed.sql, 03_procedures.sql, legacy/mysql_legacy.sql, then this file.
-- Every row of the final result should say PASS.

USE support_desk;

DROP TABLE IF EXISTS test_results;
CREATE TABLE test_results (test_no INT AUTO_INCREMENT PRIMARY KEY, test VARCHAR(120), result VARCHAR(4), detail VARCHAR(120));

-- 1. A dry run of every procedure changes nothing
CALL usp_merge_duplicate_customers('SUP-1', 1);
CALL usp_recalculate_invoice_totals('SUP-2', 1);
CALL usp_import_customers('SUP-4', 2, 1);
CALL usp_close_paid_invoices('SUP-5', 1);
CALL usp_reassign_inactive_tech_jobs('SUP-6', 1);
CALL usp_queue_duplicate_payments('SUP-8', 5, 1);
CALL usp_fix_tax_rate('SUP-9', 2, 1);
CALL usp_trim_customer_names('SUP-10', 1);

INSERT INTO test_results (test, result, detail)
SELECT 'dry runs change nothing',
       IF((SELECT COUNT(*) FROM corrections_log) = 0 AND (SELECT COUNT(*) FROM refund_queue) = 0
          AND (SELECT COUNT(*) FROM customers) = 527, 'PASS', 'FAIL'),
       CONCAT((SELECT COUNT(*) FROM corrections_log), ' log rows');

-- 2. Real runs, in ticket order
CALL usp_merge_duplicate_customers('SUP-1', 0);
CALL usp_recalculate_invoice_totals('SUP-2', 0);
CALL usp_import_customers('SUP-4', 2, 0);
CALL usp_close_paid_invoices('SUP-5', 0);
CALL usp_reassign_inactive_tech_jobs('SUP-6', 0);
CALL usp_queue_duplicate_payments('SUP-8', 5, 0);
CALL usp_fix_tax_rate('SUP-9', 2, 0);
CALL usp_trim_customer_names('SUP-10', 0);

INSERT INTO test_results (test, result, detail)
SELECT 'SUP-1 no active duplicate emails left',
       IF(COUNT(*) = 0, 'PASS', 'FAIL'), CONCAT(COUNT(*), ' left')
FROM (SELECT LOWER(TRIM(email)) FROM customers WHERE status = 'active'
      GROUP BY LOWER(TRIM(email)) HAVING COUNT(*) > 1) x;

INSERT INTO test_results (test, result, detail)
SELECT 'SUP-1 John Davis has all 3 invoices on 1047',
       IF(COUNT(*) = 3, 'PASS', 'FAIL'), CONCAT(COUNT(*), ' invoices')
FROM invoices WHERE customer_id = 1047;

INSERT INTO test_results (test, result, detail)
SELECT 'SUP-2 every invoice header matches its lines',
       IF(COUNT(*) = 0, 'PASS', 'FAIL'), CONCAT(COUNT(*), ' mismatches')
FROM (SELECT i.invoice_id FROM invoices i JOIN invoice_lines l ON l.invoice_id = i.invoice_id
      GROUP BY i.invoice_id, i.subtotal HAVING ABS(i.subtotal - SUM(l.line_total)) > 0.005) x;

INSERT INTO test_results (test, result, detail)
SELECT 'SUP-4 51 rows loaded, 9 sent back',
       IF(SUM(customer_id IS NOT NULL) = 51 AND SUM(result LIKE 'reject%') = 9, 'PASS', 'FAIL'),
       CONCAT(SUM(customer_id IS NOT NULL), ' loaded, ', SUM(result LIKE 'reject%'), ' rejected')
FROM import_results;

INSERT INTO test_results (test, result, detail)
SELECT 'SUP-5 no open invoice is paid in full',
       IF(COUNT(*) = 0, 'PASS', 'FAIL'), CONCAT(COUNT(*), ' left')
FROM (SELECT i.invoice_id FROM invoices i JOIN payments p ON p.invoice_id = i.invoice_id
      WHERE i.status = 'open' GROUP BY i.invoice_id, i.total HAVING SUM(p.amount) >= i.total) x;

INSERT INTO test_results (test, result, detail)
SELECT 'SUP-6 no scheduled job on an inactive tech',
       IF(COUNT(*) = 0, 'PASS', 'FAIL'), CONCAT(COUNT(*), ' left')
FROM appointments a JOIN technicians t ON t.tech_id = a.tech_id
WHERE t.status = 'inactive' AND a.status = 'scheduled';

INSERT INTO test_results (test, result, detail)
SELECT 'SUP-8 5 duplicate payments queued, 932.51',
       IF(COUNT(*) = 5 AND SUM(amount) = 932.51, 'PASS', 'FAIL'), CONCAT(COUNT(*), ' / ', SUM(amount))
FROM refund_queue;

INSERT INTO test_results (test, result, detail)
SELECT 'SUP-9 no tax rate above 1',
       IF(COUNT(*) = 0, 'PASS', 'FAIL'), CONCAT(COUNT(*), ' left')
FROM invoices WHERE tax_rate > 1;

INSERT INTO test_results (test, result, detail)
SELECT 'SUP-10 no names with extra spaces',
       IF(COUNT(*) = 0, 'PASS', 'FAIL'), CONCAT(COUNT(*), ' left')
FROM customers
WHERE CHAR_LENGTH(first_name) <> CHAR_LENGTH(TRIM(first_name))
   OR CHAR_LENGTH(last_name) <> CHAR_LENGTH(TRIM(last_name));

INSERT INTO test_results (test, result, detail)
SELECT 'same totals as the DuckDB casebook (254 logged changes)',
       IF(COUNT(*) = 254, 'PASS', 'FAIL'), CONCAT(COUNT(*), ' log rows')
FROM corrections_log;

-- 3. Running everything again changes nothing
CALL usp_merge_duplicate_customers('SUP-1', 0);
CALL usp_recalculate_invoice_totals('SUP-2', 0);
CALL usp_import_customers('SUP-4', 2, 0);
CALL usp_close_paid_invoices('SUP-5', 0);
CALL usp_reassign_inactive_tech_jobs('SUP-6', 0);
CALL usp_queue_duplicate_payments('SUP-8', 5, 0);
CALL usp_fix_tax_rate('SUP-9', 2, 0);
CALL usp_trim_customer_names('SUP-10', 0);

INSERT INTO test_results (test, result, detail)
SELECT 'second run changes nothing',
       IF((SELECT COUNT(*) FROM corrections_log) = 254 AND (SELECT COUNT(*) FROM customers) = 578, 'PASS', 'FAIL'),
       CONCAT((SELECT COUNT(*) FROM corrections_log), ' log rows');

-- 4. Legacy payment procedure: reproduce the bug, then check the fix
SET @inv := (SELECT MIN(i.invoice_id) FROM invoices i
             WHERE i.status = 'open' AND NOT EXISTS (SELECT 1 FROM payments p WHERE p.invoice_id = i.invoice_id));
SET @tot := (SELECT total FROM invoices WHERE invoice_id = @inv);
CALL usp_apply_payment(@inv, @tot, 'card');

INSERT INTO test_results (test, result, detail)
SELECT 'legacy: full payment leaves the invoice open (bug reproduced)',
       IF(status = 'open', 'PASS', 'FAIL'), CONCAT('invoice ', @inv, ' is ', status)
FROM invoices WHERE invoice_id = @inv;

CALL usp_apply_payment(@inv, @tot, 'card');
INSERT INTO test_results (test, result, detail)
SELECT 'legacy: a double click saves a second payment (bug reproduced)',
       IF(COUNT(*) = 2, 'PASS', 'FAIL'), CONCAT(COUNT(*), ' payments')
FROM payments WHERE invoice_id = @inv;

SET @inv2 := (SELECT MIN(i.invoice_id) FROM invoices i
              WHERE i.status = 'open' AND NOT EXISTS (SELECT 1 FROM payments p WHERE p.invoice_id = i.invoice_id));
SET @tot2 := (SELECT total FROM invoices WHERE invoice_id = @inv2);
CALL usp_apply_payment_v2(@inv2, @tot2, 'card');

INSERT INTO test_results (test, result, detail)
SELECT 'fixed: full payment closes the invoice',
       IF(status = 'paid', 'PASS', 'FAIL'), CONCAT('invoice ', @inv2, ' is ', status)
FROM invoices WHERE invoice_id = @inv2;

-- 5. Legacy route report vs fixed one, San Diego, 15 Dec 2026
INSERT INTO test_results (test, result, detail)
SELECT 'UTC-date and local-date filters give different San Diego routes',
       IF(legacy_jobs <> fixed_jobs, 'PASS', 'FAIL'), CONCAT(legacy_jobs, ' vs ', fixed_jobs, ' jobs')
FROM (SELECT
        (SELECT COUNT(*) FROM appointments a JOIN customers c ON c.customer_id = a.customer_id
         WHERE c.branch_id = 3 AND DATE(a.scheduled_at_utc) = '2026-12-15' AND a.status <> 'cancelled') AS legacy_jobs,
        (SELECT COUNT(*) FROM appointments a JOIN customers c ON c.customer_id = a.customer_id
         WHERE c.branch_id = 3 AND a.scheduled_at_utc >= '2026-12-15 08:00:00'
           AND a.scheduled_at_utc < '2026-12-16 08:00:00' AND a.status <> 'cancelled') AS fixed_jobs) x;

-- 6. Daylight saving: the same local midnight is a different UTC hour in summer and
--    winter for San Diego, but not for Phoenix (Arizona doesn't change its clocks)
INSERT INTO test_results (test, result, detail)
SELECT 'San Diego midnight is 07:00 UTC in July, 08:00 UTC in December',
       IF(s = '2026-07-15 07:00:00' AND w = '2026-12-15 08:00:00', 'PASS', 'FAIL'), CONCAT(s, ' / ', w)
FROM (SELECT fn_local_to_utc(3, '2026-07-15 00:00:00') AS s, fn_local_to_utc(3, '2026-12-15 00:00:00') AS w) x;

INSERT INTO test_results (test, result, detail)
SELECT 'Phoenix midnight is 07:00 UTC all year',
       IF(s = '2026-07-15 07:00:00' AND w = '2026-12-15 07:00:00', 'PASS', 'FAIL'), CONCAT(s, ' / ', w)
FROM (SELECT fn_local_to_utc(1, '2026-07-15 00:00:00') AS s, fn_local_to_utc(1, '2026-12-15 00:00:00') AS w) x;

INSERT INTO test_results (test, result, detail)
SELECT 'route day when the clocks go back (1 Nov 2026) is 25 hours in Dallas',
       IF(h = 25, 'PASS', 'FAIL'), CONCAT(h, ' hours')
FROM (SELECT TIMESTAMPDIFF(HOUR, fn_local_to_utc(2, '2026-11-01 00:00:00'),
                                 fn_local_to_utc(2, '2026-11-02 00:00:00')) AS h) x;

SELECT test_no, test, result, detail FROM test_results ORDER BY test_no;
