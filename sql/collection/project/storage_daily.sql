/* PROJECT scope. Loops projects, snapshots each project's TABLE_STORAGE. MERGE key
 * includes project_id so same-named datasets across projects don't collide. */
DECLARE projects ARRAY<STRING> DEFAULT [{projects_sql}];

FOR rec IN (SELECT p FROM UNNEST(projects) AS p) DO
  EXECUTE IMMEDIATE FORMAT(r"""
    MERGE `{admin_project}.{obs_dataset}.storage_daily` T
    USING (
      SELECT CURRENT_DATE() AS snapshot_date, '{region}' AS region,
             '%s' AS project_id, table_schema, table_name, total_rows,
             total_logical_bytes, active_logical_bytes, long_term_logical_bytes,
             total_physical_bytes, active_physical_bytes, long_term_physical_bytes,
             time_travel_physical_bytes, fail_safe_physical_bytes, storage_last_modified_time
      FROM `%s`.`{region}`.INFORMATION_SCHEMA.TABLE_STORAGE
      WHERE NOT deleted
    ) S
    ON  T.snapshot_date = S.snapshot_date AND T.region = S.region AND T.project_id = S.project_id
    AND T.table_schema = S.table_schema AND T.table_name = S.table_name
    WHEN NOT MATCHED THEN INSERT ROW
    WHEN MATCHED THEN UPDATE SET total_logical_bytes = S.total_logical_bytes,
      active_logical_bytes = S.active_logical_bytes, total_physical_bytes = S.total_physical_bytes
  """, rec.p, rec.p);
END FOR;
