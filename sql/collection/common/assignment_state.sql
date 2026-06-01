/* Snapshot of current reservation assignments (Google "Current Assignments").
 * Source: INFORMATION_SCHEMA.ASSIGNMENTS_BY_PROJECT. MERGE on assignment_id.
 * Target: {admin_project}.{obs_dataset}.assignment_state */
MERGE `{admin_project}.{obs_dataset}.assignment_state` T
USING (
  SELECT assignment_id, reservation_name AS reservation_id, job_type,
         assignee_id, assignee_type, '{region}' AS region, CURRENT_TIMESTAMP() AS updated_at
  FROM `{admin_project}.{region}.INFORMATION_SCHEMA.ASSIGNMENTS_BY_PROJECT`
) S
ON T.assignment_id = S.assignment_id
WHEN NOT MATCHED THEN INSERT ROW
WHEN MATCHED THEN UPDATE SET
  reservation_id = S.reservation_id, job_type = S.job_type,
  assignee_id = S.assignee_id, assignee_type = S.assignee_type, updated_at = S.updated_at;
