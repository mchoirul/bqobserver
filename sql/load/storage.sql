LOAD DATA OVERWRITE `{admin_project}.{stg_dataset}.stg_storage`
FROM FILES (format = 'PARQUET', uris = ['gs://{hub_bucket}/incoming/storage/*.parquet']);

MERGE `{admin_project}.{obs_dataset}.storage_daily` T
USING `{admin_project}.{stg_dataset}.stg_storage` S
ON  T.snapshot_date = S.snapshot_date AND T.region = S.region AND T.project_id = S.project_id
AND T.table_schema = S.table_schema AND T.table_name = S.table_name
WHEN NOT MATCHED THEN INSERT ROW
WHEN MATCHED THEN UPDATE SET
  total_logical_bytes = S.total_logical_bytes, active_logical_bytes = S.active_logical_bytes,
  long_term_logical_bytes = S.long_term_logical_bytes, total_physical_bytes = S.total_physical_bytes,
  active_physical_bytes = S.active_physical_bytes, long_term_physical_bytes = S.long_term_physical_bytes;
