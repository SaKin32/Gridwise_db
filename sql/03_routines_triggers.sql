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