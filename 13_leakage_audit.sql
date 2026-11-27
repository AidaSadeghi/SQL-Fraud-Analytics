WITH conditions AS (
    SELECT txn_id, condition_code FROM vw_risk_component
    UNION ALL
    SELECT txn_id, 'EXACT_DRAIN' FROM fct_features
    WHERE orig_balance_before > 0 AND amount = orig_balance_before
),
totals AS (
    SELECT SUM(is_fraud) AS all_fraud, COUNT(*) - SUM(is_fraud) AS all_legit
    FROM fct_features
)
SELECT
    c.condition_code,
    SUM(f.is_fraud)                                             AS fraud_matched,
    ROUND(100.0 * SUM(f.is_fraud) / t.all_fraud, 2)             AS pct_of_fraud,
    COUNT(*) - SUM(f.is_fraud)                                  AS legit_matched,
    ROUND(100.0 * (COUNT(*) - SUM(f.is_fraud)) / t.all_legit, 4) AS pct_of_legit,
    ROUND(100.0 * SUM(f.is_fraud) / COUNT(*), 2)                AS precision_alone_pct
FROM conditions c
INNER JOIN fct_features f ON c.txn_id = f.txn_id
CROSS JOIN totals t
GROUP BY c.condition_code, t.all_fraud, t.all_legit
ORDER BY pct_of_fraud DESC, legit_matched, c.condition_code;

SELECT
    txn_type,
    CASE WHEN is_fraud = 1 THEN 'Fraud' ELSE 'Legit' END            AS outcome,
    COUNT(*)                                                        AS txns,
    ROUND(100.0 * AVG(CASE WHEN dest_balance_before = dest_balance_after
                           THEN 1 ELSE 0 END), 2)                   AS pct_dest_balance_unchanged
FROM fct_features
GROUP BY txn_type, outcome
ORDER BY txn_type, outcome;

WITH hourly AS (
    SELECT hour_of_day,
           SUM(1 - is_fraud) AS legit,
           SUM(is_fraud)     AS fraud
    FROM fct_features
    GROUP BY hour_of_day
)
SELECT
    'Legit' AS population,
    MAX(legit) AS busiest_hour_txns,
    MIN(legit) AS quietest_hour_txns,
    ROUND(1.0 * MAX(legit) / NULLIF(MIN(legit), 0), 1) AS busiest_to_quietest
FROM hourly
UNION ALL
SELECT
    'Fraud',
    MAX(fraud),
    MIN(fraud),
    ROUND(1.0 * MAX(fraud) / NULLIF(MIN(fraud), 0), 1)
FROM hourly;

WITH verdict (condition_code, verdict, reason) AS (
    VALUES
    ('FULL_DRAIN',        'ARTIFACT', 'Simulated fraud empties the account exactly, every time (13.1).'),
    ('ZERO_BALANCE',      'ARTIFACT', 'Same balance arithmetic as FULL_DRAIN.'),
    ('DORMANT_RECIPIENT', 'ARTIFACT', 'Recipient balance not written on fraudulent TRANSFER only (13.2).'),
    ('OVERNIGHT',         'ARTIFACT', 'Fraud injected at a flat hourly rate; legit has a fake sleep pattern (13.3).'),
    ('HIGH_VALUE',        'KEEP',     'Amount is known at authorisation. Kept in 14 for TRANSFER only (13.5).'),
    ('COLLECTION_ACCT',   'DROPPED',  'Lift below 1 in 06. Rebuilt in 14 as past-only fan-in (new recipient).'),
    ('OFF_PROFILE',       'DROPPED',  'Cannot fire: no account has enough history (06).')
)
SELECT
    v.condition_code,
    COALESCE(w.points, 0) AS points_in_08,
    v.verdict,
    v.reason
FROM verdict v
LEFT JOIN cfg_scorecard_weight w ON v.condition_code = w.condition_code
ORDER BY v.verdict, points_in_08 DESC, v.condition_code;

SELECT
    txn_type,
    CASE WHEN is_fraud = 1 THEN 'Fraud' ELSE 'Legit' END                AS outcome,
    COUNT(*)                                                            AS txns,
    ROUND(CAST(PERCENTILE_CONT(0.99) WITHIN GROUP (ORDER BY amount) AS NUMERIC), 0)      AS p99_amount,
    ROUND(MAX(amount), 0)                                               AS max_amount,
    SUM(CASE WHEN amount >= 1000000 THEN 1 ELSE 0 END)                  AS txns_1m_plus,
    ROUND(100.0 * SUM(CASE WHEN amount >= 1000000
                            AND amount = orig_balance_before THEN 1 ELSE 0 END)
          / NULLIF(SUM(CASE WHEN amount >= 1000000 THEN 1 ELSE 0 END), 0), 2) AS pct_1m_plus_exact_drain
FROM fct_features
GROUP BY txn_type, outcome
ORDER BY txn_type, outcome;
