LOAD DATA OVERWRITE `{admin_project}.{stg_dataset}.stg_slot_agg`
FROM FILES (format = 'PARQUET', uris = ['gs://{hub_bucket}/incoming/slot_timeline/*.parquet']);

MERGE `{admin_project}.{obs_dataset}.slot_timeline` T
USING `{admin_project}.{stg_dataset}.stg_slot_agg` S
ON  T.region = S.region AND T.period_hour = S.period_hour
AND COALESCE(T.reservation_id, '-') = COALESCE(S.reservation_id, '-')
WHEN NOT MATCHED THEN INSERT ROW
WHEN MATCHED THEN UPDATE SET avg_slots_used = S.avg_slots_used, jobs_active = S.jobs_active;
