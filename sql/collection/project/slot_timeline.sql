/* PROJECT scope. Loops projects into stg_slot, then aggregates ACROSS projects per
 * (region, hour, reservation) in one MERGE (per-project MERGE would overwrite). */
DECLARE watermark TIMESTAMP DEFAULT (
  SELECT COALESCE(MAX(period_hour), TIMESTAMP '2000-01-01')
  FROM `{admin_project}.{obs_dataset}.slot_timeline` WHERE region = '{region}');
DECLARE projects ARRAY<STRING> DEFAULT [{projects_sql}];

TRUNCATE TABLE `{admin_project}.{stg_dataset}.stg_slot`;

FOR rec IN (SELECT p FROM UNNEST(projects) AS p) DO
  EXECUTE IMMEDIATE FORMAT(r"""
    INSERT `{admin_project}.{stg_dataset}.stg_slot` (period_start, reservation_id, period_slot_ms, job_id)
    SELECT period_start, reservation_id, period_slot_ms, job_id
    FROM `%s`.`{region}`.INFORMATION_SCHEMA.JOBS_TIMELINE_BY_PROJECT
    WHERE period_start > @wm_ov
  """, rec.p)
  USING TIMESTAMP_SUB(watermark, INTERVAL 3 HOUR) AS wm_ov;
END FOR;

MERGE `{admin_project}.{obs_dataset}.slot_timeline` T
USING (
  SELECT '{region}' AS region,
         TIMESTAMP_TRUNC(period_start, HOUR) AS period_hour,
         EXTRACT(DATE FROM period_start)     AS usage_date,
         reservation_id,
         SUM(period_slot_ms)/(60*60*1000)    AS avg_slots_used,
         COUNT(DISTINCT job_id)              AS jobs_active
  FROM `{admin_project}.{stg_dataset}.stg_slot`
  GROUP BY region, period_hour, usage_date, reservation_id
) S
ON  T.region = S.region AND T.period_hour = S.period_hour
AND COALESCE(T.reservation_id, '-') = COALESCE(S.reservation_id, '-')
WHEN NOT MATCHED THEN INSERT ROW
WHEN MATCHED THEN UPDATE SET avg_slots_used = S.avg_slots_used, jobs_active = S.jobs_active;
