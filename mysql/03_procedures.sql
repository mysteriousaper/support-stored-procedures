-- Fix procedures for the support desk (MySQL 8).
-- Every procedure takes a ticket number and a dry-run flag:
--   p_dry_run = 1  shows what would change and changes nothing
--   p_dry_run = 0  logs every change to corrections_log, then makes it, in one transaction
-- Running a procedure a second time changes nothing, because the problem is already gone.

USE support_desk;
DELIMITER $$

-- SUP-1: the same customer saved twice. Keep the older record, move history to it.
DROP PROCEDURE IF EXISTS usp_merge_duplicate_customers $$
CREATE PROCEDURE usp_merge_duplicate_customers(IN p_ticket VARCHAR(20), IN p_dry_run TINYINT)
BEGIN
    DECLARE v_pairs INT DEFAULT 0;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    -- Same email once case and spaces are ignored. Groups of more than two
    -- need a person to look at them, so only clear pairs are merged here.
    DROP TEMPORARY TABLE IF EXISTS tmp_dup;
    CREATE TEMPORARY TABLE tmp_dup AS
    SELECT MIN(customer_id) AS keep_id,
           MAX(customer_id) AS duplicate_id,
           LOWER(TRIM(email)) AS email_clean
    FROM customers
    WHERE status = 'active'
    GROUP BY LOWER(TRIM(email))
    HAVING COUNT(*) = 2;

    SELECT COUNT(*) INTO v_pairs FROM tmp_dup;

    IF p_dry_run = 1 THEN
        SELECT d.keep_id, d.duplicate_id, d.email_clean,
               (SELECT COUNT(*) FROM appointments a WHERE a.customer_id = d.duplicate_id) AS appointments_to_move,
               (SELECT COUNT(*) FROM invoices i WHERE i.customer_id = d.duplicate_id) AS invoices_to_move
        FROM tmp_dup d
        ORDER BY d.keep_id;
    ELSE
        START TRANSACTION;

        INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
        SELECT p_ticket, 'appointments', a.appointment_id, 'customer_id',
               CAST(a.customer_id AS CHAR), CAST(d.keep_id AS CHAR), 'moved from duplicate record'
        FROM appointments a
        JOIN tmp_dup d ON a.customer_id = d.duplicate_id;

        INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
        SELECT p_ticket, 'invoices', i.invoice_id, 'customer_id',
               CAST(i.customer_id AS CHAR), CAST(d.keep_id AS CHAR), 'moved from duplicate record'
        FROM invoices i
        JOIN tmp_dup d ON i.customer_id = d.duplicate_id;

        INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
        SELECT p_ticket, 'customers', c.customer_id, 'status',
               c.status, 'merged', CONCAT('merged into ', d.keep_id)
        FROM customers c
        JOIN tmp_dup d ON c.customer_id = d.duplicate_id;

        UPDATE appointments a JOIN tmp_dup d ON a.customer_id = d.duplicate_id
        SET a.customer_id = d.keep_id;

        UPDATE invoices i JOIN tmp_dup d ON i.customer_id = d.duplicate_id
        SET i.customer_id = d.keep_id;

        UPDATE customers c JOIN tmp_dup d ON c.customer_id = d.duplicate_id
        SET c.status = 'merged';

        COMMIT;
    END IF;

    SELECT 'usp_merge_duplicate_customers' AS procedure_name, p_dry_run AS dry_run, v_pairs AS records_found;
    DROP TEMPORARY TABLE IF EXISTS tmp_dup;
END $$


-- SUP-2: invoice header does not match the sum of its lines. The lines are the truth.
DROP PROCEDURE IF EXISTS usp_recalculate_invoice_totals $$
CREATE PROCEDURE usp_recalculate_invoice_totals(IN p_ticket VARCHAR(20), IN p_dry_run TINYINT)
BEGIN
    DECLARE v_found INT DEFAULT 0;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    DROP TEMPORARY TABLE IF EXISTS tmp_inv;
    CREATE TEMPORARY TABLE tmp_inv AS
    SELECT i.invoice_id,
           i.status,
           i.total AS old_total,
           SUM(l.line_total) AS new_subtotal,
           ROUND(SUM(l.line_total) * i.tax_rate, 2) AS new_tax,
           SUM(l.line_total) + ROUND(SUM(l.line_total) * i.tax_rate, 2) AS new_total
    FROM invoices i
    JOIN invoice_lines l ON l.invoice_id = i.invoice_id
    GROUP BY i.invoice_id, i.status, i.total, i.subtotal, i.tax_rate
    HAVING ABS(i.subtotal - SUM(l.line_total)) > 0.005;

    SELECT COUNT(*) INTO v_found FROM tmp_inv;

    IF p_dry_run = 1 THEN
        SELECT invoice_id, status, old_total, new_total,
               CASE WHEN status = 'paid' THEN old_total - new_total ELSE 0 END AS refund_due
        FROM tmp_inv
        ORDER BY invoice_id;
    ELSE
        START TRANSACTION;

        INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
        SELECT p_ticket, 'invoices', invoice_id, 'total',
               CAST(old_total AS CHAR), CAST(new_total AS CHAR),
               CASE WHEN status = 'paid'
                    THEN CONCAT('recalculated from lines - customer overpaid, refund ', old_total - new_total)
                    ELSE 'recalculated from lines' END
        FROM tmp_inv;

        UPDATE invoices i JOIN tmp_inv t ON i.invoice_id = t.invoice_id
        SET i.subtotal = t.new_subtotal,
            i.tax_amount = t.new_tax,
            i.total = t.new_total;

        COMMIT;
    END IF;

    SELECT 'usp_recalculate_invoice_totals' AS procedure_name, p_dry_run AS dry_run, v_found AS records_found;
    DROP TEMPORARY TABLE IF EXISTS tmp_inv;
END $$


-- SUP-5: paid in full but the invoice still says open.
DROP PROCEDURE IF EXISTS usp_close_paid_invoices $$
CREATE PROCEDURE usp_close_paid_invoices(IN p_ticket VARCHAR(20), IN p_dry_run TINYINT)
BEGIN
    DECLARE v_found INT DEFAULT 0;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    DROP TEMPORARY TABLE IF EXISTS tmp_paid;
    CREATE TEMPORARY TABLE tmp_paid AS
    SELECT i.invoice_id, i.total, SUM(p.amount) AS paid
    FROM invoices i
    JOIN payments p ON p.invoice_id = i.invoice_id
    WHERE i.status = 'open'
    GROUP BY i.invoice_id, i.total
    HAVING SUM(p.amount) >= i.total;

    SELECT COUNT(*) INTO v_found FROM tmp_paid;

    IF p_dry_run = 1 THEN
        SELECT * FROM tmp_paid ORDER BY invoice_id;
    ELSE
        START TRANSACTION;

        INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
        SELECT p_ticket, 'invoices', invoice_id, 'status', 'open', 'paid',
               'paid in full but still open - customer may have had a late notice'
        FROM tmp_paid;

        UPDATE invoices i JOIN tmp_paid t ON i.invoice_id = t.invoice_id
        SET i.status = 'paid';

        COMMIT;
    END IF;

    SELECT 'usp_close_paid_invoices' AS procedure_name, p_dry_run AS dry_run, v_found AS records_found;
    DROP TEMPORARY TABLE IF EXISTS tmp_paid;
END $$


-- SUP-8: the same card payment saved twice. Payments are never deleted:
-- the second one goes to the refund queue.
DROP PROCEDURE IF EXISTS usp_queue_duplicate_payments $$
CREATE PROCEDURE usp_queue_duplicate_payments(IN p_ticket VARCHAR(20), IN p_window_minutes INT, IN p_dry_run TINYINT)
BEGIN
    DECLARE v_found INT DEFAULT 0;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    DROP TEMPORARY TABLE IF EXISTS tmp_double;
    CREATE TEMPORARY TABLE tmp_double AS
    SELECT p2.payment_id, p2.invoice_id, p2.amount,
           CONCAT('duplicate of payment ', p1.payment_id) AS reason
    FROM payments p1
    JOIN payments p2
      ON  p2.invoice_id = p1.invoice_id
      AND p2.amount = p1.amount
      AND p2.method = p1.method
      AND p2.payment_id > p1.payment_id
      AND p2.paid_at >= p1.paid_at
      AND p2.paid_at <= p1.paid_at + INTERVAL p_window_minutes MINUTE
    WHERE NOT EXISTS (SELECT 1 FROM refund_queue r WHERE r.payment_id = p2.payment_id);

    SELECT COUNT(*) INTO v_found FROM tmp_double;

    IF p_dry_run = 1 THEN
        SELECT * FROM tmp_double ORDER BY invoice_id;
    ELSE
        START TRANSACTION;

        INSERT INTO refund_queue (payment_id, invoice_id, amount, reason)
        SELECT payment_id, invoice_id, amount, reason FROM tmp_double;

        INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
        SELECT p_ticket, 'payments', payment_id, 'refund_queue', NULL, CAST(amount AS CHAR), reason
        FROM tmp_double;

        COMMIT;
    END IF;

    SELECT 'usp_queue_duplicate_payments' AS procedure_name, p_dry_run AS dry_run, v_found AS records_found;
    DROP TEMPORARY TABLE IF EXISTS tmp_double;
END $$


-- SUP-6: upcoming jobs still assigned to a technician who left.
-- Shares them in date order among the active technicians of the same office.
DROP PROCEDURE IF EXISTS usp_reassign_inactive_tech_jobs $$
CREATE PROCEDURE usp_reassign_inactive_tech_jobs(IN p_ticket VARCHAR(20), IN p_dry_run TINYINT)
BEGIN
    DECLARE v_found INT DEFAULT 0;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    DROP TEMPORARY TABLE IF EXISTS tmp_move;
    CREATE TEMPORARY TABLE tmp_move AS
    SELECT j.appointment_id, j.old_tech, a.tech_id AS new_tech
    FROM (
        SELECT ap.appointment_id, ap.tech_id AS old_tech, t.branch_id,
               ROW_NUMBER() OVER (PARTITION BY t.branch_id ORDER BY ap.scheduled_at_utc, ap.appointment_id) AS job_no
        FROM appointments ap
        JOIN technicians t ON t.tech_id = ap.tech_id
        WHERE t.status = 'inactive' AND ap.status = 'scheduled'
    ) j
    JOIN (
        SELECT tech_id, branch_id,
               ROW_NUMBER() OVER (PARTITION BY branch_id ORDER BY tech_id) AS tech_no,
               COUNT(*) OVER (PARTITION BY branch_id) AS techs_in_branch
        FROM technicians
        WHERE status = 'active'
    ) a ON a.branch_id = j.branch_id
       AND a.tech_no = MOD(j.job_no - 1, a.techs_in_branch) + 1;

    SELECT COUNT(*) INTO v_found FROM tmp_move;

    IF p_dry_run = 1 THEN
        SELECT * FROM tmp_move ORDER BY appointment_id;
    ELSE
        START TRANSACTION;

        INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
        SELECT p_ticket, 'appointments', appointment_id, 'tech_id',
               CAST(old_tech AS CHAR), CAST(new_tech AS CHAR), 'technician is inactive'
        FROM tmp_move;

        UPDATE appointments ap JOIN tmp_move m ON ap.appointment_id = m.appointment_id
        SET ap.tech_id = m.new_tech;

        COMMIT;
    END IF;

    SELECT 'usp_reassign_inactive_tech_jobs' AS procedure_name, p_dry_run AS dry_run, v_found AS records_found;
    DROP TEMPORARY TABLE IF EXISTS tmp_move;
END $$


-- SUP-9: tax rate typed as a percent (8.25) instead of a decimal (0.0825).
-- The office's correct rate is taken from branches, not typed in again.
DROP PROCEDURE IF EXISTS usp_fix_tax_rate $$
CREATE PROCEDURE usp_fix_tax_rate(IN p_ticket VARCHAR(20), IN p_branch_id INT, IN p_dry_run TINYINT)
BEGIN
    DECLARE v_found INT DEFAULT 0;
    DECLARE v_rate DECIMAL(8,4);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    SELECT sales_tax_rate INTO v_rate FROM branches WHERE branch_id = p_branch_id;
    IF v_rate IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Unknown branch_id';
    END IF;

    DROP TEMPORARY TABLE IF EXISTS tmp_tax;
    CREATE TEMPORARY TABLE tmp_tax AS
    SELECT i.invoice_id, i.tax_rate AS old_rate, i.total AS old_total,
           ROUND(i.subtotal * v_rate, 2) AS new_tax,
           i.subtotal + ROUND(i.subtotal * v_rate, 2) AS new_total
    FROM invoices i
    JOIN customers c ON c.customer_id = i.customer_id
    WHERE c.branch_id = p_branch_id
      AND i.tax_rate > 1;          -- only the percent typo, nothing else

    SELECT COUNT(*) INTO v_found FROM tmp_tax;

    IF p_dry_run = 1 THEN
        SELECT * FROM tmp_tax ORDER BY invoice_id;
    ELSE
        START TRANSACTION;

        INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
        SELECT p_ticket, 'invoices', invoice_id, 'tax_rate / total',
               CONCAT(old_rate, ' / ', old_total), CONCAT(v_rate, ' / ', new_total),
               'tax rate entered as a percent'
        FROM tmp_tax;

        UPDATE invoices i JOIN tmp_tax t ON i.invoice_id = t.invoice_id
        SET i.tax_rate = v_rate,
            i.tax_amount = t.new_tax,
            i.total = t.new_total;

        COMMIT;
    END IF;

    SELECT 'usp_fix_tax_rate' AS procedure_name, p_dry_run AS dry_run, v_found AS records_found;
    DROP TEMPORARY TABLE IF EXISTS tmp_tax;
END $$


-- SUP-10: spaces before or after a name make exact search miss the customer.
DROP PROCEDURE IF EXISTS usp_trim_customer_names $$
CREATE PROCEDURE usp_trim_customer_names(IN p_ticket VARCHAR(20), IN p_dry_run TINYINT)
BEGIN
    DECLARE v_found INT DEFAULT 0;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    -- CHAR_LENGTH counts trailing spaces, so this works whatever the column collation is.
    DROP TEMPORARY TABLE IF EXISTS tmp_names;
    CREATE TEMPORARY TABLE tmp_names AS
    SELECT customer_id, first_name, last_name
    FROM customers
    WHERE CHAR_LENGTH(first_name) <> CHAR_LENGTH(TRIM(first_name))
       OR CHAR_LENGTH(last_name) <> CHAR_LENGTH(TRIM(last_name));

    SELECT COUNT(*) INTO v_found FROM tmp_names;

    IF p_dry_run = 1 THEN
        SELECT customer_id, CONCAT('[', first_name, ']') AS first_name, CONCAT('[', last_name, ']') AS last_name
        FROM tmp_names ORDER BY customer_id;
    ELSE
        START TRANSACTION;

        INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
        SELECT p_ticket, 'customers', customer_id, 'first_name', first_name, TRIM(first_name), 'removed extra spaces'
        FROM tmp_names WHERE CHAR_LENGTH(first_name) <> CHAR_LENGTH(TRIM(first_name));

        INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
        SELECT p_ticket, 'customers', customer_id, 'last_name', last_name, TRIM(last_name), 'removed extra spaces'
        FROM tmp_names WHERE CHAR_LENGTH(last_name) <> CHAR_LENGTH(TRIM(last_name));

        UPDATE customers c JOIN tmp_names n ON c.customer_id = n.customer_id
        SET c.first_name = TRIM(c.first_name),
            c.last_name = TRIM(c.last_name);

        COMMIT;
    END IF;

    SELECT 'usp_trim_customer_names' AS procedure_name, p_dry_run AS dry_run, v_found AS records_found;
    DROP TEMPORARY TABLE IF EXISTS tmp_names;
END $$


-- SUP-4: check a client's customer list row by row, load the good rows,
-- and keep a reason for every row that has to go back to the office.
DROP PROCEDURE IF EXISTS usp_import_customers $$
CREATE PROCEDURE usp_import_customers(IN p_ticket VARCHAR(20), IN p_branch_id INT, IN p_dry_run TINYINT)
BEGIN
    DECLARE v_max_id INT;
    DECLARE v_loaded INT DEFAULT 0;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    -- rows already loaded by an earlier run are skipped, so a rerun never loads twice
    DROP TEMPORARY TABLE IF EXISTS tmp_check;
    CREATE TEMPORARY TABLE tmp_check AS
    SELECT r.*,
           CASE
               WHEN r.zip IS NULL OR TRIM(r.zip) = '' THEN 'reject: missing zip'
               WHEN r.email IS NULL OR r.email NOT LIKE '%_@_%._%' THEN 'reject: invalid email'
               WHEN EXISTS (SELECT 1 FROM customers c WHERE LOWER(TRIM(c.email)) = LOWER(TRIM(r.email)))
                    THEN 'reject: already a customer'
               WHEN UPPER(TRIM(r.state)) IN ('TEXAS', 'ARIZONA', 'CALIFORNIA') THEN 'fix: state written in full'
               WHEN CHAR_LENGTH(TRIM(r.state)) <> 2 THEN 'reject: unknown state'
               ELSE 'ok'
           END AS result
    FROM import_batch r
    WHERE r.row_num NOT IN (SELECT row_num FROM import_results WHERE customer_id IS NOT NULL);

    IF p_dry_run = 1 THEN
        SELECT result, COUNT(*) AS n_rows FROM tmp_check GROUP BY result ORDER BY result;
    ELSE
        SELECT MAX(customer_id) INTO v_max_id FROM customers;

        DROP TEMPORARY TABLE IF EXISTS tmp_load;
        CREATE TEMPORARY TABLE tmp_load AS
        SELECT v_max_id + ROW_NUMBER() OVER (ORDER BY row_num) AS new_id, row_num, first_name, last_name,
               NULLIF(TRIM(company_name), '') AS company_name, LOWER(TRIM(email)) AS email, phone, address, city,
               CASE UPPER(TRIM(state))
                   WHEN 'TEXAS' THEN 'TX' WHEN 'ARIZONA' THEN 'AZ' WHEN 'CALIFORNIA' THEN 'CA'
                   ELSE UPPER(TRIM(state)) END AS state,
               zip, result
        FROM tmp_check
        WHERE result = 'ok' OR result LIKE 'fix%';

        START TRANSACTION;

        INSERT INTO customers (customer_id, first_name, last_name, company_name, email, phone, address, city,
                               state, zip, branch_id, status, created_at)
        SELECT new_id, first_name, last_name, company_name, email, phone, address, city, state, zip,
               p_branch_id, 'active', CURRENT_DATE
        FROM tmp_load;

        INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
        SELECT p_ticket, 'customers', new_id, 'all', NULL, CONCAT('imported from row ', row_num),
               CASE WHEN result LIKE 'fix%' THEN 'state corrected' ELSE 'clean row' END
        FROM tmp_load;

        INSERT INTO import_results (row_num, result, customer_id)
        SELECT c.row_num, c.result, l.new_id
        FROM tmp_check c
        LEFT JOIN tmp_load l ON l.row_num = c.row_num
        ON DUPLICATE KEY UPDATE result = VALUES(result), customer_id = VALUES(customer_id);

        COMMIT;

        SELECT COUNT(*) INTO v_loaded FROM tmp_load;
        DROP TEMPORARY TABLE IF EXISTS tmp_load;
    END IF;

    SELECT 'usp_import_customers' AS procedure_name, p_dry_run AS dry_run, v_loaded AS records_loaded;
    DROP TEMPORARY TABLE IF EXISTS tmp_check;
END $$

DELIMITER ;
