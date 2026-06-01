/* PROJECT-scope GCS extract for slot_timeline. Loops the project list, UNIONs each
 * project's raw JOBS_TIMELINE_BY_PROJECT rows over the trailing window, then aggregates
 * ACROSS the union once per (region, hour, reservation) and EXPORTs to the stable region
 * path. Mirrors sql/collection/project/slot_timeline.sql.
 * Requires roles/bigquery.resourceViewer on each project in {projects_sql}.
 * Naming convention: incoming/slot_timeline/region=<r>/slot_timeline__<r>__*.parquet */
DECLARE projects ARRAY<STRING> DEFAULT [{projects_sql}];
DECLARE union_sql STRING DEFAULT (
  SELECT STRING_AGG(FORMAT(r"""
    SELECT period_start, reservation_id, period_slot_ms, job_id
    FROM `%s`.`{region}`.INFORMATION_SCHEMA.JOBS_TIMELINE_BY_PROJECT
    WHERE period_start > TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL {extract_lookback_hours} HOUR)
  """, p), "\nUNION ALL\n")
  FROM UNNEST(projects) AS p);

EXECUTE IMMEDIATE FORMAT(r"""
  EXPORT DATA OPTIONS (uri = '{gcs_uri}', format = 'PARQUET', overwrite = true) AS
  SELECT '{region}' AS region,
    TIMESTAMP_TRUNC(period_start, HOUR) AS period_hour,
    EXTRACT(DATE FROM period_start)     AS usage_date,
    reservation_id,
    SUM(period_slot_ms)/(60*60*1000)    AS avg_slots_used,
    COUNT(DISTINCT job_id)              AS jobs_active
  FROM ( %s )
  GROUP BY region, period_hour, usage_date, reservation_id
""", union_sql);
