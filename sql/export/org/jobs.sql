/* ORG-scope extract to GCS. Runs IN {region}'s location; EXPORT bucket must be
 * co-located with {region}. Trailing window (no hub watermark read — that table is
 * cross-region); the load-side MERGE dedups. {gcs_uri} is a STABLE per-region path
 * OVERWRITTEN each run, e.g. gs://bkt/incoming/region=region-us/*.parquet, so the
 * bucket holds only the latest extract per region (no archive/cleanup needed).
 * Project scope: see sql/export/project/jobs.sql (extract.sh picks org vs project). */
EXPORT DATA OPTIONS (uri = '{gcs_uri}', format = 'PARQUET', overwrite = true) AS
SELECT
  '{region}' AS region, project_id, job_id, reservation_id,
  EXTRACT(DATE FROM creation_time) AS creation_date, creation_time, start_time, end_time,
  TIMESTAMP_DIFF(end_time, start_time, SECOND) AS job_duration_seconds,
  job_type, statement_type, user_email, state, error_result.reason AS error_reason,
  total_bytes_processed, total_bytes_billed, total_slot_ms,
  SAFE_DIVIDE(total_bytes_billed, POW(2,40)) * {on_demand_usd_per_tib} AS est_on_demand_usd,
  cache_hit, REGEXP_CONTAINS(LOWER(query), r'\bwhere\b') AS has_where, query
FROM `{admin_project}.{region}.INFORMATION_SCHEMA.JOBS_BY_ORGANIZATION`
WHERE state = 'DONE'
  AND end_time > TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL {extract_lookback_hours} HOUR);
