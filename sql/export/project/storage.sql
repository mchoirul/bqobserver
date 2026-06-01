/* PROJECT-scope GCS extract for storage. Loops the project list, UNIONs each project's
 * TABLE_STORAGE snapshot, and EXPORTs once to the stable region path. project_id is carried
 * so same-named datasets across projects don't collide on load-side MERGE. Mirrors
 * sql/collection/project/storage_daily.sql.
 * Requires roles/bigquery.resourceViewer on each project in {projects_sql}.
 * Naming convention: incoming/storage/region=<r>/storage__<r>__*.parquet */
DECLARE projects ARRAY<STRING> DEFAULT [{projects_sql}];
DECLARE union_sql STRING DEFAULT (
  SELECT STRING_AGG(FORMAT(r"""
    SELECT CURRENT_DATE() AS snapshot_date, '{region}' AS region,
      '%s' AS project_id, table_schema, table_name, total_rows,
      total_logical_bytes, active_logical_bytes, long_term_logical_bytes,
      total_physical_bytes, active_physical_bytes, long_term_physical_bytes,
      time_travel_physical_bytes, fail_safe_physical_bytes, storage_last_modified_time
    FROM `%s`.`{region}`.INFORMATION_SCHEMA.TABLE_STORAGE
    WHERE NOT deleted
  """, p, p), "\nUNION ALL\n")
  FROM UNNEST(projects) AS p);

EXECUTE IMMEDIATE FORMAT(
  "EXPORT DATA OPTIONS (uri = '{gcs_uri}', format = 'PARQUET', overwrite = true) AS %s",
  union_sql);
