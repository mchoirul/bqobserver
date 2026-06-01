/* ORG scope. Daily storage snapshot across the whole org (TABLE_STORAGE_BY_ORGANIZATION).
 * MERGE key includes project_id so identically-named datasets in different projects
 * don't collide. Target: {admin_project}.{obs_dataset}.storage_daily PART BY snapshot_date */
MERGE `{admin_project}.{obs_dataset}.storage_daily` T
USING (
  SELECT CURRENT_DATE() AS snapshot_date, '{region}' AS region,
         project_id, table_schema, table_name, total_rows,
         total_logical_bytes, active_logical_bytes, long_term_logical_bytes,
         total_physical_bytes, active_physical_bytes, long_term_physical_bytes,
         time_travel_physical_bytes, fail_safe_physical_bytes, storage_last_modified_time
  FROM `{admin_project}.{region}.INFORMATION_SCHEMA.TABLE_STORAGE_BY_ORGANIZATION`
  WHERE NOT deleted
) S
ON  T.snapshot_date = S.snapshot_date AND T.region = S.region
AND T.project_id = S.project_id
AND T.table_schema = S.table_schema AND T.table_name = S.table_name
WHEN NOT MATCHED THEN INSERT ROW
WHEN MATCHED THEN UPDATE SET
  total_logical_bytes = S.total_logical_bytes, active_logical_bytes = S.active_logical_bytes,
  long_term_logical_bytes = S.long_term_logical_bytes, total_physical_bytes = S.total_physical_bytes,
  active_physical_bytes = S.active_physical_bytes, long_term_physical_bytes = S.long_term_physical_bytes;
