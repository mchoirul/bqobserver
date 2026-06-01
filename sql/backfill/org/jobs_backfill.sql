/*
 * One-time backfill of obs.jobs, one day per run (see deploy/backfill.sh).
 * Keyed on end_time DATE to match the incremental watermark logic. Idempotent:
 * MERGE on job_id means re-running a day is safe. Bounded scan per day keeps
 * each query cheap and fills partitions cleanly. JOBS_BY_ORGANIZATION retains
 * ~180 days, so that is the furthest back this can reach.
 */

MERGE `{admin_project}.{obs_dataset}.jobs` T
USING (
  SELECT
    '{region}'                                                       AS region,
    project_id, job_id, reservation_id,
    EXTRACT(DATE FROM creation_time)                                  AS creation_date,
    creation_time, start_time, end_time,
    TIMESTAMP_DIFF(end_time, start_time, SECOND)                      AS job_duration_seconds,
    job_type, statement_type, user_email, state,
    error_result.reason                                              AS error_reason,
    total_bytes_processed, total_bytes_billed, total_slot_ms,
    SAFE_DIVIDE(total_bytes_billed, POW(2,40)) * {on_demand_usd_per_tib} AS est_on_demand_usd,
    cache_hit,
    REGEXP_CONTAINS(LOWER(query), r'\bwhere\b')                      AS has_where,
    query
  FROM `{admin_project}.{region}.INFORMATION_SCHEMA.JOBS_BY_ORGANIZATION`
  WHERE state = 'DONE'
    AND EXTRACT(DATE FROM end_time) = DATE('{backfill_date}')
) S
ON T.job_id = S.job_id AND T.region = S.region
WHEN NOT MATCHED THEN
  INSERT (region, project_id, job_id, reservation_id, creation_date, creation_time,
          start_time, end_time, job_duration_seconds, job_type, statement_type,
          user_email, state, error_reason, total_bytes_processed, total_bytes_billed,
          total_slot_ms, est_on_demand_usd, cache_hit, has_where, query)
  VALUES (S.region, S.project_id, S.job_id, S.reservation_id, S.creation_date, S.creation_time,
          S.start_time, S.end_time, S.job_duration_seconds, S.job_type, S.statement_type,
          S.user_email, S.state, S.error_reason, S.total_bytes_processed, S.total_bytes_billed,
          S.total_slot_ms, S.est_on_demand_usd, S.cache_hit, S.has_where, S.query);
