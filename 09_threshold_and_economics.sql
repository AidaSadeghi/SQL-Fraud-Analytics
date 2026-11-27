WITH totals AS (
    SELECT SUM(is_fraud)                                    AS all_fraud,
           SUM(CASE WHEN is_fraud = 1 THEN amount ELSE 0 END) AS all_fraud_value,
           COUNT(*)                                         AS all_txns,
           MAX(day_of_month)                                AS days
    FROM vw_risk_score
),
by_score AS (
    SELECT risk_score,
           COUNT(*)                                           AS n,
           SUM(is_fraud)                                      AS f,
           SUM(CASE WHEN is_fraud = 1 THEN amount ELSE 0 END) AS fv
    FROM vw_risk_score
    GROUP BY risk_score
),
cumulative AS (
    SELECT risk_score                              AS threshold,
           SUM(n)  OVER (ORDER BY risk_score DESC) AS alerts,
           SUM(f)  OVER (ORDER BY risk_score DESC) AS caught,
           SUM(fv) OVER (ORDER BY risk_score DESC) AS value_caught
    FROM by_score
)
SELECT
    c.threshold,
    c.alerts,
    ROUND(1.0 * c.alerts / NULLIF(t.days, 0), 1)                    AS alerts_per_day,
    c.caught,
    t.all_fraud - c.caught                                          AS missed,
    ROUND(100.0 * c.caught / NULLIF(t.all_fraud, 0), 2)             AS recall_pct,
    ROUND(100.0 * c.caught / NULLIF(c.alerts, 0), 2)                AS precision_pct,
    ROUND(1.0 * (c.alerts - c.caught) / NULLIF(c.caught, 0), 1)     AS reviews_per_catch,
    ROUND(100.0 * c.value_caught / NULLIF(t.all_fraud_value, 0), 2) AS pct_fraud_value_caught,
    ROUND(100.0 * c.alerts / NULLIF(t.all_txns, 0), 2)              AS pct_of_volume_alerted
FROM cumulative c
CROSS JOIN totals t
ORDER BY c.threshold DESC;

WITH totals AS (
    SELECT SUM(CASE WHEN is_fraud = 1 THEN amount ELSE 0 END) AS all_fraud_value,
           MAX(day_of_month)                                  AS days
    FROM vw_risk_score
),
by_score AS (
    SELECT risk_score, COUNT(*) AS n, SUM(is_fraud) AS f,
           SUM(CASE WHEN is_fraud = 1 THEN amount ELSE 0 END) AS fv
    FROM vw_risk_score GROUP BY risk_score
),
cumulative AS (
    SELECT risk_score                              AS threshold,
           SUM(n)  OVER (ORDER BY risk_score DESC) AS alerts,
           SUM(f)  OVER (ORDER BY risk_score DESC) AS caught,
           SUM(fv) OVER (ORDER BY risk_score DESC) AS value_caught
    FROM by_score
),
economics AS (
    SELECT
        c.threshold,
        c.alerts,
        c.caught,
        ROUND(1.0 * c.alerts / NULLIF(t.days, 0), 1)                     AS alerts_per_day,
        ROUND(100.0 * c.value_caught / NULLIF(t.all_fraud_value, 0), 2)  AS pct_value_caught,
        ROUND(c.value_caught * p.recovery_rate, 0)                       AS loss_avoided,
        ROUND(c.alerts * p.cost_per_review, 0)                           AS review_cost,
        ROUND(c.value_caught * p.recovery_rate - c.alerts * p.cost_per_review, 0) AS net_benefit,
        CASE WHEN 1.0 * c.alerts / NULLIF(t.days, 0) <= p.daily_review_capacity
             THEN 'Within capacity' ELSE 'EXCEEDS CAPACITY' END          AS capacity_check
    FROM cumulative c
    CROSS JOIN totals t
    CROSS JOIN cfg_parameter p
)
SELECT
    e.*,
    ROUND(e.net_benefit / NULLIF(e.review_cost, 0), 2) AS return_per_unit_spent,
    CASE WHEN e.net_benefit = MAX(CASE WHEN e.capacity_check = 'Within capacity'
                                       THEN e.net_benefit END) OVER ()
         THEN '<<< RECOMMENDED' ELSE '' END            AS recommendation
FROM economics e
ORDER BY e.threshold DESC;

WITH totals AS (
    SELECT SUM(CASE WHEN is_fraud = 1 THEN amount ELSE 0 END) AS all_fraud_value,
           SUM(is_fraud)                                      AS all_fraud,
           MAX(day_of_month)                                  AS days
    FROM vw_risk_score
),
by_score AS (
    SELECT risk_score, COUNT(*) AS n, SUM(is_fraud) AS f,
           SUM(CASE WHEN is_fraud = 1 THEN amount ELSE 0 END) AS fv
    FROM vw_risk_score GROUP BY risk_score
),
cumulative AS (
    SELECT risk_score                              AS threshold,
           SUM(n)  OVER (ORDER BY risk_score DESC) AS alerts,
           SUM(f)  OVER (ORDER BY risk_score DESC) AS caught,
           SUM(fv) OVER (ORDER BY risk_score DESC) AS value_caught
    FROM by_score
),
economics AS (
    SELECT c.threshold, c.alerts, c.caught, c.value_caught,
           t.all_fraud, t.days,
           1.0 * c.alerts / NULLIF(t.days, 0)                                  AS alerts_per_day,
           c.value_caught * p.recovery_rate - c.alerts * p.cost_per_review      AS net_benefit,
           p.daily_review_capacity                                             AS capacity
    FROM cumulative c CROSS JOIN totals t CROSS JOIN cfg_parameter p
),
ranked AS (
    SELECT e.*,
           ROW_NUMBER() OVER (ORDER BY e.net_benefit DESC) AS rn_any,
           ROW_NUMBER() OVER (
               PARTITION BY CASE WHEN e.alerts_per_day <= e.capacity THEN 1 ELSE 0 END
               ORDER BY e.net_benefit DESC
           ) AS rn_in_group,
           CASE WHEN e.alerts_per_day <= e.capacity THEN 1 ELSE 0 END AS within_capacity
    FROM economics e
)
SELECT 'Best within capacity' AS scenario, threshold,
       ROUND(alerts_per_day, 1) AS alerts_per_day, caught,
       ROUND(100.0 * caught / NULLIF(all_fraud, 0), 2) AS recall_pct,
       ROUND(100.0 * caught / NULLIF(alerts, 0), 2)    AS precision_pct,
       ROUND(net_benefit, 0)                           AS net_benefit_per_cycle
FROM ranked WHERE within_capacity = 1 AND rn_in_group = 1
UNION ALL
SELECT 'Best if capacity were unlimited', threshold,
       ROUND(alerts_per_day, 1), caught,
       ROUND(100.0 * caught / NULLIF(all_fraud, 0), 2),
       ROUND(100.0 * caught / NULLIF(alerts, 0), 2),
       ROUND(net_benefit, 0)
FROM ranked WHERE rn_any = 1;

SELECT
    CASE WHEN risk_score >= (SELECT operating_threshold FROM cfg_parameter)
         THEN 'Caught' ELSE 'Missed' END       AS outcome,
    txn_type,
    COUNT(*)                                   AS fraud_txns,
    ROUND(SUM(amount), 0)                      AS fraud_value,
    ROUND(AVG(amount), 0)                      AS avg_amount,
    ROUND(AVG(COALESCE(drain_ratio, 0)), 3)    AS avg_drain_ratio,
    ROUND(100.0 * AVG(CAST(dest_is_dormant AS NUMERIC)), 2) AS pct_dormant_dest,
    ROUND(100.0 * AVG(CAST(is_overnight AS NUMERIC)), 2)    AS pct_overnight,
    ROUND(AVG(risk_score), 1)                  AS avg_score
FROM vw_risk_score
WHERE is_fraud = 1
GROUP BY 1, 2
ORDER BY 1, fraud_value DESC;
