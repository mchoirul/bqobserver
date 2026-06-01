/*
 * Curated cost metrics read by the dashboard. Reads obs.jobs (cheap), not
 * INFORMATION_SCHEMA. Exposes both axes of the cost/performance tradeoff:
 * dollars (bytes-billed -> on-demand $) and slot-hours (slot_ms).
 */

CREATE OR REPLACE VIEW `{admin_project}.{obs_dataset}.v_daily_cost` AS
WITH daily AS (
  SELECT
    creation_date,
    SUM(est_on_demand_usd)                              AS on_demand_usd,
    SUM(total_slot_ms) / (1000 * 60 * 60)              AS slot_hours,
    -- what these slot-hours would cost on a reservation at the configured rate
    (SUM(total_slot_ms) / (1000*60*60)) * {slot_hour_usd} AS equiv_slot_usd
  FROM `{admin_project}.{obs_dataset}.jobs`
  WHERE state = 'DONE'
  GROUP BY creation_date
)
SELECT
  (SELECT on_demand_usd FROM daily WHERE creation_date = CURRENT_DATE())          AS est_usd_today,
  SAFE_DIVIDE(
    (SELECT on_demand_usd FROM daily WHERE creation_date = CURRENT_DATE()),
    (SELECT on_demand_usd FROM daily WHERE creation_date = CURRENT_DATE() - 1)
  ) - 1                                                                            AS pct_vs_yesterday,
  (SELECT SUM(on_demand_usd) FROM daily
     WHERE creation_date >= DATE_TRUNC(CURRENT_DATE(), MONTH))                     AS on_demand_mtd_usd,
  -- break-even hint: if equiv slot cost < on-demand cost over the month,
  -- the workload is a reservation candidate.
  (SELECT SUM(equiv_slot_usd) FROM daily
     WHERE creation_date >= DATE_TRUNC(CURRENT_DATE(), MONTH))                     AS equiv_slot_mtd_usd;
