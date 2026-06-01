-- 4.2 Top 10 most active users by job count (cost & slots shown alongside).
SELECT
  user_email,
  COUNT(*)                                  AS jobs,
  ROUND(SUM(total_slot_ms) / 3600000, 1)    AS slot_hours,
  ROUND(SUM(total_bytes_billed)/POW(2,40),3) AS tib_billed,
  ROUND(SUM(est_on_demand_usd), 2)          AS est_usd
FROM `{admin_project}.{obs_dataset}.jobs`
WHERE state = 'DONE'
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects))
GROUP BY user_email
ORDER BY jobs DESC
LIMIT 10;
