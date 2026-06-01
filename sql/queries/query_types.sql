-- 4.7b Query-type insights: where does the work/spend go?
SELECT
  job_type, statement_type,
  COUNT(*)                                   AS jobs,
  ROUND(SUM(total_slot_ms)/3600000, 1)       AS slot_hours,
  ROUND(SUM(total_bytes_billed)/POW(2,40),3) AS tib_billed,
  ROUND(SUM(est_on_demand_usd), 2)           AS est_usd
FROM `{admin_project}.{obs_dataset}.jobs`
WHERE state = 'DONE'
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects))
GROUP BY job_type, statement_type
ORDER BY est_usd DESC
LIMIT 20;
