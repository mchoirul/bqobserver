-- Job Error: multi-dimensional error table (project, job_type, statement_type, reason).
SELECT project_id, job_type, statement_type, error_reason, COUNT(*) AS errors
FROM `{obs}.jobs` WHERE state = 'DONE'
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects)) AND error_reason IS NOT NULL
GROUP BY project_id, job_type, statement_type, error_reason
ORDER BY errors DESC LIMIT 50;
