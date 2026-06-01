-- 4.3 Top 10 queries by slot-time (capacity pressure).
SELECT
  job_id, region, project_id, user_email,
  ROUND(total_slot_ms / 3600000, 2)         AS slot_hours,
  job_duration_seconds,
  ROUND(est_on_demand_usd, 2)               AS est_usd,
  SUBSTR(query, 0, 300)                     AS query_preview
FROM `{admin_project}.{obs_dataset}.jobs`
WHERE state = 'DONE' AND job_type = 'QUERY'
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects))
ORDER BY total_slot_ms DESC
LIMIT 10;
