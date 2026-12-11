-- =====================================================================
--  File 6: Core Demo Queries (9 clean queries for viva & evaluation)
--  Run each query separately in phpMyAdmin or MySQL CLI
-- =====================================================================
SET NAMES utf8mb4;
USE gridwise_db;

-- Q01 | VIEW + ORDER BY | summary of all scenarios (30 total)
SELECT scenario_id, label, source, notes_count, active_directives, plans_count, total_demand_kwh, peak_tariff
FROM v_scenario_overview
ORDER BY source, scenario_id;

-- Q02 | GROUP BY + aggregate | averages by source (sample vs synthetic)
SELECT source, COUNT(*) AS scenarios,
       ROUND(AVG(total_demand_kwh), 1) AS avg_demand_kwh,
       ROUND(AVG(total_solar_kwh), 1)  AS avg_solar_kwh,
       ROUND(AVG(active_directives), 2) AS avg_active_directives
FROM v_scenario_overview
GROUP BY source;

-- Q03 | JOIN + conditional aggregation | reference vs baseline cost side by side (sample cases)
SELECT s.scenario_id,
       MAX(CASE WHEN t.plan_name = 'reference_optimal'   THEN t.total_cost_bdt END) AS reference_cost,
       MAX(CASE WHEN t.plan_name = 'baseline_no_battery' THEN t.total_cost_bdt END) AS baseline_cost,
       ROUND(MAX(CASE WHEN t.plan_name = 'baseline_no_battery' THEN t.total_cost_bdt END)
           - MAX(CASE WHEN t.plan_name = 'reference_optimal'   THEN t.total_cost_bdt END), 2) AS saved_bdt
FROM scenario s
JOIN v_plan_totals t ON t.scenario_id = s.scenario_id
WHERE s.source = 'public_sample'
GROUP BY s.scenario_id
ORDER BY s.scenario_id;

-- Q04 | Window Function: RANK() | cheapest plan within selected scenarios
SELECT scenario_id, plan_name, total_cost_bdt,
       RANK() OVER (PARTITION BY scenario_id ORDER BY total_cost_bdt) AS cost_rank
FROM v_plan_totals
WHERE scenario_id IN ('SAMPLE-01', 'SAMPLE-02', 'SAMPLE-03', 'SYN-001', 'SYN-002')
ORDER BY scenario_id, cost_rank;

-- Q05 | ORDER BY + LIMIT | top 5 most expensive (scenario, hour) pairs
SELECT scenario_id, hour_no, tariff_bdt_per_kwh
FROM hourly_input
ORDER BY tariff_bdt_per_kwh DESC, scenario_id, hour_no
LIMIT 5;

-- Q06 | LEFT JOIN + GROUP BY | how many times each directive type is used
SELECT dt.type_code, COUNT(d.directive_id) AS used_times
FROM directive_type dt
LEFT JOIN directive d ON d.type_code = dt.type_code
GROUP BY dt.type_code
ORDER BY used_times DESC;

-- Q07 | Subquery | reference plans costing more than average
SELECT scenario_id, total_cost_bdt
FROM v_plan_totals
WHERE plan_name = 'reference_optimal'
  AND total_cost_bdt > (SELECT AVG(total_cost_bdt) FROM v_plan_totals WHERE plan_name = 'reference_optimal')
ORDER BY total_cost_bdt DESC;

-- Q08 | Integrity Audit | does any plan break physical rules? (empty result = all valid)
SELECT * FROM v_plan_violations;

-- Q09 | EXPLAIN | check index usage on hourly_input tariff filter
EXPLAIN SELECT scenario_id, hour_no, tariff_bdt_per_kwh
FROM hourly_input
WHERE tariff_bdt_per_kwh >= 12.00;
