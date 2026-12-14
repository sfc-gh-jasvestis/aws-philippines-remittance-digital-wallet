-- Synthetic outlet-day observations for the cash-in/cash-out agent network of a
-- fictional Philippine e-wallet operator. An outlet is one fictional partner
-- site (sari-sari store, pawnshop, convenience store, mall kiosk or bills
-- payment centre) in one of five Philippine cities.
-- Nothing is seeded as a prediction. Randomness is HASH-seeded, so every rebuild
-- is reproducible: per-outlet failure propensity, float drift between
-- reconciliations, missed reconciliations, format-weighted incident types,
-- incidents resolved without a failed transaction, and two city-wide power
-- interruptions.
USE DATABASE IDENTIFIER($DEMO_DB);
USE SCHEMA RAW;
USE WAREHOUSE IDENTIFIER($DEMO_WH);

CREATE TABLE RAW.OUTLETS AS
WITH outlets AS (
  SELECT ROW_NUMBER() OVER (ORDER BY SEQ4()) - 1 AS OUTLET_INDEX
  FROM TABLE(GENERATOR(ROWCOUNT => 40))
), draws AS (
  SELECT OUTLET_INDEX,
         MOD(ABS(HASH(OUTLET_INDEX, 'phdw-tenure')), 1000000) / 1e6 AS U_AGE,
         MOD(ABS(HASH(OUTLET_INDEX, 'phdw-propensity')), 1000000) / 1e6 AS U_RATE,
         MOD(ABS(HASH(OUTLET_INDEX, 'phdw-recon')), 1000000) / 1e6 AS U_RECON,
         MOD(ABS(HASH(OUTLET_INDEX, 'phdw-discipline')), 1000000) / 1e6 AS U_DISCIPLINE,
         MOD(ABS(HASH(OUTLET_INDEX, 'phdw-tier')), 1000000) / 1e6 AS U_TIER
  FROM outlets
)
SELECT 'CO-' || LPAD(OUTLET_INDEX::VARCHAR, 4, '0') AS ID,
       'Synthetic outlet ' || LPAD(OUTLET_INDEX::VARCHAR, 4, '0') AS NAME,
       -- Deterministic spread (5 and 8 are coprime): every city and format is present.
       CASE MOD(OUTLET_INDEX, 5) WHEN 0 THEN 'Makati City' WHEN 1 THEN 'Cebu City'
            WHEN 2 THEN 'Davao City' WHEN 3 THEN 'Bacolod City' ELSE 'Baguio City' END AS REGION,
       CASE MOD(OUTLET_INDEX, 8) WHEN 0 THEN 'Sari-sari store' WHEN 1 THEN 'Sari-sari store'
            WHEN 2 THEN 'Sari-sari store' WHEN 3 THEN 'Pawnshop partner' WHEN 4 THEN 'Pawnshop partner'
            WHEN 5 THEN 'Convenience store' WHEN 6 THEN 'Mall kiosk' ELSE 'Bills payment centre' END AS CATEGORY,
       OUTLET_INDEX,
       1 + FLOOR(U_TIER * 3) AS RISK_TIER,
       ROUND(0.3 + U_AGE * 9.7, 1) AS OUTLET_TENURE_YEARS,
       -- Base daily probability of a failed-transaction incident 0.6%-3.1%;
       -- ~14% of outlets are chronically weak (x3).
       (0.006 + U_RATE * 0.025) * IFF(U_RATE > 0.86, 3, 1) AS BASE_FAILURE_RATE,
       7 * (1 + FLOOR(U_RECON * 3)) AS RECON_INTERVAL_DAYS,
       0.6 + U_DISCIPLINE * 0.4 AS RECON_COMPLETION_PROB,
       'Active' AS STATUS
FROM draws;

CREATE TABLE RAW.OUTLET_DAILY AS
WITH days AS (
  SELECT ROW_NUMBER() OVER (ORDER BY SEQ4()) - 1 AS DAY_INDEX
  FROM TABLE(GENERATOR(ROWCOUNT => 90))
), city_events AS (
  -- Two city-wide power interruptions; every outlet in the city raises an
  -- incident that is resolved once power is restored.
  SELECT * FROM VALUES (27, 'Bacolod City'), (63, 'Baguio City') AS o(DAY_INDEX, REGION)
), base AS (
  SELECT r.ID AS ENTITY_ID, r.OUTLET_INDEX, r.CATEGORY, r.REGION, r.OUTLET_TENURE_YEARS,
         r.BASE_FAILURE_RATE, r.RECON_INTERVAL_DAYS, r.RECON_COMPLETION_PROB,
         d.DAY_INDEX,
         DATEADD('day', d.DAY_INDEX - 89, CURRENT_DATE()) AS EVENT_DATE,
         MOD(d.DAY_INDEX + r.OUTLET_INDEX * 3, r.RECON_INTERVAL_DAYS) AS DAYS_SINCE_RECON,
         MOD(ABS(HASH(r.ID, d.DAY_INDEX, 'phdw-fail')), 1000000) / 1e6 AS U_FAIL,
         MOD(ABS(HASH(r.ID, d.DAY_INDEX, 'phdw-detect')), 1000000) / 1e6 AS U_DETECT,
         MOD(ABS(HASH(r.ID, d.DAY_INDEX, 'phdw-clear')), 1000000) / 1e6 AS U_CLEAR,
         MOD(ABS(HASH(r.ID, d.DAY_INDEX, 'phdw-type')), 1000000) / 1e6 AS U_TYPE,
         MOD(ABS(HASH(r.ID, d.DAY_INDEX, 'phdw-done')), 1000000) / 1e6 AS U_DONE,
         MOD(ABS(HASH(r.ID, d.DAY_INDEX, 'phdw-volume')), 1000000) / 1e6 AS U_VOLUME,
         MOD(ABS(HASH(r.ID, d.DAY_INDEX, 'phdw-noise')), 1000000) / 1e6 AS U_NOISE,
         MOD(ABS(HASH(r.ID, d.DAY_INDEX, 'phdw-sla')), 1000000) / 1e6 AS U_SLA,
         e.REGION IS NOT NULL AS CITY_EVENT
  FROM RAW.OUTLETS r CROSS JOIN days d
  LEFT JOIN city_events e ON e.DAY_INDEX = d.DAY_INDEX AND e.REGION = r.REGION
), recon AS (
  SELECT *,
         IFF(DAYS_SINCE_RECON = 0, 1, 0) AS RECON_DUE,
         IFF(DAYS_SINCE_RECON = 0 AND U_DONE < RECON_COMPLETION_PROB, 1, 0) AS RECON_COMPLETED,
         -- Float drift rises between reconciliations; weak discipline carries it over.
         DAYS_SINCE_RECON / RECON_INTERVAL_DAYS + (1 - RECON_COMPLETION_PROB) AS DRIFT
  FROM base
), failures AS (
  SELECT *,
         CASE WHEN U_FAIL < LEAST(0.5, BASE_FAILURE_RATE * (0.45 + 1.5 * DRIFT) * (1 + 1 / (1 + OUTLET_TENURE_YEARS / 2))) / 4 THEN 2
              WHEN U_FAIL < LEAST(0.5, BASE_FAILURE_RATE * (0.45 + 1.5 * DRIFT) * (1 + 1 / (1 + OUTLET_TENURE_YEARS / 2))) THEN 1
              ELSE 0 END AS FAILURE_RISK_COUNT
  FROM recon
), incidents AS (
  SELECT *,
         -- About 85% of at-risk days raise an incident that ends in failed
         -- transactions; the rest recover without one being logged.
         IFF(CITY_EVENT, 0, IFF(U_DETECT < 0.85, FAILURE_RISK_COUNT, 0)) AS FAILED_COUNT,
         -- Incidents resolved without a failed transaction: higher for busy formats.
         IFF(CITY_EVENT, 1, IFF(U_CLEAR < CASE CATEGORY WHEN 'Convenience store' THEN 0.19
                                                       WHEN 'Mall kiosk' THEN 0.14
                                                       WHEN 'Bills payment centre' THEN 0.12 ELSE 0.08 END, 1, 0)) AS CLEARED_COUNT
  FROM failures
), measured AS (
  SELECT *,
         FAILED_COUNT + CLEARED_COUNT AS INCIDENT_COUNT,
         ROUND(CASE CATEGORY WHEN 'Convenience store' THEN 760 WHEN 'Mall kiosk' THEN 640
                             WHEN 'Pawnshop partner' THEN 520 WHEN 'Bills payment centre' THEN 410 ELSE 180 END
               * (0.7 + 0.6 * U_VOLUME) * (1 + 0.8 * FAILURE_RISK_COUNT)) AS TXN_COUNT,
         CASE CATEGORY WHEN 'Convenience store' THEN 1100 WHEN 'Mall kiosk' THEN 1800
                       WHEN 'Pawnshop partner' THEN 4200 WHEN 'Bills payment centre' THEN 2600 ELSE 650 END
           * (0.8 + 0.4 * U_NOISE) AS AVG_TXN_PHP
  FROM incidents
)
SELECT ENTITY_ID || '-' || TO_CHAR(EVENT_DATE, 'YYYYMMDD') AS EVENT_ID,
       ENTITY_ID, EVENT_DATE,
       TXN_COUNT,
       ROUND(TXN_COUNT * AVG_TXN_PHP, 2) AS VALUE_PHP,
       INCIDENT_COUNT, FAILED_COUNT,
       IFF(FAILED_COUNT > 0 AND U_SLA < 0.55, 1, 0) AS SLA_BREACHED,
       CASE WHEN INCIDENT_COUNT = 0 THEN 'None'
            WHEN CITY_EVENT THEN 'Area power interruption'
            WHEN CATEGORY = 'Sari-sari store' THEN IFF(U_TYPE < 0.5, 'Float shortage', IFF(U_TYPE < 0.8, 'Network link down', 'Device battery outage'))
            WHEN CATEGORY = 'Pawnshop partner' THEN IFF(U_TYPE < 0.4, 'Float shortage', IFF(U_TYPE < 0.75, 'ID verification hold', 'Settlement delay'))
            WHEN CATEGORY = 'Convenience store' THEN IFF(U_TYPE < 0.5, 'QR scan failure', IFF(U_TYPE < 0.8, 'App sync timeout', 'Float shortage'))
            WHEN CATEGORY = 'Mall kiosk' THEN IFF(U_TYPE < 0.45, 'App sync timeout', IFF(U_TYPE < 0.8, 'QR scan failure', 'Network link down'))
            ELSE IFF(U_TYPE < 0.55, 'Settlement delay', 'App sync timeout') END AS INCIDENT_TYPE,
       RECON_DUE, RECON_COMPLETED,
       ROUND(0.4 + 1.9 * DRIFT + 2.7 * FAILURE_RISK_COUNT + U_NOISE * 0.8, 2) AS APP_ERROR_PCT,
       ROUND(5 + 4 * DRIFT + 9 * FAILURE_RISK_COUNT + U_NOISE * 3, 1) AS AVG_CONFIRM_SEC,
       CURRENT_TIMESTAMP() AS LOADED_AT
FROM measured;

-- Outlet onboarding document coverage per outlet (snapshot).
CREATE TABLE RAW.ONBOARDING_DOCUMENTS AS
SELECT ID AS ENTITY_ID,
       CASE CATEGORY WHEN 'Sari-sari store' THEN 'Barangay business permit'
                     WHEN 'Pawnshop partner' THEN 'Agent agreement addendum'
                     WHEN 'Convenience store' THEN 'Cash-handling training record'
                     WHEN 'Mall kiosk' THEN 'Kiosk lease and permit'
                     ELSE 'Biller accreditation letter' END AS DOC_TYPE,
       1 + MOD(ABS(HASH(ID, 'phdw-req')), 4) AS REQUIRED_QTY,
       MOD(ABS(HASH(ID, 'phdw-file')), 5) AS ON_FILE_QTY,
       IFF(MOD(ABS(HASH(ID, 'phdw-file')), 5) < 1 + MOD(ABS(HASH(ID, 'phdw-req')), 4),
           MOD(ABS(HASH(ID, 'phdw-pending')), 3), 0) AS PENDING_QTY,
       CURRENT_DATE() AS SNAPSHOT_DATE
FROM RAW.OUTLETS;
