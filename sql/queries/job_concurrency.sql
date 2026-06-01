-- Job Comparison: count of jobs running concurrently in the same project during
-- each target job's runtime window (slot demand context).
WITH targets AS (
  SELECT job_id, project_id, start_time, end_time
  FROM `{admin_project}.{region}.INFORMATION_SCHEMA.JOBS_BY_ORGANIZATION` WHERE job_id IN (@job1, @job2)
)
SELECT t.job_id AS target_job, t.project_id,
       COUNTIF(j.state = 'RUNNING' OR j.state = 'DONE') AS concurrent_jobs,
       COUNT(DISTINCT j.reservation_id)                 AS reservations_touched
FROM targets t
JOIN `{admin_project}.{region}.INFORMATION_SCHEMA.JOBS_BY_ORGANIZATION` j
  ON j.project_id = t.project_id
 AND j.start_time < t.end_time
 AND j.end_time   > t.start_time
GROUP BY target_job, t.project_id;
