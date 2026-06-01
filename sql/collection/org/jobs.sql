/*
 * Portions adapted from Google LLC's bigquery-utils
 * (dashboards/system_tables/sql/job_execution.sql), Apache-2.0.
 *
 * One scheduled query PER REGION, RUNNING IN THAT REGION'S LOCATION.
 * BigQuery is region-local: a query reading `region-<r>`.INFORMATION_SCHEMA can
 * only write to tables in region <r>. So staging + curated for an ingest are the
 * region-local datasets {stg_dataset} / {obs_dataset} (which deploy renders to
 * obs_stg_<r> / obs_<r> for multi-region, or plain obs_stg / obs single-region).
 * A separate consolidation step copies each region's curated jobs into the hub
 * obs.jobs that the dashboard reads (SQL cannot union across regions).
 *
 * Steps: (1) truncate region-local staging  (2) extract watermark-bounded window
 * (3) MERGE staging -> region-local curated jobs (idempotent on job_id+region).
 * Cleanups vs. earlier draft: single DECLARE watermark (both bounds agree), and
 * an explicit-column MERGE INSERT (robust to schema drift, unlike INSERT ROW).
 */

DECLARE watermark TIMESTAMP DEFAULT (
  SELECT COALESCE(MAX(end_time), TIMESTAMP '2000-01-01')
  FROM `{admin_project}.{obs_dataset}.jobs` WHERE region = '{region}'
);

TRUNCATE TABLE `{admin_project}.{stg_dataset}.stg_jobs`;

INSERT `{admin_project}.{stg_dataset}.stg_jobs`
  (region, project_id, job_id, reservation_id, creation_date, creation_time,
   start_time, end_time, job_duration_seconds, job_type, statement_type,
   user_email, state, error_reason, total_bytes_processed, total_bytes_billed,
   total_slot_ms, est_on_demand_usd, cache_hit, has_where, query)
SELECT
  '{region}', project_id, job_id, reservation_id,
  EXTRACT(DATE FROM creation_time),
  creation_time, start_time, end_time,
  TIMESTAMP_DIFF(end_time, start_time, SECOND),
  job_type, statement_type, user_email, state,
  error_result.reason,
  total_bytes_processed, total_bytes_billed, total_slot_ms,
  SAFE_DIVIDE(total_bytes_billed, POW(2,40)) * {on_demand_usd_per_tib},
  cache_hit,
  REGEXP_CONTAINS(LOWER(query), r'\bwhere\b'),
  query
FROM `{admin_project}.{region}.INFORMATION_SCHEMA.JOBS_BY_ORGANIZATION`
WHERE state = 'DONE'
  AND end_time      > TIMESTAMP_SUB(watermark, INTERVAL {overlap_minutes} MINUTE)   -- overlap for late arrivals
  AND creation_time > TIMESTAMP_SUB(watermark, INTERVAL {scan_bound_days} DAY);      -- scan bound; > longest job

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
