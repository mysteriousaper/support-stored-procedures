"""Turns the CSV files in data/ into INSERT scripts for MySQL and SQL Server."""
import csv

TABLES = [  # (table, csv file, columns that are numbers, columns where '' means NULL)
    ("branches", "branches.csv", {"branch_id", "utc_offset_hours", "sales_tax_rate"}, set()),
    ("technicians", "technicians.csv", {"tech_id", "branch_id"}, {"inactive_since"}),
    ("service_types", "service_types.csv", {"service_type_id", "list_price"}, set()),
    ("customers", "customers.csv", {"customer_id", "branch_id"}, {"company_name"}),
    ("appointments", "appointments.csv", {"appointment_id", "customer_id", "tech_id", "service_type_id", "duration_min"}, set()),
    ("invoices", "invoices.csv", {"invoice_id", "customer_id", "appointment_id", "subtotal", "tax_rate", "tax_amount", "total"}, set()),
    ("invoice_lines", "invoice_lines.csv", {"line_id", "invoice_id", "qty", "unit_price", "line_total"}, set()),
    ("payments", "payments.csv", {"payment_id", "invoice_id", "amount"}, set()),
    ("import_batch", "import_batch_1121.csv", {"row_num"}, {"company_name", "zip"}),
]


def value(col, v, numbers, nulls):
    if v == "" and col in nulls:
        return "NULL"
    if col in numbers:
        return v
    return "'" + v.replace("'", "''") + "'"


def build(dialect):
    out = []
    if dialect == "mysql":
        out.append("USE support_desk;\nSET FOREIGN_KEY_CHECKS = 0;\n")
    else:
        out.append("USE support_desk;\nGO\n")
    for table, fname, numbers, nulls in TABLES:
        rows = list(csv.DictReader(open("data/" + fname, newline="")))
        cols = list(rows[0].keys())
        batch = 500 if dialect == "mysql" else 900   # SQL Server allows 1000 rows per VALUES
        for i in range(0, len(rows), batch):
            part = rows[i:i + batch]
            vals = ",\n".join("(" + ", ".join(value(c, r[c], numbers, nulls) for c in cols) + ")" for r in part)
            out.append(f"INSERT INTO {table} ({', '.join(cols)}) VALUES\n{vals};\n")
            if dialect == "sqlserver":
                out.append("GO\n")
    if dialect == "mysql":
        out.append("SET FOREIGN_KEY_CHECKS = 1;\n")
    return "\n".join(out)


open("mysql/02_seed.sql", "w").write(build("mysql"))
open("sqlserver/02_seed.sql", "w").write(build("sqlserver"))
print("seed files written")
