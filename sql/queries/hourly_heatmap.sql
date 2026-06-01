-- Hourly Utilization heatmap: avg slot-hours by day-of-week x hour-of-day.
SELECT FORMAT_TIMESTAMP('%a', end_time) AS dow,
       EXTRACT(HOUR FROM end_time)      AS hour,
       ROUND(SUM(total_slot_ms)/(1000*60*60), 2) AS slot_hours
FROM `{obs}.jobs` WHERE state = 'DONE'
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects))
GROUP BY dow, hour ORDER BY hour;
