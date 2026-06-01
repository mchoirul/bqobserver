-- 4.4 Top 10 queries by bytes processed (data volume / on-demand cost driver).
SELECT
  job_id, region, project_id, user_email,
  ROUND(total_bytes_processed/POW(2,40), 3) AS tib_processed,
  ROUND(total_bytes_billed/POW(2,40), 3)    AS tib_billed,
  ROUND(est_on_demand_usd, 2)               AS est_usd,
  cache_hit,
  SUBSTR(query, 0, 300)                     AS query_preview
FROM `{admin_project}.{obs_dataset}.jobs`
WHERE state = 'DONE' AND job_type = 'QUERY'
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects))
ORDER BY total_bytes_processed DESC
LIMIT 10;
