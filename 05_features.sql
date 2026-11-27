DROP TABLE IF EXISTS fct_features CASCADE;
CREATE TABLE fct_features AS
WITH scoped AS (
    SELECT * FROM fct_transaction
    WHERE txn_type IN ('TRANSFER', 'CASH_OUT')
),
windowed AS (
    SELECT
        s.*,

        CASE WHEN s.orig_balance_before > 0
             THEN s.amount / s.orig_balance_before
             ELSE NULL END                                   AS drain_ratio,

        CASE WHEN s.dest_kind = 'CUSTOMER'
              AND s.dest_balance_before = 0
              AND s.dest_balance_after  = 0
              AND s.amount > 0
             THEN 1 ELSE 0 END                                AS dest_is_dormant,

        COUNT(*) OVER (
            PARTITION BY s.orig_account ORDER BY s.step_hour
            RANGE BETWEEN 24 PRECEDING AND CURRENT ROW
        )                                                     AS orig_txn_24h,
        SUM(s.amount) OVER (
            PARTITION BY s.orig_account ORDER BY s.step_hour
            RANGE BETWEEN 24 PRECEDING AND CURRENT ROW
        )                                                     AS orig_value_24h,

        AVG(s.amount) OVER (PARTITION BY s.orig_account)      AS orig_avg_amount,
        COUNT(*)      OVER (PARTITION BY s.orig_account)      AS orig_lifetime_txns,
        MAX(s.amount) OVER (PARTITION BY s.orig_account)      AS orig_max_amount,

        CASE WHEN s.amount = ROUND(s.amount, -3) AND s.amount >= 1000
             THEN 1 ELSE 0 END                                AS is_round_amount
    FROM scoped s
)
SELECT
    w.*,
    r.inbound_unique_senders  AS dest_unique_senders,
    r.inbound_txns            AS dest_inbound_txns,
    r.inbound_span_hours      AS dest_active_span_hours,
    CASE WHEN w.orig_avg_amount > 0
         THEN w.amount / w.orig_avg_amount
         ELSE NULL END                                        AS amount_vs_account_norm,
    CASE WHEN w.amount >= w.orig_max_amount THEN 1 ELSE 0 END AS is_account_record_amount,
    CASE WHEN w.orig_balance_after = 0 AND w.orig_balance_before > 0
         THEN 1 ELSE 0 END                                    AS emptied_account
FROM windowed w
LEFT JOIN agg_recipient r ON w.dest_account = r.dest_account;

SELECT
    COUNT(*)                                   AS scoped_txns,
    SUM(is_fraud)                              AS fraud_txns,
    ROUND(100.0 * SUM(is_fraud) / COUNT(*), 4) AS fraud_rate_pct
FROM fct_features;

SELECT
    CASE
        WHEN inbound_unique_senders = 1               THEN '1 sender'
        WHEN inbound_unique_senders BETWEEN 2 AND 3   THEN '2-3 senders'
        WHEN inbound_unique_senders BETWEEN 4 AND 10  THEN '4-10 senders'
        WHEN inbound_unique_senders BETWEEN 11 AND 50 THEN '11-50 senders'
        ELSE '50+ senders'
    END                               AS fan_in_band,
    COUNT(*)                          AS accounts,
    ROUND(AVG(inbound_value), 0)      AS avg_inbound_value,
    ROUND(AVG(inbound_span_hours), 1) AS avg_active_span_hours
FROM agg_recipient
GROUP BY 1
ORDER BY accounts DESC;
