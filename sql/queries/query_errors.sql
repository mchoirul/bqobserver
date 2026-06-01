-- 4.7a Job/query error insights, grouped by failure reason.
SELECT
  error_reason,
  COUNT(*)                       AS failures,
  COUNT(DISTINCT user_email)     AS users_affected,
  COUNT(DISTINCT project_id)     AS projects_affected,
  ANY_VALUE(statement_type)      AS sample_statement_type
FROM `{admin_project}.{obs_dataset}.jobs`
WHERE state = 'DONE' AND error_reason IS NOT NULL
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects))
GROUP BY error_reason
ORDER BY failures DESC
LIMIT 20;
