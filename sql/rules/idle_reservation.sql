/*
 * Rule: idle_reservation
 * Reservation baseline that is under-utilized over the window. Emits a finding
 * with a `bq update` command to right-size the baseline.
 */

WITH usage AS (
  SELECT
    t.reservation_id,
    AVG(t.avg_slots_used)                       AS mean_slots_used,
    APPROX_QUANTILES(t.avg_slots_used, 100)[OFFSET(95)] AS p95_slots_used
  FROM `{admin_project}.{obs_dataset}.slot_timeline` t
  WHERE t.usage_date >= CURRENT_DATE() - {window_days}
    AND t.reservation_id IS NOT NULL
  GROUP BY t.reservation_id
)
SELECT
  'idle_reservation'                                            AS rule_id,
  'high'                                                        AS severity,
  u.reservation_id                                             AS target,
  'Reservation baseline under-utilized'                        AS summary,
  CONCAT(ROUND(r.baseline_slots), ' baseline · ',
         ROUND(100 * u.mean_slots_used / r.baseline_slots), '% used') AS detail,
  100 * u.mean_slots_used / r.baseline_slots                   AS observed,
  {utilization_pct_threshold}                                  AS threshold,
  -- monthly saving from cutting idle baseline to p95 demand
  (r.baseline_slots - CEIL(u.p95_slots_used)) * {slot_hour_usd} * 730 AS est_monthly_usd,
  CAST(NULL AS STRING)                                         AS remediation_sql,
  CONCAT('bq update --reservation --location=', '{region_short}',
         ' --slots=', CAST(CAST(CEIL(u.p95_slots_used) AS INT64) AS STRING),
         ' ', u.reservation_id)                                AS remediation_cli
FROM usage u
JOIN `{admin_project}.{obs_dataset}.reservation_state` r USING (reservation_id)
WHERE r.baseline_slots > 0
  AND 100 * u.mean_slots_used / r.baseline_slots < {utilization_pct_threshold};
