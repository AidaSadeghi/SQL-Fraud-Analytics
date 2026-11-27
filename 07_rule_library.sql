WITH tagged AS (
    SELECT
        is_fraud,
        amount,
        day_of_month,
        CASE WHEN txn_type = 'TRANSFER'
              AND amount > (SELECT legacy_amount_threshold FROM cfg_parameter)
             THEN 1 ELSE 0 END                                          AS r0_legacy,
        CASE WHEN drain_ratio >= 0.999 AND drain_ratio <= 1.001
             THEN 1 ELSE 0 END                                          AS r1_full_drain,
        CASE WHEN dest_is_dormant = 1 THEN 1 ELSE 0 END                 AS r2_dormant_dest,
        CASE WHEN drain_ratio >= 0.999 AND drain_ratio <= 1.001
              AND dest_is_dormant = 1
             THEN 1 ELSE 0 END                                          AS r3_drain_and_dormant,
        CASE WHEN drain_ratio >= 0.999 AND drain_ratio <= 1.001
              AND is_overnight = 1
             THEN 1 ELSE 0 END                                          AS r4_drain_overnight,
        CASE WHEN drain_ratio >= 0.999 AND drain_ratio <= 1.001
              AND amount >= (SELECT legacy_amount_threshold FROM cfg_parameter)
             THEN 1 ELSE 0 END                                          AS r5_drain_high_value,
        CASE WHEN dest_unique_senders >= 4 AND amount >= 10000
             THEN 1 ELSE 0 END                                          AS r6_collection_acct,
        CASE WHEN emptied_account = 1 THEN 1 ELSE 0 END                 AS r7_emptied
    FROM vw_features_dev
),
unpivoted AS (
    SELECT 'R0 Legacy: TRANSFER over limit'  AS rule_name, r0_legacy AS fired, is_fraud, amount, day_of_month FROM tagged
    UNION ALL SELECT 'R1 Full balance drain',           r1_full_drain,        is_fraud, amount, day_of_month FROM tagged
    UNION ALL SELECT 'R2 Dormant recipient',            r2_dormant_dest,      is_fraud, amount, day_of_month FROM tagged
    UNION ALL SELECT 'R3 Drain + dormant recipient',    r3_drain_and_dormant, is_fraud, amount, day_of_month FROM tagged
    UNION ALL SELECT 'R4 Drain + overnight',            r4_drain_overnight,   is_fraud, amount, day_of_month FROM tagged
    UNION ALL SELECT 'R5 Drain + high value',           r5_drain_high_value,  is_fraud, amount, day_of_month FROM tagged
    UNION ALL SELECT 'R6 Collection acct 4+ payers',    r6_collection_acct,   is_fraud, amount, day_of_month FROM tagged
    UNION ALL SELECT 'R7 Account emptied to zero',      r7_emptied,           is_fraud, amount, day_of_month FROM tagged
),
scored AS (
    SELECT
        rule_name,
        SUM(CASE WHEN fired = 1 AND is_fraud = 1 THEN 1 ELSE 0 END)      AS true_pos,
        SUM(CASE WHEN fired = 1 AND is_fraud = 0 THEN 1 ELSE 0 END)      AS false_pos,
        SUM(CASE WHEN fired = 0 AND is_fraud = 1 THEN 1 ELSE 0 END)      AS false_neg,
        SUM(CASE WHEN fired = 1 AND is_fraud = 1 THEN amount ELSE 0 END) AS value_caught,
        MAX(day_of_month)                                               AS days
    FROM unpivoted
    GROUP BY rule_name
)
SELECT
    rule_name,
    true_pos  AS dev_caught,
    false_pos AS dev_false_alarms,
    false_neg AS dev_missed,
    ROUND(100.0 * true_pos / NULLIF(true_pos + false_neg, 0), 2)             AS dev_recall_pct,
    ROUND(100.0 * true_pos / NULLIF(true_pos + false_pos, 0), 2)             AS dev_precision_pct,
    ROUND(2.0 * true_pos / NULLIF(2 * true_pos + false_pos + false_neg, 0), 3) AS dev_f1,
    ROUND(1.0 * (true_pos + false_pos) / NULLIF(days, 0), 1)                 AS dev_alerts_per_day,
    ROUND(1.0 * false_pos / NULLIF(true_pos, 0), 1)                          AS dev_reviews_per_catch,
    ROUND(value_caught, 0)                                                   AS dev_fraud_value_caught
FROM scored
ORDER BY dev_f1 DESC, rule_name;
