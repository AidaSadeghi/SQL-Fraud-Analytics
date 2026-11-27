CREATE OR REPLACE VIEW vw_daily_monitoring AS
WITH daily AS (
    SELECT
        day_of_month,
        COUNT(*)   AS txns,
        SUM(amount) AS value,
        SUM(CASE WHEN risk_score >= (SELECT operating_threshold FROM cfg_parameter)
                 THEN 1 ELSE 0 END) AS alerts,
        SUM(is_fraud) AS frauds,
        SUM(CASE WHEN risk_score >= (SELECT operating_threshold FROM cfg_parameter)
                  AND is_fraud = 1 THEN 1 ELSE 0 END) AS caught,
        SUM(CASE WHEN is_fraud = 1 THEN amount ELSE 0 END) AS fraud_value,
        SUM(CASE WHEN risk_score >= (SELECT operating_threshold FROM cfg_parameter)
                  AND is_fraud = 1 THEN amount ELSE 0 END) AS value_caught
    FROM vw_risk_score
    GROUP BY day_of_month
)
SELECT
    day_of_month,
    txns, alerts, frauds, caught,
    ROUND(100.0 * alerts / NULLIF(txns, 0), 4)   AS alert_rate_pct,
    ROUND(100.0 * caught / NULLIF(frauds, 0), 2) AS recall_pct,
    ROUND(100.0 * caught / NULLIF(alerts, 0), 2) AS precision_pct,
    ROUND(fraud_value, 0)                        AS fraud_value,
    ROUND(value_caught, 0)                       AS value_caught,
    ROUND(AVG(alerts) OVER (ORDER BY day_of_month
          ROWS BETWEEN 7 PRECEDING AND 1 PRECEDING), 1) AS baseline_alerts,
    CASE
        WHEN AVG(alerts) OVER (ORDER BY day_of_month
             ROWS BETWEEN 7 PRECEDING AND 1 PRECEDING) IS NULL
            THEN 'Warming up'
        WHEN alerts > 1.5 * AVG(alerts) OVER (ORDER BY day_of_month
             ROWS BETWEEN 7 PRECEDING AND 1 PRECEDING)
            THEN 'ALERT SPIKE - investigate'
        WHEN alerts < 0.5 * AVG(alerts) OVER (ORDER BY day_of_month
             ROWS BETWEEN 7 PRECEDING AND 1 PRECEDING)
            THEN 'ALERT DROP - check pipeline'
        ELSE 'Stable'
    END AS drift_status,
    CASE
        WHEN AVG(txns) OVER (ORDER BY day_of_month
             ROWS BETWEEN 7 PRECEDING AND 1 PRECEDING) IS NULL
            THEN 'Warming up'
        WHEN txns > 1.5 * AVG(txns) OVER (ORDER BY day_of_month
             ROWS BETWEEN 7 PRECEDING AND 1 PRECEDING)
            THEN 'VOLUME SPIKE - investigate'
        WHEN txns < 0.5 * AVG(txns) OVER (ORDER BY day_of_month
             ROWS BETWEEN 7 PRECEDING AND 1 PRECEDING)
            THEN 'VOLUME DROP - check feed'
        ELSE 'Stable'
    END AS volume_status
FROM daily;

SELECT * FROM vw_daily_monitoring ORDER BY day_of_month;

CREATE OR REPLACE VIEW vw_alert_queue AS
SELECT
    txn_id,
    day_of_month,
    hour_of_day,
    txn_type,
    ROUND(amount, 2) AS amount,
    orig_account     AS sender,
    dest_account     AS recipient,
    risk_score,
    reason_codes,
    CASE
        WHEN risk_score >= (SELECT queue_hold_score FROM cfg_parameter)
         AND amount >= (SELECT legacy_amount_threshold FROM cfg_parameter)
            THEN 'P1 - hold and call'
        WHEN risk_score >= (SELECT queue_hold_score FROM cfg_parameter)
            THEN 'P2 - hold'
        WHEN risk_score >= (SELECT queue_same_day_score FROM cfg_parameter)
            THEN 'P3 - review same day'
        ELSE 'P4 - monitor'
    END AS action,
    is_fraud AS outcome_label
FROM vw_risk_score
WHERE risk_score >= (SELECT operating_threshold FROM cfg_parameter);

SELECT * FROM vw_alert_queue ORDER BY risk_score DESC, amount DESC, txn_id LIMIT 20;

SELECT
    action,
    COUNT(*)                                        AS alerts,
    ROUND(AVG(risk_score), 1)                       AS avg_score,
    ROUND(SUM(amount), 0)                           AS exposure,
    SUM(outcome_label)                              AS true_fraud,
    ROUND(100.0 * SUM(outcome_label) / COUNT(*), 2) AS precision_pct
FROM vw_alert_queue
GROUP BY action
ORDER BY action;
