-- Job Error scorecards: error count and % of jobs errored.
SELECT COUNTIF(error_reason IS NOT NULL) AS errors,
       ROUND(100*SAFE_DIVIDE(COUNTIF(error_reason IS NOT NULL), COUNT(*)),2) AS pct_errored
FROM `{obs}.jobs` WHERE state = 'DONE'
  AND end_time >= @start_ts
  AND (ARRAY_LENGTH(@regions)  = 0 OR region     IN UNNEST(@regions))
  AND (ARRAY_LENGTH(@projects) = 0 OR project_id IN UNNEST(@projects));
