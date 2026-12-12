-- SQL Server schema for the support desk database.
-- Run in SSMS or: sqlcmd -S localhost\SQLEXPRESS -E -i sqlserver\01_schema.sql

IF DB_ID('support_desk') IS NOT NULL
BEGIN
    ALTER DATABASE support_desk SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE support_desk;
END;
GO
CREATE DATABASE support_desk;
GO
USE support_desk;
GO

CREATE TABLE branches (
    branch_id        INT PRIMARY KEY,
    branch_name      VARCHAR(50)  NOT NULL,
    state            CHAR(2)      NOT NULL,
    utc_offset_hours INT          NOT NULL,
    sales_tax_rate   DECIMAL(8,4) NOT NULL
);

CREATE TABLE technicians (
    tech_id        INT PRIMARY KEY,
    tech_name      VARCHAR(80) NOT NULL,
    branch_id      INT         NOT NULL,
    status         VARCHAR(20) NOT NULL,
    inactive_since DATE        NULL,
    FOREIGN KEY (branch_id) REFERENCES branches (branch_id)
);

CREATE TABLE service_types (
    service_type_id INT PRIMARY KEY,
    service_name    VARCHAR(80)   NOT NULL,
    list_price      DECIMAL(10,2) NOT NULL
);

CREATE TABLE customers (
    customer_id  INT PRIMARY KEY,
    first_name   VARCHAR(50)  NOT NULL,
    last_name    VARCHAR(50)  NOT NULL,
    company_name VARCHAR(100) NULL,
    email        VARCHAR(120) NOT NULL,
    phone        VARCHAR(30)  NULL,
    address      VARCHAR(120) NULL,
    city         VARCHAR(50)  NULL,
    state        VARCHAR(20)  NULL,
    zip          VARCHAR(10)  NULL,
    branch_id    INT          NOT NULL,
    status       VARCHAR(20)  NOT NULL,
    created_at   DATE         NOT NULL,
    FOREIGN KEY (branch_id) REFERENCES branches (branch_id)
);
CREATE INDEX ix_customers_email ON customers (email);
CREATE INDEX ix_customers_last_name ON customers (last_name);

CREATE TABLE appointments (
    appointment_id   INT PRIMARY KEY,
    customer_id      INT         NOT NULL,
    tech_id          INT         NOT NULL,
    service_type_id  INT         NOT NULL,
    scheduled_at_utc DATETIME2(0) NOT NULL,
    duration_min     INT         NOT NULL,
    status           VARCHAR(20) NOT NULL,
    FOREIGN KEY (customer_id) REFERENCES customers (customer_id),
    FOREIGN KEY (tech_id) REFERENCES technicians (tech_id),
    FOREIGN KEY (service_type_id) REFERENCES service_types (service_type_id)
);

CREATE TABLE invoices (
    invoice_id     INT PRIMARY KEY,
    customer_id    INT           NOT NULL,
    appointment_id INT           NOT NULL,
    invoice_date   DATE          NOT NULL,
    subtotal       DECIMAL(10,2) NOT NULL,
    tax_rate       DECIMAL(8,4)  NOT NULL,
    tax_amount     DECIMAL(10,2) NOT NULL,
    total          DECIMAL(10,2) NOT NULL,
    status         VARCHAR(20)   NOT NULL,
    FOREIGN KEY (customer_id) REFERENCES customers (customer_id),
    FOREIGN KEY (appointment_id) REFERENCES appointments (appointment_id)
);

CREATE TABLE invoice_lines (
    line_id     INT PRIMARY KEY,
    invoice_id  INT           NOT NULL,
    description VARCHAR(80)   NOT NULL,
    qty         INT           NOT NULL,
    unit_price  DECIMAL(10,2) NOT NULL,
    line_total  DECIMAL(10,2) NOT NULL,
    FOREIGN KEY (invoice_id) REFERENCES invoices (invoice_id)
);

CREATE TABLE payments (
    payment_id INT PRIMARY KEY,
    invoice_id INT           NOT NULL,
    amount     DECIMAL(10,2) NOT NULL,
    method     VARCHAR(20)   NOT NULL,
    paid_at    DATETIME2(0)  NOT NULL,
    FOREIGN KEY (invoice_id) REFERENCES invoices (invoice_id)
);

-- A customer list a branch office sent in, loaded as text exactly as received.
CREATE TABLE import_batch (
    row_num      INT PRIMARY KEY,
    first_name   VARCHAR(50)  NULL,
    last_name    VARCHAR(50)  NULL,
    company_name VARCHAR(100) NULL,
    email        VARCHAR(120) NULL,
    phone        VARCHAR(30)  NULL,
    address      VARCHAR(120) NULL,
    city         VARCHAR(50)  NULL,
    state        VARCHAR(20)  NULL,
    zip          VARCHAR(10)  NULL
);

-- Every data fix writes one row per changed value here.
CREATE TABLE corrections_log (
    log_id      INT IDENTITY(1,1) PRIMARY KEY,
    fixed_at    DATETIME2(0)  NOT NULL DEFAULT SYSDATETIME(),
    ticket      VARCHAR(20)  NOT NULL,
    table_name  VARCHAR(40)  NOT NULL,
    record_id   INT          NOT NULL,
    column_name VARCHAR(40)  NOT NULL,
    old_value   VARCHAR(200) NULL,
    new_value   VARCHAR(200) NULL,
    note        VARCHAR(200) NULL
);

-- Payments the office has to refund through the card processor.
CREATE TABLE refund_queue (
    payment_id INT PRIMARY KEY,
    invoice_id INT           NOT NULL,
    amount     DECIMAL(10,2) NOT NULL,
    reason     VARCHAR(200)  NOT NULL,
    queued_at  DATETIME2(0)  NOT NULL DEFAULT SYSDATETIME()
);

-- Result of the last import check: one row per file row.
CREATE TABLE import_results (
    row_num     INT PRIMARY KEY,
    result      VARCHAR(60) NOT NULL,
    customer_id INT         NULL
);
GO
