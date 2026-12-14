# Philippines E-Wallet Cash Agent Operations

**Philippines - E-Wallet Cash-In/Cash-Out Agent Network**
Use case: outlet incidents, confirmation service levels, float reconciliation and onboarding controls

> Operations monitoring for 40 partner outlets of a fictional Philippine e-wallet operator in 5 cities: dynamic tables, a holdout-evaluated failed-transaction classifier, an incident-volume forecast and grounded AI answers.

## Why Snowflake

- **Dynamic tables** reconcile transactions, incidents, failed-transaction incidents, confirmation SLA breaches and float reconciliation compliance from RAW outlet data, with checks in `run_core.py`
- **Failed-transaction classification** gives a holdout-evaluated next-7-day probability per outlet
- **Incident forecast** projects 14 days of network-wide incident volume with prediction intervals, for field-support staffing
- **Grounded AI**: the Cortex Agent (Analyst over a semantic view, plus Search over SOPs) shows its SQL and SOP citations
- **Live transactions**: a native simulator (Snowflake only) or Firehose, S3 and Snowpipe (AWS build), then an alert and email

## What is built

| | |
|---|---|
| Dimension table | `RAW.OUTLETS` (40 rows) |
| Fact table | `RAW.OUTLET_DAILY` (3,600 outlet-days, 90 days) |
| Curated layer | `CURATED.KPI_SUMMARY`, `PERFORMANCE_SUMMARY`, `INCIDENT_SUMMARY`, `TREND_ANALYSIS` |
| ML | `ML.FAILURE_RISK_SCORES`, `ML.FAILURE_RISK_HOLDOUT_METRICS`, `ML.INCIDENT_FORECAST`, `ML.APP_ERROR_ANOMALIES` |

Cities: Makati City, Cebu City, Davao City, Bacolod City, Baguio City (PHP).
Formats: Sari-sari store, Pawnshop partner, Convenience store, Mall kiosk, Bills payment centre.

## KPI cards (live from `CURATED.KPI_SUMMARY`; no fallback values)

| Card | Value from the seeded data |
|---|---|
| Incident-Free Transaction Rate | 99.96% |
| Incidents Raised | 627 |
| Failed-Transaction Incidents | 247 |
| Incident Failure Rate | 39.4% |
| SLA Breaches | 103 |
| Value Processed (PHP M) | 3,752 |
| Transactions Processed | 1,620,061 |
| Float Reconciliation Compliance | 81.3% |
| Outlets Monitored | 40 |
| Onboarding Document Coverage | 51.0% |
| Onboarding Documents Pending | 21 |

Values are synthetic. A rebuild reproduces them because the data is HASH-seeded; dates are relative to the build day.

## Demo flow

1. Executive Cockpit: KPIs, daily incidents against failed-transaction incidents, incidents and failures by incident type, outlet table
2. Predictive: holdout metrics, risk bands, 14-day incident forecast, app error-rate anomalies
3. Controls: float reconciliation compliance, onboarding document coverage and pending documents, reconciliation compliance against failed transactions, then generate the action memo
4. Live Transactions: run `CALL APP.SIMULATE_TRANSACTIONS(20)` (Snowflake only) or `python aws/publish_transactions.py --count 20` (AWS build). Then run `EXECUTE ALERT APP.LIVE_INCIDENT_ALERT` and show the alert log and email.
5. Ask AI: the Cortex Agent answers metric questions through the semantic view and cites SOPs from Cortex Search. The SQL is shown.
6. QuickSight (AWS build): the same Snowflake tables through DIRECT_QUERY
7. Architecture: both builds side by side

## Talking points

- 99.96% of wallet transactions are untouched by an incident; the 627 incidents are where agent network operations time goes, and 39.4% of them end in failed transactions.
- Float shortage produces the most failed-transaction incidents (96 of 194): outlets run out of cash for cash-out requests. Area power interruptions hit every outlet in a city at once and always resolve.
- The risk model is evaluated on a time-based holdout: precision 0.59 and recall 0.48 at 0.5, against a 0.302 base rate. Present it as triage, not a verdict.
- Area power interruptions are excluded from model training, because they are not outlet-driven.

## Business impact

Use only the sourced references in `README.md` (Business Impact).
