/* GCS extract: slot_timeline (hourly slots per reservation, region-tagged).
 * Aggregated at export to keep parquet small; load-side MERGE recomputes recent
 * hours. Naming convention: incoming/slot_timeline/region=<r>/slot_timeline__<r>__*.parquet */
EXPORT DATA OPTIONS (uri = '{gcs_uri}', format = 'PARQUET', overwrite = true) AS
SELECT '{region}' AS region,
  TIMESTAMP_TRUNC(period_start, HOUR) AS period_hour,
  EXTRACT(DATE FROM period_start)     AS usage_date,
  reservation_id,
  SUM(period_slot_ms)/(60*60*1000)    AS avg_slots_used,
  COUNT(DISTINCT job_id)              AS jobs_active
FROM `{admin_project}.{region}.INFORMATION_SCHEMA.JOBS_TIMELINE_BY_ORGANIZATION`
WHERE period_start > TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL {extract_lookback_hours} HOUR)
GROUP BY region, period_hour, usage_date, reservation_id;
