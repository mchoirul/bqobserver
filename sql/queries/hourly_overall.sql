-- Hourly Utilization: overall slot-hours = SUM(total_slot_ms)/ms_per_hour.
SELECT TIMESTAMP_TRUNC(end_time, HOUR) AS hour,
       ROUND(SUM(total_slot_ms)/(1000*60*60), 2) AS slot_hours
FROM `{obs}.jobs` WHERE state = 'DONE'
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects))
GROUP BY hour ORDER BY hour;
