-- Daily Utilization scorecards (Google: projects/reservations/users used).
SELECT COUNT(DISTINCT project_id)     AS projects,
       COUNT(DISTINCT reservation_id) AS reservations,
       COUNT(DISTINCT user_email)     AS users,
       COUNT(*)                       AS jobs
FROM `{obs}.jobs` WHERE state = 'DONE'
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects));
