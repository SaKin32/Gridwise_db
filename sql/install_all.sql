-- GridWise DB: everything in one file (01 schema + 02 views + 03 routines/triggers + 04 and 05 data)
-- In phpMyAdmin > Import this single file is enough. It recreates gridwise_db (existing data is dropped).

-- >>>>>>>>>> 01_schema.sql
-- =====================================================================
--  GridWise Database Project  |  File 1: Schema (tables, keys, constraints, indexes)
--  Target: XAMPP MySQL / MariaDB (10.4+); also runs on MySQL 8
--  How to run: phpMyAdmin > Import, or  mysql -u root < 01_schema.sql
-- =====================================================================
SET NAMES utf8mb4;
CREATE DATABASE IF NOT EXISTS gridwise_db
  CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE gridwise_db;

SET FOREIGN_KEY_CHECKS = 0;
DROP TABLE IF EXISTS hourly_plan;
DROP TABLE IF EXISTS plan;
DROP TABLE IF EXISTS directive_hour;
DROP TABLE IF EXISTS directive;
DROP TABLE IF EXISTS directive_type;
DROP TABLE IF EXISTS operator_note;
DROP TABLE IF EXISTS hourly_input;
DROP TABLE IF EXISTS battery_config;
DROP TABLE IF EXISTS scenario;
SET FOREIGN_KEY_CHECKS = 1;

-- ---------------------------------------------------------------------
-- 1. scenario : one 24-hour case (scenario_id from the JSON)
-- ---------------------------------------------------------------------
CREATE TABLE scenario (
  scenario_id  VARCHAR(30)  NOT NULL,
  label        VARCHAR(120) NOT NULL,
  source       ENUM('public_sample','synthetic','user') NOT NULL DEFAULT 'user',
  created_at   TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (scenario_id)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------
-- 2. battery_config : 1:1 relationship with scenario
--    (kept as a separate table so battery data is its own entity)
-- ---------------------------------------------------------------------
CREATE TABLE battery_config (
  scenario_id                 VARCHAR(30)   NOT NULL,
  capacity_kwh                DECIMAL(10,2) NOT NULL,
  initial_energy_kwh          DECIMAL(10,2) NOT NULL,
  minimum_energy_kwh          DECIMAL(10,2) NOT NULL,
  max_charge_kwh_per_hour     DECIMAL(10,2) NOT NULL,
  max_discharge_kwh_per_hour  DECIMAL(10,2) NOT NULL,
  PRIMARY KEY (scenario_id),
  CONSTRAINT fk_battery_scenario FOREIGN KEY (scenario_id)
    REFERENCES scenario (scenario_id) ON DELETE CASCADE,
  CONSTRAINT ck_battery_capacity  CHECK (capacity_kwh > 0),
  CONSTRAINT ck_battery_levels    CHECK (minimum_energy_kwh >= 0
                                     AND minimum_energy_kwh <= initial_energy_kwh
                                     AND initial_energy_kwh <= capacity_kwh),
  CONSTRAINT ck_battery_rates     CHECK (max_charge_kwh_per_hour > 0
                                     AND max_discharge_kwh_per_hour > 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------
-- 3. hourly_input : 24 hourly rows of demand / solar / tariff per scenario
--    PK (scenario_id, hour_no) = composite key
-- ---------------------------------------------------------------------
CREATE TABLE hourly_input (
  scenario_id         VARCHAR(30)      NOT NULL,
  hour_no             TINYINT UNSIGNED NOT NULL,
  demand_kwh          DECIMAL(10,2)    NOT NULL,
  solar_kwh           DECIMAL(10,2)    NOT NULL,
  tariff_bdt_per_kwh  DECIMAL(10,2)    NOT NULL,
  PRIMARY KEY (scenario_id, hour_no),
  CONSTRAINT fk_input_scenario FOREIGN KEY (scenario_id)
    REFERENCES scenario (scenario_id) ON DELETE CASCADE,
  CONSTRAINT ck_input_hour   CHECK (hour_no BETWEEN 0 AND 23),
  CONSTRAINT ck_input_values CHECK (demand_kwh >= 0 AND solar_kwh >= 0 AND tariff_bdt_per_kwh >= 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------
-- 4. operator_note : 1-3 natural-language notes per scenario (utf8mb4)
-- ---------------------------------------------------------------------
CREATE TABLE operator_note (
  note_id      INT UNSIGNED     NOT NULL AUTO_INCREMENT,
  scenario_id  VARCHAR(30)      NOT NULL,
  note_index   TINYINT UNSIGNED NOT NULL,
  note_text    VARCHAR(600)     NOT NULL,
  PRIMARY KEY (note_id),
  UNIQUE KEY uq_note_position (scenario_id, note_index),
  FULLTEXT KEY ft_note_text (note_text),
  CONSTRAINT fk_note_scenario FOREIGN KEY (scenario_id)
    REFERENCES scenario (scenario_id) ON DELETE CASCADE,
  CONSTRAINT ck_note_index CHECK (note_index BETWEEN 0 AND 2),
  CONSTRAINT ck_note_text  CHECK (CHAR_LENGTH(TRIM(note_text)) > 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------
-- 5. directive_type : lookup table (a separate table instead of an ENUM = better normalization)
-- ---------------------------------------------------------------------
CREATE TABLE directive_type (
  type_code    VARCHAR(30)  NOT NULL,
  description  VARCHAR(200) NOT NULL,
  param_name   VARCHAR(30)  NULL,
  PRIMARY KEY (type_code)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

INSERT INTO directive_type (type_code, description, param_name) VALUES
 ('solar_reduction',        'Usable solar is reduced in the listed hours (factor = fraction that remains)', 'factor'),
 ('minimum_battery_reserve','Battery energy must not drop below a reserve level in the listed hours',             'minimum_energy_kwh'),
 ('no_charge_window',       'Battery charging is not allowed in the listed hours',                          NULL),
 ('no_discharge_window',    'Battery discharging is not allowed in the listed hours',                       NULL),
 ('max_grid_window',        'Grid import is capped at max_grid_kwh in the listed hours',               'max_grid_kwh'),
 ('no_op',                  'The note has no effect on today''s 24-hour schedule',                     NULL);

-- ---------------------------------------------------------------------
-- 6. directive : exactly one directive per note (note_id UNIQUE => 1:1)
--    the parameter required by each type is enforced with CHECK constraints
-- ---------------------------------------------------------------------
CREATE TABLE directive (
  directive_id        INT UNSIGNED  NOT NULL AUTO_INCREMENT,
  note_id             INT UNSIGNED  NOT NULL,
  type_code           VARCHAR(30)   NOT NULL,
  applies             TINYINT(1)    NOT NULL,
  factor              DECIMAL(5,4)  NULL,
  minimum_energy_kwh  DECIMAL(10,2) NULL,
  max_grid_kwh        DECIMAL(10,2) NULL,
  explanation         VARCHAR(500)  NULL,
  PRIMARY KEY (directive_id),
  UNIQUE KEY uq_directive_note (note_id),
  KEY idx_directive_type (type_code),
  CONSTRAINT fk_directive_note FOREIGN KEY (note_id)
    REFERENCES operator_note (note_id) ON DELETE CASCADE,
  CONSTRAINT fk_directive_type FOREIGN KEY (type_code)
    REFERENCES directive_type (type_code),
  -- no_op => applies=0, every other type => applies=1
  CONSTRAINT ck_directive_applies CHECK (
        (type_code = 'no_op' AND applies = 0)
     OR (type_code <> 'no_op' AND applies = 1)),
  -- each type may carry only its own parameter
  CONSTRAINT ck_directive_factor CHECK (
        (type_code = 'solar_reduction' AND factor IS NOT NULL AND factor BETWEEN 0 AND 1)
     OR (type_code <> 'solar_reduction' AND factor IS NULL)),
  CONSTRAINT ck_directive_reserve CHECK (
        (type_code = 'minimum_battery_reserve' AND minimum_energy_kwh IS NOT NULL AND minimum_energy_kwh >= 0)
     OR (type_code <> 'minimum_battery_reserve' AND minimum_energy_kwh IS NULL)),
  CONSTRAINT ck_directive_gridcap CHECK (
        (type_code = 'max_grid_window' AND max_grid_kwh IS NOT NULL AND max_grid_kwh >= 0)
     OR (type_code <> 'max_grid_window' AND max_grid_kwh IS NULL))
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------
-- 7. directive_hour : the JSON "hours":[..] array split into separate rows (1NF)
-- ---------------------------------------------------------------------
CREATE TABLE directive_hour (
  directive_id  INT UNSIGNED     NOT NULL,
  hour_no       TINYINT UNSIGNED NOT NULL,
  PRIMARY KEY (directive_id, hour_no),
  KEY idx_dirhour_hour (hour_no),
  CONSTRAINT fk_dirhour_directive FOREIGN KEY (directive_id)
    REFERENCES directive (directive_id) ON DELETE CASCADE,
  CONSTRAINT ck_dirhour_hour CHECK (hour_no BETWEEN 0 AND 23)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------
-- 8. plan : a scenario can have several plans (reference, baseline, your own ...)
-- ---------------------------------------------------------------------
CREATE TABLE plan (
  plan_id      INT UNSIGNED NOT NULL AUTO_INCREMENT,
  scenario_id  VARCHAR(30)  NOT NULL,
  plan_name    VARCHAR(60)  NOT NULL,
  plan_summary VARCHAR(700) NULL,
  created_at   TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (plan_id),
  UNIQUE KEY uq_plan_name (scenario_id, plan_name),
  CONSTRAINT fk_plan_scenario FOREIGN KEY (scenario_id)
    REFERENCES scenario (scenario_id) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------
-- 9. hourly_plan : the 24 rows of a plan
--    total_grid / total_cost / peak_grid are NOT stored here because they are derived
--    (computed by view v_plan_totals) => keeps the schema in 3NF, no redundancy
-- ---------------------------------------------------------------------
CREATE TABLE hourly_plan (
  plan_id            INT UNSIGNED     NOT NULL,
  hour_no            TINYINT UNSIGNED NOT NULL,
  grid_kwh           DECIMAL(10,2)    NOT NULL,
  solar_used_kwh     DECIMAL(10,2)    NOT NULL,
  battery_action     ENUM('charge','discharge','idle') NOT NULL,
  battery_kwh        DECIMAL(10,2)    NOT NULL,
  energy_after_kwh   DECIMAL(10,2)    NOT NULL,
  PRIMARY KEY (plan_id, hour_no),
  KEY idx_hplan_action (battery_action),
  CONSTRAINT fk_hplan_plan FOREIGN KEY (plan_id)
    REFERENCES plan (plan_id) ON DELETE CASCADE,
  CONSTRAINT ck_hplan_hour   CHECK (hour_no BETWEEN 0 AND 23),
  CONSTRAINT ck_hplan_values CHECK (grid_kwh >= 0 AND solar_used_kwh >= 0
                                AND battery_kwh >= 0 AND energy_after_kwh >= 0),
  CONSTRAINT ck_hplan_idle   CHECK (battery_action <> 'idle' OR battery_kwh = 0)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- ---------------------------------------------------------------------
-- Extra index (06_queries.sql has a before/after EXPLAIN demo)
-- ---------------------------------------------------------------------
CREATE INDEX idx_input_tariff ON hourly_input (tariff_bdt_per_kwh);

-- >>>>>>>>>> 02_views.sql
-- =====================================================================
--  File 2: Views
--  Views keep "rule application + calculation" in one place so queries stay short
-- =====================================================================
SET NAMES utf8mb4;
USE gridwise_db;

-- 1. every active directive hour as its own row (directive + directive_hour + note)
CREATE OR REPLACE VIEW v_directive_hours AS
SELECT n.scenario_id, d.directive_id, d.type_code,
       d.factor, d.minimum_energy_kwh, d.max_grid_kwh, dh.hour_no
FROM directive d
JOIN operator_note  n  ON n.note_id = d.note_id
JOIN directive_hour dh ON dh.directive_id = d.directive_id
WHERE d.applies = 1;

-- 2. the "effective rules" of every (scenario, hour) after all directives are applied
--    solar_reduction -> effective_solar (several overlap: strictest factor = MIN)
--    reserve         -> max(base min, directive min)
--    grid cap        -> several overlap: MIN
CREATE OR REPLACE VIEW v_hour_constraints AS
SELECT h.scenario_id, h.hour_no, h.demand_kwh, h.solar_kwh, h.tariff_bdt_per_kwh,
       ROUND(h.solar_kwh * COALESCE(
         (SELECT MIN(x.factor) FROM v_directive_hours x
           WHERE x.scenario_id = h.scenario_id AND x.hour_no = h.hour_no
             AND x.type_code = 'solar_reduction'), 1), 2)                       AS effective_solar_kwh,
       GREATEST(b.minimum_energy_kwh, COALESCE(
         (SELECT MAX(x.minimum_energy_kwh) FROM v_directive_hours x
           WHERE x.scenario_id = h.scenario_id AND x.hour_no = h.hour_no
             AND x.type_code = 'minimum_battery_reserve'), 0))                  AS min_energy_kwh,
       EXISTS(SELECT 1 FROM v_directive_hours x
               WHERE x.scenario_id = h.scenario_id AND x.hour_no = h.hour_no
                 AND x.type_code = 'no_charge_window')                          AS no_charge,
       EXISTS(SELECT 1 FROM v_directive_hours x
               WHERE x.scenario_id = h.scenario_id AND x.hour_no = h.hour_no
                 AND x.type_code = 'no_discharge_window')                       AS no_discharge,
       (SELECT MIN(x.max_grid_kwh) FROM v_directive_hours x
         WHERE x.scenario_id = h.scenario_id AND x.hour_no = h.hour_no
           AND x.type_code = 'max_grid_window')                                 AS max_grid_kwh,
       b.capacity_kwh, b.initial_energy_kwh,
       b.max_charge_kwh_per_hour, b.max_discharge_kwh_per_hour
FROM hourly_input h
JOIN battery_config b ON b.scenario_id = h.scenario_id;

-- 3. every plan row + the effective rules of that hour + battery level of the previous hour
CREATE OR REPLACE VIEW v_plan_rows AS
SELECT p.plan_id, p.scenario_id, p.plan_name, hp.hour_no,
       hp.grid_kwh, hp.solar_used_kwh, hp.battery_action, hp.battery_kwh, hp.energy_after_kwh,
       CASE hp.battery_action WHEN 'charge'    THEN hp.battery_kwh ELSE 0 END AS charge_kwh,
       CASE hp.battery_action WHEN 'discharge' THEN hp.battery_kwh ELSE 0 END AS discharge_kwh,
       c.demand_kwh, c.solar_kwh, c.tariff_bdt_per_kwh, c.effective_solar_kwh,
       c.min_energy_kwh, c.no_charge, c.no_discharge, c.max_grid_kwh,
       c.capacity_kwh, c.initial_energy_kwh,
       c.max_charge_kwh_per_hour, c.max_discharge_kwh_per_hour,
       COALESCE(prev.energy_after_kwh, c.initial_energy_kwh) AS energy_before_kwh,
       hp.grid_kwh * c.tariff_bdt_per_kwh                    AS hour_cost_bdt
FROM hourly_plan hp
JOIN plan p                 ON p.plan_id = hp.plan_id
JOIN v_hour_constraints c   ON c.scenario_id = p.scenario_id AND c.hour_no = hp.hour_no
LEFT JOIN hourly_plan prev  ON prev.plan_id = hp.plan_id AND prev.hour_no + 1 = hp.hour_no;

-- 4. plan totals: total_grid, total_cost, peak (derived, so never stored)
CREATE OR REPLACE VIEW v_plan_totals AS
SELECT p.plan_id, p.scenario_id, p.plan_name,
       COUNT(*)                                            AS hours_count,
       ROUND(SUM(hp.grid_kwh), 2)                          AS total_grid_kwh,
       ROUND(SUM(hp.grid_kwh * hi.tariff_bdt_per_kwh), 2)  AS total_cost_bdt,
       MAX(hp.grid_kwh)                                    AS peak_grid_kwh
FROM plan p
JOIN hourly_plan hp ON hp.plan_id = p.plan_id
JOIN hourly_input hi ON hi.scenario_id = p.scenario_id AND hi.hour_no = hp.hour_no
GROUP BY p.plan_id, p.scenario_id, p.plan_name;

-- 5. violation audit: any row returned is a problem; an empty result means the plan is valid (tolerance 0.01)
CREATE OR REPLACE VIEW v_plan_violations AS
SELECT plan_id, scenario_id, hour_no, 'SOLAR_EXCEEDS_AVAILABLE' AS rule_code,
       CONCAT('solar_used=', solar_used_kwh, ' > effective_solar=', effective_solar_kwh) AS detail
FROM v_plan_rows WHERE solar_used_kwh > effective_solar_kwh + 0.01
UNION ALL
SELECT plan_id, scenario_id, hour_no, 'ENERGY_BALANCE',
       CONCAT('grid+solar+discharge=', grid_kwh + solar_used_kwh + discharge_kwh,
              ' but demand+charge=', demand_kwh + charge_kwh)
FROM v_plan_rows
WHERE ABS((grid_kwh + solar_used_kwh + discharge_kwh) - (demand_kwh + charge_kwh)) > 0.01
UNION ALL
SELECT plan_id, scenario_id, hour_no, 'CHARGE_RATE_EXCEEDED',
       CONCAT('charge=', battery_kwh, ' > max=', max_charge_kwh_per_hour)
FROM v_plan_rows WHERE battery_action = 'charge' AND battery_kwh > max_charge_kwh_per_hour + 0.01
UNION ALL
SELECT plan_id, scenario_id, hour_no, 'DISCHARGE_RATE_EXCEEDED',
       CONCAT('discharge=', battery_kwh, ' > max=', max_discharge_kwh_per_hour)
FROM v_plan_rows WHERE battery_action = 'discharge' AND battery_kwh > max_discharge_kwh_per_hour + 0.01
UNION ALL
SELECT plan_id, scenario_id, hour_no, 'NO_CHARGE_WINDOW_BROKEN',
       CONCAT('charging ', battery_kwh, ' kWh in a no-charge hour')
FROM v_plan_rows WHERE no_charge = 1 AND battery_action = 'charge' AND battery_kwh > 0.01
UNION ALL
SELECT plan_id, scenario_id, hour_no, 'NO_DISCHARGE_WINDOW_BROKEN',
       CONCAT('discharging ', battery_kwh, ' kWh in a no-discharge hour')
FROM v_plan_rows WHERE no_discharge = 1 AND battery_action = 'discharge' AND battery_kwh > 0.01
UNION ALL
SELECT plan_id, scenario_id, hour_no, 'GRID_CAP_EXCEEDED',
       CONCAT('grid=', grid_kwh, ' > cap=', max_grid_kwh)
FROM v_plan_rows WHERE max_grid_kwh IS NOT NULL AND grid_kwh > max_grid_kwh + 0.01
UNION ALL
SELECT plan_id, scenario_id, hour_no, 'ENERGY_BELOW_MINIMUM',
       CONCAT('energy_after=', energy_after_kwh, ' < min=', min_energy_kwh)
FROM v_plan_rows WHERE energy_after_kwh < min_energy_kwh - 0.01
UNION ALL
SELECT plan_id, scenario_id, hour_no, 'ENERGY_ABOVE_CAPACITY',
       CONCAT('energy_after=', energy_after_kwh, ' > capacity=', capacity_kwh)
FROM v_plan_rows WHERE energy_after_kwh > capacity_kwh + 0.01
UNION ALL
SELECT plan_id, scenario_id, hour_no, 'BATTERY_TRANSITION_WRONG',
       CONCAT('before=', energy_before_kwh, ' ', battery_action, ' ', battery_kwh, ' but after=', energy_after_kwh)
FROM v_plan_rows
WHERE ABS(energy_after_kwh - (energy_before_kwh + charge_kwh - discharge_kwh)) > 0.01
UNION ALL
SELECT plan_id, scenario_id, hour_no, 'END_OF_DAY_NEUTRALITY',
       CONCAT('final=', energy_after_kwh, ' but initial=', initial_energy_kwh)
FROM v_plan_rows WHERE hour_no = 23 AND ABS(energy_after_kwh - initial_energy_kwh) > 0.01
UNION ALL
SELECT p.plan_id, p.scenario_id, NULL, 'INCOMPLETE_PLAN',
       CONCAT('plan has ', (SELECT COUNT(*) FROM hourly_plan x WHERE x.plan_id = p.plan_id), ' hours, expected 24')
FROM plan p
WHERE (SELECT COUNT(*) FROM hourly_plan x WHERE x.plan_id = p.plan_id) <> 24;

-- 6. validity summary of every plan
-- starts from table plan + LEFT JOIN, so a plan with 0 hourly rows is still listed (as INVALID)
CREATE OR REPLACE VIEW v_plan_status AS
SELECT p.plan_id, p.scenario_id, p.plan_name, t.total_cost_bdt,
       (SELECT COUNT(*) FROM v_plan_violations v WHERE v.plan_id = p.plan_id) AS violation_count,
       CASE WHEN (SELECT COUNT(*) FROM v_plan_violations v WHERE v.plan_id = p.plan_id) = 0
            THEN 'VALID' ELSE 'INVALID' END AS status
FROM plan p
LEFT JOIN v_plan_totals t ON t.plan_id = p.plan_id;

-- 7. compact directive view (note + type + parameter + list of hours)
CREATE OR REPLACE VIEW v_directive_summary AS
SELECT n.scenario_id, n.note_index, n.note_text, d.directive_id, d.type_code, d.applies,
       COALESCE(CAST(d.factor AS CHAR), CAST(d.minimum_energy_kwh AS CHAR),
                CAST(d.max_grid_kwh AS CHAR))                          AS parameter_value,
       (SELECT GROUP_CONCAT(dh.hour_no ORDER BY dh.hour_no SEPARATOR ',')
          FROM directive_hour dh WHERE dh.directive_id = d.directive_id) AS hours_list,
       d.explanation
FROM operator_note n
LEFT JOIN directive d ON d.note_id = n.note_id;

-- 8. scenario overview
CREATE OR REPLACE VIEW v_scenario_overview AS
SELECT s.scenario_id, s.label, s.source,
       (SELECT COUNT(*) FROM hourly_input h WHERE h.scenario_id = s.scenario_id)        AS hours_count,
       (SELECT ROUND(SUM(h.demand_kwh),2) FROM hourly_input h WHERE h.scenario_id = s.scenario_id) AS total_demand_kwh,
       (SELECT ROUND(SUM(h.solar_kwh),2)  FROM hourly_input h WHERE h.scenario_id = s.scenario_id) AS total_solar_kwh,
       (SELECT MAX(h.tariff_bdt_per_kwh)  FROM hourly_input h WHERE h.scenario_id = s.scenario_id) AS peak_tariff,
       (SELECT COUNT(*) FROM operator_note n WHERE n.scenario_id = s.scenario_id)       AS notes_count,
       (SELECT COUNT(*) FROM operator_note n JOIN directive d ON d.note_id = n.note_id
         WHERE n.scenario_id = s.scenario_id AND d.applies = 1)                         AS active_directives,
       (SELECT COUNT(*) FROM plan p WHERE p.scenario_id = s.scenario_id)                AS plans_count
FROM scenario s;

-- 10. hypothetical "no battery" cost (comparison baseline): grid = demand - used solar
CREATE OR REPLACE VIEW v_no_battery_cost AS
SELECT c.scenario_id,
       ROUND(SUM((c.demand_kwh - LEAST(c.effective_solar_kwh, c.demand_kwh)) * c.tariff_bdt_per_kwh), 2) AS no_battery_cost_bdt
FROM v_hour_constraints c
GROUP BY c.scenario_id;

-- 11. plan cost versus the "no battery" cost: how much money is saved
CREATE OR REPLACE VIEW v_plan_comparison AS
SELECT t.plan_id, t.scenario_id, t.plan_name, t.total_grid_kwh, t.total_cost_bdt, t.peak_grid_kwh,
       nb.no_battery_cost_bdt,
       ROUND(nb.no_battery_cost_bdt - t.total_cost_bdt, 2)                              AS savings_bdt,
       ROUND(100 * (nb.no_battery_cost_bdt - t.total_cost_bdt) / nb.no_battery_cost_bdt, 2) AS savings_pct
FROM v_plan_totals t
JOIN v_no_battery_cost nb ON nb.scenario_id = t.scenario_id;

-- >>>>>>>>>> 03_routines_triggers.sql
-- =====================================================================
--  File 3: Stored procedures, functions and triggers
--  (run via phpMyAdmin Import, or  mysql -u root < 03_routines_triggers.sql)
-- =====================================================================
SET NAMES utf8mb4;
USE gridwise_db;

DROP TRIGGER   IF EXISTS trg_hplan_bi;
DROP TRIGGER   IF EXISTS trg_hplan_bu;
DROP PROCEDURE IF EXISTS sp_check_plan_row;
DROP PROCEDURE IF EXISTS sp_validate_plan;
DROP PROCEDURE IF EXISTS sp_create_baseline_plan;

DELIMITER $$

-- ---------------------------------------------------------------------
-- sp_check_plan_row : checks every rule of one row; on a violation SIGNAL blocks the INSERT/UPDATE.
--   Both triggers (BEFORE INSERT / BEFORE UPDATE) call it, so the logic lives in one place.
-- ---------------------------------------------------------------------
CREATE PROCEDURE sp_check_plan_row(
  IN p_plan_id INT UNSIGNED, IN p_hour TINYINT UNSIGNED,
  IN p_grid DECIMAL(10,2),   IN p_solar DECIMAL(10,2),
  IN p_action VARCHAR(10),   IN p_kwh DECIMAL(10,2), IN p_after DECIMAL(10,2))
BEGIN
  DECLARE v_scn      VARCHAR(30);
  DECLARE v_demand, v_eff_solar, v_min_e, v_cap, v_init   DECIMAL(10,2);
  DECLARE v_max_ch, v_max_dis, v_max_grid                  DECIMAL(10,2);
  DECLARE v_no_ch, v_no_dis                                TINYINT;
  DECLARE v_charge, v_discharge, v_before                  DECIMAL(10,2);
  DECLARE v_n_after, v_n_kwh                               DECIMAL(10,2);
  DECLARE v_n_action                                       VARCHAR(10);

  SET v_demand = NULL;
  SELECT scenario_id INTO v_scn FROM plan WHERE plan_id = p_plan_id;

  SELECT c.demand_kwh, c.effective_solar_kwh, c.min_energy_kwh, c.capacity_kwh, c.initial_energy_kwh,
         c.max_charge_kwh_per_hour, c.max_discharge_kwh_per_hour, c.max_grid_kwh, c.no_charge, c.no_discharge
    INTO v_demand, v_eff_solar, v_min_e, v_cap, v_init,
         v_max_ch, v_max_dis, v_max_grid, v_no_ch, v_no_dis
    FROM v_hour_constraints c
   WHERE c.scenario_id = v_scn AND c.hour_no = p_hour;

  IF v_demand IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'hourly_input row not found for this scenario/hour';
  END IF;

  SET v_charge    = IF(p_action = 'charge',    p_kwh, 0);
  SET v_discharge = IF(p_action = 'discharge', p_kwh, 0);

  -- (1) solar: may not use more than the effective solar
  IF p_solar > v_eff_solar + 0.01 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'RULE: solar_used exceeds effective solar for this hour';
  END IF;

  -- (2) energy balance: grid + solar + discharge = demand + charge
  IF ABS((p_grid + p_solar + v_discharge) - (v_demand + v_charge)) > 0.01 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'RULE: energy balance broken (grid+solar+discharge <> demand+charge)';
  END IF;

  -- (3) hourly rate limits
  IF p_action = 'charge' AND p_kwh > v_max_ch + 0.01 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'RULE: charge exceeds max_charge_kwh_per_hour';
  END IF;
  IF p_action = 'discharge' AND p_kwh > v_max_dis + 0.01 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'RULE: discharge exceeds max_discharge_kwh_per_hour';
  END IF;

  -- (4) directives: no_charge / no_discharge / grid cap
  IF v_no_ch = 1 AND v_charge > 0.01 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'DIRECTIVE: no_charge_window is active in this hour';
  END IF;
  IF v_no_dis = 1 AND v_discharge > 0.01 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'DIRECTIVE: no_discharge_window is active in this hour';
  END IF;
  IF v_max_grid IS NOT NULL AND p_grid > v_max_grid + 0.01 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'DIRECTIVE: max_grid_window cap exceeded in this hour';
  END IF;

  -- (5) battery bounds (including any active reserve) and capacity
  IF p_after < v_min_e - 0.01 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'RULE: battery energy below active minimum/reserve';
  END IF;
  IF p_after > v_cap + 0.01 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'RULE: battery energy above capacity';
  END IF;

  -- (6) continuity: this level must follow from the previous hour's final level (initial level for hour 0)
  SET v_before = NULL;
  IF p_hour = 0 THEN
    SET v_before = v_init;
  ELSE
    SELECT energy_after_kwh INTO v_before FROM hourly_plan
     WHERE plan_id = p_plan_id AND hour_no = p_hour - 1;
  END IF;
  IF v_before IS NOT NULL AND ABS(p_after - (v_before + v_charge - v_discharge)) > 0.01 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'RULE: battery transition wrong (energy_after <> before +/- battery_kwh)';
  END IF;

  -- if the next hour's row already exists (UPDATE case) its continuity must still hold
  IF p_hour < 23 THEN
    SET v_n_after = NULL;
    SELECT energy_after_kwh, battery_kwh, battery_action INTO v_n_after, v_n_kwh, v_n_action
      FROM hourly_plan WHERE plan_id = p_plan_id AND hour_no = p_hour + 1;
    IF v_n_after IS NOT NULL AND
       ABS(v_n_after - (p_after + IF(v_n_action = 'charge', v_n_kwh, 0)
                                - IF(v_n_action = 'discharge', v_n_kwh, 0))) > 0.01 THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'RULE: change breaks the next hour''s battery transition';
    END IF;
  END IF;

  -- (7) end of day: the battery must return to its initial level
  IF p_hour = 23 AND ABS(p_after - v_init) > 0.01 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'RULE: end-of-day battery energy must equal initial energy';
  END IF;
END$$

-- ---------------------------------------------------------------------
-- hourly_plan triggers
-- ---------------------------------------------------------------------
CREATE TRIGGER trg_hplan_bi BEFORE INSERT ON hourly_plan FOR EACH ROW
BEGIN
  CALL sp_check_plan_row(NEW.plan_id, NEW.hour_no, NEW.grid_kwh, NEW.solar_used_kwh,
                         NEW.battery_action, NEW.battery_kwh, NEW.energy_after_kwh);
END$$

CREATE TRIGGER trg_hplan_bu BEFORE UPDATE ON hourly_plan FOR EACH ROW
BEGIN
  CALL sp_check_plan_row(NEW.plan_id, NEW.hour_no, NEW.grid_kwh, NEW.solar_used_kwh,
                         NEW.battery_action, NEW.battery_kwh, NEW.energy_after_kwh);
END$$

-- ---------------------------------------------------------------------
-- sp_validate_plan : full audit of one plan. Returns a single 'VALID' row when nothing is wrong.
-- ---------------------------------------------------------------------
CREATE PROCEDURE sp_validate_plan(IN p_plan_id INT UNSIGNED)
BEGIN
  DECLARE v_cnt INT;
  SELECT COUNT(*) INTO v_cnt FROM v_plan_violations WHERE plan_id = p_plan_id;
  IF v_cnt = 0 THEN
    SELECT p_plan_id AS plan_id, NULL AS hour_no, 'VALID' AS rule_code, 'all rules satisfied' AS detail;
  ELSE
    SELECT plan_id, hour_no, rule_code, detail
      FROM v_plan_violations WHERE plan_id = p_plan_id
     ORDER BY hour_no, rule_code;
  END IF;
END$$

-- ---------------------------------------------------------------------
-- sp_create_baseline_plan : creates a plan that keeps the battery idle all day (inside a transaction).
--   If a directive makes it invalid the trigger blocks it, and we ROLLBACK and return the reason.
-- ---------------------------------------------------------------------
CREATE PROCEDURE sp_create_baseline_plan(
  IN p_scenario_id VARCHAR(30), IN p_plan_name VARCHAR(60),
  OUT p_ok TINYINT, OUT p_msg VARCHAR(255))
BEGIN
  DECLARE v_plan_id INT UNSIGNED;
  DECLARE v_hours INT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
    ROLLBACK;
    SET p_ok = 0;
  END;

  SET p_ok = 1;
  SET p_msg = 'OK';

  SELECT COUNT(*) INTO v_hours FROM hourly_input WHERE scenario_id = p_scenario_id;
  IF v_hours <> 24 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'scenario must have exactly 24 hourly_input rows';
  END IF;

  START TRANSACTION;
    INSERT INTO plan (scenario_id, plan_name, plan_summary)
    VALUES (p_scenario_id, p_plan_name,
            'Baseline: battery stays idle all day; solar used first, remaining demand from grid.');
    SET v_plan_id = LAST_INSERT_ID();

    INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh)
    SELECT v_plan_id, c.hour_no,
           c.demand_kwh - LEAST(c.effective_solar_kwh, c.demand_kwh),
           LEAST(c.effective_solar_kwh, c.demand_kwh),
           'idle', 0, c.initial_energy_kwh
      FROM v_hour_constraints c
     WHERE c.scenario_id = p_scenario_id
     ORDER BY c.hour_no;
  COMMIT;
END$$

DELIMITER ;

-- >>>>>>>>>> 04_seed_samples.sql
-- =====================================================================
--  File 4: 10 public sample cases (generated automatically from the JSON)
--  Source: BUP CSE Fest 2026 Preliminary - GridWise Public Sample Case Pack
--  (every reference plan is validated by the triggers while it is inserted)
-- =====================================================================
SET NAMES utf8mb4;
USE gridwise_db;
START TRANSACTION;

INSERT INTO scenario (scenario_id, label, source) VALUES
  ('SAMPLE-01', 'Solar cleaning + distractor', 'public_sample'),
  ('SAMPLE-02', 'Battery charging maintenance', 'public_sample'),
  ('SAMPLE-03', 'Emergency reserve as percentage', 'public_sample'),
  ('SAMPLE-04', 'No-discharge protection test', 'public_sample'),
  ('SAMPLE-05', 'Temporary feeder grid cap', 'public_sample'),
  ('SAMPLE-06', 'Multiple notes with distractor', 'public_sample'),
  ('SAMPLE-07', 'Reserve plus transformer cap', 'public_sample'),
  ('SAMPLE-08', 'Separate charge/discharge outages', 'public_sample'),
  ('SAMPLE-09', 'Reduction wording normalization', 'public_sample'),
  ('SAMPLE-10', 'Multi-constraint evening operation', 'public_sample');

INSERT INTO battery_config (scenario_id, capacity_kwh, initial_energy_kwh, minimum_energy_kwh, max_charge_kwh_per_hour, max_discharge_kwh_per_hour) VALUES
  ('SAMPLE-01', 220, 110, 40, 50, 50),
  ('SAMPLE-02', 200, 70, 30, 55, 55),
  ('SAMPLE-03', 200, 120, 40, 50, 50),
  ('SAMPLE-04', 230, 130, 40, 55, 55),
  ('SAMPLE-05', 240, 120, 30, 60, 60),
  ('SAMPLE-06', 220, 100, 35, 50, 50),
  ('SAMPLE-07', 250, 150, 40, 60, 60),
  ('SAMPLE-08', 210, 105, 35, 50, 50),
  ('SAMPLE-09', 240, 120, 40, 60, 60),
  ('SAMPLE-10', 260, 140, 40, 65, 65);

INSERT INTO hourly_input (scenario_id, hour_no, demand_kwh, solar_kwh, tariff_bdt_per_kwh) VALUES
  ('SAMPLE-01', 0, 90, 0, 6),
  ('SAMPLE-01', 1, 85, 0, 6),
  ('SAMPLE-01', 2, 80, 0, 5),
  ('SAMPLE-01', 3, 80, 0, 5),
  ('SAMPLE-01', 4, 85, 0, 5),
  ('SAMPLE-01', 5, 95, 0, 6),
  ('SAMPLE-01', 6, 110, 5, 8),
  ('SAMPLE-01', 7, 130, 20, 10),
  ('SAMPLE-01', 8, 150, 50, 12),
  ('SAMPLE-01', 9, 165, 90, 14),
  ('SAMPLE-01', 10, 175, 130, 16),
  ('SAMPLE-01', 11, 180, 160, 16),
  ('SAMPLE-01', 12, 185, 180, 15),
  ('SAMPLE-01', 13, 180, 170, 14),
  ('SAMPLE-01', 14, 170, 140, 13),
  ('SAMPLE-01', 15, 165, 90, 14),
  ('SAMPLE-01', 16, 170, 45, 18),
  ('SAMPLE-01', 17, 185, 10, 22),
  ('SAMPLE-01', 18, 205, 0, 28),
  ('SAMPLE-01', 19, 215, 0, 30),
  ('SAMPLE-01', 20, 205, 0, 26),
  ('SAMPLE-01', 21, 175, 0, 18),
  ('SAMPLE-01', 22, 135, 0, 10),
  ('SAMPLE-01', 23, 105, 0, 7),
  ('SAMPLE-02', 0, 100, 0, 6),
  ('SAMPLE-02', 1, 95, 0, 5),
  ('SAMPLE-02', 2, 90, 0, 4),
  ('SAMPLE-02', 3, 90, 0, 4),
  ('SAMPLE-02', 4, 95, 0, 4),
  ('SAMPLE-02', 5, 105, 0, 5),
  ('SAMPLE-02', 6, 120, 0, 7),
  ('SAMPLE-02', 7, 135, 10, 9),
  ('SAMPLE-02', 8, 145, 30, 11),
  ('SAMPLE-02', 9, 155, 55, 13),
  ('SAMPLE-02', 10, 165, 80, 15),
  ('SAMPLE-02', 11, 175, 100, 16),
  ('SAMPLE-02', 12, 180, 110, 16),
  ('SAMPLE-02', 13, 175, 105, 15),
  ('SAMPLE-02', 14, 165, 85, 14),
  ('SAMPLE-02', 15, 160, 60, 15),
  ('SAMPLE-02', 16, 170, 30, 19),
  ('SAMPLE-02', 17, 190, 10, 24),
  ('SAMPLE-02', 18, 210, 0, 31),
  ('SAMPLE-02', 19, 220, 0, 33),
  ('SAMPLE-02', 20, 210, 0, 29),
  ('SAMPLE-02', 21, 180, 0, 20),
  ('SAMPLE-02', 22, 145, 0, 11),
  ('SAMPLE-02', 23, 115, 0, 7),
  ('SAMPLE-03', 0, 90, 0, 6),
  ('SAMPLE-03', 1, 85, 0, 6),
  ('SAMPLE-03', 2, 80, 0, 5),
  ('SAMPLE-03', 3, 80, 0, 5),
  ('SAMPLE-03', 4, 85, 0, 5),
  ('SAMPLE-03', 5, 95, 0, 6),
  ('SAMPLE-03', 6, 110, 5, 8),
  ('SAMPLE-03', 7, 130, 20, 10),
  ('SAMPLE-03', 8, 150, 50, 12),
  ('SAMPLE-03', 9, 165, 90, 14),
  ('SAMPLE-03', 10, 175, 130, 16),
  ('SAMPLE-03', 11, 180, 160, 16),
  ('SAMPLE-03', 12, 185, 180, 15),
  ('SAMPLE-03', 13, 180, 170, 14),
  ('SAMPLE-03', 14, 170, 140, 13),
  ('SAMPLE-03', 15, 165, 90, 14),
  ('SAMPLE-03', 16, 170, 45, 18),
  ('SAMPLE-03', 17, 185, 10, 22),
  ('SAMPLE-03', 18, 205, 0, 28),
  ('SAMPLE-03', 19, 215, 0, 30),
  ('SAMPLE-03', 20, 205, 0, 26),
  ('SAMPLE-03', 21, 175, 0, 18),
  ('SAMPLE-03', 22, 135, 0, 10),
  ('SAMPLE-03', 23, 105, 0, 7),
  ('SAMPLE-04', 0, 95, 0, 7),
  ('SAMPLE-04', 1, 90, 0, 6),
  ('SAMPLE-04', 2, 85, 0, 6),
  ('SAMPLE-04', 3, 85, 0, 5),
  ('SAMPLE-04', 4, 90, 0, 5),
  ('SAMPLE-04', 5, 100, 0, 6),
  ('SAMPLE-04', 6, 115, 5, 8),
  ('SAMPLE-04', 7, 130, 15, 10),
  ('SAMPLE-04', 8, 145, 40, 12),
  ('SAMPLE-04', 9, 155, 75, 14),
  ('SAMPLE-04', 10, 165, 110, 16),
  ('SAMPLE-04', 11, 175, 145, 16),
  ('SAMPLE-04', 12, 180, 165, 15),
  ('SAMPLE-04', 13, 175, 155, 14),
  ('SAMPLE-04', 14, 170, 125, 13),
  ('SAMPLE-04', 15, 165, 80, 14),
  ('SAMPLE-04', 16, 175, 35, 17),
  ('SAMPLE-04', 17, 195, 5, 21),
  ('SAMPLE-04', 18, 215, 0, 29),
  ('SAMPLE-04', 19, 225, 0, 32),
  ('SAMPLE-04', 20, 215, 0, 30),
  ('SAMPLE-04', 21, 185, 0, 20),
  ('SAMPLE-04', 22, 150, 0, 11),
  ('SAMPLE-04', 23, 120, 0, 8),
  ('SAMPLE-05', 0, 90, 0, 6),
  ('SAMPLE-05', 1, 85, 0, 6),
  ('SAMPLE-05', 2, 80, 0, 5),
  ('SAMPLE-05', 3, 80, 0, 5),
  ('SAMPLE-05', 4, 85, 0, 5),
  ('SAMPLE-05', 5, 95, 0, 6),
  ('SAMPLE-05', 6, 110, 5, 8),
  ('SAMPLE-05', 7, 130, 20, 10),
  ('SAMPLE-05', 8, 150, 50, 12),
  ('SAMPLE-05', 9, 165, 90, 14),
  ('SAMPLE-05', 10, 175, 130, 16),
  ('SAMPLE-05', 11, 180, 160, 16),
  ('SAMPLE-05', 12, 185, 180, 15),
  ('SAMPLE-05', 13, 180, 170, 14),
  ('SAMPLE-05', 14, 170, 140, 13),
  ('SAMPLE-05', 15, 165, 90, 14),
  ('SAMPLE-05', 16, 170, 45, 18),
  ('SAMPLE-05', 17, 185, 10, 22),
  ('SAMPLE-05', 18, 205, 0, 28),
  ('SAMPLE-05', 19, 215, 0, 30),
  ('SAMPLE-05', 20, 205, 0, 26),
  ('SAMPLE-05', 21, 175, 0, 18),
  ('SAMPLE-05', 22, 135, 0, 10),
  ('SAMPLE-05', 23, 105, 0, 7),
  ('SAMPLE-06', 0, 85, 0, 5),
  ('SAMPLE-06', 1, 80, 0, 5),
  ('SAMPLE-06', 2, 80, 0, 5),
  ('SAMPLE-06', 3, 80, 0, 6),
  ('SAMPLE-06', 4, 85, 0, 6),
  ('SAMPLE-06', 5, 95, 0, 7),
  ('SAMPLE-06', 6, 110, 5, 8),
  ('SAMPLE-06', 7, 125, 20, 9),
  ('SAMPLE-06', 8, 140, 55, 11),
  ('SAMPLE-06', 9, 155, 100, 13),
  ('SAMPLE-06', 10, 165, 150, 15),
  ('SAMPLE-06', 11, 175, 190, 16),
  ('SAMPLE-06', 12, 180, 210, 16),
  ('SAMPLE-06', 13, 175, 200, 15),
  ('SAMPLE-06', 14, 170, 160, 14),
  ('SAMPLE-06', 15, 165, 100, 15),
  ('SAMPLE-06', 16, 175, 50, 18),
  ('SAMPLE-06', 17, 190, 15, 22),
  ('SAMPLE-06', 18, 205, 0, 27),
  ('SAMPLE-06', 19, 215, 0, 29),
  ('SAMPLE-06', 20, 205, 0, 27),
  ('SAMPLE-06', 21, 175, 0, 18),
  ('SAMPLE-06', 22, 140, 0, 10),
  ('SAMPLE-06', 23, 110, 0, 7),
  ('SAMPLE-07', 0, 100, 0, 6),
  ('SAMPLE-07', 1, 95, 0, 6),
  ('SAMPLE-07', 2, 90, 0, 5),
  ('SAMPLE-07', 3, 90, 0, 5),
  ('SAMPLE-07', 4, 95, 0, 5),
  ('SAMPLE-07', 5, 105, 0, 6),
  ('SAMPLE-07', 6, 120, 5, 8),
  ('SAMPLE-07', 7, 135, 20, 10),
  ('SAMPLE-07', 8, 150, 50, 12),
  ('SAMPLE-07', 9, 165, 90, 14),
  ('SAMPLE-07', 10, 175, 135, 15),
  ('SAMPLE-07', 11, 185, 170, 16),
  ('SAMPLE-07', 12, 190, 190, 16),
  ('SAMPLE-07', 13, 185, 180, 15),
  ('SAMPLE-07', 14, 175, 145, 14),
  ('SAMPLE-07', 15, 170, 95, 15),
  ('SAMPLE-07', 16, 180, 45, 18),
  ('SAMPLE-07', 17, 195, 10, 23),
  ('SAMPLE-07', 18, 210, 0, 29),
  ('SAMPLE-07', 19, 225, 0, 32),
  ('SAMPLE-07', 20, 215, 0, 30),
  ('SAMPLE-07', 21, 185, 0, 21),
  ('SAMPLE-07', 22, 145, 0, 11),
  ('SAMPLE-07', 23, 115, 0, 7),
  ('SAMPLE-08', 0, 90, 0, 6),
  ('SAMPLE-08', 1, 85, 0, 6),
  ('SAMPLE-08', 2, 80, 0, 5),
  ('SAMPLE-08', 3, 80, 0, 5),
  ('SAMPLE-08', 4, 85, 0, 5),
  ('SAMPLE-08', 5, 95, 0, 6),
  ('SAMPLE-08', 6, 110, 0, 8),
  ('SAMPLE-08', 7, 125, 15, 10),
  ('SAMPLE-08', 8, 140, 40, 12),
  ('SAMPLE-08', 9, 155, 80, 14),
  ('SAMPLE-08', 10, 165, 120, 15),
  ('SAMPLE-08', 11, 175, 155, 16),
  ('SAMPLE-08', 12, 180, 175, 15),
  ('SAMPLE-08', 13, 175, 165, 14),
  ('SAMPLE-08', 14, 165, 130, 13),
  ('SAMPLE-08', 15, 160, 85, 14),
  ('SAMPLE-08', 16, 170, 40, 18),
  ('SAMPLE-08', 17, 190, 10, 24),
  ('SAMPLE-08', 18, 210, 0, 30),
  ('SAMPLE-08', 19, 220, 0, 31),
  ('SAMPLE-08', 20, 210, 0, 28),
  ('SAMPLE-08', 21, 180, 0, 19),
  ('SAMPLE-08', 22, 145, 0, 10),
  ('SAMPLE-08', 23, 115, 0, 7),
  ('SAMPLE-09', 0, 90, 0, 6),
  ('SAMPLE-09', 1, 85, 0, 6),
  ('SAMPLE-09', 2, 80, 0, 5),
  ('SAMPLE-09', 3, 80, 0, 5),
  ('SAMPLE-09', 4, 85, 0, 5),
  ('SAMPLE-09', 5, 95, 0, 6),
  ('SAMPLE-09', 6, 105, 5, 8),
  ('SAMPLE-09', 7, 120, 25, 10),
  ('SAMPLE-09', 8, 135, 65, 12),
  ('SAMPLE-09', 9, 150, 120, 13),
  ('SAMPLE-09', 10, 165, 180, 14),
  ('SAMPLE-09', 11, 175, 230, 15),
  ('SAMPLE-09', 12, 180, 260, 15),
  ('SAMPLE-09', 13, 175, 240, 14),
  ('SAMPLE-09', 14, 165, 190, 13),
  ('SAMPLE-09', 15, 160, 120, 14),
  ('SAMPLE-09', 16, 170, 55, 18),
  ('SAMPLE-09', 17, 185, 10, 22),
  ('SAMPLE-09', 18, 200, 0, 27),
  ('SAMPLE-09', 19, 210, 0, 29),
  ('SAMPLE-09', 20, 200, 0, 26),
  ('SAMPLE-09', 21, 170, 0, 18),
  ('SAMPLE-09', 22, 135, 0, 10),
  ('SAMPLE-09', 23, 105, 0, 7),
  ('SAMPLE-10', 0, 105, 0, 7),
  ('SAMPLE-10', 1, 100, 0, 6),
  ('SAMPLE-10', 2, 95, 0, 6),
  ('SAMPLE-10', 3, 95, 0, 5),
  ('SAMPLE-10', 4, 100, 0, 5),
  ('SAMPLE-10', 5, 110, 0, 6),
  ('SAMPLE-10', 6, 125, 5, 8),
  ('SAMPLE-10', 7, 140, 20, 10),
  ('SAMPLE-10', 8, 155, 50, 12),
  ('SAMPLE-10', 9, 170, 90, 14),
  ('SAMPLE-10', 10, 180, 130, 16),
  ('SAMPLE-10', 11, 190, 165, 17),
  ('SAMPLE-10', 12, 195, 185, 16),
  ('SAMPLE-10', 13, 190, 175, 15),
  ('SAMPLE-10', 14, 180, 140, 14),
  ('SAMPLE-10', 15, 175, 90, 15),
  ('SAMPLE-10', 16, 185, 40, 19),
  ('SAMPLE-10', 17, 200, 10, 24),
  ('SAMPLE-10', 18, 215, 0, 30),
  ('SAMPLE-10', 19, 230, 0, 34),
  ('SAMPLE-10', 20, 220, 0, 31),
  ('SAMPLE-10', 21, 190, 0, 21),
  ('SAMPLE-10', 22, 150, 0, 11),
  ('SAMPLE-10', 23, 120, 0, 8);

INSERT INTO operator_note (note_id, scenario_id, note_index, note_text) VALUES
  (1, 'SAMPLE-01', 0, 'Facilities will wash the rooftop solar panels from noon until 2 PM. During cleaning, usable solar should be treated as roughly 25% of the forecast.'),
  (2, 'SAMPLE-01', 1, 'The sports office moved next month''s registration deadline.'),
  (3, 'SAMPLE-02', 0, 'The battery charger will be isolated from 2 AM until 5 AM for electrical maintenance.'),
  (4, 'SAMPLE-03', 0, 'Keep at least 50% of the battery capacity stored in the battery from 6 PM until 9 PM for emergency operations.'),
  (5, 'SAMPLE-04', 0, 'For protection testing, the battery must not discharge from 6 PM until 8 PM.'),
  (6, 'SAMPLE-05', 0, 'From 6 PM until 9 PM, campus grid import must not exceed 155 kWh in any hour because the feeder is operating under a temporary limit.'),
  (7, 'SAMPLE-06', 0, 'Cloud cover during panel inspection will leave about half of the forecast solar output from 10 AM until noon.'),
  (8, 'SAMPLE-06', 1, 'The charging circuit will be unavailable from 2 PM until 4 PM.'),
  (9, 'SAMPLE-06', 2, 'The library is extending book-return hours next week.'),
  (10, 'SAMPLE-07', 0, 'Keep at least 90 kWh in the battery from 6 PM until 10 PM for emergency services.'),
  (11, 'SAMPLE-07', 1, 'The evening transformer limit is 180 kWh of grid import from 7 PM until 9 PM.'),
  (12, 'SAMPLE-08', 0, 'Battery charging is disabled from 11 AM until 1 PM while technicians inspect the charger.'),
  (13, 'SAMPLE-08', 1, 'Do not discharge the battery from 5 PM until 7 PM during relay testing.'),
  (14, 'SAMPLE-09', 0, 'Expect an 80% reduction in rooftop solar between 11 AM and 2 PM because of inverter work.'),
  (15, 'SAMPLE-09', 1, 'The student affairs office will publish club notices tomorrow.'),
  (16, 'SAMPLE-10', 0, 'The data center requires at least 80 kWh to remain in the battery from 6 PM until 10 PM.'),
  (17, 'SAMPLE-10', 1, 'Grid intake must stay at or below 190 kWh from 7 PM until 10 PM while the substation is constrained.'),
  (18, 'SAMPLE-10', 2, 'A seminar room booking was moved to next week.');

INSERT INTO directive (directive_id, note_id, type_code, applies, factor, minimum_energy_kwh, max_grid_kwh, explanation) VALUES
  (1, 1, 'solar_reduction', 1, 0.25, NULL, NULL, 'Solar availability is reduced to 25% during the panel-cleaning window.'),
  (2, 2, 'no_op', 0, NULL, NULL, NULL, 'This note does not affect today''s 24-hour energy schedule.'),
  (3, 3, 'no_charge_window', 1, NULL, NULL, NULL, 'Battery charging is unavailable during maintenance.'),
  (4, 4, 'minimum_battery_reserve', 1, NULL, 100, NULL, 'Half of the 200 kWh battery is 100 kWh, which must remain available during the stated window.'),
  (5, 5, 'no_discharge_window', 1, NULL, NULL, NULL, 'Battery discharge is disabled during the protection-test window.'),
  (6, 6, 'max_grid_window', 1, NULL, NULL, 155, 'Grid import is capped at 155 kWh for each hour in the feeder-restriction window.'),
  (7, 7, 'solar_reduction', 1, 0.5, NULL, NULL, 'Usable solar is reduced to 50% during the stated inspection window.'),
  (8, 8, 'no_charge_window', 1, NULL, NULL, NULL, 'Battery charging is unavailable during the charging-circuit outage.'),
  (9, 9, 'no_op', 0, NULL, NULL, NULL, 'This note does not affect today''s energy schedule.'),
  (10, 10, 'minimum_battery_reserve', 1, NULL, 90, NULL, 'A 90 kWh emergency reserve is required for the full stated window.'),
  (11, 11, 'max_grid_window', 1, NULL, NULL, 180, 'Grid import is capped at 180 kWh in the transformer-limit window.'),
  (12, 12, 'no_charge_window', 1, NULL, NULL, NULL, 'Battery charging is disabled during charger inspection.'),
  (13, 13, 'no_discharge_window', 1, NULL, NULL, NULL, 'Battery discharge is disabled during relay testing.'),
  (14, 14, 'solar_reduction', 1, 0.2, NULL, NULL, 'An 80% reduction leaves 20% usable solar during the stated hours.'),
  (15, 15, 'no_op', 0, NULL, NULL, NULL, 'This note does not affect today''s energy schedule.'),
  (16, 16, 'minimum_battery_reserve', 1, NULL, 80, NULL, 'An 80 kWh reserve is required during the data-center backup window.'),
  (17, 17, 'max_grid_window', 1, NULL, NULL, 190, 'Grid import is capped at 190 kWh during the substation constraint.'),
  (18, 18, 'no_op', 0, NULL, NULL, NULL, 'This note does not affect today''s energy schedule.');

INSERT INTO directive_hour (directive_id, hour_no) VALUES
  (1, 12),
  (1, 13),
  (3, 2),
  (3, 3),
  (3, 4),
  (4, 18),
  (4, 19),
  (4, 20),
  (5, 18),
  (5, 19),
  (6, 18),
  (6, 19),
  (6, 20),
  (7, 10),
  (7, 11),
  (8, 14),
  (8, 15),
  (10, 18),
  (10, 19),
  (10, 20),
  (10, 21),
  (11, 19),
  (11, 20),
  (12, 11),
  (12, 12),
  (13, 17),
  (13, 18),
  (14, 11),
  (14, 12),
  (14, 13),
  (16, 18),
  (16, 19),
  (16, 20),
  (16, 21),
  (17, 19),
  (17, 20),
  (17, 21);

INSERT INTO plan (plan_id, scenario_id, plan_name, plan_summary) VALUES
  (1, 'SAMPLE-01', 'reference_optimal', 'Uses the reduced midday solar availability, ignores the unrelated note, and shifts battery energy toward higher-tariff hours while restoring the initial battery level.'),
  (2, 'SAMPLE-02', 'reference_optimal', 'Avoids charging during the maintenance window, charges in other economical hours, and discharges during expensive periods while preserving all battery limits.'),
  (3, 'SAMPLE-03', 'reference_optimal', 'Maintains the 100 kWh emergency reserve during the evening window and optimizes the remaining battery flexibility around tariff peaks.'),
  (4, 'SAMPLE-04', 'reference_optimal', 'Keeps battery discharge at zero during protection testing and uses available battery flexibility outside that window to reduce grid cost.'),
  (5, 'SAMPLE-05', 'reference_optimal', 'Respects the 155 kWh feeder import cap during the evening window by preparing sufficient battery energy in advance, then restores end-of-day battery neutrality.'),
  (6, 'SAMPLE-06', 'reference_optimal', 'Applies both the 50% solar reduction and the no-charge maintenance window, ignores the unrelated library note, and optimizes the remaining feasible schedule.'),
  (7, 'SAMPLE-07', 'reference_optimal', 'Meets both the 90 kWh emergency reserve and the evening grid-import cap, using battery scheduling to satisfy the tighter combined operating conditions.'),
  (8, 'SAMPLE-08', 'reference_optimal', 'Observes separate no-charge and no-discharge maintenance windows while still shifting battery energy to lower total grid cost.'),
  (9, 'SAMPLE-09', 'reference_optimal', 'Correctly converts an 80% solar reduction into a 0.2 usable-solar factor, ignores the distractor note, and optimizes using the reduced solar profile.'),
  (10, 'SAMPLE-10', 'reference_optimal', 'Combines an evening battery-reserve requirement with a substation grid cap, ignores the unrelated seminar note, and returns a valid low-cost plan.');

INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (1, 0, 90, 0, 'idle', 0, 110),
  (1, 1, 45, 0, 'discharge', 40, 70),
  (1, 2, 130, 0, 'charge', 50, 120),
  (1, 3, 130, 0, 'charge', 50, 170),
  (1, 4, 135, 0, 'charge', 50, 220),
  (1, 5, 95, 0, 'idle', 0, 220),
  (1, 6, 105, 5, 'idle', 0, 220),
  (1, 7, 110, 20, 'idle', 0, 220),
  (1, 8, 100, 50, 'idle', 0, 220),
  (1, 9, 75, 90, 'idle', 0, 220),
  (1, 10, 0, 130, 'discharge', 45, 175),
  (1, 11, 0, 160, 'discharge', 20, 155),
  (1, 12, 90, 45, 'discharge', 50, 105),
  (1, 13, 152.5, 42.5, 'charge', 15, 120),
  (1, 14, 80, 140, 'charge', 50, 170),
  (1, 15, 125, 90, 'charge', 50, 220),
  (1, 16, 125, 45, 'idle', 0, 220),
  (1, 17, 145, 10, 'discharge', 30, 190),
  (1, 18, 155, 0, 'discharge', 50, 140),
  (1, 19, 165, 0, 'discharge', 50, 90),
  (1, 20, 155, 0, 'discharge', 50, 40),
  (1, 21, 175, 0, 'idle', 0, 40),
  (1, 22, 155, 0, 'charge', 20, 60),
  (1, 23, 155, 0, 'charge', 50, 110);

INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (2, 0, 120, 0, 'charge', 20, 90),
  (2, 1, 150, 0, 'charge', 55, 145),
  (2, 2, 90, 0, 'idle', 0, 145),
  (2, 3, 90, 0, 'idle', 0, 145),
  (2, 4, 95, 0, 'idle', 0, 145),
  (2, 5, 160, 0, 'charge', 55, 200),
  (2, 6, 120, 0, 'idle', 0, 200),
  (2, 7, 125, 10, 'idle', 0, 200),
  (2, 8, 115, 30, 'idle', 0, 200),
  (2, 9, 100, 55, 'idle', 0, 200),
  (2, 10, 85, 80, 'idle', 0, 200),
  (2, 11, 20, 100, 'discharge', 55, 145),
  (2, 12, 15, 110, 'discharge', 55, 90),
  (2, 13, 70, 105, 'idle', 0, 90),
  (2, 14, 135, 85, 'charge', 55, 145),
  (2, 15, 155, 60, 'charge', 55, 200),
  (2, 16, 140, 30, 'idle', 0, 200),
  (2, 17, 175, 10, 'discharge', 5, 195),
  (2, 18, 155, 0, 'discharge', 55, 140),
  (2, 19, 165, 0, 'discharge', 55, 85),
  (2, 20, 155, 0, 'discharge', 55, 30),
  (2, 21, 180, 0, 'idle', 0, 30),
  (2, 22, 145, 0, 'idle', 0, 30),
  (2, 23, 155, 0, 'charge', 40, 70);

INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (3, 0, 70, 0, 'discharge', 20, 100),
  (3, 1, 35, 0, 'discharge', 50, 50),
  (3, 2, 130, 0, 'charge', 50, 100),
  (3, 3, 130, 0, 'charge', 50, 150),
  (3, 4, 135, 0, 'charge', 50, 200),
  (3, 5, 95, 0, 'idle', 0, 200),
  (3, 6, 105, 5, 'idle', 0, 200),
  (3, 7, 110, 20, 'idle', 0, 200),
  (3, 8, 100, 50, 'idle', 0, 200),
  (3, 9, 75, 90, 'idle', 0, 200),
  (3, 10, 0, 130, 'discharge', 45, 155),
  (3, 11, 0, 160, 'discharge', 20, 135),
  (3, 12, 0, 180, 'discharge', 5, 130),
  (3, 13, 10, 170, 'idle', 0, 130),
  (3, 14, 80, 140, 'charge', 50, 180),
  (3, 15, 95, 90, 'charge', 20, 200),
  (3, 16, 125, 45, 'idle', 0, 200),
  (3, 17, 175, 10, 'idle', 0, 200),
  (3, 18, 155, 0, 'discharge', 50, 150),
  (3, 19, 165, 0, 'discharge', 50, 100),
  (3, 20, 205, 0, 'idle', 0, 100),
  (3, 21, 125, 0, 'discharge', 50, 50),
  (3, 22, 155, 0, 'charge', 20, 70),
  (3, 23, 155, 0, 'charge', 50, 120);

INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (4, 0, 40, 0, 'discharge', 55, 75),
  (4, 1, 90, 0, 'idle', 0, 75),
  (4, 2, 85, 0, 'idle', 0, 75),
  (4, 3, 140, 0, 'charge', 55, 130),
  (4, 4, 145, 0, 'charge', 55, 185),
  (4, 5, 145, 0, 'charge', 45, 230),
  (4, 6, 110, 5, 'idle', 0, 230),
  (4, 7, 115, 15, 'idle', 0, 230),
  (4, 8, 105, 40, 'idle', 0, 230),
  (4, 9, 80, 75, 'idle', 0, 230),
  (4, 10, 0, 110, 'discharge', 55, 175),
  (4, 11, 0, 145, 'discharge', 30, 145),
  (4, 12, 0, 165, 'discharge', 15, 130),
  (4, 13, 20, 155, 'idle', 0, 130),
  (4, 14, 100, 125, 'charge', 55, 185),
  (4, 15, 130, 80, 'charge', 45, 230),
  (4, 16, 115, 35, 'discharge', 25, 205),
  (4, 17, 135, 5, 'discharge', 55, 150),
  (4, 18, 215, 0, 'idle', 0, 150),
  (4, 19, 225, 0, 'idle', 0, 150),
  (4, 20, 160, 0, 'discharge', 55, 95),
  (4, 21, 130, 0, 'discharge', 55, 40),
  (4, 22, 185, 0, 'charge', 35, 75),
  (4, 23, 175, 0, 'charge', 55, 130);

INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (5, 0, 90, 0, 'idle', 0, 120),
  (5, 1, 25, 0, 'discharge', 60, 60),
  (5, 2, 140, 0, 'charge', 60, 120),
  (5, 3, 140, 0, 'charge', 60, 180),
  (5, 4, 145, 0, 'charge', 60, 240),
  (5, 5, 95, 0, 'idle', 0, 240),
  (5, 6, 105, 5, 'idle', 0, 240),
  (5, 7, 110, 20, 'idle', 0, 240),
  (5, 8, 100, 50, 'idle', 0, 240),
  (5, 9, 75, 90, 'idle', 0, 240),
  (5, 10, 0, 130, 'discharge', 45, 195),
  (5, 11, 0, 160, 'discharge', 20, 175),
  (5, 12, 0, 180, 'discharge', 5, 170),
  (5, 13, 20, 170, 'charge', 10, 180),
  (5, 14, 90, 140, 'charge', 60, 240),
  (5, 15, 75, 90, 'idle', 0, 240),
  (5, 16, 125, 45, 'idle', 0, 240),
  (5, 17, 145, 10, 'discharge', 30, 210),
  (5, 18, 145, 0, 'discharge', 60, 150),
  (5, 19, 155, 0, 'discharge', 60, 90),
  (5, 20, 145, 0, 'discharge', 60, 30),
  (5, 21, 175, 0, 'idle', 0, 30),
  (5, 22, 165, 0, 'charge', 30, 60),
  (5, 23, 165, 0, 'charge', 60, 120);

INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (6, 0, 105, 0, 'charge', 20, 120),
  (6, 1, 130, 0, 'charge', 50, 170),
  (6, 2, 130, 0, 'charge', 50, 220),
  (6, 3, 80, 0, 'idle', 0, 220),
  (6, 4, 85, 0, 'idle', 0, 220),
  (6, 5, 95, 0, 'idle', 0, 220),
  (6, 6, 105, 5, 'idle', 0, 220),
  (6, 7, 105, 20, 'idle', 0, 220),
  (6, 8, 85, 55, 'idle', 0, 220),
  (6, 9, 55, 100, 'idle', 0, 220),
  (6, 10, 85, 75, 'discharge', 5, 215),
  (6, 11, 30, 95, 'discharge', 50, 165),
  (6, 12, 0, 210, 'charge', 30, 195),
  (6, 13, 0, 200, 'charge', 25, 220),
  (6, 14, 10, 160, 'idle', 0, 220),
  (6, 15, 65, 100, 'idle', 0, 220),
  (6, 16, 125, 50, 'idle', 0, 220),
  (6, 17, 140, 15, 'discharge', 35, 185),
  (6, 18, 155, 0, 'discharge', 50, 135),
  (6, 19, 165, 0, 'discharge', 50, 85),
  (6, 20, 155, 0, 'discharge', 50, 35),
  (6, 21, 175, 0, 'idle', 0, 35),
  (6, 22, 155, 0, 'charge', 15, 50),
  (6, 23, 160, 0, 'charge', 50, 100);

INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (7, 0, 80, 0, 'discharge', 20, 130),
  (7, 1, 35, 0, 'discharge', 60, 70),
  (7, 2, 150, 0, 'charge', 60, 130),
  (7, 3, 150, 0, 'charge', 60, 190),
  (7, 4, 155, 0, 'charge', 60, 250),
  (7, 5, 105, 0, 'idle', 0, 250),
  (7, 6, 115, 5, 'idle', 0, 250),
  (7, 7, 115, 20, 'idle', 0, 250),
  (7, 8, 100, 50, 'idle', 0, 250),
  (7, 9, 75, 90, 'idle', 0, 250),
  (7, 10, 0, 135, 'discharge', 40, 210),
  (7, 11, 0, 170, 'discharge', 15, 195),
  (7, 12, 0, 190, 'idle', 0, 195),
  (7, 13, 0, 180, 'discharge', 5, 190),
  (7, 14, 90, 145, 'charge', 60, 250),
  (7, 15, 75, 95, 'idle', 0, 250),
  (7, 16, 135, 45, 'idle', 0, 250),
  (7, 17, 185, 10, 'idle', 0, 250),
  (7, 18, 170, 0, 'discharge', 40, 210),
  (7, 19, 165, 0, 'discharge', 60, 150),
  (7, 20, 155, 0, 'discharge', 60, 90),
  (7, 21, 185, 0, 'idle', 0, 90),
  (7, 22, 145, 0, 'idle', 0, 90),
  (7, 23, 175, 0, 'charge', 60, 150);

INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (8, 0, 90, 0, 'idle', 0, 105),
  (8, 1, 40, 0, 'discharge', 45, 60),
  (8, 2, 130, 0, 'charge', 50, 110),
  (8, 3, 130, 0, 'charge', 50, 160),
  (8, 4, 135, 0, 'charge', 50, 210),
  (8, 5, 95, 0, 'idle', 0, 210),
  (8, 6, 110, 0, 'idle', 0, 210),
  (8, 7, 110, 15, 'idle', 0, 210),
  (8, 8, 100, 40, 'idle', 0, 210),
  (8, 9, 75, 80, 'idle', 0, 210),
  (8, 10, 0, 120, 'discharge', 45, 165),
  (8, 11, 0, 155, 'discharge', 20, 145),
  (8, 12, 0, 175, 'discharge', 5, 140),
  (8, 13, 10, 165, 'idle', 0, 140),
  (8, 14, 85, 130, 'charge', 50, 190),
  (8, 15, 95, 85, 'charge', 20, 210),
  (8, 16, 105, 40, 'discharge', 25, 185),
  (8, 17, 180, 10, 'idle', 0, 185),
  (8, 18, 210, 0, 'idle', 0, 185),
  (8, 19, 170, 0, 'discharge', 50, 135),
  (8, 20, 160, 0, 'discharge', 50, 85),
  (8, 21, 130, 0, 'discharge', 50, 35),
  (8, 22, 165, 0, 'charge', 20, 55),
  (8, 23, 165, 0, 'charge', 50, 105);

INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (9, 0, 90, 0, 'idle', 0, 120),
  (9, 1, 25, 0, 'discharge', 60, 60),
  (9, 2, 140, 0, 'charge', 60, 120),
  (9, 3, 140, 0, 'charge', 60, 180),
  (9, 4, 145, 0, 'charge', 60, 240),
  (9, 5, 95, 0, 'idle', 0, 240),
  (9, 6, 100, 5, 'idle', 0, 240),
  (9, 7, 95, 25, 'idle', 0, 240),
  (9, 8, 70, 65, 'idle', 0, 240),
  (9, 9, 15, 120, 'discharge', 15, 225),
  (9, 10, 0, 180, 'charge', 15, 240),
  (9, 11, 69, 46, 'discharge', 60, 180),
  (9, 12, 68, 52, 'discharge', 60, 120),
  (9, 13, 127, 48, 'idle', 0, 120),
  (9, 14, 35, 190, 'charge', 60, 180),
  (9, 15, 100, 120, 'charge', 60, 240),
  (9, 16, 115, 55, 'idle', 0, 240),
  (9, 17, 155, 10, 'discharge', 20, 220),
  (9, 18, 140, 0, 'discharge', 60, 160),
  (9, 19, 150, 0, 'discharge', 60, 100),
  (9, 20, 140, 0, 'discharge', 60, 40),
  (9, 21, 170, 0, 'idle', 0, 40),
  (9, 22, 155, 0, 'charge', 20, 60),
  (9, 23, 165, 0, 'charge', 60, 120);

INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (10, 0, 40, 0, 'discharge', 65, 75),
  (10, 1, 155, 0, 'charge', 55, 130),
  (10, 2, 95, 0, 'idle', 0, 130),
  (10, 3, 160, 0, 'charge', 65, 195),
  (10, 4, 165, 0, 'charge', 65, 260),
  (10, 5, 110, 0, 'idle', 0, 260),
  (10, 6, 120, 5, 'idle', 0, 260),
  (10, 7, 120, 20, 'idle', 0, 260),
  (10, 8, 105, 50, 'idle', 0, 260),
  (10, 9, 80, 90, 'idle', 0, 260),
  (10, 10, 0, 130, 'discharge', 50, 210),
  (10, 11, 0, 165, 'discharge', 25, 185),
  (10, 12, 0, 185, 'discharge', 10, 175),
  (10, 13, 15, 175, 'idle', 0, 175),
  (10, 14, 105, 140, 'charge', 65, 240),
  (10, 15, 105, 90, 'charge', 20, 260),
  (10, 16, 145, 40, 'idle', 0, 260),
  (10, 17, 190, 10, 'idle', 0, 260),
  (10, 18, 165, 0, 'discharge', 50, 210),
  (10, 19, 165, 0, 'discharge', 65, 145),
  (10, 20, 155, 0, 'discharge', 65, 80),
  (10, 21, 190, 0, 'idle', 0, 80),
  (10, 22, 145, 0, 'discharge', 5, 75),
  (10, 23, 185, 0, 'charge', 65, 140);

COMMIT;

-- Try to build a 'battery idle' baseline plan for each sample (stored procedure + transaction).
-- In cases where the baseline is invalid because of a directive (for example a grid cap), the procedure rolls back by itself
-- and stores the reason in @msg. This is proof that the triggers work.
CALL sp_create_baseline_plan('SAMPLE-01', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SAMPLE-02', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SAMPLE-03', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SAMPLE-04', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SAMPLE-05', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SAMPLE-06', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SAMPLE-07', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SAMPLE-08', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SAMPLE-09', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SAMPLE-10', 'baseline_no_battery', @ok, @msg);

-- >>>>>>>>>> 05_seed_synthetic.sql
-- =====================================================================
--  File 5: Synthetic data (auto-generated by tools/gen_synthetic.py)
--  20 scenarios, English notes, a baseline plan and a heuristic plan for each
-- =====================================================================
SET NAMES utf8mb4;
USE gridwise_db;
START TRANSACTION;

INSERT INTO scenario (scenario_id, label, source) VALUES
  ('SYN-001', 'Synthetic 001: solar_reduction', 'synthetic'),
  ('SYN-002', 'Synthetic 002: solar_reduction, minimum_battery_reserve', 'synthetic'),
  ('SYN-003', 'Synthetic 003: max_grid_window, minimum_battery_reserve', 'synthetic'),
  ('SYN-004', 'Synthetic 004: solar_reduction', 'synthetic'),
  ('SYN-005', 'Synthetic 005: no_charge_window, solar_reduction, max_grid_window', 'synthetic'),
  ('SYN-006', 'Synthetic 006: max_grid_window', 'synthetic'),
  ('SYN-007', 'Synthetic 007: minimum_battery_reserve', 'synthetic'),
  ('SYN-008', 'Synthetic 008: solar_reduction', 'synthetic'),
  ('SYN-009', 'Synthetic 009: no_discharge_window, no_charge_window', 'synthetic'),
  ('SYN-010', 'Synthetic 010: minimum_battery_reserve, no_discharge_window, solar_reduction', 'synthetic'),
  ('SYN-011', 'Synthetic 011: max_grid_window', 'synthetic'),
  ('SYN-012', 'Synthetic 012: solar_reduction, minimum_battery_reserve', 'synthetic'),
  ('SYN-013', 'Synthetic 013: solar_reduction', 'synthetic'),
  ('SYN-014', 'Synthetic 014: max_grid_window, minimum_battery_reserve', 'synthetic'),
  ('SYN-015', 'Synthetic 015: no_charge_window', 'synthetic'),
  ('SYN-016', 'Synthetic 016: no_charge_window', 'synthetic'),
  ('SYN-017', 'Synthetic 017: max_grid_window, no_discharge_window', 'synthetic'),
  ('SYN-018', 'Synthetic 018: no_charge_window, no_discharge_window', 'synthetic'),
  ('SYN-019', 'Synthetic 019: minimum_battery_reserve, solar_reduction', 'synthetic'),
  ('SYN-020', 'Synthetic 020: minimum_battery_reserve, no_discharge_window', 'synthetic');


INSERT INTO battery_config (scenario_id, capacity_kwh, initial_energy_kwh, minimum_energy_kwh, max_charge_kwh_per_hour, max_discharge_kwh_per_hour) VALUES
  ('SYN-001', 330, 205, 60, 75, 75),
  ('SYN-002', 370, 175, 45, 85, 85),
  ('SYN-003', 180, 65, 35, 45, 45),
  ('SYN-004', 250, 100, 35, 60, 60),
  ('SYN-005', 290, 145, 55, 60, 60),
  ('SYN-006', 320, 130, 50, 90, 90),
  ('SYN-007', 380, 160, 55, 80, 80),
  ('SYN-008', 230, 90, 45, 50, 50),
  ('SYN-009', 300, 195, 55, 80, 80),
  ('SYN-010', 240, 150, 30, 70, 70),
  ('SYN-011', 380, 235, 65, 85, 85),
  ('SYN-012', 280, 150, 50, 75, 75),
  ('SYN-013', 400, 155, 65, 115, 115),
  ('SYN-014', 230, 130, 35, 65, 65),
  ('SYN-015', 230, 95, 40, 45, 45),
  ('SYN-016', 330, 160, 60, 70, 70),
  ('SYN-017', 320, 125, 60, 85, 85),
  ('SYN-018', 340, 140, 45, 70, 70),
  ('SYN-019', 310, 150, 50, 85, 85),
  ('SYN-020', 330, 140, 55, 70, 70);


INSERT INTO hourly_input (scenario_id, hour_no, demand_kwh, solar_kwh, tariff_bdt_per_kwh) VALUES
  ('SYN-001', 0, 120, 0, 7),
  ('SYN-001', 1, 110, 0, 6),
  ('SYN-001', 2, 110, 0, 6),
  ('SYN-001', 3, 110, 0, 6),
  ('SYN-001', 4, 115, 0, 5),
  ('SYN-001', 5, 130, 0, 7),
  ('SYN-001', 6, 140, 0, 10),
  ('SYN-001', 7, 180, 5, 11),
  ('SYN-001', 8, 190, 20, 12),
  ('SYN-001', 9, 235, 30, 15),
  ('SYN-001', 10, 240, 45, 18),
  ('SYN-001', 11, 240, 50, 19),
  ('SYN-001', 12, 255, 55, 17),
  ('SYN-001', 13, 245, 55, 16),
  ('SYN-001', 14, 240, 40, 14),
  ('SYN-001', 15, 230, 25, 16),
  ('SYN-001', 16, 235, 15, 19),
  ('SYN-001', 17, 250, 5, 25),
  ('SYN-001', 18, 265, 0, 31),
  ('SYN-001', 19, 290, 0, 34),
  ('SYN-001', 20, 260, 0, 29),
  ('SYN-001', 21, 245, 0, 20),
  ('SYN-001', 22, 185, 0, 11),
  ('SYN-001', 23, 135, 0, 7),
  ('SYN-002', 0, 100, 0, 4),
  ('SYN-002', 1, 90, 0, 4),
  ('SYN-002', 2, 95, 0, 5),
  ('SYN-002', 3, 90, 0, 3),
  ('SYN-002', 4, 90, 0, 3),
  ('SYN-002', 5, 110, 0, 5),
  ('SYN-002', 6, 115, 5, 6),
  ('SYN-002', 7, 135, 20, 8),
  ('SYN-002', 8, 170, 45, 11),
  ('SYN-002', 9, 175, 85, 11),
  ('SYN-002', 10, 195, 135, 14),
  ('SYN-002', 11, 195, 170, 15),
  ('SYN-002', 12, 215, 180, 12),
  ('SYN-002', 13, 210, 150, 12),
  ('SYN-002', 14, 195, 135, 11),
  ('SYN-002', 15, 175, 90, 11),
  ('SYN-002', 16, 200, 45, 16),
  ('SYN-002', 17, 215, 10, 19),
  ('SYN-002', 18, 240, 0, 24),
  ('SYN-002', 19, 245, 0, 27),
  ('SYN-002', 20, 235, 0, 22),
  ('SYN-002', 21, 200, 0, 15),
  ('SYN-002', 22, 155, 0, 9),
  ('SYN-002', 23, 110, 0, 7),
  ('SYN-003', 0, 100, 0, 5),
  ('SYN-003', 1, 90, 0, 6),
  ('SYN-003', 2, 90, 0, 6),
  ('SYN-003', 3, 90, 0, 5),
  ('SYN-003', 4, 100, 0, 5),
  ('SYN-003', 5, 110, 0, 6),
  ('SYN-003', 6, 120, 10, 9),
  ('SYN-003', 7, 145, 25, 10),
  ('SYN-003', 8, 170, 75, 12),
  ('SYN-003', 9, 185, 115, 15),
  ('SYN-003', 10, 195, 170, 16),
  ('SYN-003', 11, 200, 235, 16),
  ('SYN-003', 12, 205, 235, 15),
  ('SYN-003', 13, 195, 240, 14),
  ('SYN-003', 14, 190, 205, 13),
  ('SYN-003', 15, 180, 125, 15),
  ('SYN-003', 16, 180, 65, 19),
  ('SYN-003', 17, 200, 15, 23),
  ('SYN-003', 18, 225, 0, 29),
  ('SYN-003', 19, 240, 0, 31),
  ('SYN-003', 20, 230, 0, 27),
  ('SYN-003', 21, 180, 0, 19),
  ('SYN-003', 22, 145, 0, 11),
  ('SYN-003', 23, 110, 0, 7),
  ('SYN-004', 0, 95, 0, 7),
  ('SYN-004', 1, 90, 0, 6),
  ('SYN-004', 2, 85, 0, 5),
  ('SYN-004', 3, 80, 0, 5),
  ('SYN-004', 4, 85, 0, 6),
  ('SYN-004', 5, 100, 0, 8),
  ('SYN-004', 6, 120, 5, 10),
  ('SYN-004', 7, 130, 30, 11),
  ('SYN-004', 8, 160, 70, 13),
  ('SYN-004', 9, 160, 115, 16),
  ('SYN-004', 10, 175, 175, 18),
  ('SYN-004', 11, 175, 225, 19),
  ('SYN-004', 12, 195, 230, 18),
  ('SYN-004', 13, 180, 230, 17),
  ('SYN-004', 14, 170, 185, 15),
  ('SYN-004', 15, 170, 130, 16),
  ('SYN-004', 16, 175, 60, 21),
  ('SYN-004', 17, 180, 15, 26),
  ('SYN-004', 18, 210, 0, 32),
  ('SYN-004', 19, 220, 0, 34),
  ('SYN-004', 20, 220, 0, 30),
  ('SYN-004', 21, 190, 0, 21),
  ('SYN-004', 22, 135, 0, 11),
  ('SYN-004', 23, 105, 0, 9),
  ('SYN-005', 0, 95, 0, 8),
  ('SYN-005', 1, 95, 0, 7),
  ('SYN-005', 2, 85, 0, 6),
  ('SYN-005', 3, 85, 0, 6),
  ('SYN-005', 4, 95, 0, 5),
  ('SYN-005', 5, 100, 0, 7),
  ('SYN-005', 6, 115, 5, 9),
  ('SYN-005', 7, 135, 30, 11),
  ('SYN-005', 8, 165, 80, 14),
  ('SYN-005', 9, 185, 130, 17),
  ('SYN-005', 10, 185, 210, 19),
  ('SYN-005', 11, 185, 235, 17),
  ('SYN-005', 12, 200, 270, 16),
  ('SYN-005', 13, 190, 250, 15),
  ('SYN-005', 14, 175, 210, 14),
  ('SYN-005', 15, 180, 130, 16),
  ('SYN-005', 16, 195, 60, 20),
  ('SYN-005', 17, 195, 15, 25),
  ('SYN-005', 18, 230, 0, 33),
  ('SYN-005', 19, 245, 0, 35),
  ('SYN-005', 20, 235, 0, 29),
  ('SYN-005', 21, 200, 0, 20),
  ('SYN-005', 22, 155, 0, 12),
  ('SYN-005', 23, 120, 0, 8),
  ('SYN-006', 0, 90, 0, 6),
  ('SYN-006', 1, 85, 0, 8),
  ('SYN-006', 2, 80, 0, 6),
  ('SYN-006', 3, 85, 0, 5),
  ('SYN-006', 4, 85, 0, 5),
  ('SYN-006', 5, 95, 0, 8),
  ('SYN-006', 6, 105, 5, 10),
  ('SYN-006', 7, 120, 15, 12),
  ('SYN-006', 8, 140, 45, 13),
  ('SYN-006', 9, 155, 75, 16),
  ('SYN-006', 10, 165, 100, 19),
  ('SYN-006', 11, 185, 135, 19),
  ('SYN-006', 12, 185, 160, 17),
  ('SYN-006', 13, 165, 130, 16),
  ('SYN-006', 14, 160, 115, 15),
  ('SYN-006', 15, 155, 70, 15),
  ('SYN-006', 16, 175, 35, 20),
  ('SYN-006', 17, 190, 10, 26),
  ('SYN-006', 18, 190, 0, 33),
  ('SYN-006', 19, 205, 0, 36),
  ('SYN-006', 20, 190, 0, 30),
  ('SYN-006', 21, 170, 0, 20),
  ('SYN-006', 22, 130, 0, 12),
  ('SYN-006', 23, 100, 0, 9),
  ('SYN-007', 0, 120, 0, 6),
  ('SYN-007', 1, 120, 0, 8),
  ('SYN-007', 2, 105, 0, 6),
  ('SYN-007', 3, 105, 0, 7),
  ('SYN-007', 4, 110, 0, 5),
  ('SYN-007', 5, 135, 0, 8),
  ('SYN-007', 6, 155, 5, 9),
  ('SYN-007', 7, 185, 30, 11),
  ('SYN-007', 8, 195, 75, 14),
  ('SYN-007', 9, 240, 135, 16),
  ('SYN-007', 10, 235, 190, 18),
  ('SYN-007', 11, 255, 240, 18),
  ('SYN-007', 12, 245, 290, 19),
  ('SYN-007', 13, 255, 250, 17),
  ('SYN-007', 14, 245, 230, 16),
  ('SYN-007', 15, 215, 145, 18),
  ('SYN-007', 16, 230, 65, 22),
  ('SYN-007', 17, 260, 15, 26),
  ('SYN-007', 18, 280, 0, 34),
  ('SYN-007', 19, 290, 0, 36),
  ('SYN-007', 20, 290, 0, 32),
  ('SYN-007', 21, 235, 0, 21),
  ('SYN-007', 22, 185, 0, 11),
  ('SYN-007', 23, 140, 0, 8),
  ('SYN-008', 0, 100, 0, 4),
  ('SYN-008', 1, 100, 0, 4),
  ('SYN-008', 2, 95, 0, 3),
  ('SYN-008', 3, 90, 0, 4),
  ('SYN-008', 4, 90, 0, 4),
  ('SYN-008', 5, 105, 0, 6),
  ('SYN-008', 6, 115, 5, 7),
  ('SYN-008', 7, 150, 15, 8),
  ('SYN-008', 8, 165, 35, 10),
  ('SYN-008', 9, 180, 60, 12),
  ('SYN-008', 10, 185, 90, 14),
  ('SYN-008', 11, 190, 115, 14),
  ('SYN-008', 12, 200, 125, 12),
  ('SYN-008', 13, 190, 125, 12),
  ('SYN-008', 14, 185, 95, 10),
  ('SYN-008', 15, 180, 60, 11),
  ('SYN-008', 16, 200, 30, 14),
  ('SYN-008', 17, 200, 5, 18),
  ('SYN-008', 18, 220, 0, 23),
  ('SYN-008', 19, 235, 0, 25),
  ('SYN-008', 20, 220, 0, 21),
  ('SYN-008', 21, 205, 0, 16),
  ('SYN-008', 22, 150, 0, 8),
  ('SYN-008', 23, 115, 0, 6),
  ('SYN-009', 0, 80, 0, 7),
  ('SYN-009', 1, 75, 0, 7),
  ('SYN-009', 2, 65, 0, 4),
  ('SYN-009', 3, 65, 0, 6),
  ('SYN-009', 4, 70, 0, 6),
  ('SYN-009', 5, 80, 0, 7),
  ('SYN-009', 6, 95, 0, 8),
  ('SYN-009', 7, 105, 10, 10),
  ('SYN-009', 8, 130, 25, 12),
  ('SYN-009', 9, 140, 45, 16),
  ('SYN-009', 10, 145, 60, 18),
  ('SYN-009', 11, 150, 75, 16),
  ('SYN-009', 12, 150, 95, 16),
  ('SYN-009', 13, 155, 80, 15),
  ('SYN-009', 14, 150, 70, 13),
  ('SYN-009', 15, 135, 45, 16),
  ('SYN-009', 16, 145, 20, 19),
  ('SYN-009', 17, 155, 5, 24),
  ('SYN-009', 18, 180, 0, 31),
  ('SYN-009', 19, 180, 0, 33),
  ('SYN-009', 20, 180, 0, 29),
  ('SYN-009', 21, 145, 0, 20),
  ('SYN-009', 22, 110, 0, 10),
  ('SYN-009', 23, 85, 0, 8),
  ('SYN-010', 0, 105, 0, 6),
  ('SYN-010', 1, 110, 0, 7),
  ('SYN-010', 2, 105, 0, 5),
  ('SYN-010', 3, 95, 0, 5),
  ('SYN-010', 4, 110, 0, 5),
  ('SYN-010', 5, 120, 0, 7),
  ('SYN-010', 6, 135, 5, 9),
  ('SYN-010', 7, 155, 20, 10),
  ('SYN-010', 8, 190, 45, 12),
  ('SYN-010', 9, 200, 95, 15),
  ('SYN-010', 10, 220, 140, 17),
  ('SYN-010', 11, 230, 165, 16),
  ('SYN-010', 12, 230, 185, 15),
  ('SYN-010', 13, 210, 155, 14),
  ('SYN-010', 14, 210, 125, 12),
  ('SYN-010', 15, 210, 95, 14),
  ('SYN-010', 16, 215, 45, 19),
  ('SYN-010', 17, 240, 10, 22),
  ('SYN-010', 18, 245, 0, 28),
  ('SYN-010', 19, 280, 0, 30),
  ('SYN-010', 20, 245, 0, 26),
  ('SYN-010', 21, 230, 0, 19),
  ('SYN-010', 22, 175, 0, 11),
  ('SYN-010', 23, 135, 0, 7),
  ('SYN-011', 0, 90, 0, 6),
  ('SYN-011', 1, 80, 0, 6),
  ('SYN-011', 2, 80, 0, 5),
  ('SYN-011', 3, 80, 0, 5),
  ('SYN-011', 4, 85, 0, 5),
  ('SYN-011', 5, 95, 0, 6),
  ('SYN-011', 6, 110, 5, 8),
  ('SYN-011', 7, 125, 20, 11),
  ('SYN-011', 8, 145, 60, 12),
  ('SYN-011', 9, 165, 95, 15),
  ('SYN-011', 10, 175, 145, 16),
  ('SYN-011', 11, 180, 175, 16),
  ('SYN-011', 12, 175, 195, 15),
  ('SYN-011', 13, 185, 195, 14),
  ('SYN-011', 14, 175, 175, 14),
  ('SYN-011', 15, 165, 105, 14),
  ('SYN-011', 16, 175, 45, 18),
  ('SYN-011', 17, 185, 10, 23),
  ('SYN-011', 18, 195, 0, 29),
  ('SYN-011', 19, 220, 0, 31),
  ('SYN-011', 20, 195, 0, 28),
  ('SYN-011', 21, 185, 0, 18),
  ('SYN-011', 22, 130, 0, 11),
  ('SYN-011', 23, 110, 0, 8),
  ('SYN-012', 0, 85, 0, 8),
  ('SYN-012', 1, 85, 0, 6),
  ('SYN-012', 2, 80, 0, 6),
  ('SYN-012', 3, 75, 0, 6),
  ('SYN-012', 4, 80, 0, 7),
  ('SYN-012', 5, 90, 0, 8),
  ('SYN-012', 6, 100, 5, 9),
  ('SYN-012', 7, 130, 20, 12),
  ('SYN-012', 8, 140, 45, 14),
  ('SYN-012', 9, 160, 90, 16),
  ('SYN-012', 10, 175, 115, 19),
  ('SYN-012', 11, 180, 165, 19),
  ('SYN-012', 12, 175, 165, 17),
  ('SYN-012', 13, 170, 175, 15),
  ('SYN-012', 14, 170, 125, 14),
  ('SYN-012', 15, 170, 80, 16),
  ('SYN-012', 16, 165, 45, 20),
  ('SYN-012', 17, 185, 10, 25),
  ('SYN-012', 18, 195, 0, 32),
  ('SYN-012', 19, 200, 0, 34),
  ('SYN-012', 20, 190, 0, 31),
  ('SYN-012', 21, 160, 0, 20),
  ('SYN-012', 22, 135, 0, 11),
  ('SYN-012', 23, 100, 0, 8),
  ('SYN-013', 0, 130, 0, 5),
  ('SYN-013', 1, 120, 0, 5),
  ('SYN-013', 2, 120, 0, 4),
  ('SYN-013', 3, 110, 0, 5),
  ('SYN-013', 4, 125, 0, 4),
  ('SYN-013', 5, 125, 0, 6),
  ('SYN-013', 6, 155, 5, 7),
  ('SYN-013', 7, 190, 30, 9),
  ('SYN-013', 8, 215, 70, 10),
  ('SYN-013', 9, 225, 120, 12),
  ('SYN-013', 10, 240, 170, 14),
  ('SYN-013', 11, 265, 210, 15),
  ('SYN-013', 12, 270, 225, 13),
  ('SYN-013', 13, 255, 235, 13),
  ('SYN-013', 14, 240, 205, 12),
  ('SYN-013', 15, 240, 120, 13),
  ('SYN-013', 16, 245, 65, 16),
  ('SYN-013', 17, 270, 15, 19),
  ('SYN-013', 18, 280, 0, 24),
  ('SYN-013', 19, 295, 0, 27),
  ('SYN-013', 20, 280, 0, 23),
  ('SYN-013', 21, 240, 0, 16),
  ('SYN-013', 22, 190, 0, 10),
  ('SYN-013', 23, 150, 0, 7),
  ('SYN-014', 0, 100, 0, 8),
  ('SYN-014', 1, 95, 0, 6),
  ('SYN-014', 2, 85, 0, 5),
  ('SYN-014', 3, 90, 0, 7),
  ('SYN-014', 4, 95, 0, 6),
  ('SYN-014', 5, 100, 0, 7),
  ('SYN-014', 6, 130, 5, 9),
  ('SYN-014', 7, 150, 20, 12),
  ('SYN-014', 8, 170, 60, 15),
  ('SYN-014', 9, 180, 100, 16),
  ('SYN-014', 10, 205, 135, 19),
  ('SYN-014', 11, 195, 170, 17),
  ('SYN-014', 12, 200, 205, 18),
  ('SYN-014', 13, 205, 175, 16),
  ('SYN-014', 14, 185, 145, 14),
  ('SYN-014', 15, 195, 110, 16),
  ('SYN-014', 16, 180, 55, 20),
  ('SYN-014', 17, 200, 10, 25),
  ('SYN-014', 18, 230, 0, 31),
  ('SYN-014', 19, 235, 0, 34),
  ('SYN-014', 20, 225, 0, 30),
  ('SYN-014', 21, 185, 0, 20),
  ('SYN-014', 22, 160, 0, 11),
  ('SYN-014', 23, 120, 0, 8),
  ('SYN-015', 0, 70, 0, 7),
  ('SYN-015', 1, 65, 0, 8),
  ('SYN-015', 2, 65, 0, 6),
  ('SYN-015', 3, 65, 0, 5),
  ('SYN-015', 4, 65, 0, 6),
  ('SYN-015', 5, 80, 0, 7),
  ('SYN-015', 6, 90, 5, 10),
  ('SYN-015', 7, 105, 25, 13),
  ('SYN-015', 8, 120, 60, 15),
  ('SYN-015', 9, 135, 105, 18),
  ('SYN-015', 10, 140, 145, 20),
  ('SYN-015', 11, 145, 170, 20),
  ('SYN-015', 12, 145, 235, 19),
  ('SYN-015', 13, 145, 220, 17),
  ('SYN-015', 14, 135, 150, 16),
  ('SYN-015', 15, 135, 105, 17),
  ('SYN-015', 16, 130, 50, 21),
  ('SYN-015', 17, 140, 10, 27),
  ('SYN-015', 18, 170, 0, 35),
  ('SYN-015', 19, 165, 0, 37),
  ('SYN-015', 20, 155, 0, 32),
  ('SYN-015', 21, 135, 0, 23),
  ('SYN-015', 22, 105, 0, 12),
  ('SYN-015', 23, 80, 0, 8),
  ('SYN-016', 0, 85, 0, 8),
  ('SYN-016', 1, 90, 0, 7),
  ('SYN-016', 2, 75, 0, 6),
  ('SYN-016', 3, 80, 0, 6),
  ('SYN-016', 4, 85, 0, 6),
  ('SYN-016', 5, 95, 0, 6),
  ('SYN-016', 6, 110, 5, 10),
  ('SYN-016', 7, 125, 25, 12),
  ('SYN-016', 8, 150, 60, 14),
  ('SYN-016', 9, 155, 115, 16),
  ('SYN-016', 10, 170, 150, 19),
  ('SYN-016', 11, 175, 185, 19),
  ('SYN-016', 12, 180, 235, 17),
  ('SYN-016', 13, 185, 210, 16),
  ('SYN-016', 14, 165, 165, 15),
  ('SYN-016', 15, 160, 105, 15),
  ('SYN-016', 16, 165, 55, 22),
  ('SYN-016', 17, 180, 10, 26),
  ('SYN-016', 18, 190, 0, 34),
  ('SYN-016', 19, 210, 0, 35),
  ('SYN-016', 20, 195, 0, 30),
  ('SYN-016', 21, 170, 0, 21),
  ('SYN-016', 22, 130, 0, 12),
  ('SYN-016', 23, 105, 0, 9),
  ('SYN-017', 0, 95, 0, 5),
  ('SYN-017', 1, 95, 0, 4),
  ('SYN-017', 2, 90, 0, 4),
  ('SYN-017', 3, 90, 0, 4),
  ('SYN-017', 4, 95, 0, 4),
  ('SYN-017', 5, 105, 0, 5),
  ('SYN-017', 6, 120, 5, 7),
  ('SYN-017', 7, 140, 20, 10),
  ('SYN-017', 8, 160, 50, 9),
  ('SYN-017', 9, 175, 85, 11),
  ('SYN-017', 10, 190, 130, 13),
  ('SYN-017', 11, 195, 155, 13),
  ('SYN-017', 12, 210, 175, 13),
  ('SYN-017', 13, 195, 165, 12),
  ('SYN-017', 14, 175, 145, 11),
  ('SYN-017', 15, 180, 80, 12),
  ('SYN-017', 16, 185, 40, 15),
  ('SYN-017', 17, 200, 10, 19),
  ('SYN-017', 18, 230, 0, 24),
  ('SYN-017', 19, 225, 0, 25),
  ('SYN-017', 20, 215, 0, 21),
  ('SYN-017', 21, 180, 0, 15),
  ('SYN-017', 22, 140, 0, 8),
  ('SYN-017', 23, 115, 0, 5),
  ('SYN-018', 0, 95, 0, 6),
  ('SYN-018', 1, 85, 0, 5),
  ('SYN-018', 2, 80, 0, 4),
  ('SYN-018', 3, 85, 0, 4),
  ('SYN-018', 4, 85, 0, 5),
  ('SYN-018', 5, 100, 0, 5),
  ('SYN-018', 6, 105, 5, 7),
  ('SYN-018', 7, 135, 25, 10),
  ('SYN-018', 8, 160, 75, 11),
  ('SYN-018', 9, 175, 130, 14),
  ('SYN-018', 10, 180, 190, 15),
  ('SYN-018', 11, 175, 200, 16),
  ('SYN-018', 12, 185, 255, 15),
  ('SYN-018', 13, 185, 230, 14),
  ('SYN-018', 14, 180, 195, 13),
  ('SYN-018', 15, 175, 110, 15),
  ('SYN-018', 16, 175, 65, 18),
  ('SYN-018', 17, 185, 15, 22),
  ('SYN-018', 18, 220, 0, 27),
  ('SYN-018', 19, 210, 0, 28),
  ('SYN-018', 20, 195, 0, 26),
  ('SYN-018', 21, 180, 0, 18),
  ('SYN-018', 22, 135, 0, 9),
  ('SYN-018', 23, 105, 0, 7),
  ('SYN-019', 0, 65, 0, 8),
  ('SYN-019', 1, 65, 0, 8),
  ('SYN-019', 2, 55, 0, 7),
  ('SYN-019', 3, 55, 0, 7),
  ('SYN-019', 4, 60, 0, 6),
  ('SYN-019', 5, 65, 0, 9),
  ('SYN-019', 6, 75, 5, 11),
  ('SYN-019', 7, 95, 20, 13),
  ('SYN-019', 8, 110, 55, 16),
  ('SYN-019', 9, 115, 110, 18),
  ('SYN-019', 10, 125, 150, 22),
  ('SYN-019', 11, 135, 190, 22),
  ('SYN-019', 12, 135, 190, 20),
  ('SYN-019', 13, 130, 205, 18),
  ('SYN-019', 14, 130, 150, 18),
  ('SYN-019', 15, 120, 100, 20),
  ('SYN-019', 16, 125, 50, 25),
  ('SYN-019', 17, 130, 10, 29),
  ('SYN-019', 18, 150, 0, 38),
  ('SYN-019', 19, 155, 0, 41),
  ('SYN-019', 20, 150, 0, 35),
  ('SYN-019', 21, 125, 0, 25),
  ('SYN-019', 22, 105, 0, 14),
  ('SYN-019', 23, 75, 0, 10),
  ('SYN-020', 0, 70, 0, 7),
  ('SYN-020', 1, 65, 0, 6),
  ('SYN-020', 2, 60, 0, 5),
  ('SYN-020', 3, 60, 0, 5),
  ('SYN-020', 4, 65, 0, 5),
  ('SYN-020', 5, 75, 0, 6),
  ('SYN-020', 6, 80, 5, 8),
  ('SYN-020', 7, 105, 10, 11),
  ('SYN-020', 8, 115, 25, 15),
  ('SYN-020', 9, 130, 40, 16),
  ('SYN-020', 10, 130, 65, 17),
  ('SYN-020', 11, 135, 80, 18),
  ('SYN-020', 12, 150, 80, 17),
  ('SYN-020', 13, 145, 90, 17),
  ('SYN-020', 14, 135, 75, 15),
  ('SYN-020', 15, 125, 45, 16),
  ('SYN-020', 16, 135, 20, 20),
  ('SYN-020', 17, 140, 5, 25),
  ('SYN-020', 18, 155, 0, 32),
  ('SYN-020', 19, 180, 0, 34),
  ('SYN-020', 20, 170, 0, 29),
  ('SYN-020', 21, 145, 0, 21),
  ('SYN-020', 22, 105, 0, 11),
  ('SYN-020', 23, 80, 0, 7);


INSERT INTO operator_note (note_id, scenario_id, note_index, note_text) VALUES
  (101, 'SYN-001', 0, 'Expect a 75% reduction in solar output from 3 PM to 4 PM.'),
  (102, 'SYN-002', 0, 'Cloud cover is expected between 1 AM and 4 AM; usable solar should be treated as roughly 20% of normal.'),
  (103, 'SYN-002', 1, 'Keep at least 30% of the battery capacity stored from 2 AM until 6 AM for emergency operations.'),
  (104, 'SYN-003', 0, 'The transformer limit is 65 kWh of grid import from 1 PM until 4 PM.'),
  (105, 'SYN-003', 1, 'Keep at least 45 kWh in the battery from 5 PM until 9 PM for emergency services.'),
  (106, 'SYN-004', 0, 'Rooftop solar will produce only about 60% of forecast from 3 AM until 4 AM because of panel maintenance.'),
  (107, 'SYN-005', 0, 'Do not charge the battery between 1 AM and 4 AM.'),
  (108, 'SYN-005', 1, 'Expect a 75% reduction in solar output from 10 AM to 1 PM.'),
  (109, 'SYN-005', 2, 'The transformer limit is 215 kWh of grid import from 9 PM until 11 PM.'),
  (110, 'SYN-006', 0, 'The admission office extended the form submission deadline.'),
  (111, 'SYN-006', 1, 'The transformer limit is 115 kWh of grid import from 3 AM until 7 AM.'),
  (112, 'SYN-007', 0, 'Keep at least 30% of the battery capacity stored from 10 AM until 2 PM for emergency operations.'),
  (113, 'SYN-008', 0, 'Expect a 60% reduction in solar output from 12 AM to 2 AM.'),
  (114, 'SYN-009', 0, 'For relay testing, the battery must not discharge from 3 PM until 4 PM.'),
  (115, 'SYN-009', 1, 'The battery charger is isolated for maintenance from 2 AM until 5 AM.'),
  (116, 'SYN-009', 2, 'The admission office extended the form submission deadline.'),
  (117, 'SYN-010', 0, 'Keep at least 100 kWh in the battery from 7 PM until 8 PM for emergency services.'),
  (118, 'SYN-010', 1, 'Battery discharge is disabled from 10 PM to 11 PM during protection tests.'),
  (119, 'SYN-010', 2, 'Rooftop solar will produce only about 20% of forecast from 4 PM until 5 PM because of panel maintenance.'),
  (120, 'SYN-011', 0, 'Grid import must not exceed 45 kWh in any hour from 10 AM until 2 PM (temporary feeder limit).'),
  (121, 'SYN-012', 0, 'Rooftop solar will produce only about 30% of forecast from 12 PM until 3 PM because of panel maintenance.'),
  (122, 'SYN-012', 1, 'Keep at least 75 kWh in the battery from 5 AM until 9 AM for emergency services.'),
  (123, 'SYN-012', 2, 'The sports office published the new tournament fixtures.'),
  (124, 'SYN-013', 0, 'The cafeteria menu changes tomorrow.'),
  (125, 'SYN-013', 1, 'Cloud cover is expected between 7 AM and 9 AM; usable solar should be treated as roughly 40% of normal.'),
  (126, 'SYN-014', 0, 'Grid import must not exceed 135 kWh in any hour from 7 AM until 10 AM (temporary feeder limit).'),
  (127, 'SYN-014', 1, 'Keep at least 40% of the battery capacity stored from 10 PM until 11 PM for emergency operations.'),
  (128, 'SYN-015', 0, 'The admission office extended the form submission deadline.'),
  (129, 'SYN-015', 1, 'The battery charger is isolated for maintenance from 1 AM until 3 AM.'),
  (130, 'SYN-016', 0, 'The battery charger is isolated for maintenance from 10 AM until 12 PM.'),
  (131, 'SYN-017', 0, 'Grid import must not exceed 165 kWh in any hour from 3 PM until 5 PM (temporary feeder limit).'),
  (132, 'SYN-017', 1, 'For relay testing, the battery must not discharge from 5 PM until 8 PM.'),
  (133, 'SYN-018', 0, 'The battery charger is isolated for maintenance from 2 AM until 6 AM.'),
  (134, 'SYN-018', 1, 'Battery discharge is disabled from 4 PM to 5 PM during protection tests.'),
  (135, 'SYN-019', 0, 'Keep at least 40% of the battery capacity stored from 8 PM until 11 PM for emergency operations.'),
  (136, 'SYN-019', 1, 'Cloud cover is expected between 8 AM and 9 AM; usable solar should be treated as roughly 25% of normal.'),
  (137, 'SYN-020', 0, 'Keep at least 30% of the battery capacity stored from 7 AM until 11 AM for emergency operations.'),
  (138, 'SYN-020', 1, 'Battery discharge is disabled from 2 AM to 6 AM during protection tests.');


INSERT INTO directive (directive_id, note_id, type_code, applies, factor, minimum_energy_kwh, max_grid_kwh, explanation) VALUES
  (101, 101, 'solar_reduction', 1, 0.25, NULL, NULL, 'Solar is reduced to 25% of forecast in the stated window.'),
  (102, 102, 'solar_reduction', 1, 0.2, NULL, NULL, 'Solar is reduced to 20% of forecast in the stated window.'),
  (103, 103, 'minimum_battery_reserve', 1, NULL, 111, NULL, 'Battery reserve of 111 kWh is required in the stated window.'),
  (104, 104, 'max_grid_window', 1, NULL, NULL, 65, 'Grid import is capped at 65 kWh per hour in the stated window.'),
  (105, 105, 'minimum_battery_reserve', 1, NULL, 45, NULL, 'Battery reserve of 45 kWh is required in the stated window.'),
  (106, 106, 'solar_reduction', 1, 0.6, NULL, NULL, 'Solar is reduced to 60% of forecast in the stated window.'),
  (107, 107, 'no_charge_window', 1, NULL, NULL, NULL, 'Battery charging is unavailable in the stated window.'),
  (108, 108, 'solar_reduction', 1, 0.25, NULL, NULL, 'Solar is reduced to 25% of forecast in the stated window.'),
  (109, 109, 'max_grid_window', 1, NULL, NULL, 215, 'Grid import is capped at 215 kWh per hour in the stated window.'),
  (110, 110, 'no_op', 0, NULL, NULL, NULL, 'This note does not affect today''s 24-hour energy schedule.'),
  (111, 111, 'max_grid_window', 1, NULL, NULL, 115, 'Grid import is capped at 115 kWh per hour in the stated window.'),
  (112, 112, 'minimum_battery_reserve', 1, NULL, 114, NULL, 'Battery reserve of 114 kWh is required in the stated window.'),
  (113, 113, 'solar_reduction', 1, 0.4, NULL, NULL, 'Solar is reduced to 40% of forecast in the stated window.'),
  (114, 114, 'no_discharge_window', 1, NULL, NULL, NULL, 'Battery discharging is unavailable in the stated window.'),
  (115, 115, 'no_charge_window', 1, NULL, NULL, NULL, 'Battery charging is unavailable in the stated window.'),
  (116, 116, 'no_op', 0, NULL, NULL, NULL, 'This note does not affect today''s 24-hour energy schedule.'),
  (117, 117, 'minimum_battery_reserve', 1, NULL, 100, NULL, 'Battery reserve of 100 kWh is required in the stated window.'),
  (118, 118, 'no_discharge_window', 1, NULL, NULL, NULL, 'Battery discharging is unavailable in the stated window.'),
  (119, 119, 'solar_reduction', 1, 0.2, NULL, NULL, 'Solar is reduced to 20% of forecast in the stated window.'),
  (120, 120, 'max_grid_window', 1, NULL, NULL, 45, 'Grid import is capped at 45 kWh per hour in the stated window.'),
  (121, 121, 'solar_reduction', 1, 0.3, NULL, NULL, 'Solar is reduced to 30% of forecast in the stated window.'),
  (122, 122, 'minimum_battery_reserve', 1, NULL, 75, NULL, 'Battery reserve of 75 kWh is required in the stated window.'),
  (123, 123, 'no_op', 0, NULL, NULL, NULL, 'This note does not affect today''s 24-hour energy schedule.'),
  (124, 124, 'no_op', 0, NULL, NULL, NULL, 'This note does not affect today''s 24-hour energy schedule.'),
  (125, 125, 'solar_reduction', 1, 0.4, NULL, NULL, 'Solar is reduced to 40% of forecast in the stated window.'),
  (126, 126, 'max_grid_window', 1, NULL, NULL, 135, 'Grid import is capped at 135 kWh per hour in the stated window.'),
  (127, 127, 'minimum_battery_reserve', 1, NULL, 92, NULL, 'Battery reserve of 92 kWh is required in the stated window.'),
  (128, 128, 'no_op', 0, NULL, NULL, NULL, 'This note does not affect today''s 24-hour energy schedule.'),
  (129, 129, 'no_charge_window', 1, NULL, NULL, NULL, 'Battery charging is unavailable in the stated window.'),
  (130, 130, 'no_charge_window', 1, NULL, NULL, NULL, 'Battery charging is unavailable in the stated window.'),
  (131, 131, 'max_grid_window', 1, NULL, NULL, 165, 'Grid import is capped at 165 kWh per hour in the stated window.'),
  (132, 132, 'no_discharge_window', 1, NULL, NULL, NULL, 'Battery discharging is unavailable in the stated window.'),
  (133, 133, 'no_charge_window', 1, NULL, NULL, NULL, 'Battery charging is unavailable in the stated window.'),
  (134, 134, 'no_discharge_window', 1, NULL, NULL, NULL, 'Battery discharging is unavailable in the stated window.'),
  (135, 135, 'minimum_battery_reserve', 1, NULL, 124, NULL, 'Battery reserve of 124 kWh is required in the stated window.'),
  (136, 136, 'solar_reduction', 1, 0.25, NULL, NULL, 'Solar is reduced to 25% of forecast in the stated window.'),
  (137, 137, 'minimum_battery_reserve', 1, NULL, 99, NULL, 'Battery reserve of 99 kWh is required in the stated window.'),
  (138, 138, 'no_discharge_window', 1, NULL, NULL, NULL, 'Battery discharging is unavailable in the stated window.');


INSERT INTO directive_hour (directive_id, hour_no) VALUES
  (101, 15),
  (102, 1),
  (102, 2),
  (102, 3),
  (103, 2),
  (103, 3),
  (103, 4),
  (103, 5),
  (104, 13),
  (104, 14),
  (104, 15),
  (105, 17),
  (105, 18),
  (105, 19),
  (105, 20),
  (106, 3),
  (107, 1),
  (107, 2),
  (107, 3),
  (108, 10),
  (108, 11),
  (108, 12),
  (109, 21),
  (109, 22),
  (111, 3),
  (111, 4),
  (111, 5),
  (111, 6),
  (112, 10),
  (112, 11),
  (112, 12),
  (112, 13),
  (113, 0),
  (113, 1),
  (114, 15),
  (115, 2),
  (115, 3),
  (115, 4),
  (117, 19),
  (118, 22),
  (119, 16),
  (120, 10),
  (120, 11),
  (120, 12),
  (120, 13),
  (121, 12),
  (121, 13),
  (121, 14),
  (122, 5),
  (122, 6),
  (122, 7),
  (122, 8),
  (125, 7),
  (125, 8),
  (126, 7),
  (126, 8),
  (126, 9),
  (127, 22),
  (129, 1),
  (129, 2),
  (130, 10),
  (130, 11),
  (131, 15),
  (131, 16),
  (132, 17),
  (132, 18),
  (132, 19),
  (133, 2),
  (133, 3),
  (133, 4),
  (133, 5),
  (134, 16),
  (135, 20),
  (135, 21),
  (135, 22),
  (136, 8),
  (137, 7),
  (137, 8),
  (137, 9),
  (137, 10),
  (138, 2),
  (138, 3),
  (138, 4),
  (138, 5);


INSERT INTO plan (plan_id, scenario_id, plan_name, plan_summary) VALUES
  (101, 'SYN-001', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 270 kWh of battery energy from cheap to expensive tariff hours.'),
  (102, 'SYN-002', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 275 kWh of battery energy from cheap to expensive tariff hours.'),
  (103, 'SYN-003', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 135 kWh of battery energy from cheap to expensive tariff hours.'),
  (104, 'SYN-004', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 210 kWh of battery energy from cheap to expensive tariff hours.'),
  (105, 'SYN-005', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 205 kWh of battery energy from cheap to expensive tariff hours.'),
  (106, 'SYN-006', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 270 kWh of battery energy from cheap to expensive tariff hours.'),
  (107, 'SYN-007', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 300 kWh of battery energy from cheap to expensive tariff hours.'),
  (108, 'SYN-008', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 185 kWh of battery energy from cheap to expensive tariff hours.'),
  (109, 'SYN-009', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 240 kWh of battery energy from cheap to expensive tariff hours.'),
  (110, 'SYN-010', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 210 kWh of battery energy from cheap to expensive tariff hours.'),
  (111, 'SYN-011', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 255 kWh of battery energy from cheap to expensive tariff hours.'),
  (112, 'SYN-012', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 225 kWh of battery energy from cheap to expensive tariff hours.'),
  (113, 'SYN-013', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 335 kWh of battery energy from cheap to expensive tariff hours.'),
  (114, 'SYN-014', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 195 kWh of battery energy from cheap to expensive tariff hours.'),
  (115, 'SYN-015', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 180 kWh of battery energy from cheap to expensive tariff hours.'),
  (116, 'SYN-016', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 240 kWh of battery energy from cheap to expensive tariff hours.'),
  (117, 'SYN-017', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 170 kWh of battery energy from cheap to expensive tariff hours.'),
  (118, 'SYN-018', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 280 kWh of battery energy from cheap to expensive tariff hours.'),
  (119, 'SYN-019', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 170 kWh of battery energy from cheap to expensive tariff hours.'),
  (120, 'SYN-020', 'tariff_shift_heuristic', 'Heuristic (not optimal): shifts about 260 kWh of battery energy from cheap to expensive tariff hours.');


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (101, 0, 120, 0, 'idle', 0, 205),
  (101, 1, 110, 0, 'idle', 0, 205),
  (101, 2, 110, 0, 'idle', 0, 205),
  (101, 3, 160, 0, 'charge', 50, 255),
  (101, 4, 190, 0, 'charge', 75, 330),
  (101, 5, 130, 0, 'idle', 0, 330),
  (101, 6, 140, 0, 'idle', 0, 330),
  (101, 7, 175, 5, 'idle', 0, 330),
  (101, 8, 170, 20, 'idle', 0, 330),
  (101, 9, 205, 30, 'idle', 0, 330),
  (101, 10, 195, 45, 'idle', 0, 330),
  (101, 11, 190, 50, 'idle', 0, 330),
  (101, 12, 200, 55, 'idle', 0, 330),
  (101, 13, 190, 55, 'idle', 0, 330),
  (101, 14, 200, 40, 'idle', 0, 330),
  (101, 15, 223.75, 6.25, 'idle', 0, 330),
  (101, 16, 220, 15, 'idle', 0, 330),
  (101, 17, 200, 5, 'discharge', 45, 285),
  (101, 18, 190, 0, 'discharge', 75, 210),
  (101, 19, 215, 0, 'discharge', 75, 135),
  (101, 20, 185, 0, 'discharge', 75, 60),
  (101, 21, 245, 0, 'idle', 0, 60),
  (101, 22, 255, 0, 'charge', 70, 130),
  (101, 23, 210, 0, 'charge', 75, 205);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (102, 0, 100, 0, 'idle', 0, 175),
  (102, 1, 110, 0, 'charge', 20, 195),
  (102, 2, 95, 0, 'idle', 0, 195),
  (102, 3, 175, 0, 'charge', 85, 280),
  (102, 4, 175, 0, 'charge', 85, 365),
  (102, 5, 110, 0, 'idle', 0, 365),
  (102, 6, 110, 5, 'idle', 0, 365),
  (102, 7, 115, 20, 'idle', 0, 365),
  (102, 8, 125, 45, 'idle', 0, 365),
  (102, 9, 90, 85, 'idle', 0, 365),
  (102, 10, 60, 135, 'idle', 0, 365),
  (102, 11, 25, 170, 'idle', 0, 365),
  (102, 12, 35, 180, 'idle', 0, 365),
  (102, 13, 60, 150, 'idle', 0, 365),
  (102, 14, 60, 135, 'idle', 0, 365),
  (102, 15, 85, 90, 'idle', 0, 365),
  (102, 16, 155, 45, 'idle', 0, 365),
  (102, 17, 185, 10, 'discharge', 20, 345),
  (102, 18, 155, 0, 'discharge', 85, 260),
  (102, 19, 160, 0, 'discharge', 85, 175),
  (102, 20, 150, 0, 'discharge', 85, 90),
  (102, 21, 200, 0, 'idle', 0, 90),
  (102, 22, 155, 0, 'idle', 0, 90),
  (102, 23, 195, 0, 'charge', 85, 175);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (103, 0, 125, 0, 'charge', 25, 90),
  (103, 1, 90, 0, 'idle', 0, 90),
  (103, 2, 90, 0, 'idle', 0, 90),
  (103, 3, 135, 0, 'charge', 45, 135),
  (103, 4, 145, 0, 'charge', 45, 180),
  (103, 5, 110, 0, 'idle', 0, 180),
  (103, 6, 110, 10, 'idle', 0, 180),
  (103, 7, 120, 25, 'idle', 0, 180),
  (103, 8, 95, 75, 'idle', 0, 180),
  (103, 9, 70, 115, 'idle', 0, 180),
  (103, 10, 25, 170, 'idle', 0, 180),
  (103, 11, 0, 200, 'idle', 0, 180),
  (103, 12, 0, 205, 'idle', 0, 180),
  (103, 13, 0, 195, 'idle', 0, 180),
  (103, 14, 0, 190, 'idle', 0, 180),
  (103, 15, 55, 125, 'idle', 0, 180),
  (103, 16, 115, 65, 'idle', 0, 180),
  (103, 17, 185, 15, 'idle', 0, 180),
  (103, 18, 180, 0, 'discharge', 45, 135),
  (103, 19, 195, 0, 'discharge', 45, 90),
  (103, 20, 185, 0, 'discharge', 45, 45),
  (103, 21, 180, 0, 'idle', 0, 45),
  (103, 22, 145, 0, 'idle', 0, 45),
  (103, 23, 130, 0, 'charge', 20, 65);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (104, 0, 95, 0, 'idle', 0, 100),
  (104, 1, 90, 0, 'idle', 0, 100),
  (104, 2, 145, 0, 'charge', 60, 160),
  (104, 3, 140, 0, 'charge', 60, 220),
  (104, 4, 115, 0, 'charge', 30, 250),
  (104, 5, 100, 0, 'idle', 0, 250),
  (104, 6, 115, 5, 'idle', 0, 250),
  (104, 7, 100, 30, 'idle', 0, 250),
  (104, 8, 90, 70, 'idle', 0, 250),
  (104, 9, 45, 115, 'idle', 0, 250),
  (104, 10, 0, 175, 'idle', 0, 250),
  (104, 11, 0, 175, 'idle', 0, 250),
  (104, 12, 0, 195, 'idle', 0, 250),
  (104, 13, 0, 180, 'idle', 0, 250),
  (104, 14, 0, 170, 'idle', 0, 250),
  (104, 15, 40, 130, 'idle', 0, 250),
  (104, 16, 115, 60, 'idle', 0, 250),
  (104, 17, 135, 15, 'discharge', 30, 220),
  (104, 18, 150, 0, 'discharge', 60, 160),
  (104, 19, 160, 0, 'discharge', 60, 100),
  (104, 20, 160, 0, 'discharge', 60, 40),
  (104, 21, 190, 0, 'idle', 0, 40),
  (104, 22, 135, 0, 'idle', 0, 40),
  (104, 23, 165, 0, 'charge', 60, 100);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (105, 0, 120, 0, 'charge', 25, 170),
  (105, 1, 95, 0, 'idle', 0, 170),
  (105, 2, 85, 0, 'idle', 0, 170),
  (105, 3, 85, 0, 'idle', 0, 170),
  (105, 4, 155, 0, 'charge', 60, 230),
  (105, 5, 160, 0, 'charge', 60, 290),
  (105, 6, 110, 5, 'idle', 0, 290),
  (105, 7, 105, 30, 'idle', 0, 290),
  (105, 8, 85, 80, 'idle', 0, 290),
  (105, 9, 55, 130, 'idle', 0, 290),
  (105, 10, 132.5, 52.5, 'idle', 0, 290),
  (105, 11, 126.25, 58.75, 'idle', 0, 290),
  (105, 12, 132.5, 67.5, 'idle', 0, 290),
  (105, 13, 0, 190, 'idle', 0, 290),
  (105, 14, 0, 175, 'idle', 0, 290),
  (105, 15, 50, 130, 'idle', 0, 290),
  (105, 16, 135, 60, 'idle', 0, 290),
  (105, 17, 155, 15, 'discharge', 25, 265),
  (105, 18, 170, 0, 'discharge', 60, 205),
  (105, 19, 185, 0, 'discharge', 60, 145),
  (105, 20, 175, 0, 'discharge', 60, 85),
  (105, 21, 200, 0, 'idle', 0, 85),
  (105, 22, 155, 0, 'idle', 0, 85),
  (105, 23, 180, 0, 'charge', 60, 145);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (106, 0, 130, 0, 'charge', 40, 170),
  (106, 1, 85, 0, 'idle', 0, 170),
  (106, 2, 170, 0, 'charge', 90, 260),
  (106, 3, 115, 0, 'charge', 30, 290),
  (106, 4, 115, 0, 'charge', 30, 320),
  (106, 5, 95, 0, 'idle', 0, 320),
  (106, 6, 100, 5, 'idle', 0, 320),
  (106, 7, 105, 15, 'idle', 0, 320),
  (106, 8, 95, 45, 'idle', 0, 320),
  (106, 9, 80, 75, 'idle', 0, 320),
  (106, 10, 65, 100, 'idle', 0, 320),
  (106, 11, 50, 135, 'idle', 0, 320),
  (106, 12, 25, 160, 'idle', 0, 320),
  (106, 13, 35, 130, 'idle', 0, 320),
  (106, 14, 45, 115, 'idle', 0, 320),
  (106, 15, 85, 70, 'idle', 0, 320),
  (106, 16, 140, 35, 'idle', 0, 320),
  (106, 17, 180, 10, 'idle', 0, 320),
  (106, 18, 100, 0, 'discharge', 90, 230),
  (106, 19, 115, 0, 'discharge', 90, 140),
  (106, 20, 100, 0, 'discharge', 90, 50),
  (106, 21, 170, 0, 'idle', 0, 50),
  (106, 22, 130, 0, 'idle', 0, 50),
  (106, 23, 180, 0, 'charge', 80, 130);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (107, 0, 180, 0, 'charge', 60, 220),
  (107, 1, 120, 0, 'idle', 0, 220),
  (107, 2, 185, 0, 'charge', 80, 300),
  (107, 3, 105, 0, 'idle', 0, 300),
  (107, 4, 190, 0, 'charge', 80, 380),
  (107, 5, 135, 0, 'idle', 0, 380),
  (107, 6, 150, 5, 'idle', 0, 380),
  (107, 7, 155, 30, 'idle', 0, 380),
  (107, 8, 120, 75, 'idle', 0, 380),
  (107, 9, 105, 135, 'idle', 0, 380),
  (107, 10, 45, 190, 'idle', 0, 380),
  (107, 11, 15, 240, 'idle', 0, 380),
  (107, 12, 0, 245, 'idle', 0, 380),
  (107, 13, 5, 250, 'idle', 0, 380),
  (107, 14, 15, 230, 'idle', 0, 380),
  (107, 15, 70, 145, 'idle', 0, 380),
  (107, 16, 165, 65, 'idle', 0, 380),
  (107, 17, 185, 15, 'discharge', 60, 320),
  (107, 18, 200, 0, 'discharge', 80, 240),
  (107, 19, 210, 0, 'discharge', 80, 160),
  (107, 20, 210, 0, 'discharge', 80, 80),
  (107, 21, 235, 0, 'idle', 0, 80),
  (107, 22, 185, 0, 'idle', 0, 80),
  (107, 23, 220, 0, 'charge', 80, 160);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (108, 0, 100, 0, 'idle', 0, 90),
  (108, 1, 100, 0, 'idle', 0, 90),
  (108, 2, 145, 0, 'charge', 50, 140),
  (108, 3, 130, 0, 'charge', 40, 180),
  (108, 4, 140, 0, 'charge', 50, 230),
  (108, 5, 105, 0, 'idle', 0, 230),
  (108, 6, 110, 5, 'idle', 0, 230),
  (108, 7, 135, 15, 'idle', 0, 230),
  (108, 8, 130, 35, 'idle', 0, 230),
  (108, 9, 120, 60, 'idle', 0, 230),
  (108, 10, 95, 90, 'idle', 0, 230),
  (108, 11, 75, 115, 'idle', 0, 230),
  (108, 12, 75, 125, 'idle', 0, 230),
  (108, 13, 65, 125, 'idle', 0, 230),
  (108, 14, 90, 95, 'idle', 0, 230),
  (108, 15, 120, 60, 'idle', 0, 230),
  (108, 16, 170, 30, 'idle', 0, 230),
  (108, 17, 160, 5, 'discharge', 35, 195),
  (108, 18, 170, 0, 'discharge', 50, 145),
  (108, 19, 185, 0, 'discharge', 50, 95),
  (108, 20, 170, 0, 'discharge', 50, 45),
  (108, 21, 205, 0, 'idle', 0, 45),
  (108, 22, 150, 0, 'idle', 0, 45),
  (108, 23, 160, 0, 'charge', 45, 90);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (109, 0, 80, 0, 'idle', 0, 195),
  (109, 1, 95, 0, 'charge', 20, 215),
  (109, 2, 65, 0, 'idle', 0, 215),
  (109, 3, 65, 0, 'idle', 0, 215),
  (109, 4, 70, 0, 'idle', 0, 215),
  (109, 5, 160, 0, 'charge', 80, 295),
  (109, 6, 95, 0, 'idle', 0, 295),
  (109, 7, 95, 10, 'idle', 0, 295),
  (109, 8, 105, 25, 'idle', 0, 295),
  (109, 9, 95, 45, 'idle', 0, 295),
  (109, 10, 85, 60, 'idle', 0, 295),
  (109, 11, 75, 75, 'idle', 0, 295),
  (109, 12, 55, 95, 'idle', 0, 295),
  (109, 13, 75, 80, 'idle', 0, 295),
  (109, 14, 80, 70, 'idle', 0, 295),
  (109, 15, 90, 45, 'idle', 0, 295),
  (109, 16, 125, 20, 'idle', 0, 295),
  (109, 17, 150, 5, 'idle', 0, 295),
  (109, 18, 100, 0, 'discharge', 80, 215),
  (109, 19, 100, 0, 'discharge', 80, 135),
  (109, 20, 100, 0, 'discharge', 80, 55),
  (109, 21, 145, 0, 'idle', 0, 55),
  (109, 22, 170, 0, 'charge', 60, 115),
  (109, 23, 165, 0, 'charge', 80, 195);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (110, 0, 105, 0, 'idle', 0, 150),
  (110, 1, 110, 0, 'idle', 0, 150),
  (110, 2, 105, 0, 'idle', 0, 150),
  (110, 3, 115, 0, 'charge', 20, 170),
  (110, 4, 180, 0, 'charge', 70, 240),
  (110, 5, 120, 0, 'idle', 0, 240),
  (110, 6, 130, 5, 'idle', 0, 240),
  (110, 7, 135, 20, 'idle', 0, 240),
  (110, 8, 145, 45, 'idle', 0, 240),
  (110, 9, 105, 95, 'idle', 0, 240),
  (110, 10, 80, 140, 'idle', 0, 240),
  (110, 11, 65, 165, 'idle', 0, 240),
  (110, 12, 45, 185, 'idle', 0, 240),
  (110, 13, 55, 155, 'idle', 0, 240),
  (110, 14, 85, 125, 'idle', 0, 240),
  (110, 15, 115, 95, 'idle', 0, 240),
  (110, 16, 206, 9, 'idle', 0, 240),
  (110, 17, 230, 10, 'idle', 0, 240),
  (110, 18, 175, 0, 'discharge', 70, 170),
  (110, 19, 210, 0, 'discharge', 70, 100),
  (110, 20, 175, 0, 'discharge', 70, 30),
  (110, 21, 230, 0, 'idle', 0, 30),
  (110, 22, 225, 0, 'charge', 50, 80),
  (110, 23, 205, 0, 'charge', 70, 150);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (111, 0, 90, 0, 'idle', 0, 235),
  (111, 1, 80, 0, 'idle', 0, 235),
  (111, 2, 80, 0, 'idle', 0, 235),
  (111, 3, 140, 0, 'charge', 60, 295),
  (111, 4, 170, 0, 'charge', 85, 380),
  (111, 5, 95, 0, 'idle', 0, 380),
  (111, 6, 105, 5, 'idle', 0, 380),
  (111, 7, 105, 20, 'idle', 0, 380),
  (111, 8, 85, 60, 'idle', 0, 380),
  (111, 9, 70, 95, 'idle', 0, 380),
  (111, 10, 30, 145, 'idle', 0, 380),
  (111, 11, 5, 175, 'idle', 0, 380),
  (111, 12, 0, 175, 'idle', 0, 380),
  (111, 13, 0, 185, 'idle', 0, 380),
  (111, 14, 0, 175, 'idle', 0, 380),
  (111, 15, 60, 105, 'idle', 0, 380),
  (111, 16, 130, 45, 'idle', 0, 380),
  (111, 17, 175, 10, 'idle', 0, 380),
  (111, 18, 110, 0, 'discharge', 85, 295),
  (111, 19, 135, 0, 'discharge', 85, 210),
  (111, 20, 110, 0, 'discharge', 85, 125),
  (111, 21, 185, 0, 'idle', 0, 125),
  (111, 22, 155, 0, 'charge', 25, 150),
  (111, 23, 195, 0, 'charge', 85, 235);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (112, 0, 85, 0, 'idle', 0, 150),
  (112, 1, 85, 0, 'idle', 0, 150),
  (112, 2, 135, 0, 'charge', 55, 205),
  (112, 3, 150, 0, 'charge', 75, 280),
  (112, 4, 80, 0, 'idle', 0, 280),
  (112, 5, 90, 0, 'idle', 0, 280),
  (112, 6, 95, 5, 'idle', 0, 280),
  (112, 7, 110, 20, 'idle', 0, 280),
  (112, 8, 95, 45, 'idle', 0, 280),
  (112, 9, 70, 90, 'idle', 0, 280),
  (112, 10, 60, 115, 'idle', 0, 280),
  (112, 11, 15, 165, 'idle', 0, 280),
  (112, 12, 125.5, 49.5, 'idle', 0, 280),
  (112, 13, 117.5, 52.5, 'idle', 0, 280),
  (112, 14, 132.5, 37.5, 'idle', 0, 280),
  (112, 15, 90, 80, 'idle', 0, 280),
  (112, 16, 120, 45, 'idle', 0, 280),
  (112, 17, 175, 10, 'idle', 0, 280),
  (112, 18, 120, 0, 'discharge', 75, 205),
  (112, 19, 125, 0, 'discharge', 75, 130),
  (112, 20, 115, 0, 'discharge', 75, 55),
  (112, 21, 160, 0, 'idle', 0, 55),
  (112, 22, 155, 0, 'charge', 20, 75),
  (112, 23, 175, 0, 'charge', 75, 150);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (113, 0, 130, 0, 'idle', 0, 155),
  (113, 1, 120, 0, 'idle', 0, 155),
  (113, 2, 235, 0, 'charge', 115, 270),
  (113, 3, 125, 0, 'charge', 15, 285),
  (113, 4, 240, 0, 'charge', 115, 400),
  (113, 5, 125, 0, 'idle', 0, 400),
  (113, 6, 150, 5, 'idle', 0, 400),
  (113, 7, 178, 12, 'idle', 0, 400),
  (113, 8, 187, 28, 'idle', 0, 400),
  (113, 9, 105, 120, 'idle', 0, 400),
  (113, 10, 70, 170, 'idle', 0, 400),
  (113, 11, 55, 210, 'idle', 0, 400),
  (113, 12, 45, 225, 'idle', 0, 400),
  (113, 13, 20, 235, 'idle', 0, 400),
  (113, 14, 35, 205, 'idle', 0, 400),
  (113, 15, 120, 120, 'idle', 0, 400),
  (113, 16, 180, 65, 'idle', 0, 400),
  (113, 17, 255, 15, 'idle', 0, 400),
  (113, 18, 165, 0, 'discharge', 115, 285),
  (113, 19, 180, 0, 'discharge', 115, 170),
  (113, 20, 175, 0, 'discharge', 105, 65),
  (113, 21, 240, 0, 'idle', 0, 65),
  (113, 22, 190, 0, 'idle', 0, 65),
  (113, 23, 240, 0, 'charge', 90, 155);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (114, 0, 100, 0, 'idle', 0, 130),
  (114, 1, 95, 0, 'idle', 0, 130),
  (114, 2, 150, 0, 'charge', 65, 195),
  (114, 3, 90, 0, 'idle', 0, 195),
  (114, 4, 130, 0, 'charge', 35, 230),
  (114, 5, 100, 0, 'idle', 0, 230),
  (114, 6, 125, 5, 'idle', 0, 230),
  (114, 7, 130, 20, 'idle', 0, 230),
  (114, 8, 110, 60, 'idle', 0, 230),
  (114, 9, 80, 100, 'idle', 0, 230),
  (114, 10, 70, 135, 'idle', 0, 230),
  (114, 11, 25, 170, 'idle', 0, 230),
  (114, 12, 0, 200, 'idle', 0, 230),
  (114, 13, 30, 175, 'idle', 0, 230),
  (114, 14, 40, 145, 'idle', 0, 230),
  (114, 15, 85, 110, 'idle', 0, 230),
  (114, 16, 125, 55, 'idle', 0, 230),
  (114, 17, 190, 10, 'idle', 0, 230),
  (114, 18, 165, 0, 'discharge', 65, 165),
  (114, 19, 170, 0, 'discharge', 65, 100),
  (114, 20, 160, 0, 'discharge', 65, 35),
  (114, 21, 185, 0, 'idle', 0, 35),
  (114, 22, 220, 0, 'charge', 60, 95),
  (114, 23, 155, 0, 'charge', 35, 130);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (115, 0, 70, 0, 'idle', 0, 95),
  (115, 1, 65, 0, 'idle', 0, 95),
  (115, 2, 65, 0, 'idle', 0, 95),
  (115, 3, 110, 0, 'charge', 45, 140),
  (115, 4, 110, 0, 'charge', 45, 185),
  (115, 5, 125, 0, 'charge', 45, 230),
  (115, 6, 85, 5, 'idle', 0, 230),
  (115, 7, 80, 25, 'idle', 0, 230),
  (115, 8, 60, 60, 'idle', 0, 230),
  (115, 9, 30, 105, 'idle', 0, 230),
  (115, 10, 0, 140, 'idle', 0, 230),
  (115, 11, 0, 145, 'idle', 0, 230),
  (115, 12, 0, 145, 'idle', 0, 230),
  (115, 13, 0, 145, 'idle', 0, 230),
  (115, 14, 0, 135, 'idle', 0, 230),
  (115, 15, 30, 105, 'idle', 0, 230),
  (115, 16, 80, 50, 'idle', 0, 230),
  (115, 17, 85, 10, 'discharge', 45, 185),
  (115, 18, 125, 0, 'discharge', 45, 140),
  (115, 19, 120, 0, 'discharge', 45, 95),
  (115, 20, 110, 0, 'discharge', 45, 50),
  (115, 21, 135, 0, 'idle', 0, 50),
  (115, 22, 105, 0, 'idle', 0, 50),
  (115, 23, 125, 0, 'charge', 45, 95);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (116, 0, 85, 0, 'idle', 0, 160),
  (116, 1, 90, 0, 'idle', 0, 160),
  (116, 2, 75, 0, 'idle', 0, 160),
  (116, 3, 110, 0, 'charge', 30, 190),
  (116, 4, 155, 0, 'charge', 70, 260),
  (116, 5, 165, 0, 'charge', 70, 330),
  (116, 6, 105, 5, 'idle', 0, 330),
  (116, 7, 100, 25, 'idle', 0, 330),
  (116, 8, 90, 60, 'idle', 0, 330),
  (116, 9, 40, 115, 'idle', 0, 330),
  (116, 10, 20, 150, 'idle', 0, 330),
  (116, 11, 0, 175, 'idle', 0, 330),
  (116, 12, 0, 180, 'idle', 0, 330),
  (116, 13, 0, 185, 'idle', 0, 330),
  (116, 14, 0, 165, 'idle', 0, 330),
  (116, 15, 55, 105, 'idle', 0, 330),
  (116, 16, 110, 55, 'idle', 0, 330),
  (116, 17, 140, 10, 'discharge', 30, 300),
  (116, 18, 120, 0, 'discharge', 70, 230),
  (116, 19, 140, 0, 'discharge', 70, 160),
  (116, 20, 125, 0, 'discharge', 70, 90),
  (116, 21, 170, 0, 'idle', 0, 90),
  (116, 22, 130, 0, 'idle', 0, 90),
  (116, 23, 175, 0, 'charge', 70, 160);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (117, 0, 95, 0, 'idle', 0, 125),
  (117, 1, 95, 0, 'idle', 0, 125),
  (117, 2, 90, 0, 'idle', 0, 125),
  (117, 3, 175, 0, 'charge', 85, 210),
  (117, 4, 180, 0, 'charge', 85, 295),
  (117, 5, 105, 0, 'idle', 0, 295),
  (117, 6, 115, 5, 'idle', 0, 295),
  (117, 7, 120, 20, 'idle', 0, 295),
  (117, 8, 110, 50, 'idle', 0, 295),
  (117, 9, 90, 85, 'idle', 0, 295),
  (117, 10, 60, 130, 'idle', 0, 295),
  (117, 11, 40, 155, 'idle', 0, 295),
  (117, 12, 35, 175, 'idle', 0, 295),
  (117, 13, 30, 165, 'idle', 0, 295),
  (117, 14, 30, 145, 'idle', 0, 295),
  (117, 15, 100, 80, 'idle', 0, 295),
  (117, 16, 145, 40, 'idle', 0, 295),
  (117, 17, 190, 10, 'idle', 0, 295),
  (117, 18, 230, 0, 'idle', 0, 295),
  (117, 19, 225, 0, 'idle', 0, 295),
  (117, 20, 130, 0, 'discharge', 85, 210),
  (117, 21, 95, 0, 'discharge', 85, 125),
  (117, 22, 140, 0, 'idle', 0, 125),
  (117, 23, 115, 0, 'idle', 0, 125);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (118, 0, 165, 0, 'charge', 70, 210),
  (118, 1, 155, 0, 'charge', 70, 280),
  (118, 2, 80, 0, 'idle', 0, 280),
  (118, 3, 85, 0, 'idle', 0, 280),
  (118, 4, 85, 0, 'idle', 0, 280),
  (118, 5, 100, 0, 'idle', 0, 280),
  (118, 6, 160, 5, 'charge', 60, 340),
  (118, 7, 110, 25, 'idle', 0, 340),
  (118, 8, 85, 75, 'idle', 0, 340),
  (118, 9, 45, 130, 'idle', 0, 340),
  (118, 10, 0, 180, 'idle', 0, 340),
  (118, 11, 0, 175, 'idle', 0, 340),
  (118, 12, 0, 185, 'idle', 0, 340),
  (118, 13, 0, 185, 'idle', 0, 340),
  (118, 14, 0, 180, 'idle', 0, 340),
  (118, 15, 65, 110, 'idle', 0, 340),
  (118, 16, 110, 65, 'idle', 0, 340),
  (118, 17, 100, 15, 'discharge', 70, 270),
  (118, 18, 150, 0, 'discharge', 70, 200),
  (118, 19, 140, 0, 'discharge', 70, 130),
  (118, 20, 125, 0, 'discharge', 70, 60),
  (118, 21, 180, 0, 'idle', 0, 60),
  (118, 22, 145, 0, 'charge', 10, 70),
  (118, 23, 175, 0, 'charge', 70, 140);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (119, 0, 65, 0, 'idle', 0, 150),
  (119, 1, 65, 0, 'idle', 0, 150),
  (119, 2, 55, 0, 'idle', 0, 150),
  (119, 3, 130, 0, 'charge', 75, 225),
  (119, 4, 145, 0, 'charge', 85, 310),
  (119, 5, 65, 0, 'idle', 0, 310),
  (119, 6, 70, 5, 'idle', 0, 310),
  (119, 7, 75, 20, 'idle', 0, 310),
  (119, 8, 96.25, 13.75, 'idle', 0, 310),
  (119, 9, 5, 110, 'idle', 0, 310),
  (119, 10, 0, 125, 'idle', 0, 310),
  (119, 11, 0, 135, 'idle', 0, 310),
  (119, 12, 0, 135, 'idle', 0, 310),
  (119, 13, 0, 130, 'idle', 0, 310),
  (119, 14, 0, 130, 'idle', 0, 310),
  (119, 15, 20, 100, 'idle', 0, 310),
  (119, 16, 75, 50, 'idle', 0, 310),
  (119, 17, 120, 10, 'idle', 0, 310),
  (119, 18, 65, 0, 'discharge', 85, 225),
  (119, 19, 70, 0, 'discharge', 85, 140),
  (119, 20, 150, 0, 'idle', 0, 140),
  (119, 21, 125, 0, 'idle', 0, 140),
  (119, 22, 105, 0, 'idle', 0, 140),
  (119, 23, 85, 0, 'charge', 10, 150);


INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh) VALUES
  (120, 0, 70, 0, 'idle', 0, 140),
  (120, 1, 65, 0, 'idle', 0, 140),
  (120, 2, 110, 0, 'charge', 50, 190),
  (120, 3, 130, 0, 'charge', 70, 260),
  (120, 4, 135, 0, 'charge', 70, 330),
  (120, 5, 75, 0, 'idle', 0, 330),
  (120, 6, 75, 5, 'idle', 0, 330),
  (120, 7, 95, 10, 'idle', 0, 330),
  (120, 8, 90, 25, 'idle', 0, 330),
  (120, 9, 90, 40, 'idle', 0, 330),
  (120, 10, 65, 65, 'idle', 0, 330),
  (120, 11, 55, 80, 'idle', 0, 330),
  (120, 12, 70, 80, 'idle', 0, 330),
  (120, 13, 55, 90, 'idle', 0, 330),
  (120, 14, 60, 75, 'idle', 0, 330),
  (120, 15, 80, 45, 'idle', 0, 330),
  (120, 16, 115, 20, 'idle', 0, 330),
  (120, 17, 85, 5, 'discharge', 50, 280),
  (120, 18, 85, 0, 'discharge', 70, 210),
  (120, 19, 110, 0, 'discharge', 70, 140),
  (120, 20, 100, 0, 'discharge', 70, 70),
  (120, 21, 145, 0, 'idle', 0, 70),
  (120, 22, 105, 0, 'idle', 0, 70),
  (120, 23, 150, 0, 'charge', 70, 140);










































COMMIT;

-- baseline plans (created through the stored procedure)
CALL sp_create_baseline_plan('SYN-001', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-002', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-003', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-004', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-005', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-006', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-007', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-008', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-009', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-010', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-011', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-012', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-013', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-014', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-015', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-016', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-017', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-018', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-019', 'baseline_no_battery', @ok, @msg);
CALL sp_create_baseline_plan('SYN-020', 'baseline_no_battery', @ok, @msg);

