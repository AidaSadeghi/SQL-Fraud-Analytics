CREATE OR REPLACE VIEW vw_risk_component AS
    SELECT txn_id, 'FULL_DRAIN'        AS condition_code FROM fct_features
    WHERE drain_ratio >= 0.999 AND drain_ratio <= 1.001
UNION ALL
    SELECT txn_id, 'DORMANT_RECIPIENT' FROM fct_features
    WHERE dest_is_dormant = 1
UNION ALL
    SELECT txn_id, 'HIGH_VALUE'        FROM fct_features
    WHERE amount >= (SELECT legacy_amount_threshold FROM cfg_parameter)
UNION ALL
    SELECT txn_id, 'OVERNIGHT'         FROM fct_features
    WHERE is_overnight = 1
UNION ALL
    SELECT txn_id, 'ZERO_BALANCE'      FROM fct_features
    WHERE emptied_account = 1;

CREATE OR REPLACE VIEW vw_risk_score AS
SELECT
    f.*,
    COALESCE(s.risk_score, 0) AS risk_score,
    COALESCE(s.reason_codes, '(none)') AS reason_codes
FROM fct_features f
LEFT JOIN (
    SELECT
        c.txn_id,
        SUM(w.points)                                          AS risk_score,
        STRING_AGG(c.condition_code, ' | ' ORDER BY w.points DESC) AS reason_codes
    FROM vw_risk_component c
    INNER JOIN cfg_scorecard_weight w ON c.condition_code = w.condition_code
    GROUP BY c.txn_id
) s ON f.txn_id = s.txn_id;

SELECT
    risk_score,
    COUNT(*)                                                   AS txns,
    SUM(is_fraud)                                              AS fraud_txns,
    COUNT(*) - SUM(is_fraud)                                   AS legit_txns,
    ROUND(100.0 * SUM(is_fraud) / COUNT(*), 4)                 AS fraud_rate_pct,
    ROUND(SUM(CASE WHEN is_fraud = 1 THEN amount ELSE 0 END), 0) AS fraud_value
FROM vw_risk_score
GROUP BY risk_score
ORDER BY risk_score DESC;

SELECT
    w.condition_code,
    w.points,
    COUNT(*)                                     AS times_fired,
    SUM(f.is_fraud)                              AS fraud_among_fired,
    ROUND(100.0 * SUM(f.is_fraud) / COUNT(*), 2) AS precision_if_used_alone_pct,
    w.rationale
FROM vw_risk_component c
INNER JOIN cfg_scorecard_weight w ON c.condition_code = w.condition_code
INNER JOIN fct_features f         ON c.txn_id         = f.txn_id
GROUP BY w.condition_code, w.points, w.rationale
ORDER BY w.points DESC;

WITH scored AS (
    SELECT s.*,
           CASE WHEN s.risk_score >= (SELECT operating_threshold FROM cfg_parameter)
                THEN 1 ELSE 0 END AS alerted
    FROM vw_risk_score s
),
metrics AS (
    SELECT 'New scorecard' AS control,
           SUM(CASE WHEN alerted = 1 AND is_fraud = 1 THEN 1 ELSE 0 END) AS tp,
           SUM(CASE WHEN alerted = 1 AND is_fraud = 0 THEN 1 ELSE 0 END) AS fp,
           SUM(CASE WHEN alerted = 0 AND is_fraud = 1 THEN 1 ELSE 0 END) AS fn,
           SUM(CASE WHEN alerted = 0 AND is_fraud = 0 THEN 1 ELSE 0 END) AS tn,
           SUM(CASE WHEN alerted = 1 AND is_fraud = 1 THEN amount ELSE 0 END) AS value_caught,
           MAX(day_of_month) AS days
    FROM scored
    UNION ALL
    SELECT 'Incumbent legacy rule',
           SUM(CASE WHEN legacy_flag = 1 AND is_fraud = 1 THEN 1 ELSE 0 END),
           SUM(CASE WHEN legacy_flag = 1 AND is_fraud = 0 THEN 1 ELSE 0 END),
           SUM(CASE WHEN legacy_flag = 0 AND is_fraud = 1 THEN 1 ELSE 0 END),
           SUM(CASE WHEN legacy_flag = 0 AND is_fraud = 0 THEN 1 ELSE 0 END),
           SUM(CASE WHEN legacy_flag = 1 AND is_fraud = 1 THEN amount ELSE 0 END),
           MAX(day_of_month)
    FROM scored
)
SELECT
    control,
    tp AS caught, fp AS false_alarms, fn AS missed, tn AS correctly_passed,
    ROUND(100.0 * tp / NULLIF(tp + fn, 0), 2)  AS recall_pct,
    ROUND(100.0 * tp / NULLIF(tp + fp, 0), 2)  AS precision_pct,
    ROUND(1.0 * (tp + fp) / NULLIF(days, 0), 1) AS alerts_per_day,
    ROUND(value_caught, 0)                      AS fraud_value_caught
FROM metrics;
