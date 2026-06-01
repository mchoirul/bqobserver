/* ORG scope. Region-tagged hourly slot usage. Watermark scoped to this region so a
 * busier region can't suppress a quieter one. Trailing 3h recompute (recent hours
 * aren't final until their jobs finish). Target: {obs_dataset}.slot_timeline. */
DECLARE watermark TIMESTAMP DEFAULT (
  SELECT COALESCE(MAX(period_hour), TIMESTAMP '2000-01-01')
  FROM `{admin_project}.{obs_dataset}.slot_timeline` WHERE region = '{region}');

MERGE `{admin_project}.{obs_dataset}.slot_timeline` T
USING (
  SELECT '{region}' AS region,
         TIMESTAMP_TRUNC(period_start, HOUR) AS period_hour,
         EXTRACT(DATE FROM period_start)     AS usage_date,
         reservation_id,
         SUM(period_slot_ms)/(60*60*1000)    AS avg_slots_used,
         COUNT(DISTINCT job_id)              AS jobs_active
  FROM `{admin_project}.{region}.INFORMATION_SCHEMA.JOBS_TIMELINE_BY_ORGANIZATION`
  WHERE period_start > TIMESTAMP_SUB(watermark, INTERVAL 3 HOUR)
  GROUP BY region, period_hour, usage_date, reservation_id
) S
ON  T.region = S.region AND T.period_hour = S.period_hour
AND COALESCE(T.reservation_id, '-') = COALESCE(S.reservation_id, '-')
WHEN NOT MATCHED THEN INSERT ROW
WHEN MATCHED THEN UPDATE SET avg_slots_used = S.avg_slots_used, jobs_active = S.jobs_active;
