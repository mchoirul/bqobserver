-- Job Execution per-job table (Google: sorted by end_time desc).
SELECT project_id, job_id, reservation_id, start_time, end_time,
       job_duration_seconds AS dur_s, job_type, state, user_email,
       ROUND(SAFE_DIVIDE(total_slot_ms, NULLIF(job_duration_seconds,0)*1000),1) AS avg_slots,
       ROUND(total_bytes_processed/POW(2,40),3) AS tib_processed
FROM `{obs}.jobs` WHERE state = 'DONE'
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects))
ORDER BY end_time DESC LIMIT 200;
