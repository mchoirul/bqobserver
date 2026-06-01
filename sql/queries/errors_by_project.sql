-- Job Error: errors by project (pie).
SELECT project_id, COUNT(*) AS errors
FROM `{obs}.jobs` WHERE state = 'DONE'
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects)) AND error_reason IS NOT NULL
GROUP BY project_id ORDER BY errors DESC LIMIT 20;
