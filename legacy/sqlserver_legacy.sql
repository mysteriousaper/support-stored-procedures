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
-- The first version used a fixed UTC offset per office, which is wrong for half the year
-- (San Diego and Dallas change their clocks, Phoenix does not). Each office now has a
-- Windows time zone name and AT TIME ZONE does the conversion, daylight saving included.
IF COL_LENGTH('dbo.branches', 'time_zone') IS NULL
    ALTER TABLE dbo.branches ADD time_zone VARCHAR(40) NULL;
GO
UPDATE dbo.branches SET time_zone = CASE branch_id
    WHEN 1 THEN 'US Mountain Standard Time'   -- Phoenix, no daylight saving
    WHEN 2 THEN 'Central Standard Time'       -- Dallas
    WHEN 3 THEN 'Pacific Standard Time' END;  -- San Diego
GO

-- local date and time at an office -> UTC
CREATE OR ALTER FUNCTION dbo.fn_local_to_utc (@branch_id INT, @local DATETIME2(0))
RETURNS DATETIME2(0)
AS
BEGIN
    DECLARE @tz VARCHAR(40) = (SELECT time_zone FROM dbo.branches WHERE branch_id = @branch_id);
    RETURN CAST((@local AT TIME ZONE @tz) AT TIME ZONE 'UTC' AS DATETIME2(0));
END;
GO

-- Both ends of the day are converted separately, so the day the clocks change is
-- 23 or 25 hours long.
CREATE OR ALTER PROCEDURE dbo.usp_daily_route_v2
    @branch_id INT,
    @route_date DATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @tz VARCHAR(40);
    DECLARE @from_utc DATETIME2(0);
    DECLARE @to_utc DATETIME2(0);

    SELECT @tz = time_zone FROM dbo.branches WHERE branch_id = @branch_id;
    IF @tz IS NULL
        THROW 50001, 'Unknown branch_id or branch has no time zone', 1;

    SET @from_utc = dbo.fn_local_to_utc(@branch_id, CAST(@route_date AS DATETIME2(0)));
    SET @to_utc   = dbo.fn_local_to_utc(@branch_id, CAST(DATEADD(DAY, 1, @route_date) AS DATETIME2(0)));

    SELECT a.appointment_id, t.tech_name, c.first_name, c.last_name, s.service_name,
           CAST((a.scheduled_at_utc AT TIME ZONE 'UTC') AT TIME ZONE @tz AS DATETIME2(0)) AS local_time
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
