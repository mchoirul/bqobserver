-- 4.1 Top 10 slowest queries in the selected interval.
SELECT
  job_id, region, project_id, user_email, statement_type,
  job_duration_seconds,
  ROUND(total_slot_ms / 3600000, 1)        AS slot_hours,
  ROUND(total_bytes_billed / POW(2,40), 3) AS tib_billed,
  ROUND(est_on_demand_usd, 2)              AS est_usd,
  SUBSTR(query, 0, 300)                    AS query_preview
FROM `{admin_project}.{obs_dataset}.jobs`
WHERE state = 'DONE' AND job_type = 'QUERY'
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects))
ORDER BY job_duration_seconds DESC
LIMIT 10;
