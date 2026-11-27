WITH split AS (
    SELECT s.*,
           CASE WHEN s.day_of_month <= (SELECT dev_period_end_day FROM cfg_parameter)
                THEN 'A. Development' ELSE 'B. Holdout' END AS period,
           CASE WHEN s.risk_score >= (SELECT operating_threshold FROM cfg_parameter)
                THEN 1 ELSE 0 END                           AS alerted
    FROM vw_risk_score s
)
SELECT
    period,
    MIN(day_of_month)                                           AS first_day,
    MAX(day_of_month)                                           AS last_day,
    COUNT(*)                                                    AS txns,
    SUM(is_fraud)                                               AS fraud_txns,
    ROUND(100.0 * SUM(is_fraud) / COUNT(*), 4)                  AS fraud_rate_pct,
    SUM(CASE WHEN alerted = 1 AND is_fraud = 1 THEN 1 ELSE 0 END) AS caught,
    SUM(CASE WHEN alerted = 1 AND is_fraud = 0 THEN 1 ELSE 0 END) AS false_alarms,
    ROUND(100.0 * SUM(CASE WHEN alerted = 1 AND is_fraud = 1 THEN 1 ELSE 0 END)
          / NULLIF(SUM(is_fraud), 0), 2)                        AS recall_pct,
    ROUND(100.0 * SUM(CASE WHEN alerted = 1 AND is_fraud = 1 THEN 1 ELSE 0 END)
          / NULLIF(SUM(alerted), 0), 2)                         AS precision_pct,
    ROUND(SUM(CASE WHEN alerted = 1 AND is_fraud = 1 THEN amount ELSE 0 END), 0) AS value_caught
FROM split
GROUP BY period
ORDER BY period;

WITH daily AS (
    SELECT
        day_of_month,
        COUNT(*)      AS txns,
        SUM(is_fraud) AS frauds,
        SUM(CASE WHEN risk_score >= (SELECT operating_threshold FROM cfg_parameter)
                 THEN 1 ELSE 0 END) AS alerts,
        SUM(CASE WHEN risk_score >= (SELECT operating_threshold FROM cfg_parameter)
                  AND is_fraud = 1 THEN 1 ELSE 0 END) AS caught
    FROM vw_risk_score
    GROUP BY day_of_month
)
SELECT
    day_of_month,
    txns, alerts, frauds, caught,
    ROUND(100.0 * caught / NULLIF(frauds, 0), 2) AS recall_pct,
    ROUND(100.0 * caught / NULLIF(alerts, 0), 2) AS precision_pct,
    ROUND(AVG(alerts) OVER (ORDER BY day_of_month
          ROWS BETWEEN 6 PRECEDING AND CURRENT ROW), 1) AS alerts_7day_avg
FROM daily
ORDER BY day_of_month;
