/* PROJECT-scope GCS extract for jobs (no org permission needed). Loops the configured
 * project list, UNIONs each project's JOBS_BY_PROJECT over the trailing window, and EXPORTs
 * once to the stable region path. (A per-project EXPORT loop would overwrite the same URI,
 * so we build one UNION and export it.) Mirrors sql/collection/project/jobs.sql.
 * Requires roles/bigquery.resourceViewer on each project in {projects_sql}.
 * Naming convention: incoming/jobs/region=<r>/jobs__<r>__*.parquet */
DECLARE projects ARRAY<STRING> DEFAULT [{projects_sql}];
DECLARE union_sql STRING DEFAULT (
  SELECT STRING_AGG(FORMAT(r"""
    SELECT '{region}' AS region, project_id, job_id, reservation_id,
      EXTRACT(DATE FROM creation_time) AS creation_date, creation_time, start_time, end_time,
      TIMESTAMP_DIFF(end_time, start_time, SECOND) AS job_duration_seconds,
      job_type, statement_type, user_email, state, error_result.reason AS error_reason,
      total_bytes_processed, total_bytes_billed, total_slot_ms,
      SAFE_DIVIDE(total_bytes_billed, POW(2,40)) * {on_demand_usd_per_tib} AS est_on_demand_usd,
      cache_hit, REGEXP_CONTAINS(LOWER(query), r'\bwhere\b') AS has_where, query
    FROM `%s`.`{region}`.INFORMATION_SCHEMA.JOBS_BY_PROJECT
    WHERE state = 'DONE'
      AND end_time > TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL {extract_lookback_hours} HOUR)
  """, p), "\nUNION ALL\n")
  FROM UNNEST(projects) AS p);

EXECUTE IMMEDIATE FORMAT(
  "EXPORT DATA OPTIONS (uri = '{gcs_uri}', format = 'PARQUET', overwrite = true) AS %s",
  union_sql);
