-- Two procedures "as found" in the old codebase, and the fixed versions.
-- The walkthrough of how each bug was found is in legacy/README.md.

USE support_desk;
DELIMITER $$

-- ---------------------------------------------------------------------
-- AS FOUND: daily route for one office (behind ticket SUP-3)
-- ---------------------------------------------------------------------
DROP PROCEDURE IF EXISTS usp_daily_route $$
CREATE PROCEDURE usp_daily_route(IN p_branch_id INT, IN p_route_date DATE)
BEGIN
    SELECT a.appointment_id, t.tech_name, c.first_name, c.last_name,
           s.service_name, a.scheduled_at_utc
    FROM appointments a
    JOIN customers c     ON c.customer_id = a.customer_id
    JOIN technicians t   ON t.tech_id = a.tech_id
    JOIN service_types s ON s.service_type_id = a.service_type_id
    WHERE c.branch_id = p_branch_id
      AND DATE(a.scheduled_at_utc) = p_route_date
      AND a.status <> 'cancelled'
    ORDER BY t.tech_name, a.scheduled_at_utc;
END $$

-- FIXED: the route date is a local date, so convert before comparing.
-- The first version of this fix used a fixed UTC offset per office, which is wrong for
-- half the year: San Diego and Dallas move their clocks, Phoenix does not. Each office
-- now has a named time zone and the conversion uses the time zone tables
-- (load legacy/mysql_time_zones.sql once, or the full tables with mysql_tzinfo_to_sql).
ALTER TABLE branches ADD COLUMN time_zone VARCHAR(40) NULL $$
UPDATE branches SET time_zone = CASE branch_id
    WHEN 1 THEN 'America/Phoenix' WHEN 2 THEN 'America/Chicago' WHEN 3 THEN 'America/Los_Angeles' END $$

-- local date and time at an office -> UTC
DROP FUNCTION IF EXISTS fn_local_to_utc $$
CREATE FUNCTION fn_local_to_utc(p_branch_id INT, p_local DATETIME) RETURNS DATETIME
READS SQL DATA
BEGIN
    DECLARE v_tz VARCHAR(40);
    DECLARE v_utc DATETIME;
    SELECT time_zone INTO v_tz FROM branches WHERE branch_id = p_branch_id;
    IF v_tz IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Unknown branch_id or branch has no time zone';
    END IF;
    SET v_utc = CONVERT_TZ(p_local, v_tz, '+00:00');
    IF v_utc IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Time zone tables are not loaded (run legacy/mysql_time_zones.sql)';
    END IF;
    RETURN v_utc;
END $$

-- The local day is turned into a UTC range first, which keeps the filter on the raw
-- column (an index on scheduled_at_utc can still be used). Both ends are converted
-- separately, so the day the clocks change is 23 or 25 hours long, as it should be.
DROP PROCEDURE IF EXISTS usp_daily_route_v2 $$
CREATE PROCEDURE usp_daily_route_v2(IN p_branch_id INT, IN p_route_date DATE)
BEGIN
    DECLARE v_tz VARCHAR(40);
    DECLARE v_from_utc DATETIME;
    DECLARE v_to_utc DATETIME;

    SET v_from_utc = fn_local_to_utc(p_branch_id, TIMESTAMP(p_route_date));
    SET v_to_utc   = fn_local_to_utc(p_branch_id, TIMESTAMP(p_route_date + INTERVAL 1 DAY));
    SELECT time_zone INTO v_tz FROM branches WHERE branch_id = p_branch_id;

    SELECT a.appointment_id, t.tech_name, c.first_name, c.last_name, s.service_name,
           CONVERT_TZ(a.scheduled_at_utc, '+00:00', v_tz) AS local_time
    FROM appointments a
    JOIN customers c     ON c.customer_id = a.customer_id
    JOIN technicians t   ON t.tech_id = a.tech_id
    JOIN service_types s ON s.service_type_id = a.service_type_id
    WHERE c.branch_id = p_branch_id
      AND a.scheduled_at_utc >= v_from_utc
      AND a.scheduled_at_utc <  v_to_utc
      AND a.status <> 'cancelled'
    ORDER BY t.tech_name, local_time;
END $$

-- ---------------------------------------------------------------------
-- AS FOUND: record a payment (behind tickets SUP-5 and SUP-8)
-- ---------------------------------------------------------------------
DROP PROCEDURE IF EXISTS usp_apply_payment $$
CREATE PROCEDURE usp_apply_payment(IN p_invoice_id INT, IN p_amount DECIMAL(10,2), IN p_method VARCHAR(20))
BEGIN
    DECLARE v_total DECIMAL(10,2);
    DECLARE v_paid DECIMAL(10,2);
    DECLARE v_new_id INT;

    SELECT total INTO v_total FROM invoices WHERE invoice_id = p_invoice_id;
    SELECT IFNULL(SUM(amount), 0) INTO v_paid FROM payments WHERE invoice_id = p_invoice_id;
    SELECT MAX(payment_id) + 1 INTO v_new_id FROM payments;

    INSERT INTO payments (payment_id, invoice_id, amount, method, paid_at)
    VALUES (v_new_id, p_invoice_id, p_amount, p_method, NOW());

    IF v_paid > v_total THEN
        UPDATE invoices SET status = 'paid' WHERE invoice_id = p_invoice_id;
    END IF;
END $$

-- FIXED: checks its inputs, refuses an identical payment within 5 minutes,
-- counts the new payment before deciding the status, uses >=, and does it
-- all in one transaction with the invoice row locked.
DROP PROCEDURE IF EXISTS usp_apply_payment_v2 $$
CREATE PROCEDURE usp_apply_payment_v2(IN p_invoice_id INT, IN p_amount DECIMAL(10,2), IN p_method VARCHAR(20))
BEGIN
    DECLARE v_total DECIMAL(10,2);
    DECLARE v_status VARCHAR(20);
    DECLARE v_paid DECIMAL(10,2);
    DECLARE v_new_id INT;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    IF p_amount IS NULL OR p_amount <= 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Payment amount must be more than zero';
    END IF;

    START TRANSACTION;

    -- lock the invoice so two payments on it cannot be processed at the same moment
    SELECT total, status INTO v_total, v_status
    FROM invoices WHERE invoice_id = p_invoice_id
    FOR UPDATE;

    IF v_total IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invoice not found';
    END IF;
    IF v_status = 'void' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invoice is void';
    END IF;

    IF EXISTS (SELECT 1 FROM payments
               WHERE invoice_id = p_invoice_id AND amount = p_amount AND method = p_method
                 AND paid_at >= NOW() - INTERVAL 5 MINUTE) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Same payment already recorded in the last 5 minutes';
    END IF;

    -- a real fix would make payment_id AUTO_INCREMENT; until then, lock the top of the range
    SELECT IFNULL(MAX(payment_id), 0) + 1 INTO v_new_id FROM payments FOR UPDATE;

    INSERT INTO payments (payment_id, invoice_id, amount, method, paid_at)
    VALUES (v_new_id, p_invoice_id, p_amount, p_method, NOW());

    SELECT SUM(amount) INTO v_paid FROM payments WHERE invoice_id = p_invoice_id;

    IF v_paid >= v_total AND v_status <> 'paid' THEN
        UPDATE invoices SET status = 'paid' WHERE invoice_id = p_invoice_id;
        SET v_status = 'paid';
    END IF;

    COMMIT;

    SELECT v_new_id AS payment_id, v_paid AS paid_so_far, v_total AS invoice_total, v_status AS invoice_status;
END $$

DELIMITER ;
