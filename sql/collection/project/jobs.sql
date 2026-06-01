/* PROJECT scope (no org permission). Loops the configured project list and reads
 * each project's JOBS_BY_PROJECT into staging, then one MERGE. Requires
 * roles/bigquery.resourceViewer on each project in {projects_sql}.
 * deploy renders {projects_sql} to a quoted CSV, e.g. 'proj-a','proj-b'. */
DECLARE watermark TIMESTAMP DEFAULT (
  SELECT COALESCE(MAX(end_time), TIMESTAMP '2000-01-01')
  FROM `{admin_project}.{obs_dataset}.jobs` WHERE region = '{region}');
DECLARE projects ARRAY<STRING> DEFAULT [{projects_sql}];

TRUNCATE TABLE `{admin_project}.{stg_dataset}.stg_jobs`;

FOR rec IN (SELECT p FROM UNNEST(projects) AS p) DO
  EXECUTE IMMEDIATE FORMAT(r"""
    INSERT `{admin_project}.{stg_dataset}.stg_jobs`
      (region, project_id, job_id, reservation_id, creation_date, creation_time,
       start_time, end_time, job_duration_seconds, job_type, statement_type,
       user_email, state, error_reason, total_bytes_processed, total_bytes_billed,
       total_slot_ms, est_on_demand_usd, cache_hit, has_where, query)
    SELECT '{region}', project_id, job_id, reservation_id,
      EXTRACT(DATE FROM creation_time), creation_time, start_time, end_time,
      TIMESTAMP_DIFF(end_time, start_time, SECOND),
      job_type, statement_type, user_email, state, error_result.reason,
      total_bytes_processed, total_bytes_billed, total_slot_ms,
      SAFE_DIVIDE(total_bytes_billed, POW(2,40)) * {on_demand_usd_per_tib},
      cache_hit, REGEXP_CONTAINS(LOWER(query), r'\bwhere\b'), query
    FROM `%s`.`{region}`.INFORMATION_SCHEMA.JOBS_BY_PROJECT
    WHERE state='DONE' AND end_time > @wm_ov AND creation_time > @wm_scan
  """, rec.p)
  USING TIMESTAMP_SUB(watermark, INTERVAL {overlap_minutes} MINUTE) AS wm_ov,
        TIMESTAMP_SUB(watermark, INTERVAL {scan_bound_days} DAY)   AS wm_scan;
END FOR;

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
