WITH base AS (
    SELECT AVG(CAST(is_fraud AS NUMERIC)) AS portfolio_rate FROM fct_transaction
)
SELECT
    f.txn_type,
    COUNT(*)                                                            AS txns,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2)                  AS pct_of_volume,
    ROUND(SUM(f.amount), 0)                                             AS total_value,
    ROUND(100.0 * SUM(f.amount) / SUM(SUM(f.amount)) OVER (), 2)        AS pct_of_value,
    SUM(f.is_fraud)                                                     AS fraud_txns,
    ROUND(SUM(CASE WHEN f.is_fraud = 1 THEN f.amount ELSE 0 END), 0)    AS fraud_value,
    ROUND(100.0 * SUM(f.is_fraud) / COUNT(*), 4)                        AS fraud_rate_pct,
    ROUND((1.0 * SUM(f.is_fraud) / COUNT(*)) / MAX(b.portfolio_rate), 1) AS lift_vs_portfolio
FROM fct_transaction f
CROSS JOIN base b
GROUP BY f.txn_type
ORDER BY fraud_value DESC, txns DESC;

WITH banded AS (
    SELECT
        CASE
            WHEN amount <   1000 THEN '1. Under 1k'
            WHEN amount <  10000 THEN '2. 1k - 10k'
            WHEN amount < 100000 THEN '3. 10k - 100k'
            WHEN amount < 200000 THEN '4. 100k - 200k'
            WHEN amount < 500000 THEN '5. 200k - 500k'
            ELSE                      '6. 500k plus'
        END AS amount_band,
        amount, is_fraud
    FROM fct_transaction
    WHERE txn_type IN ('TRANSFER', 'CASH_OUT')
)
SELECT
    amount_band,
    COUNT(*)                                                     AS txns,
    SUM(is_fraud)                                                AS fraud_txns,
    ROUND(100.0 * SUM(is_fraud) / COUNT(*), 4)                   AS fraud_rate_pct,
    ROUND(SUM(CASE WHEN is_fraud = 1 THEN amount ELSE 0 END), 0) AS fraud_value,
    ROUND(100.0 * SUM(CASE WHEN is_fraud = 1 THEN amount ELSE 0 END)
          / SUM(SUM(CASE WHEN is_fraud = 1 THEN amount ELSE 0 END)) OVER (), 2) AS pct_of_fraud_value,
    ROUND(100.0 * SUM(is_fraud) / SUM(SUM(is_fraud)) OVER (), 2) AS pct_of_fraud_cases
FROM banded
GROUP BY amount_band
ORDER BY amount_band;

SELECT
    hour_of_day,
    COUNT(*)                                                               AS txns,
    SUM(is_fraud)                                                          AS fraud_txns,
    ROUND(100.0 * SUM(CASE WHEN is_fraud = 0 THEN 1 ELSE 0 END)
          / SUM(SUM(CASE WHEN is_fraud = 0 THEN 1 ELSE 0 END)) OVER (), 2) AS pct_of_legit_volume,
    ROUND(100.0 * SUM(is_fraud)
          / NULLIF(SUM(SUM(is_fraud)) OVER (), 0), 2)                      AS pct_of_fraud_volume,
    ROUND(100.0 * SUM(is_fraud) / COUNT(*), 4)                             AS fraud_rate_pct
FROM fct_transaction
WHERE txn_type IN ('TRANSFER', 'CASH_OUT')
GROUP BY hour_of_day
ORDER BY hour_of_day;

SELECT
    day_of_month,
    COUNT(*)                                                     AS txns,
    SUM(is_fraud)                                                AS fraud_txns,
    ROUND(100.0 * SUM(is_fraud) / COUNT(*), 4)                   AS fraud_rate_pct,
    ROUND(SUM(CASE WHEN is_fraud = 1 THEN amount ELSE 0 END), 0) AS fraud_value,
    ROUND(AVG(SUM(is_fraud)) OVER (ORDER BY day_of_month
          ROWS BETWEEN 6 PRECEDING AND CURRENT ROW), 1)          AS fraud_7day_moving_avg
FROM fct_transaction
GROUP BY day_of_month
ORDER BY day_of_month;
