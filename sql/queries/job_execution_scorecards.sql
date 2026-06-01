-- Job Execution scorecards.
SELECT COUNT(DISTINCT project_id) AS projects,
       COUNT(DISTINCT user_email) AS users,
       COUNTIF(job_type='QUERY')   AS query_jobs,
       COUNTIF(job_type='LOAD')    AS load_jobs,
       COUNTIF(job_type='COPY')    AS copy_jobs,
       COUNTIF(job_type='EXTRACT') AS extract_jobs,
       ROUND(AVG(SAFE_DIVIDE(total_slot_ms, NULLIF(job_duration_seconds,0)*1000)),1) AS avg_slots,
       ROUND(SUM(total_bytes_processed)/POW(2,40),2) AS tib_processed,
       ROUND(AVG(job_duration_seconds),1) AS avg_duration_s
FROM `{obs}.jobs` WHERE state = 'DONE'
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects));
