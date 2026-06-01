-- Job Comparison: query stages as % of slot-time, per job (bottleneck finder).
SELECT job_id, stage.name AS stage_name,
       SUM(stage.slot_ms) AS stage_slot_ms,
       ROUND(100 * SAFE_DIVIDE(SUM(stage.slot_ms),
             SUM(SUM(stage.slot_ms)) OVER (PARTITION BY job_id)), 1) AS pct_of_slot_ms
FROM `{admin_project}.{region}.INFORMATION_SCHEMA.JOBS_BY_ORGANIZATION`, UNNEST(job_stages) AS stage
WHERE job_id IN (@job1, @job2)
GROUP BY job_id, stage_name
ORDER BY job_id, stage_slot_ms DESC;
