/* Daily snapshot of capacity commitments (Google "Commitments Timeline").
 * Source: INFORMATION_SCHEMA.CAPACITY_COMMITMENTS_BY_PROJECT. MERGE per day+id.
 * Target: {admin_project}.{obs_dataset}.commitment_daily PARTITION BY snapshot_date */
MERGE `{admin_project}.{obs_dataset}.commitment_daily` T
USING (
  SELECT CURRENT_DATE() AS snapshot_date, '{region}' AS region,
         capacity_commitment_id AS commitment_id, commitment_plan, edition,
         slot_count, state
  FROM `{admin_project}.{region}.INFORMATION_SCHEMA.CAPACITY_COMMITMENTS_BY_PROJECT`
) S
ON T.snapshot_date = S.snapshot_date AND T.commitment_id = S.commitment_id
WHEN NOT MATCHED THEN INSERT ROW
WHEN MATCHED THEN UPDATE SET slot_count = S.slot_count, state = S.state, edition = S.edition;
