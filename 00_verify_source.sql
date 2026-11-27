SELECT 'Row count'                         AS check_name,
       CAST(COUNT(*) AS VARCHAR)           AS actual,
       '6362620'                           AS expected,
       CASE WHEN COUNT(*) = 6362620 THEN 'PASS'
            ELSE 'FAIL - incomplete or wrong file' END AS verdict
FROM raw_paysim
UNION ALL
SELECT 'Fraud case count',
       CAST(SUM("isFraud") AS VARCHAR),
       '8213',
       CASE WHEN SUM("isFraud") = 8213 THEN 'PASS'
            ELSE 'FAIL - label column suspect' END
FROM raw_paysim
UNION ALL
SELECT 'Fraud prevalence',
       CAST(ROUND(100.0 * SUM("isFraud") / COUNT(*), 4) AS VARCHAR) || '%',
       '~0.1291%',
       CASE WHEN ROUND(100.0 * SUM("isFraud") / COUNT(*), 3) = 0.129 THEN 'PASS'
            ELSE 'REVIEW' END
FROM raw_paysim
UNION ALL
SELECT 'Distinct transaction types',
       CAST(COUNT(DISTINCT type) AS VARCHAR),
       '5',
       CASE WHEN COUNT(DISTINCT type) = 5 THEN 'PASS' ELSE 'FAIL' END
FROM raw_paysim
UNION ALL
SELECT 'Step range',
       CAST(MIN(step) AS VARCHAR) || ' to ' || CAST(MAX(step) AS VARCHAR),
       '1 to 743',
       CASE WHEN MIN(step) = 1 AND MAX(step) = 743 THEN 'PASS' ELSE 'FAIL' END
FROM raw_paysim
UNION ALL
SELECT 'Legacy flag fires',
       CAST(SUM("isFlaggedFraud") AS VARCHAR),
       '16',
       CASE WHEN SUM("isFlaggedFraud") = 16 THEN 'PASS' ELSE 'REVIEW' END
FROM raw_paysim
UNION ALL
SELECT 'Amount parsed as numeric',
       CAST(ROUND(AVG(amount), 2) AS VARCHAR),
       'a number, not 0 or null',
       CASE WHEN AVG(amount) > 1000 THEN 'PASS'
            ELSE 'FAIL - amount read as text?' END
FROM raw_paysim
UNION ALL
SELECT 'Null amounts',
       CAST(COUNT(*) - COUNT(amount) AS VARCHAR),
       '0',
       CASE WHEN COUNT(*) = COUNT(amount) THEN 'PASS' ELSE 'FAIL' END
FROM raw_paysim;

SELECT column_name, data_type
FROM information_schema.columns
WHERE table_name = 'raw_paysim'
ORDER BY ordinal_position;

SELECT * FROM raw_paysim LIMIT 10;
