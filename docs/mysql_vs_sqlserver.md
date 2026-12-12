# MySQL vs SQL Server: what changed between the two versions

I wrote every procedure twice. These are the differences I actually had to deal with, not a full list.

| Task | MySQL 8 | SQL Server (T-SQL) |
|---|---|---|
| Procedure header | `CREATE PROCEDURE p(IN p_id INT)` inside `DELIMITER $$` | `CREATE OR ALTER PROCEDURE dbo.p @id INT AS` and `GO` between batches |
| Variables | `DECLARE v INT DEFAULT 0;` then `SELECT COUNT(*) INTO v` | `DECLARE @v INT = 0;` then `SELECT @v = COUNT(*)` |
| Error handling | `DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;` | `SET XACT_ABORT ON;` plus `BEGIN TRY ... END TRY BEGIN CATCH ... THROW; END CATCH` |
| Raise your own error | `SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '...'` | `THROW 50001, '...', 1;` (the statement before it must end with `;`) |
| Transactions | `START TRANSACTION; ... COMMIT;` | `BEGIN TRANSACTION; ... COMMIT TRANSACTION;` |
| Temp tables | `CREATE TEMPORARY TABLE t AS SELECT ...` | `SELECT ... INTO #t FROM ...` |
| Temp table gotcha | a temporary table can't be used twice in one query ("Can't reopen table") | no such limit |
| UPDATE with a join | `UPDATE a JOIN b ON ... SET a.x = b.y` | `UPDATE a SET a.x = b.y FROM a JOIN b ON ...` |
| Insert or update | `INSERT ... ON DUPLICATE KEY UPDATE` | `MERGE ... WHEN MATCHED ... WHEN NOT MATCHED ...;` |
| Auto ids | `AUTO_INCREMENT` | `IDENTITY(1,1)` |
| Date maths | `paid_at + INTERVAL 5 MINUTE` | `DATEADD(MINUTE, 5, paid_at)` |
| Date only | `DATE(ts)` | `CAST(ts AS DATE)` |
| Today | `CURRENT_DATE`, `NOW()` | `CAST(GETDATE() AS DATE)`, `SYSDATETIME()` |
| Null fallback | `IFNULL(x, 0)` | `ISNULL(x, 0)` |
| Remainder | `MOD(a, b)` | `a % b` |
| First N rows | `LIMIT 5` | `TOP 5` |
| Row locks | `SELECT ... FOR UPDATE` | `SELECT ... FROM t WITH (UPDLOCK, HOLDLOCK)` |

## Two traps worth knowing

**Trailing spaces.** In SQL Server, `'Thompson ' = 'Thompson'` is true, and `LEN('Thompson ')` is 8, because both ignore trailing spaces. So the obvious check `last_name <> TRIM(last_name)` finds nothing. `DATALENGTH` counts the spaces, so that's what the SQL Server procedure uses. MySQL 8's default collation does see trailing spaces, but older PAD SPACE collations don't, so the MySQL procedure compares `CHAR_LENGTH` to be safe either way.

**Case.** Both databases compare text without caring about case under their default collations, so `'John.davis@example.com' = 'john.davis@example.com'` is true in both. I still wrote `LOWER(TRIM(email))`, so the procedures behave the same on a case-sensitive database and the intent is clear to whoever reads them next.
