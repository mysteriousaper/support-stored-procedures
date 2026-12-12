-- Fix procedures for the support desk (SQL Server 2017 or later, Express is fine).
-- Same procedures as mysql/03_procedures.sql, written in T-SQL:
--   @dry_run = 1  shows what would change and changes nothing
--   @dry_run = 0  logs every change to corrections_log, then makes it, in one transaction
-- XACT_ABORT plus TRY/CATCH means any error rolls the whole fix back.

USE support_desk;
GO

-- SUP-1: the same customer saved twice. Keep the older record, move history to it.
CREATE OR ALTER PROCEDURE dbo.usp_merge_duplicate_customers
    @ticket VARCHAR(20),
    @dry_run BIT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @pairs INT = 0;

    BEGIN TRY
        DROP TABLE IF EXISTS #dup;
        SELECT MIN(customer_id) AS keep_id,
               MAX(customer_id) AS duplicate_id,
               LOWER(TRIM(email)) AS email_clean
        INTO #dup
        FROM customers
        WHERE status = 'active'
        GROUP BY LOWER(TRIM(email))
        HAVING COUNT(*) = 2;

        SELECT @pairs = COUNT(*) FROM #dup;

        IF @dry_run = 1
        BEGIN
            SELECT d.keep_id, d.duplicate_id, d.email_clean,
                   (SELECT COUNT(*) FROM appointments a WHERE a.customer_id = d.duplicate_id) AS appointments_to_move,
                   (SELECT COUNT(*) FROM invoices i WHERE i.customer_id = d.duplicate_id) AS invoices_to_move
            FROM #dup d
            ORDER BY d.keep_id;
        END
        ELSE
        BEGIN
            BEGIN TRANSACTION;

            INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
            SELECT @ticket, 'appointments', a.appointment_id, 'customer_id',
                   CAST(a.customer_id AS VARCHAR(20)), CAST(d.keep_id AS VARCHAR(20)), 'moved from duplicate record'
            FROM appointments a
            JOIN #dup d ON a.customer_id = d.duplicate_id;

            INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
            SELECT @ticket, 'invoices', i.invoice_id, 'customer_id',
                   CAST(i.customer_id AS VARCHAR(20)), CAST(d.keep_id AS VARCHAR(20)), 'moved from duplicate record'
            FROM invoices i
            JOIN #dup d ON i.customer_id = d.duplicate_id;

            INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
            SELECT @ticket, 'customers', c.customer_id, 'status',
                   c.status, 'merged', CONCAT('merged into ', d.keep_id)
            FROM customers c
            JOIN #dup d ON c.customer_id = d.duplicate_id;

            UPDATE a SET a.customer_id = d.keep_id
            FROM appointments a JOIN #dup d ON a.customer_id = d.duplicate_id;

            UPDATE i SET i.customer_id = d.keep_id
            FROM invoices i JOIN #dup d ON i.customer_id = d.duplicate_id;

            UPDATE c SET c.status = 'merged'
            FROM customers c JOIN #dup d ON c.customer_id = d.duplicate_id;

            COMMIT TRANSACTION;
        END

        SELECT 'usp_merge_duplicate_customers' AS procedure_name, @dry_run AS dry_run, @pairs AS records_found;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO


-- SUP-2: invoice header does not match the sum of its lines. The lines are the truth.
CREATE OR ALTER PROCEDURE dbo.usp_recalculate_invoice_totals
    @ticket VARCHAR(20),
    @dry_run BIT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @found INT = 0;

    BEGIN TRY
        DROP TABLE IF EXISTS #inv;
        SELECT i.invoice_id,
               i.status,
               i.total AS old_total,
               SUM(l.line_total) AS new_subtotal,
               ROUND(SUM(l.line_total) * i.tax_rate, 2) AS new_tax,
               SUM(l.line_total) + ROUND(SUM(l.line_total) * i.tax_rate, 2) AS new_total
        INTO #inv
        FROM invoices i
        JOIN invoice_lines l ON l.invoice_id = i.invoice_id
        GROUP BY i.invoice_id, i.status, i.total, i.subtotal, i.tax_rate
        HAVING ABS(i.subtotal - SUM(l.line_total)) > 0.005;

        SELECT @found = COUNT(*) FROM #inv;

        IF @dry_run = 1
        BEGIN
            SELECT invoice_id, status, old_total, new_total,
                   CASE WHEN status = 'paid' THEN old_total - new_total ELSE 0 END AS refund_due
            FROM #inv
            ORDER BY invoice_id;
        END
        ELSE
        BEGIN
            BEGIN TRANSACTION;

            INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
            SELECT @ticket, 'invoices', invoice_id, 'total',
                   CAST(old_total AS VARCHAR(20)), CAST(new_total AS VARCHAR(20)),
                   CASE WHEN status = 'paid'
                        THEN CONCAT('recalculated from lines - customer overpaid, refund ', old_total - new_total)
                        ELSE 'recalculated from lines' END
            FROM #inv;

            UPDATE i
            SET i.subtotal = t.new_subtotal,
                i.tax_amount = t.new_tax,
                i.total = t.new_total
            FROM invoices i JOIN #inv t ON i.invoice_id = t.invoice_id;

            COMMIT TRANSACTION;
        END

        SELECT 'usp_recalculate_invoice_totals' AS procedure_name, @dry_run AS dry_run, @found AS records_found;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO


-- SUP-5: paid in full but the invoice still says open.
CREATE OR ALTER PROCEDURE dbo.usp_close_paid_invoices
    @ticket VARCHAR(20),
    @dry_run BIT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @found INT = 0;

    BEGIN TRY
        DROP TABLE IF EXISTS #paid;
        SELECT i.invoice_id, i.total, SUM(p.amount) AS paid
        INTO #paid
        FROM invoices i
        JOIN payments p ON p.invoice_id = i.invoice_id
        WHERE i.status = 'open'
        GROUP BY i.invoice_id, i.total
        HAVING SUM(p.amount) >= i.total;

        SELECT @found = COUNT(*) FROM #paid;

        IF @dry_run = 1
            SELECT * FROM #paid ORDER BY invoice_id;
        ELSE
        BEGIN
            BEGIN TRANSACTION;

            INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
            SELECT @ticket, 'invoices', invoice_id, 'status', 'open', 'paid',
                   'paid in full but still open - customer may have had a late notice'
            FROM #paid;

            UPDATE i SET i.status = 'paid'
            FROM invoices i JOIN #paid t ON i.invoice_id = t.invoice_id;

            COMMIT TRANSACTION;
        END

        SELECT 'usp_close_paid_invoices' AS procedure_name, @dry_run AS dry_run, @found AS records_found;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO


-- SUP-8: the same card payment saved twice. Payments are never deleted:
-- the second one goes to the refund queue.
CREATE OR ALTER PROCEDURE dbo.usp_queue_duplicate_payments
    @ticket VARCHAR(20),
    @window_minutes INT,
    @dry_run BIT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @found INT = 0;

    BEGIN TRY
        DROP TABLE IF EXISTS #double;
        SELECT p2.payment_id, p2.invoice_id, p2.amount,
               CONCAT('duplicate of payment ', p1.payment_id) AS reason
        INTO #double
        FROM payments p1
        JOIN payments p2
          ON  p2.invoice_id = p1.invoice_id
          AND p2.amount = p1.amount
          AND p2.method = p1.method
          AND p2.payment_id > p1.payment_id
          AND p2.paid_at >= p1.paid_at
          AND p2.paid_at <= DATEADD(MINUTE, @window_minutes, p1.paid_at)
        WHERE NOT EXISTS (SELECT 1 FROM refund_queue r WHERE r.payment_id = p2.payment_id);

        SELECT @found = COUNT(*) FROM #double;

        IF @dry_run = 1
            SELECT * FROM #double ORDER BY invoice_id;
        ELSE
        BEGIN
            BEGIN TRANSACTION;

            INSERT INTO refund_queue (payment_id, invoice_id, amount, reason)
            SELECT payment_id, invoice_id, amount, reason FROM #double;

            INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
            SELECT @ticket, 'payments', payment_id, 'refund_queue', NULL, CAST(amount AS VARCHAR(20)), reason
            FROM #double;

            COMMIT TRANSACTION;
        END

        SELECT 'usp_queue_duplicate_payments' AS procedure_name, @dry_run AS dry_run, @found AS records_found;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO


-- SUP-6: upcoming jobs still assigned to a technician who left.
-- Shares them in date order among the active technicians of the same office.
CREATE OR ALTER PROCEDURE dbo.usp_reassign_inactive_tech_jobs
    @ticket VARCHAR(20),
    @dry_run BIT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @found INT = 0;

    BEGIN TRY
        DROP TABLE IF EXISTS #move;
        WITH jobs AS (
            SELECT ap.appointment_id, ap.tech_id AS old_tech, t.branch_id,
                   ROW_NUMBER() OVER (PARTITION BY t.branch_id ORDER BY ap.scheduled_at_utc, ap.appointment_id) AS job_no
            FROM appointments ap
            JOIN technicians t ON t.tech_id = ap.tech_id
            WHERE t.status = 'inactive' AND ap.status = 'scheduled'
        ),
        active AS (
            SELECT tech_id, branch_id,
                   ROW_NUMBER() OVER (PARTITION BY branch_id ORDER BY tech_id) AS tech_no,
                   COUNT(*) OVER (PARTITION BY branch_id) AS techs_in_branch
            FROM technicians
            WHERE status = 'active'
        )
        SELECT j.appointment_id, j.old_tech, a.tech_id AS new_tech
        INTO #move
        FROM jobs j
        JOIN active a ON a.branch_id = j.branch_id
                     AND a.tech_no = (j.job_no - 1) % a.techs_in_branch + 1;

        SELECT @found = COUNT(*) FROM #move;

        IF @dry_run = 1
            SELECT * FROM #move ORDER BY appointment_id;
        ELSE
        BEGIN
            BEGIN TRANSACTION;

            INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
            SELECT @ticket, 'appointments', appointment_id, 'tech_id',
                   CAST(old_tech AS VARCHAR(20)), CAST(new_tech AS VARCHAR(20)), 'technician is inactive'
            FROM #move;

            UPDATE ap SET ap.tech_id = m.new_tech
            FROM appointments ap JOIN #move m ON ap.appointment_id = m.appointment_id;

            COMMIT TRANSACTION;
        END

        SELECT 'usp_reassign_inactive_tech_jobs' AS procedure_name, @dry_run AS dry_run, @found AS records_found;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO


-- SUP-9: tax rate typed as a percent (8.25) instead of a decimal (0.0825).
-- The office's correct rate is taken from branches, not typed in again.
CREATE OR ALTER PROCEDURE dbo.usp_fix_tax_rate
    @ticket VARCHAR(20),
    @branch_id INT,
    @dry_run BIT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @found INT = 0;
    DECLARE @rate DECIMAL(8,4);

    BEGIN TRY
        SELECT @rate = sales_tax_rate FROM branches WHERE branch_id = @branch_id;
        IF @rate IS NULL
            THROW 50001, 'Unknown branch_id', 1;

        DROP TABLE IF EXISTS #tax;
        SELECT i.invoice_id, i.tax_rate AS old_rate, i.total AS old_total,
               ROUND(i.subtotal * @rate, 2) AS new_tax,
               i.subtotal + ROUND(i.subtotal * @rate, 2) AS new_total
        INTO #tax
        FROM invoices i
        JOIN customers c ON c.customer_id = i.customer_id
        WHERE c.branch_id = @branch_id
          AND i.tax_rate > 1;          -- only the percent typo, nothing else

        SELECT @found = COUNT(*) FROM #tax;

        IF @dry_run = 1
            SELECT * FROM #tax ORDER BY invoice_id;
        ELSE
        BEGIN
            BEGIN TRANSACTION;

            INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
            SELECT @ticket, 'invoices', invoice_id, 'tax_rate / total',
                   CONCAT(old_rate, ' / ', old_total), CONCAT(@rate, ' / ', new_total),
                   'tax rate entered as a percent'
            FROM #tax;

            UPDATE i
            SET i.tax_rate = @rate,
                i.tax_amount = t.new_tax,
                i.total = t.new_total
            FROM invoices i JOIN #tax t ON i.invoice_id = t.invoice_id;

            COMMIT TRANSACTION;
        END

        SELECT 'usp_fix_tax_rate' AS procedure_name, @dry_run AS dry_run, @found AS records_found;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO


-- SUP-10: spaces before or after a name make exact search miss the customer.
-- In SQL Server, LEN() ignores trailing spaces and = treats 'Thompson ' and
-- 'Thompson' as equal, so DATALENGTH is used to see the spaces.
CREATE OR ALTER PROCEDURE dbo.usp_trim_customer_names
    @ticket VARCHAR(20),
    @dry_run BIT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @found INT = 0;

    BEGIN TRY
        DROP TABLE IF EXISTS #names;
        SELECT customer_id, first_name, last_name
        INTO #names
        FROM customers
        WHERE DATALENGTH(first_name) <> DATALENGTH(TRIM(first_name))
           OR DATALENGTH(last_name) <> DATALENGTH(TRIM(last_name));

        SELECT @found = COUNT(*) FROM #names;

        IF @dry_run = 1
            SELECT customer_id, CONCAT('[', first_name, ']') AS first_name, CONCAT('[', last_name, ']') AS last_name
            FROM #names ORDER BY customer_id;
        ELSE
        BEGIN
            BEGIN TRANSACTION;

            INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
            SELECT @ticket, 'customers', customer_id, 'first_name', first_name, TRIM(first_name), 'removed extra spaces'
            FROM #names WHERE DATALENGTH(first_name) <> DATALENGTH(TRIM(first_name));

            INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
            SELECT @ticket, 'customers', customer_id, 'last_name', last_name, TRIM(last_name), 'removed extra spaces'
            FROM #names WHERE DATALENGTH(last_name) <> DATALENGTH(TRIM(last_name));

            UPDATE c
            SET c.first_name = TRIM(c.first_name),
                c.last_name = TRIM(c.last_name)
            FROM customers c JOIN #names n ON c.customer_id = n.customer_id;

            COMMIT TRANSACTION;
        END

        SELECT 'usp_trim_customer_names' AS procedure_name, @dry_run AS dry_run, @found AS records_found;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO


-- SUP-4: check a client's customer list row by row, load the good rows,
-- and keep a reason for every row that has to go back to the office.
CREATE OR ALTER PROCEDURE dbo.usp_import_customers
    @ticket VARCHAR(20),
    @branch_id INT,
    @dry_run BIT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @max_id INT;
    DECLARE @loaded INT = 0;

    BEGIN TRY
        -- rows already loaded by an earlier run are skipped, so a rerun never loads twice
        DROP TABLE IF EXISTS #check;
        SELECT r.*,
               CASE
                   WHEN r.zip IS NULL OR TRIM(r.zip) = '' THEN 'reject: missing zip'
                   WHEN r.email IS NULL OR r.email NOT LIKE '%_@_%._%' THEN 'reject: invalid email'
                   WHEN EXISTS (SELECT 1 FROM customers c WHERE LOWER(TRIM(c.email)) = LOWER(TRIM(r.email)))
                        THEN 'reject: already a customer'
                   WHEN UPPER(TRIM(r.state)) IN ('TEXAS', 'ARIZONA', 'CALIFORNIA') THEN 'fix: state written in full'
                   WHEN LEN(TRIM(r.state)) <> 2 THEN 'reject: unknown state'
                   ELSE 'ok'
               END AS result
        INTO #check
        FROM import_batch r
        WHERE r.row_num NOT IN (SELECT row_num FROM import_results WHERE customer_id IS NOT NULL);

        IF @dry_run = 1
            SELECT result, COUNT(*) AS n_rows FROM #check GROUP BY result ORDER BY result;
        ELSE
        BEGIN
            SELECT @max_id = MAX(customer_id) FROM customers;

            DROP TABLE IF EXISTS #load;
            SELECT @max_id + ROW_NUMBER() OVER (ORDER BY row_num) AS new_id, row_num, first_name, last_name,
                   NULLIF(TRIM(company_name), '') AS company_name, LOWER(TRIM(email)) AS email, phone, address, city,
                   CASE UPPER(TRIM(state))
                       WHEN 'TEXAS' THEN 'TX' WHEN 'ARIZONA' THEN 'AZ' WHEN 'CALIFORNIA' THEN 'CA'
                       ELSE UPPER(TRIM(state)) END AS state,
                   zip, result
            INTO #load
            FROM #check
            WHERE result = 'ok' OR result LIKE 'fix%';

            BEGIN TRANSACTION;

            INSERT INTO customers (customer_id, first_name, last_name, company_name, email, phone, address, city,
                                   state, zip, branch_id, status, created_at)
            SELECT new_id, first_name, last_name, company_name, email, phone, address, city, state, zip,
                   @branch_id, 'active', CAST(GETDATE() AS DATE)
            FROM #load;

            INSERT INTO corrections_log (ticket, table_name, record_id, column_name, old_value, new_value, note)
            SELECT @ticket, 'customers', new_id, 'all', NULL, CONCAT('imported from row ', row_num),
                   CASE WHEN result LIKE 'fix%' THEN 'state corrected' ELSE 'clean row' END
            FROM #load;

            MERGE import_results AS target
            USING (SELECT c.row_num, c.result, l.new_id
                   FROM #check c LEFT JOIN #load l ON l.row_num = c.row_num) AS src
            ON target.row_num = src.row_num
            WHEN MATCHED THEN UPDATE SET result = src.result, customer_id = src.new_id
            WHEN NOT MATCHED THEN INSERT (row_num, result, customer_id) VALUES (src.row_num, src.result, src.new_id);

            COMMIT TRANSACTION;

            SELECT @loaded = COUNT(*) FROM #load;
        END

        SELECT 'usp_import_customers' AS procedure_name, @dry_run AS dry_run, @loaded AS records_loaded;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
