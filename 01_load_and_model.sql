DROP TABLE IF EXISTS cfg_parameter CASCADE;
CREATE TABLE cfg_parameter AS
SELECT
    32     AS operating_threshold,
    12.0   AS cost_per_review,
    0.85   AS recovery_rate,
    150    AS daily_review_capacity,
    20     AS dev_period_end_day,
    200000 AS legacy_amount_threshold,
    75     AS queue_hold_score,
    55     AS queue_same_day_score;

DROP TABLE IF EXISTS cfg_scorecard_weight CASCADE;
CREATE TABLE cfg_scorecard_weight (
    condition_code  VARCHAR,
    points          INTEGER,
    rationale       VARCHAR
);

INSERT INTO cfg_scorecard_weight VALUES
    ('FULL_DRAIN',        35, 'Highest single-feature lift. Balance moved in full.'),
    ('DORMANT_RECIPIENT', 25, 'Second-highest lift. Overlaps drain heavily, so weighted below it.'),
    ('HIGH_VALUE',        10, 'Severity weighting rather than detection.'),
    ('OVERNIGHT',          8, 'Amplifier. Weak alone, sharpens a real trigger.'),
    ('ZERO_BALANCE',       5, 'Correlated with FULL_DRAIN, so weighted down to '
                           || 'avoid double-counting one piece of evidence.');

DROP TABLE IF EXISTS stg_transaction CASCADE;
CREATE TABLE stg_transaction AS
SELECT
    ROW_NUMBER() OVER (ORDER BY step, "nameOrig", "nameDest", amount) AS txn_id,
    CAST(step             AS INTEGER) AS step_hour,
    UPPER(TRIM(type))                 AS txn_type,
    CAST(amount           AS DECIMAL(18,2)) AS amount,
    "nameOrig"                        AS orig_account,
    CAST("oldbalanceOrg"  AS DECIMAL(18,2)) AS orig_balance_before,
    CAST("newbalanceOrig" AS DECIMAL(18,2)) AS orig_balance_after,
    "nameDest"                        AS dest_account,
    CAST("oldbalanceDest" AS DECIMAL(18,2)) AS dest_balance_before,
    CAST("newbalanceDest" AS DECIMAL(18,2)) AS dest_balance_after,
    CAST("isFraud"        AS INTEGER) AS is_fraud,
    CAST("isFlaggedFraud" AS INTEGER) AS legacy_flag
FROM raw_paysim;

DROP TABLE IF EXISTS dim_calendar CASCADE;
CREATE TABLE dim_calendar AS
SELECT
    step_hour,
    CAST(FLOOR((step_hour - 1) / 24.0) AS INTEGER) + 1 AS day_of_month,
    (step_hour - 1) % 24                               AS hour_of_day,
    CASE WHEN (step_hour - 1) % 24 BETWEEN 0 AND 8 THEN 1 ELSE 0 END AS is_overnight,
    CASE
        WHEN (step_hour - 1) % 24 BETWEEN  0 AND  5 THEN 'Overnight 00-05'
        WHEN (step_hour - 1) % 24 BETWEEN  6 AND  8 THEN 'Early 06-08'
        WHEN (step_hour - 1) % 24 BETWEEN  9 AND 16 THEN 'Business 09-16'
        WHEN (step_hour - 1) % 24 BETWEEN 17 AND 20 THEN 'Evening 17-20'
        ELSE 'Late 21-23'
    END                                                AS day_part
FROM (SELECT DISTINCT step_hour FROM stg_transaction) s;

DROP TABLE IF EXISTS dim_account CASCADE;
CREATE TABLE dim_account AS
WITH all_parties AS (
    SELECT orig_account AS account_id FROM stg_transaction
    UNION
    SELECT dest_account AS account_id FROM stg_transaction
),
sending AS (
    SELECT orig_account                AS account_id,
           COUNT(*)                    AS txns_sent,
           SUM(amount)                 AS value_sent,
           COUNT(DISTINCT dest_account) AS distinct_payees,
           MIN(step_hour)              AS first_send_hour,
           MAX(step_hour)              AS last_send_hour
    FROM stg_transaction
    GROUP BY orig_account
),
receiving AS (
    SELECT dest_account                AS account_id,
           COUNT(*)                    AS txns_received,
           SUM(amount)                 AS value_received,
           COUNT(DISTINCT orig_account) AS distinct_payers,
           MIN(step_hour)              AS first_receive_hour,
           MAX(step_hour)              AS last_receive_hour
    FROM stg_transaction
    GROUP BY dest_account
)
SELECT
    p.account_id,
    CASE WHEN LEFT(p.account_id, 1) = 'M' THEN 'MERCHANT' ELSE 'CUSTOMER' END AS account_kind,
    COALESCE(s.txns_sent, 0)       AS txns_sent,
    COALESCE(s.value_sent, 0)      AS value_sent,
    COALESCE(s.distinct_payees, 0) AS distinct_payees,
    COALESCE(r.txns_received, 0)   AS txns_received,
    COALESCE(r.value_received, 0)  AS value_received,
    COALESCE(r.distinct_payers, 0) AS distinct_payers,
    LEAST(COALESCE(s.first_send_hour, 9999), COALESCE(r.first_receive_hour, 9999)) AS first_seen_hour,
    GREATEST(COALESCE(s.last_send_hour, -1), COALESCE(r.last_receive_hour, -1))    AS last_seen_hour
FROM all_parties p
LEFT JOIN sending   s ON p.account_id = s.account_id
LEFT JOIN receiving r ON p.account_id = r.account_id;

DROP TABLE IF EXISTS agg_recipient CASCADE;
CREATE TABLE agg_recipient AS
SELECT
    dest_account,
    COUNT(*)                        AS inbound_txns,
    COUNT(DISTINCT orig_account)    AS inbound_unique_senders,
    SUM(amount)                     AS inbound_value,
    MIN(step_hour)                  AS first_inbound_hour,
    MAX(step_hour)                  AS last_inbound_hour,
    MAX(step_hour) - MIN(step_hour) AS inbound_span_hours
FROM stg_transaction
GROUP BY dest_account;

DROP TABLE IF EXISTS fct_transaction CASCADE;
CREATE TABLE fct_transaction AS
SELECT
    t.txn_id,
    t.step_hour,
    c.day_of_month,
    c.hour_of_day,
    c.day_part,
    c.is_overnight,
    t.txn_type,
    t.amount,
    t.orig_account,
    a.account_kind    AS orig_kind,
    t.orig_balance_before,
    t.orig_balance_after,
    t.dest_account,
    b.account_kind    AS dest_kind,
    b.distinct_payers AS dest_distinct_payers,
    b.txns_received   AS dest_txns_received,
    t.dest_balance_before,
    t.dest_balance_after,
    t.is_fraud,
    t.legacy_flag
FROM stg_transaction t
INNER JOIN dim_calendar c ON t.step_hour    = c.step_hour
INNER JOIN dim_account  a ON t.orig_account = a.account_id
INNER JOIN dim_account  b ON t.dest_account = b.account_id;

SELECT
    (SELECT COUNT(*) FROM stg_transaction) AS staged_rows,
    (SELECT COUNT(*) FROM fct_transaction) AS fact_rows,
    (SELECT COUNT(*) FROM stg_transaction)
  - (SELECT COUNT(*) FROM fct_transaction) AS variance;
