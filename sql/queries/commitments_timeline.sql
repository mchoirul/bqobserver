-- Reservation report: capacity commitments over time (Commitments Timeline).
SELECT snapshot_date, edition, commitment_plan,
       SUM(slot_count) AS committed_slots
FROM `{obs}.commitment_daily`
WHERE (ARRAY_LENGTH(@regions) = 0 OR region IN UNNEST(@regions))
GROUP BY snapshot_date, edition, commitment_plan
ORDER BY snapshot_date;
