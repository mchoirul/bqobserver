/*
 * Reservation snapshot: capacity, edition, and autoscale ceiling per reservation,
 * from INFORMATION_SCHEMA.RESERVATIONS. Feeds the capacity line, reservation-type
 * insight, and the idle-reservation rule. MERGE on reservation_id.
 * Target: {admin_project}.{obs_dataset}.reservation_state
 */
MERGE `{admin_project}.{obs_dataset}.reservation_state` T
USING (
  SELECT
    reservation_name                                    AS reservation_id,
    slot_capacity                                       AS baseline_slots,
    ignore_idle_slots,
    edition,                                            -- STANDARD | ENTERPRISE | ENTERPRISE_PLUS
    autoscale.max_slots                                 AS autoscale_max_slots,
    CURRENT_TIMESTAMP()                                 AS updated_at
  FROM `{admin_project}.{region}.INFORMATION_SCHEMA.RESERVATIONS`
) S
ON T.reservation_id = S.reservation_id
WHEN NOT MATCHED THEN INSERT (reservation_id, baseline_slots, ignore_idle_slots, edition, autoscale_max_slots, updated_at)
  VALUES (S.reservation_id, S.baseline_slots, S.ignore_idle_slots, S.edition, S.autoscale_max_slots, S.updated_at)
WHEN MATCHED THEN UPDATE SET
  baseline_slots = S.baseline_slots, ignore_idle_slots = S.ignore_idle_slots,
  edition = S.edition, autoscale_max_slots = S.autoscale_max_slots, updated_at = S.updated_at;
