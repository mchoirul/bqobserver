-- Daily Utilization: overall slot-days = SUM(total_slot_ms)/ms_per_day.
SELECT EXTRACT(DATE FROM end_time) AS day,
       ROUND(SUM(total_slot_ms) / (1000*60*60*24), 2) AS slot_days
FROM `{obs}.jobs` WHERE state = 'DONE'
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects))
GROUP BY day ORDER BY day;
