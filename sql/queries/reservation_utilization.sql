-- 4.6 Reservation utilization & type. Joins slot usage to reservation capacity.
WITH used AS (
  SELECT reservation_id,
         AVG(avg_slots_used)                                   AS mean_slots,
         APPROX_QUANTILES(avg_slots_used, 100)[OFFSET(95)]     AS p95_slots,
         MAX(avg_slots_used)                                   AS peak_slots
  FROM `{admin_project}.{obs_dataset}.slot_timeline`
  WHERE period_hour >= @start_ts AND reservation_id IS NOT NULL
  GROUP BY reservation_id
)
SELECT
  r.reservation_id,
  r.edition,                                                   -- reservation TYPE
  IF(r.autoscale_max_slots > 0, 'autoscale', 'baseline')       AS scaling,
  r.baseline_slots,
  r.autoscale_max_slots,
  ROUND(u.mean_slots, 1)                                       AS mean_slots_used,
  ROUND(u.p95_slots, 1)                                        AS p95_slots_used,
  ROUND(u.peak_slots, 1)                                       AS peak_slots_used,
  ROUND(100 * SAFE_DIVIDE(u.mean_slots, r.baseline_slots), 1)  AS utilization_pct
FROM `{admin_project}.{obs_dataset}.reservation_state` r
LEFT JOIN used u USING (reservation_id)
ORDER BY utilization_pct;
