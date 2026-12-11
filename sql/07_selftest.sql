-- =====================================================================
--  File 7: Simple Self-Test (3 demo cases to prove triggers work)
--  Usage:  CALL sp_selftest();   (ends with ROLLBACK, so data is unchanged)
-- =====================================================================
SET NAMES utf8mb4;
USE gridwise_db;

DROP PROCEDURE IF EXISTS sp_selftest;
DELIMITER $$

CREATE PROCEDURE sp_selftest()
BEGIN
  DECLARE v_err VARCHAR(255);
  DECLARE p1 INT UNSIGNED;

  DROP TEMPORARY TABLE IF EXISTS selftest_results;
  CREATE TEMPORARY TABLE selftest_results (
    test_no   INT AUTO_INCREMENT PRIMARY KEY,
    test_name VARCHAR(120),
    expected  VARCHAR(80),
    actual    VARCHAR(255),
    verdict   VARCHAR(4)
  ) ENGINE=MEMORY;

  START TRANSACTION;
  INSERT INTO plan (scenario_id, plan_name) VALUES ('SAMPLE-01', '__selftest__');
  SET p1 = LAST_INSERT_ID();

  -- Test 1: Valid row is accepted
  SET v_err = NULL;
  BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 v_err = MESSAGE_TEXT;
    INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh)
    VALUES (p1, 0, 90, 0, 'idle', 0, 110);
  END;
  INSERT INTO selftest_results (test_name, expected, actual, verdict)
  VALUES ('1. Valid row is accepted (SAMPLE-01, hour 0)', 'no error (accepted)', IFNULL(v_err, '(no error)'), IF(v_err IS NULL, 'PASS', 'FAIL'));

  -- Test 2: Energy balance broken -> rejected by trigger
  SET v_err = NULL;
  BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 v_err = MESSAGE_TEXT;
    INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh)
    VALUES (p1, 0, 80, 0, 'idle', 0, 110);
  END;
  INSERT INTO selftest_results (test_name, expected, actual, verdict)
  VALUES ('2. Energy balance broken -> rejected', 'error: energy balance', IFNULL(v_err, '(no error)'), IF(v_err LIKE '%energy balance%', 'PASS', 'FAIL'));

  -- Test 3: Battery charge rate limit exceeded -> rejected by trigger
  SET v_err = NULL;
  BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION GET DIAGNOSTICS CONDITION 1 v_err = MESSAGE_TEXT;
    INSERT INTO hourly_plan (plan_id, hour_no, grid_kwh, solar_used_kwh, battery_action, battery_kwh, energy_after_kwh)
    VALUES (p1, 0, 150, 0, 'charge', 60, 170);
  END;
  INSERT INTO selftest_results (test_name, expected, actual, verdict)
  VALUES ('3. Charge rate limit exceeded -> rejected', 'error: charge exceeds', IFNULL(v_err, '(no error)'), IF(v_err LIKE '%charge exceeds%', 'PASS', 'FAIL'));

  ROLLBACK;

  SELECT * FROM selftest_results ORDER BY test_no;
  DROP TEMPORARY TABLE IF EXISTS selftest_results;
END$$

DELIMITER ;
