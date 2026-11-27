CREATE OR REPLACE VIEW vw_features_dev AS
SELECT * FROM fct_features
WHERE day_of_month <= (SELECT dev_period_end_day FROM cfg_parameter);

WITH base AS (SELECT AVG(CAST(is_fraud AS NUMERIC)) AS rate FROM vw_features_dev)
SELECT
    CASE
        WHEN f.drain_ratio IS NULL   THEN '0. No balance'
        WHEN f.drain_ratio <  0.25   THEN '1. Under 25%'
        WHEN f.drain_ratio <  0.50   THEN '2. 25-50%'
        WHEN f.drain_ratio <  0.90   THEN '3. 50-90%'
        WHEN f.drain_ratio <  0.999  THEN '4. 90-99.9%'
        WHEN f.drain_ratio <= 1.001  THEN '5. Full balance'
        ELSE                              '6. Over balance'
    END                                                     AS drain_band,
    COUNT(*)                                                AS txns,
    SUM(f.is_fraud)                                         AS fraud_txns,
    ROUND(100.0 * SUM(f.is_fraud) / COUNT(*), 4)            AS dev_fraud_rate_pct,
    ROUND((1.0 * SUM(f.is_fraud) / COUNT(*)) / MAX(b.rate), 1) AS dev_lift,
    ROUND(100.0 * SUM(f.is_fraud)
          / NULLIF(SUM(SUM(f.is_fraud)) OVER (), 0), 2)     AS pct_of_dev_fraud
FROM vw_features_dev f
CROSS JOIN base b
GROUP BY 1
ORDER BY 1;

WITH base AS (SELECT AVG(CAST(is_fraud AS NUMERIC)) AS rate FROM vw_features_dev),
tests AS (
    SELECT 'dest_is_dormant' AS feature, CAST(dest_is_dormant AS VARCHAR) AS band, is_fraud
    FROM vw_features_dev
    UNION ALL
    SELECT 'dest_fan_in',
           CASE WHEN dest_unique_senders >= 4 THEN '4+ senders'
                WHEN dest_unique_senders >= 2 THEN '2-3 senders'
                ELSE '1 sender' END, is_fraud
    FROM vw_features_dev
    UNION ALL
    SELECT 'is_overnight', CAST(is_overnight AS VARCHAR), is_fraud FROM vw_features_dev
    UNION ALL
    SELECT 'velocity_24h',
           CASE WHEN orig_txn_24h >= 4 THEN '4+ txns'
                WHEN orig_txn_24h >= 2 THEN '2-3 txns'
                ELSE '1 txn' END, is_fraud
    FROM vw_features_dev
    UNION ALL
    SELECT 'amount_vs_own_norm',
           CASE WHEN amount_vs_account_norm IS NULL  THEN 'n/a'
                WHEN amount_vs_account_norm >= 3     THEN '3x or more'
                WHEN amount_vs_account_norm >= 1.5   THEN '1.5-3x'
                ELSE 'under 1.5x' END, is_fraud
    FROM vw_features_dev
    UNION ALL
    SELECT 'is_round_amount', CAST(is_round_amount AS VARCHAR), is_fraud FROM vw_features_dev
    UNION ALL
    SELECT 'is_high_value',
           CASE WHEN amount >= (SELECT legacy_amount_threshold FROM cfg_parameter)
                THEN '1' ELSE '0' END, is_fraud
    FROM vw_features_dev
    UNION ALL
    SELECT 'emptied_account', CAST(emptied_account AS VARCHAR), is_fraud FROM vw_features_dev
)
SELECT
    t.feature,
    t.band,
    COUNT(*)                                                   AS txns,
    SUM(t.is_fraud)                                            AS fraud_txns,
    ROUND(100.0 * SUM(t.is_fraud) / COUNT(*), 4)               AS dev_fraud_rate_pct,
    ROUND((1.0 * SUM(t.is_fraud) / COUNT(*)) / MAX(b.rate), 1) AS dev_lift,
    ROUND(100.0 * SUM(t.is_fraud)
          / NULLIF(SUM(SUM(t.is_fraud)) OVER (PARTITION BY t.feature), 0), 2) AS pct_of_dev_fraud
FROM tests t
CROSS JOIN base b
GROUP BY t.feature, t.band
ORDER BY t.feature, dev_lift DESC, t.band;
