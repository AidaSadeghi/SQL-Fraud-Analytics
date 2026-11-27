SELECT
    COUNT(*)                                       AS total_rows,
    COUNT(DISTINCT txn_id)                         AS distinct_txn_ids,
    COUNT(*) - COUNT(amount)                       AS null_amount,
    COUNT(*) - COUNT(txn_type)                     AS null_type,
    COUNT(*) - COUNT(orig_balance_before)          AS null_orig_balance,
    COUNT(*) - COUNT(dest_balance_before)          AS null_dest_balance,
    COUNT(*) - COUNT(is_fraud)                     AS null_label,
    SUM(CASE WHEN amount <= 0 THEN 1 ELSE 0 END)   AS non_positive_amount,
    COUNT(DISTINCT orig_account)                   AS distinct_senders,
    COUNT(DISTINCT dest_account)                   AS distinct_recipients
FROM fct_transaction;

WITH recon AS (
    SELECT
        txn_type,
        is_fraud,
        orig_balance_after AS actual_after,
        CASE WHEN txn_type = 'CASH_IN'
             THEN orig_balance_before + amount
             ELSE orig_balance_before - amount
        END                AS expected_after
    FROM fct_transaction
)
SELECT
    txn_type,
    COUNT(*)                                                                    AS txns,
    SUM(CASE WHEN ABS(actual_after - expected_after) <= 0.01 THEN 1 ELSE 0 END) AS reconciles,
    SUM(CASE WHEN ABS(actual_after - expected_after) >  0.01 THEN 1 ELSE 0 END) AS breaks,
    ROUND(100.0 * SUM(CASE WHEN ABS(actual_after - expected_after) > 0.01 THEN 1 ELSE 0 END)
          / COUNT(*), 2)                                                        AS break_pct,
    SUM(CASE WHEN ABS(actual_after - expected_after) > 0.01 AND is_fraud = 1
             THEN 1 ELSE 0 END)                                                 AS fraud_breaks
FROM recon
GROUP BY txn_type
ORDER BY breaks DESC;

SELECT
    dest_kind,
    txn_type,
    COUNT(*)                                                     AS txns,
    SUM(CASE WHEN dest_balance_before = 0 AND dest_balance_after = 0
             THEN 1 ELSE 0 END)                                  AS both_balances_zero,
    ROUND(100.0 * SUM(CASE WHEN dest_balance_before = 0 AND dest_balance_after = 0
                           THEN 1 ELSE 0 END) / COUNT(*), 2)     AS pct_unusable,
    SUM(is_fraud)                                                AS fraud_txns
FROM fct_transaction
GROUP BY dest_kind, txn_type
ORDER BY dest_kind, txns DESC;

SELECT 'Row count' AS check_name,
       CAST(COUNT(*) AS VARCHAR) AS value,
       'INFO' AS verdict
FROM fct_transaction
UNION ALL
SELECT 'Duplicate transaction ids',
       CAST(COUNT(*) - COUNT(DISTINCT txn_id) AS VARCHAR),
       CASE WHEN COUNT(*) = COUNT(DISTINCT txn_id) THEN 'PASS' ELSE 'FAIL' END
FROM fct_transaction
UNION ALL
SELECT 'Null or non-positive amounts',
       CAST(SUM(CASE WHEN amount IS NULL OR amount <= 0 THEN 1 ELSE 0 END) AS VARCHAR),
       CASE WHEN SUM(CASE WHEN amount IS NULL OR amount <= 0 THEN 1 ELSE 0 END) = 0
            THEN 'PASS' ELSE 'REVIEW' END
FROM fct_transaction
UNION ALL
SELECT 'Label coverage',
       CAST(ROUND(100.0 * COUNT(is_fraud) / COUNT(*), 2) AS VARCHAR) || '%',
       CASE WHEN COUNT(is_fraud) = COUNT(*) THEN 'PASS' ELSE 'FAIL' END
FROM fct_transaction
UNION ALL
SELECT 'Fraud prevalence',
       CAST(ROUND(100.0 * SUM(is_fraud) / COUNT(*), 4) AS VARCHAR) || '%',
       'INFO'
FROM fct_transaction
UNION ALL
SELECT 'Observation window (hours)',
       CAST(MAX(step_hour) - MIN(step_hour) + 1 AS VARCHAR),
       CASE WHEN MAX(step_hour) - MIN(step_hour) + 1 >= 336 THEN 'PASS' ELSE 'REVIEW' END
FROM fct_transaction
UNION ALL
SELECT 'Self-loops (sender = recipient)',
       CAST(SUM(CASE WHEN orig_account = dest_account THEN 1 ELSE 0 END) AS VARCHAR),
       CASE WHEN SUM(CASE WHEN orig_account = dest_account THEN 1 ELSE 0 END) = 0
            THEN 'PASS' ELSE 'REVIEW' END
FROM fct_transaction
UNION ALL
SELECT 'Legacy flags that are not fraud',
       CAST(SUM(CASE WHEN legacy_flag = 1 AND is_fraud = 0 THEN 1 ELSE 0 END) AS VARCHAR),
       'INFO'
FROM fct_transaction;
