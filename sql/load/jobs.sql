/* Runs in the HUB location. Loads all pending parquet from the hub bucket into
 * staging (OVERWRITE = fresh each load), then MERGEs into the consolidated raw
 * jobs table. Region tag travels in the files, so one load covers every region.
 * load.sh archives the files afterward so they aren't re-loaded. */
LOAD DATA OVERWRITE `{admin_project}.{stg_dataset}.stg_jobs`
FROM FILES (format = 'PARQUET', uris = ['gs://{hub_bucket}/incoming/jobs/*.parquet']);

MERGE `{admin_project}.{obs_dataset}.jobs` T
USING `{admin_project}.{stg_dataset}.stg_jobs` S
ON T.job_id = S.job_id AND T.region = S.region
WHEN NOT MATCHED THEN
  INSERT (region, project_id, job_id, reservation_id, creation_date, creation_time,
          start_time, end_time, job_duration_seconds, job_type, statement_type,
          user_email, state, error_reason, total_bytes_processed, total_bytes_billed,
          total_slot_ms, est_on_demand_usd, cache_hit, has_where, query)
  VALUES (S.region, S.project_id, S.job_id, S.reservation_id, S.creation_date, S.creation_time,
          S.start_time, S.end_time, S.job_duration_seconds, S.job_type, S.statement_type,
          S.user_email, S.state, S.error_reason, S.total_bytes_processed, S.total_bytes_billed,
          S.total_slot_ms, S.est_on_demand_usd, S.cache_hit, S.has_where, S.query)
WHEN MATCHED THEN UPDATE SET
  end_time = S.end_time, state = S.state,
  total_bytes_billed = S.total_bytes_billed, total_slot_ms = S.total_slot_ms,
  est_on_demand_usd = S.est_on_demand_usd;
