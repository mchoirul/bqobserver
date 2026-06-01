-- Daily Utilization broken down by {dimension} (job_type|project_id|reservation_id|user_email).
-- {dimension} is substituted by the app from a fixed allowlist (not user free-text).
SELECT EXTRACT(DATE FROM end_time)              AS day,
       CAST(IFNULL(CAST({dimension} AS STRING), 'null') AS STRING) AS series,
       ROUND(SUM(total_slot_ms)/(1000*60*60*24), 2) AS slot_days
FROM `{obs}.jobs` WHERE state = 'DONE'
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects))
GROUP BY day, series ORDER BY day;
