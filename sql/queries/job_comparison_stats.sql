-- Job Comparison: side-by-side KPIs for a fast vs slow job (@job1 / @job2).
SELECT job_id, project_id, reservation_id, user_email, statement_type,
       TIMESTAMP_DIFF(end_time, start_time, SECOND) AS duration_s,
       ROUND(total_bytes_processed/POW(2,40),3)     AS tib_processed,
       ROUND(total_bytes_billed/POW(2,40),3)        AS tib_billed,
       ROUND(total_slot_ms/3600000,2)               AS slot_hours,
       cache_hit, error_result.reason                AS error_reason
FROM `{admin_project}.{region}.INFORMATION_SCHEMA.JOBS_BY_ORGANIZATION`
WHERE job_id IN (@job1, @job2);
