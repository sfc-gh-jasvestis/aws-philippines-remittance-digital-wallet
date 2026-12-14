-- ============================================================================
-- 06_INTELLIGENCE.SQL - search, anomaly detection, semantic view, agent,
-- live-incident alert and on-demand refresh DAG.
-- Run with snowflake/run_intelligence.py (substitutes checked __DEMO_DB__ /
-- __DEMO_WH__ / __ALERT_EMAIL__). Requires 00-05, plus 08 (Snowflake only) or
-- aws/setup_aws.py (AWS build) for RAW.LIVE_TRANSACTIONS.
-- Alerts and tasks are created SUSPENDED; run them with EXECUTE ALERT / EXECUTE TASK.
-- ============================================================================
USE DATABASE __DEMO_DB__;
CREATE SCHEMA IF NOT EXISTS SEARCH;
CREATE SCHEMA IF NOT EXISTS APP;

-- ---------- Synthetic incident-handling knowledge base (clearly synthetic SOPs) ----------
CREATE OR REPLACE TABLE SEARCH.INCIDENT_DOCS AS
WITH types AS (
  SELECT DISTINCT r.INCIDENT_TYPE, a.CATEGORY
  FROM RAW.OUTLET_DAILY r JOIN RAW.OUTLETS a ON a.ID = r.ENTITY_ID
  WHERE r.FAILED_COUNT > 0
)
SELECT
  'SOP-' || LPAD(ROW_NUMBER() OVER (ORDER BY CATEGORY, INCIDENT_TYPE)::VARCHAR, 3, '0') AS DOC_ID,
  'SOP' AS DOC_TYPE,
  CATEGORY,
  INCIDENT_TYPE,
  CATEGORY || ' - ' || INCIDENT_TYPE || ' incident handling' AS TITLE,
  'Synthetic demo SOP. Outlet format: ' || CATEGORY || '. Incident type: ' || INCIDENT_TYPE || '. '
  || 'Step 1: open an incident ticket in the agent support console, note the affected wallet transactions and tell waiting customers the expected recovery time. '
  || 'Step 2: ' || CASE
       WHEN INCIDENT_TYPE = 'Float shortage' THEN 'pause cash-out requests above the remaining float, request an emergency float top-up from the area super-agent, and review the outlet float limit against its recent cash-out volume.'
       WHEN INCIDENT_TYPE = 'App sync timeout' THEN 'keep the transaction reference numbers, do not repeat a cash-in until the wallet confirms the first attempt, and raise a ticket with the platform support desk if timeouts continue after 10 minutes.'
       WHEN INCIDENT_TYPE = 'QR scan failure' THEN 'switch to the manual merchant code entry, clean or reprint the displayed QR code, and report the device model to field support if scans keep failing.'
       WHEN INCIDENT_TYPE = 'Network link down' THEN 'move the agent device to the backup mobile data SIM, confirm that pending transactions settle, and escalate to field support if both links are down.'
       WHEN INCIDENT_TYPE = 'Settlement delay' THEN 'check the settlement batch status in the agent console, reconcile the outlet cash drawer against confirmed transactions, and inform customers of the new expected credit time.'
       WHEN INCIDENT_TYPE = 'ID verification hold' THEN 'ask the customer for a second valid ID, record the hold reason, and route the case to the compliance review queue instead of releasing cash.'
       WHEN INCIDENT_TYPE = 'Device battery outage' THEN 'connect the agent device to the backup power bank, resume the queued transactions in order, and request a replacement battery from field support.'
       ELSE 'review the incident against the outlet profile and escalate if unexplained.'
     END
  || ' Step 3: if the outlet app error rate exceeds 4% or the average confirmation time exceeds 15 seconds after the fix, keep the ticket open and request an outlet review. '
  || 'Step 4: record the resolution; if transactions failed or the confirmation SLA was breached, log the breach for the weekly agent network operations report.' AS CONTENT
FROM types;

CREATE OR REPLACE CORTEX SEARCH SERVICE SEARCH.INCIDENT_SOP_SEARCH
  ON CONTENT
  ATTRIBUTES CATEGORY, INCIDENT_TYPE
  WAREHOUSE = __DEMO_WH__
  TARGET_LAG = '7 days'
AS (SELECT DOC_ID, TITLE, CATEGORY, INCIDENT_TYPE, CONTENT FROM SEARCH.INCIDENT_DOCS);

-- ---------- app error rate anomaly detection (train first 75 days, detect last 15) ----------
CREATE OR REPLACE VIEW ML.APP_ERROR_SERIES AS
SELECT ENTITY_ID, EVENT_DATE::TIMESTAMP_NTZ AS TS, APP_ERROR_PCT::FLOAT AS APP_ERROR
FROM RAW.OUTLET_DAILY;
CREATE OR REPLACE VIEW ML.APP_ERROR_TRAIN AS
SELECT * FROM ML.APP_ERROR_SERIES WHERE TS < (SELECT DATEADD(day, -15, MAX(TS)) FROM ML.APP_ERROR_SERIES);
CREATE OR REPLACE VIEW ML.APP_ERROR_DETECT AS
SELECT * FROM ML.APP_ERROR_SERIES WHERE TS >= (SELECT DATEADD(day, -15, MAX(TS)) FROM ML.APP_ERROR_SERIES);

CREATE OR REPLACE SNOWFLAKE.ML.ANOMALY_DETECTION ML.APP_ERROR_ANOMALY_MODEL(
  INPUT_DATA => SYSTEM$REFERENCE('VIEW', 'ML.APP_ERROR_TRAIN'),
  SERIES_COLNAME => 'ENTITY_ID', TIMESTAMP_COLNAME => 'TS', TARGET_COLNAME => 'APP_ERROR',
  LABEL_COLNAME => '');

CREATE OR REPLACE TABLE ML.APP_ERROR_ANOMALIES AS
SELECT SERIES::VARCHAR AS ENTITY_ID, TS::DATE AS EVENT_DATE, Y AS APP_ERROR, FORECAST AS EXPECTED,
       LOWER_BOUND, UPPER_BOUND, IS_ANOMALY, PERCENTILE
FROM TABLE(ML.APP_ERROR_ANOMALY_MODEL!DETECT_ANOMALIES(
  INPUT_DATA => SYSTEM$REFERENCE('VIEW', 'ML.APP_ERROR_DETECT'),
  SERIES_COLNAME => 'ENTITY_ID', TIMESTAMP_COLNAME => 'TS', TARGET_COLNAME => 'APP_ERROR'));

-- ---------- Semantic view ----------
CREATE OR REPLACE SEMANTIC VIEW APP.WALLET_ANALYTICS
  TABLES (
    outlets AS CURATED.PERFORMANCE_SUMMARY PRIMARY KEY (ENTITY_ID)
      WITH SYNONYMS = ('entities', 'outlets', 'sites')
      COMMENT = 'One row per fictional cash agent outlet in a Philippine city, 90-day totals',
    risk AS ML.FAILURE_RISK_SCORES PRIMARY KEY (ENTITY_ID)
      COMMENT = 'Latest next-7-day failed-transaction probability per outlet',
    incidents AS CURATED.INCIDENT_SUMMARY PRIMARY KEY (INCIDENT_TYPE)
      COMMENT = 'Incidents, failed transactions and confirmation SLA breaches by incident type, 90 days',
    daily AS CURATED.TREND_ANALYSIS PRIMARY KEY (METRIC_DATE)
      COMMENT = 'Network-wide totals per day'
  )
  RELATIONSHIPS (risk_outlet AS risk (ENTITY_ID) REFERENCES outlets)
  FACTS (
    outlets.incidents_f AS INCIDENT_COUNT,
    outlets.failed_f AS FAILED_COUNT,
    outlets.breaches_f AS SLA_BREACH_COUNT,
    outlets.txns_f AS TXN_COUNT,
    outlets.value_f AS VALUE_PHP,
    outlets.recon_due_f AS RECON_DUE,
    outlets.recon_done_f AS RECON_COMPLETED,
    risk.failure_prob_f AS FAILURE_PROB_7D,
    incidents.type_incidents_f AS INCIDENT_COUNT,
    incidents.type_failed_f AS FAILED_COUNT,
    incidents.type_breaches_f AS SLA_BREACH_COUNT,
    incidents.type_value_f AS EXPOSED_VALUE_PHP,
    daily.day_incidents_f AS INCIDENT_COUNT,
    daily.day_failed_f AS FAILED_COUNT,
    daily.day_value_f AS VALUE_PHP
  )
  DIMENSIONS (
    outlets.outlet_id AS ENTITY_ID WITH SYNONYMS = ('outlet', 'outlet code', 'entity'),
    outlets.outlet_name AS ENTITY_NAME,
    outlets.city AS REGION WITH SYNONYMS = ('city', 'region', 'location')
      COMMENT = 'Philippine city of the outlet',
    outlets.outlet_format AS CATEGORY WITH SYNONYMS = ('format', 'outlet type', 'site type'),
    outlets.risk_tier AS RISK_TIER COMMENT = 'Outlet operational risk tier 1 (low) to 3 (high)',
    risk.risk_band AS RISK_BAND COMMENT = 'High >= 0.5, Medium >= 0.25, else Low',
    risk.scored_as_of AS SCORED_AS_OF,
    incidents.incident_type AS INCIDENT_TYPE WITH SYNONYMS = ('incident', 'incident reason', 'outage type'),
    daily.metric_date AS METRIC_DATE
  )
  METRICS (
    outlets.outlet_total AS COUNT(outlets.outlet_id)
      WITH SYNONYMS = ('number of outlets', 'number of entities', 'how many outlets'),
    outlets.incident_free_pct AS 100 * (SUM(outlets.txns_f) - SUM(outlets.incidents_f)) / NULLIF(SUM(outlets.txns_f), 0)
      WITH SYNONYMS = ('incident-free transaction rate', 'incident-free rate')
      COMMENT = 'Transactions not touched by an incident / transactions processed',
    outlets.failure_share_pct AS 100 * SUM(outlets.failed_f) / NULLIF(SUM(outlets.incidents_f), 0)
      COMMENT = 'Failed transactions / incidents raised',
    outlets.incidents_raised AS SUM(outlets.incidents_f) WITH SYNONYMS = ('incidents', 'incident volume'),
    outlets.failed_transactions AS SUM(outlets.failed_f) WITH SYNONYMS = ('failures', 'failed transactions'),
    outlets.sla_breaches AS SUM(outlets.breaches_f) WITH SYNONYMS = ('confirmation SLA breaches', 'SLA misses'),
    outlets.transactions_processed AS SUM(outlets.txns_f),
    outlets.total_value_php AS SUM(outlets.value_f) WITH SYNONYMS = ('value', 'value in PHP'),
    outlets.recon_compliance_pct AS 100 * SUM(outlets.recon_done_f) / NULLIF(SUM(outlets.recon_due_f), 0)
      COMMENT = 'Float reconciliations completed / reconciliations due',
    risk.avg_failure_prob AS AVG(risk.failure_prob_f),
    incidents.type_incidents AS SUM(incidents.type_incidents_f),
    incidents.type_failed AS SUM(incidents.type_failed_f),
    incidents.type_breaches AS SUM(incidents.type_breaches_f),
    incidents.type_failed_share_pct AS 100 * SUM(incidents.type_failed_f) / NULLIF(SUM(incidents.type_incidents_f), 0),
    daily.daily_incidents AS SUM(daily.day_incidents_f),
    daily.daily_failed AS SUM(daily.day_failed_f),
    daily.daily_value_php AS SUM(daily.day_value_f)
  )
  COMMENT = 'Synthetic Philippine e-wallet cash agent operations analytics (demo)';

-- ---------- Cortex Agent ----------
CREATE OR REPLACE AGENT APP.WALLET_OPS_AGENT
  COMMENT = 'Agent network operations assistant over a synthetic Philippine e-wallet cash agent network'
  FROM SPECIFICATION
$$
models:
  orchestration: claude-sonnet-4-5
instructions:
  response: "Answer only from tool results. State that data is synthetic. Give outlet IDs and numbers with units (PHP, %)."
  orchestration: "Use outlet_analyst for outlets, cities, outlet formats, transactions, incidents, failed transactions, confirmation SLA breaches, float reconciliation compliance, incident types and failed-transaction risk. Use sop_search for incident-handling procedures."
tools:
  - tool_spec:
      type: cortex_analyst_text_to_sql
      name: outlet_analyst
      description: "Outlet count, transactions processed, value in PHP, incidents, failed transactions, confirmation SLA breaches, incident-free transaction rate, float reconciliation compliance, incident types and failed-transaction risk scores by outlet, city and format"
  - tool_spec:
      type: cortex_search
      name: sop_search
      description: "Synthetic outlet incident-handling SOPs by outlet format and incident type"
tool_resources:
  outlet_analyst:
    semantic_view: __DEMO_DB__.APP.WALLET_ANALYTICS
    execution_environment:
      type: warehouse
      warehouse: __DEMO_WH__
  sop_search:
    name: __DEMO_DB__.SEARCH.INCIDENT_SOP_SEARCH
    max_results: 3
    id_column: DOC_ID
    title_column: TITLE
$$;
-- ---------- Live-incident alert ----------
CREATE TABLE IF NOT EXISTS APP.ALERT_LOG (
  ALERTED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(), OUTLET_ID VARCHAR,
  EVENT_TS TIMESTAMP_NTZ, AMOUNT_PHP FLOAT, CONFIRM_SECONDS FLOAT, SOP_HINT VARCHAR);

CREATE OR REPLACE NOTIFICATION INTEGRATION PH_REMITTANCE_DIGITAL_WALLET_EMAIL_INT
  TYPE = EMAIL ENABLED = TRUE ALLOWED_RECIPIENTS = ('__ALERT_EMAIL__');

CREATE OR REPLACE PROCEDURE APP.LOG_LIVE_ALERTS()
RETURNS NUMBER
LANGUAGE SQL
EXECUTE AS OWNER
AS
$$
DECLARE
  n NUMBER;
BEGIN
  INSERT INTO APP.ALERT_LOG (OUTLET_ID, EVENT_TS, AMOUNT_PHP, CONFIRM_SECONDS, SOP_HINT)
    SELECT p.OUTLET_ID, p.EVENT_TS, p.AMOUNT_PHP, p.CONFIRM_SECONDS,
           'Check ' || r.CATEGORY || ' incident SOPs; current risk band ' || COALESCE(s.RISK_BAND, 'n/a')
    FROM RAW.LIVE_TRANSACTIONS p
    JOIN RAW.OUTLETS r ON r.ID = p.OUTLET_ID
    LEFT JOIN ML.FAILURE_RISK_SCORES s ON s.ENTITY_ID = p.OUTLET_ID
    WHERE p.STATUS = 'INCIDENT'
      AND NOT EXISTS (SELECT 1 FROM APP.ALERT_LOG l WHERE l.OUTLET_ID = p.OUTLET_ID AND l.EVENT_TS = p.EVENT_TS);
  n := SQLROWCOUNT;
  IF (n > 0) THEN
    CALL SYSTEM$SEND_EMAIL('PH_REMITTANCE_DIGITAL_WALLET_EMAIL_INT', '__ALERT_EMAIL__',
      '[Demo] Outlet incident alert',
      'New live outlet incidents logged in APP.ALERT_LOG: ' || :n || '. Data is synthetic.');
  END IF;
  RETURN n;
END;
$$;

CREATE OR REPLACE ALERT APP.LIVE_INCIDENT_ALERT
  WAREHOUSE = __DEMO_WH__
  SCHEDULE = '5 MINUTE'
  IF (EXISTS (
    SELECT 1 FROM RAW.LIVE_TRANSACTIONS p
    WHERE p.STATUS = 'INCIDENT'
      AND NOT EXISTS (SELECT 1 FROM APP.ALERT_LOG l WHERE l.OUTLET_ID = p.OUTLET_ID AND l.EVENT_TS = p.EVENT_TS)))
  THEN CALL APP.LOG_LIVE_ALERTS();

-- ---------- On-demand refresh DAG (suspended; run with EXECUTE TASK APP.TASK_REFRESH_CURATED) ----------
CREATE OR REPLACE PROCEDURE APP.REFRESH_CURATED()
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS OWNER
AS
$$
BEGIN
  ALTER DYNAMIC TABLE CURATED.PERFORMANCE_SUMMARY REFRESH;
  ALTER DYNAMIC TABLE CURATED.TREND_ANALYSIS REFRESH;
  ALTER DYNAMIC TABLE CURATED.INCIDENT_SUMMARY REFRESH;
  ALTER DYNAMIC TABLE CURATED.KPI_SUMMARY REFRESH;
  RETURN 'refreshed';
END;
$$;

CREATE OR REPLACE TASK APP.TASK_REFRESH_CURATED
  WAREHOUSE = __DEMO_WH__
AS
  CALL APP.REFRESH_CURATED();

CREATE OR REPLACE TASK APP.TASK_RESCORE_RISK
  WAREHOUSE = __DEMO_WH__
  AFTER APP.TASK_REFRESH_CURATED
AS
  CREATE OR REPLACE TABLE ML.FAILURE_RISK_SCORES COPY GRANTS AS
  WITH latest AS (
    SELECT * FROM ML.FAILURE_FEATURES QUALIFY ROW_NUMBER() OVER (PARTITION BY ENTITY_ID ORDER BY EVENT_DATE DESC) = 1
  ), p AS (
    SELECT ENTITY_ID, EVENT_DATE,
           ML.FAILURE_RISK_MODEL!PREDICT(INPUT_DATA => OBJECT_CONSTRUCT(
             'CATEGORY', CATEGORY, 'RISK_TIER', RISK_TIER, 'OUTLET_TENURE_YEARS', OUTLET_TENURE_YEARS,
             'APP_ERROR_PCT', APP_ERROR_PCT, 'AVG_CONFIRM_SEC', AVG_CONFIRM_SEC,
             'APP_ERROR_7D', APP_ERROR_7D, 'FAILED_30D', FAILED_30D)) AS PRED
    FROM latest
  )
  SELECT ENTITY_ID, EVENT_DATE AS SCORED_AS_OF, ROUND(PRED:probability:FAILURE::FLOAT, 4) AS FAILURE_PROB_7D,
         CASE WHEN PRED:probability:FAILURE::FLOAT >= 0.5 THEN 'High'
              WHEN PRED:probability:FAILURE::FLOAT >= 0.25 THEN 'Medium' ELSE 'Low' END AS RISK_BAND,
         CURRENT_TIMESTAMP() AS SCORED_AT
  FROM p;
