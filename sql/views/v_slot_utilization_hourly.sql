/*
 * Hourly slots used vs reserved capacity, for the slot-usage bar panel.
 * Capacity comes from the reservation baseline (joined from obs.reservation_state,
 * populated by deploy.sh from RESERVATION_CHANGES). On-demand projects show
 * NULL capacity (autoscaled, no fixed ceiling).
 */

CREATE OR REPLACE VIEW `{admin_project}.{obs_dataset}.v_slot_utilization_hourly` AS
SELECT
  FORMAT_TIMESTAMP('%H:00', t.period_hour)            AS hour,
  t.period_hour,
  ROUND(SUM(t.avg_slots_used))                        AS slots_used,
  ANY_VALUE(r.baseline_slots)                         AS slots_capacity
FROM `{admin_project}.{obs_dataset}.slot_timeline` t
LEFT JOIN `{admin_project}.{obs_dataset}.reservation_state` r
  USING (reservation_id)
WHERE t.period_hour >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 24 HOUR)
GROUP BY hour, t.period_hour
ORDER BY t.period_hour;
