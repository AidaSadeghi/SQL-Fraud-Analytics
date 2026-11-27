DROP TABLE IF EXISTS fct_leakfree CASCADE;
CREATE TABLE fct_leakfree AS
WITH pair_first AS (
    SELECT dest_account, orig_account, MIN(step_hour) AS first_step
    FROM fct_transaction
    GROUP BY dest_account, orig_account
),
timeline AS (
    SELECT dest_account, first_step AS step_hour, 1 AS new_sender, NULL AS txn_id
    FROM pair_first
    UNION ALL
    SELECT dest_account, step_hour, 0, txn_id
    FROM fct_transaction
    WHERE txn_type IN ('TRANSFER', 'CASH_OUT')
),
prior AS (
    SELECT txn_id,
           COALESCE(SUM(new_sender) OVER (
               PARTITION BY dest_account ORDER BY step_hour
               RANGE BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
           ), 0) AS prior_senders
    FROM timeline
)
SELECT
    f.txn_id,
    f.day_of_month,
    CASE WHEN f.day_of_month <= (SELECT dev_period_end_day FROM cfg_parameter)
         THEN 'A. Development' ELSE 'B. Holdout' END AS period,
    f.txn_type,
    f.amount,
    p.prior_senders,
    f.is_fraud,
    f.legacy_flag
FROM fct_transaction f
INNER JOIN prior p ON f.txn_id = p.txn_id
WHERE p.txn_id IS NOT NULL;

CREATE OR REPLACE VIEW vw_leakfree_component AS
    SELECT txn_id, 'NEW_RECIPIENT_TRANSFER' AS condition_code FROM fct_leakfree
    WHERE txn_type = 'TRANSFER' AND prior_senders = 0
UNION ALL
    SELECT txn_id, 'NEW_RECIPIENT_CASHOUT' FROM fct_leakfree
    WHERE txn_type = 'CASH_OUT' AND prior_senders = 0
UNION ALL
    SELECT txn_id, 'LARGE_TRANSFER' FROM fct_leakfree
    WHERE txn_type = 'TRANSFER' AND amount >= 1000000;

DROP TABLE IF EXISTS cfg_leakfree_weight CASCADE;
CREATE TABLE cfg_leakfree_weight AS
WITH dev_base AS (
    SELECT 1.0 * SUM(is_fraud) / COUNT(*) AS base_rate
    FROM fct_leakfree WHERE period = 'A. Development'
)
SELECT
    c.condition_code,
    CAST(GREATEST(0, ROUND(10 * LN(NULLIF(1.0 * SUM(f.is_fraud) / COUNT(*), 0)
                                   / b.base_rate))) AS INTEGER) AS points,
    COUNT(*)                                                     AS dev_fired,
    SUM(f.is_fraud)                                              AS dev_fraud,
    ROUND(1.0 * SUM(f.is_fraud) / COUNT(*) / b.base_rate, 1)     AS dev_lift
FROM vw_leakfree_component c
INNER JOIN fct_leakfree f ON c.txn_id = f.txn_id
CROSS JOIN dev_base b
WHERE f.period = 'A. Development'
GROUP BY c.condition_code, b.base_rate;

SELECT * FROM cfg_leakfree_weight ORDER BY points DESC;

CREATE OR REPLACE VIEW vw_leakfree_score AS
SELECT
    f.*,
    COALESCE(s.risk_score, 0)          AS risk_score,
    COALESCE(s.reason_codes, '(none)') AS reason_codes
FROM fct_leakfree f
LEFT JOIN (
    SELECT c.txn_id,
           SUM(w.points) AS risk_score,
           STRING_AGG(c.condition_code, ' | ' ORDER BY w.points DESC) AS reason_codes
    FROM vw_leakfree_component c
    INNER JOIN cfg_leakfree_weight w ON c.condition_code = w.condition_code
    GROUP BY c.txn_id
) s ON f.txn_id = s.txn_id;

DROP TABLE IF EXISTS cfg_leakfree_threshold CASCADE;
CREATE TABLE cfg_leakfree_threshold AS
WITH dev AS (
    SELECT risk_score, COUNT(*) AS n, SUM(is_fraud) AS f
    FROM vw_leakfree_score
    WHERE period = 'A. Development'
    GROUP BY risk_score
),
cumulative AS (
    SELECT risk_score AS threshold,
           SUM(n) OVER (ORDER BY risk_score DESC) AS alerts,
           SUM(f) OVER (ORDER BY risk_score DESC) AS caught,
           SUM(f) OVER ()                         AS all_fraud
    FROM dev
),
dev_menu AS (
    SELECT threshold, alerts, caught,
           ROUND(1.0 * alerts / (SELECT dev_period_end_day FROM cfg_parameter), 1) AS dev_alerts_per_day,
           ROUND(100.0 * caught / all_fraud, 2) AS dev_recall_pct,
           ROUND(100.0 * caught / alerts, 2)    AS dev_precision_pct,
           2.0 * caught / (alerts + all_fraud)  AS dev_f1
    FROM cumulative
)
SELECT threshold, dev_alerts_per_day, dev_recall_pct, dev_precision_pct,
       ROUND(dev_f1, 3) AS dev_f1
FROM dev_menu
ORDER BY dev_f1 DESC, threshold DESC
LIMIT 1;

SELECT * FROM cfg_leakfree_threshold;

WITH scored AS (
    SELECT s.*,
           CASE WHEN s.risk_score >= (SELECT threshold FROM cfg_leakfree_threshold)
                THEN 1 ELSE 0 END AS alerted
    FROM vw_leakfree_score s
)
SELECT
    period,
    COUNT(DISTINCT day_of_month)                                  AS days,
    COUNT(*)                                                      AS txns,
    SUM(is_fraud)                                                 AS fraud_txns,
    ROUND(100.0 * SUM(is_fraud) / COUNT(*), 4)                    AS fraud_rate_pct,
    SUM(alerted)                                                  AS alerts,
    ROUND(1.0 * SUM(alerted) / COUNT(DISTINCT day_of_month), 1)   AS alerts_per_day,
    SUM(CASE WHEN alerted = 1 AND is_fraud = 1 THEN 1 ELSE 0 END) AS caught,
    ROUND(100.0 * SUM(CASE WHEN alerted = 1 AND is_fraud = 1 THEN 1 ELSE 0 END)
          / NULLIF(SUM(is_fraud), 0), 2)                          AS recall_pct,
    ROUND(100.0 * SUM(CASE WHEN alerted = 1 AND is_fraud = 1 THEN 1 ELSE 0 END)
          / NULLIF(SUM(alerted), 0), 2)                           AS precision_pct,
    ROUND((1.0 * SUM(CASE WHEN alerted = 1 AND is_fraud = 1 THEN 1 ELSE 0 END)
           / NULLIF(SUM(alerted), 0))
          / (1.0 * SUM(is_fraud) / COUNT(*)), 1)                  AS lift
FROM scored
GROUP BY period
ORDER BY period;

WITH holdout AS (
    SELECT l.txn_id, l.is_fraud, l.legacy_flag,
           CASE WHEN l.risk_score >= (SELECT threshold FROM cfg_leakfree_threshold)
                THEN 1 ELSE 0 END AS leakfree_alert,
           CASE WHEN o.risk_score >= (SELECT operating_threshold FROM cfg_parameter)
                THEN 1 ELSE 0 END AS original_alert
    FROM vw_leakfree_score l
    INNER JOIN vw_risk_score o ON l.txn_id = o.txn_id
    WHERE l.period = 'B. Holdout'
),
controls AS (
    SELECT '1. Legacy rule' AS control, legacy_flag AS alerted, is_fraud FROM holdout
    UNION ALL
    SELECT '2. Original scorecard (leaky)', original_alert, is_fraud FROM holdout
    UNION ALL
    SELECT '3. Leak-free scorecard', leakfree_alert, is_fraud FROM holdout
),
base AS (
    SELECT 1.0 * SUM(is_fraud) / COUNT(*) AS fraud_rate FROM holdout
)
SELECT
    c.control,
    SUM(c.alerted)                                                    AS alerts,
    SUM(c.alerted * c.is_fraud)                                       AS caught,
    SUM(c.is_fraud) - SUM(c.alerted * c.is_fraud)                     AS missed,
    ROUND(100.0 * SUM(c.alerted * c.is_fraud) / NULLIF(SUM(c.is_fraud), 0), 2) AS recall_pct,
    ROUND(100.0 * SUM(c.alerted * c.is_fraud) / NULLIF(SUM(c.alerted), 0), 2)  AS precision_pct,
    ROUND((1.0 * SUM(c.alerted * c.is_fraud) / NULLIF(SUM(c.alerted), 0))
          / b.fraud_rate, 1)                                          AS lift,
    ROUND(100.0 * b.fraud_rate, 4)                                    AS holdout_fraud_rate_pct
FROM controls c
CROSS JOIN base b
GROUP BY c.control, b.fraud_rate
ORDER BY c.control;

WITH h AS (
    SELECT risk_score, COUNT(*) AS n, SUM(is_fraud) AS f
    FROM vw_leakfree_score
    WHERE period = 'B. Holdout'
    GROUP BY risk_score
),
totals AS (
    SELECT SUM(f) AS all_fraud FROM h
)
SELECT
    risk_score                                               AS threshold,
    SUM(n) OVER w                                            AS alerts,
    SUM(f) OVER w                                            AS caught,
    ROUND(100.0 * SUM(f) OVER w / t.all_fraud, 2)            AS recall_pct,
    ROUND(100.0 * SUM(f) OVER w / SUM(n) OVER w, 2)          AS precision_pct
FROM h
CROSS JOIN totals t
WINDOW w AS (ORDER BY risk_score DESC)
ORDER BY threshold DESC;
