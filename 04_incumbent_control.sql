WITH cm AS (
    SELECT
        SUM(CASE WHEN legacy_flag = 1 AND is_fraud = 1 THEN 1 ELSE 0 END) AS true_pos,
        SUM(CASE WHEN legacy_flag = 1 AND is_fraud = 0 THEN 1 ELSE 0 END) AS false_pos,
        SUM(CASE WHEN legacy_flag = 0 AND is_fraud = 1 THEN 1 ELSE 0 END) AS false_neg,
        SUM(CASE WHEN legacy_flag = 0 AND is_fraud = 0 THEN 1 ELSE 0 END) AS true_neg,
        SUM(CASE WHEN legacy_flag = 1 AND is_fraud = 1 THEN amount ELSE 0 END) AS value_caught,
        SUM(CASE WHEN legacy_flag = 0 AND is_fraud = 1 THEN amount ELSE 0 END) AS value_missed,
        MAX(day_of_month) AS days
    FROM fct_transaction
)
SELECT
    true_pos   AS caught,
    false_pos  AS false_alarms,
    false_neg  AS missed,
    true_neg   AS correctly_passed,
    ROUND(100.0 * true_pos / NULLIF(true_pos + false_neg, 0), 2) AS recall_pct,
    ROUND(100.0 * true_pos / NULLIF(true_pos + false_pos, 0), 2) AS precision_pct,
    ROUND(1.0 * (true_pos + false_pos) / NULLIF(days, 0), 1)     AS alerts_per_day,
    ROUND(value_caught, 0)                                       AS fraud_value_caught,
    ROUND(value_missed, 0)                                       AS fraud_value_missed,
    ROUND(100.0 * value_caught / NULLIF(value_caught + value_missed, 0), 2) AS pct_value_caught
FROM cm;

SELECT
    f.txn_type,
    COUNT(*)                                                         AS fraud_txns,
    ROUND(MIN(f.amount), 0)                                          AS min_amt,
    ROUND(CAST(PERCENTILE_CONT(0.25) WITHIN GROUP (ORDER BY f.amount) AS NUMERIC), 0) AS p25_amt,
    ROUND(CAST(PERCENTILE_CONT(0.50) WITHIN GROUP (ORDER BY f.amount) AS NUMERIC), 0) AS median_amt,
    ROUND(CAST(PERCENTILE_CONT(0.75) WITHIN GROUP (ORDER BY f.amount) AS NUMERIC), 0) AS p75_amt,
    ROUND(MAX(f.amount), 0)                                          AS max_amt,
    SUM(CASE WHEN f.amount > (SELECT legacy_amount_threshold FROM cfg_parameter)
             THEN 1 ELSE 0 END)                                      AS above_legacy_threshold,
    SUM(f.legacy_flag)                                               AS actually_flagged
FROM fct_transaction f
WHERE f.is_fraud = 1
GROUP BY f.txn_type
ORDER BY fraud_txns DESC;

SELECT
    'Fraud value outside legacy scope (CASH_OUT)' AS defect,
    ROUND(SUM(CASE WHEN txn_type = 'CASH_OUT' AND is_fraud = 1 THEN amount ELSE 0 END), 0) AS value,
    ROUND(100.0 * SUM(CASE WHEN txn_type = 'CASH_OUT' AND is_fraud = 1 THEN amount ELSE 0 END)
          / NULLIF(SUM(CASE WHEN is_fraud = 1 THEN amount ELSE 0 END), 0), 2) AS pct_of_fraud_value
FROM fct_transaction
UNION ALL
SELECT
    'Fraud below the legacy amount threshold',
    ROUND(SUM(CASE WHEN f.is_fraud = 1
                    AND f.amount <= (SELECT legacy_amount_threshold FROM cfg_parameter)
                   THEN f.amount ELSE 0 END), 0),
    ROUND(100.0 * SUM(CASE WHEN f.is_fraud = 1
                            AND f.amount <= (SELECT legacy_amount_threshold FROM cfg_parameter)
                           THEN f.amount ELSE 0 END)
          / NULLIF(SUM(CASE WHEN f.is_fraud = 1 THEN f.amount ELSE 0 END), 0), 2)
FROM fct_transaction f;

SELECT
    COUNT(*)            AS transfers_above_limit,
    SUM(is_fraud)       AS of_which_fraud,
    SUM(legacy_flag)    AS actually_flagged
FROM fct_transaction
WHERE txn_type = 'TRANSFER'
  AND amount > (SELECT legacy_amount_threshold FROM cfg_parameter);
