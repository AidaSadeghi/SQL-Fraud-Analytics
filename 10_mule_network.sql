WITH fraud_recipients AS (
    SELECT DISTINCT dest_account
    FROM fct_transaction
    WHERE txn_type = 'TRANSFER' AND is_fraud = 1
),
senders AS (
    SELECT DISTINCT orig_account FROM fct_transaction
)
SELECT
    COUNT(*)                                                         AS fraud_transfer_recipients,
    SUM(CASE WHEN s.orig_account IS NOT NULL THEN 1 ELSE 0 END)      AS ever_send_anything,
    ROUND(100.0 * SUM(CASE WHEN s.orig_account IS NOT NULL THEN 1 ELSE 0 END)
          / COUNT(*), 2)                                             AS pct_linkable
FROM fraud_recipients r
LEFT JOIN senders s ON r.dest_account = s.orig_account;

WITH chains AS (
    SELECT
        t.txn_id                  AS transfer_id,
        c.txn_id                  AS cashout_id,
        t.orig_account            AS victim_account,
        t.dest_account            AS mule_account,
        c.dest_account            AS final_destination,
        t.amount                  AS transfer_amount,
        c.amount                  AS cashout_amount,
        c.step_hour - t.step_hour AS hours_to_cashout,
        t.is_fraud                AS transfer_is_fraud,
        c.is_fraud                AS cashout_is_fraud
    FROM fct_features t
    INNER JOIN fct_features c
        ON  t.dest_account = c.orig_account
        AND c.step_hour   >= t.step_hour
        AND c.step_hour   <= t.step_hour + 24
        AND ABS(c.amount - t.amount) <= t.amount * 0.02
    WHERE t.txn_type = 'TRANSFER'
      AND c.txn_type = 'CASH_OUT'
)
SELECT
    COUNT(*)                                                                      AS chains_detected,
    COALESCE(SUM(CASE WHEN transfer_is_fraud = 1 AND cashout_is_fraud = 1 THEN 1 ELSE 0 END), 0) AS both_legs_fraud,
    COALESCE(SUM(CASE WHEN transfer_is_fraud = 0 AND cashout_is_fraud = 0 THEN 1 ELSE 0 END), 0) AS both_legs_legit,
    ROUND(100.0 * SUM(CASE WHEN transfer_is_fraud = 1 THEN 1 ELSE 0 END)
          / NULLIF(COUNT(*), 0), 2)                                               AS pct_chains_fraudulent,
    ROUND(AVG(hours_to_cashout), 2)                                               AS avg_hours_to_cashout,
    ROUND(MAX(hours_to_cashout), 0)                                               AS max_hours_to_cashout,
    ROUND(SUM(transfer_amount), 0)                                                AS total_chained_value
FROM chains;

SELECT
    f.dest_account                               AS suspect_account,
    COUNT(*)                                     AS inbound_txns,
    COUNT(DISTINCT f.orig_account)               AS unique_senders,
    ROUND(SUM(f.amount), 0)                      AS total_received,
    ROUND(AVG(f.amount), 0)                      AS avg_received,
    MAX(f.step_hour) - MIN(f.step_hour)          AS active_span_hours,
    SUM(f.is_fraud)                              AS confirmed_fraud_inbound,
    ROUND(100.0 * SUM(f.is_fraud) / COUNT(*), 2) AS pct_inbound_fraud,
    ROUND(AVG(f.drain_ratio), 3)                 AS avg_sender_drain_ratio
FROM fct_features f
WHERE f.dest_kind = 'CUSTOMER'
GROUP BY f.dest_account
HAVING COUNT(DISTINCT f.orig_account) >= 3
ORDER BY total_received DESC, suspect_account
LIMIT 25;
