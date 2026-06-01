-- Reservation report: current assignments (assignee, job type, reservation, capacity).
SELECT a.assignee_type, a.assignee_id, a.job_type,
       a.reservation_id, r.edition, r.baseline_slots AS slot_capacity
FROM `{obs}.assignment_state` a
LEFT JOIN `{obs}.reservation_state` r USING (reservation_id)
WHERE (ARRAY_LENGTH(@regions) = 0 OR a.region IN UNNEST(@regions))
ORDER BY a.reservation_id, a.assignee_type;
