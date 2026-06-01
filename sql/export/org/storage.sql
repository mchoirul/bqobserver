/* GCS extract: storage snapshot (region-tagged). Naming convention:
 * incoming/storage/region=<r>/storage__<r>__*.parquet */
EXPORT DATA OPTIONS (uri = '{gcs_uri}', format = 'PARQUET', overwrite = true) AS
SELECT CURRENT_DATE() AS snapshot_date, '{region}' AS region,
  project_id, table_schema, table_name, total_rows,
  total_logical_bytes, active_logical_bytes, long_term_logical_bytes,
  total_physical_bytes, active_physical_bytes, long_term_physical_bytes,
  time_travel_physical_bytes, fail_safe_physical_bytes, storage_last_modified_time
FROM `{admin_project}.{region}.INFORMATION_SCHEMA.TABLE_STORAGE_BY_ORGANIZATION`
WHERE NOT deleted;
