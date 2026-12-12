-- Two procedures "as found" in the old codebase, and the fixed versions (T-SQL).
-- The walkthrough of how each bug was found is in legacy/README.md.

USE support_desk;
GO

-- AS FOUND: daily route for one office (behind ticket SUP-3)
CREATE OR ALTER PROCEDURE dbo.usp_daily_route
    @branch_id INT,
    @route_date DATE
AS
BEGIN
    SET NOCOUNT ON;
    SELECT a.appointment_id, t.tech_name, c.first_name, c.last_name,
           s.service_name, a.scheduled_at_utc
    FROM appointments a
    JOIN customers c     ON c.customer_id = a.customer_id
    JOIN technicians t   ON t.tech_id = a.tech_id
    JOIN service_types s ON s.service_type_id = a.service_type_id
    WHERE c.branch_id = @branch_id
      AND CAST(a.scheduled_at_utc AS DATE) = @route_date
      AND a.status <> 'cancelled'
    ORDER BY t.tech_name, a.scheduled_at_utc;
END;
GO

-- FIXED: convert the local route date to a UTC range, then filter the raw column.
CREATE OR ALTER PROCEDURE dbo.usp_daily_route_v2
    @branch_id INT,
    @route_date DATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @offset INT;
    DECLARE @from_utc DATETIME2(0);
    DECLARE @to_utc DATETIME2(0);

    SELECT @offset = utc_offset_hours FROM branches WHERE branch_id = @branch_id;
    IF @offset IS NULL
        THROW 50001, 'Unknown branch_id', 1;

    SET @from_utc = DATEADD(HOUR, -@offset, CAST(@route_date AS DATETIME2(0)));
    SET @to_utc   = DATEADD(DAY, 1, @from_utc);

    SELECT a.appointment_id, t.tech_name, c.first_name, c.last_name, s.service_name,
           DATEADD(HOUR, @offset, a.scheduled_at_utc) AS local_time
    FROM appointments a
    JOIN customers c     ON c.customer_id = a.customer_id
    JOIN technicians t   ON t.tech_id = a.tech_id
    JOIN service_types s ON s.service_type_id = a.service_type_id
    WHERE c.branch_id = @branch_id
      AND a.scheduled_at_utc >= @from_utc
      AND a.scheduled_at_utc <  @to_utc
      AND a.status <> 'cancelled'
    ORDER BY t.tech_name, local_time;
END;
GO

-- AS FOUND: record a payment (behind tickets SUP-5 and SUP-8)
CREATE OR ALTER PROCEDURE dbo.usp_apply_payment
    @invoice_id INT,
    @amount DECIMAL(10,2),
    @method VARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @total DECIMAL(10,2);
    DECLARE @paid DECIMAL(10,2);
    DECLARE @new_id INT;

    SELECT @total = total FROM invoices WHERE invoice_id = @invoice_id;
    SELECT @paid = ISNULL(SUM(amount), 0) FROM payments WHERE invoice_id = @invoice_id;
    SELECT @new_id = MAX(payment_id) + 1 FROM payments;

    INSERT INTO payments (payment_id, invoice_id, amount, method, paid_at)
    VALUES (@new_id, @invoice_id, @amount, @method, SYSDATETIME());

    IF @paid > @total
        UPDATE invoices SET status = 'paid' WHERE invoice_id = @invoice_id;
END;
GO

-- FIXED: validated, duplicate-safe, counts the new payment, uses >=, one transaction.
CREATE OR ALTER PROCEDURE dbo.usp_apply_payment_v2
    @invoice_id INT,
    @amount DECIMAL(10,2),
    @method VARCHAR(20)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @total DECIMAL(10,2);
    DECLARE @status VARCHAR(20);
    DECLARE @paid DECIMAL(10,2);
    DECLARE @new_id INT;

    IF @amount IS NULL OR @amount <= 0
        THROW 50002, 'Payment amount must be more than zero', 1;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- UPDLOCK + HOLDLOCK keeps the invoice row locked until COMMIT
        SELECT @total = total, @status = status
        FROM invoices WITH (UPDLOCK, HOLDLOCK)
        WHERE invoice_id = @invoice_id;

        IF @total IS NULL
            THROW 50003, 'Invoice not found', 1;
        IF @status = 'void'
            THROW 50004, 'Invoice is void', 1;

        IF EXISTS (SELECT 1 FROM payments
                   WHERE invoice_id = @invoice_id AND amount = @amount AND method = @method
                     AND paid_at >= DATEADD(MINUTE, -5, SYSDATETIME()))
            THROW 50005, 'Same payment already recorded in the last 5 minutes', 1;

        -- a real fix would make payment_id an IDENTITY column
        SELECT @new_id = ISNULL(MAX(payment_id), 0) + 1 FROM payments WITH (UPDLOCK, HOLDLOCK);

        INSERT INTO payments (payment_id, invoice_id, amount, method, paid_at)
        VALUES (@new_id, @invoice_id, @amount, @method, SYSDATETIME());

        SELECT @paid = SUM(amount) FROM payments WHERE invoice_id = @invoice_id;

        IF @paid >= @total AND @status <> 'paid'
        BEGIN
            UPDATE invoices SET status = 'paid' WHERE invoice_id = @invoice_id;
            SET @status = 'paid';
        END

        COMMIT TRANSACTION;

        SELECT @new_id AS payment_id, @paid AS paid_so_far, @total AS invoice_total, @status AS invoice_status;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
