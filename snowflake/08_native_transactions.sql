-- ============================================================================
-- 08_native_transactions.sql - Snowflake-only build: live wallet transaction feed without AWS.
-- Creates RAW.LIVE_TRANSACTIONS (same columns as the Snowpipe target created by
-- aws/setup_aws.py) and APP.SIMULATE_TRANSACTIONS(N), which inserts synthetic
-- wallet transaction events with the same value ranges and ~10% INCIDENT rate as
-- aws/publish_transactions.py. Rows are inserted directly; this simulates an outlet
-- transaction feed and is not Snowpipe Streaming.
-- Run before 06_intelligence.sql (the alert reads RAW.LIVE_TRANSACTIONS).
-- Idempotent: safe to run in the AWS build too.
-- ============================================================================
CREATE SCHEMA IF NOT EXISTS RAW;
CREATE SCHEMA IF NOT EXISTS APP;

CREATE TABLE IF NOT EXISTS RAW.LIVE_TRANSACTIONS (
  OUTLET_ID VARCHAR, EVENT_TS TIMESTAMP_NTZ, AMOUNT_PHP FLOAT, CONFIRM_SECONDS FLOAT,
  STATUS VARCHAR, SENT_TS TIMESTAMP_NTZ, SOURCE_FILE VARCHAR,
  LOADED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP());

CREATE OR REPLACE PROCEDURE APP.SIMULATE_TRANSACTIONS(N NUMBER)
RETURNS NUMBER
LANGUAGE SQL
EXECUTE AS OWNER
AS
$$
BEGIN
  IF (N < 1 OR N > 1000) THEN
    RETURN 0;
  END IF;
  INSERT INTO RAW.LIVE_TRANSACTIONS (OUTLET_ID, EVENT_TS, AMOUNT_PHP, CONFIRM_SECONDS, STATUS, SENT_TS, SOURCE_FILE)
    WITH g AS (
      SELECT 'CO-' || LPAD(UNIFORM(0, 39, RANDOM())::VARCHAR, 4, '0') AS OUTLET_ID,
             UNIFORM(0::FLOAT, 1::FLOAT, RANDOM()) < 0.1 AS IS_INCIDENT,
             SYSDATE() AS TS, SEQ4() AS I
      FROM TABLE(GENERATOR(ROWCOUNT => 1000))
    )
    -- NORMAL() needs constant arguments, so the incident offset is applied outside it.
    SELECT OUTLET_ID, TS,
           ROUND(IFF(IS_INCIDENT, 6500, 1800) * EXP(NORMAL(0, 0.5, RANDOM())), 2),
           ROUND(IFF(IS_INCIDENT, 45, 6) * EXP(NORMAL(0, 0.4, RANDOM())), 1),
           IFF(IS_INCIDENT, 'INCIDENT', 'OK'), TS, 'APP.SIMULATE_TRANSACTIONS'
    FROM g
    WHERE I < :N;
  RETURN SQLROWCOUNT;
END;
$$;

-- Optional continuous feed for longer demos (suspended; RESUME to start, SUSPEND after).
CREATE OR REPLACE TASK APP.TASK_SIMULATE_TRANSACTIONS
  WAREHOUSE = __DEMO_WH__
  SCHEDULE = '1 MINUTE'
AS
  CALL APP.SIMULATE_TRANSACTIONS(5);
