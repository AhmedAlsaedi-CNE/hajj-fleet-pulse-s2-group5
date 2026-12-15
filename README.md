# hajj-fleet-pulse-s2-group5
CEN2901 Data Engineering Project - Section 2, Group 5
# One-Page Data Quality (DQ) Report — Milestone 2
**Project:** `hajj-fleet-pulse` | **Course:** CEN2901 Data Engineering | **Section 2, Group 5**  
**Database:** PostgreSQL 17 + PostGIS 3.5 + MobilityDB 1.3 (`transit`)

---

## 1. Execution Summary
After initializing the normalized 3NF reference schema (`ref.*`) and ingesting raw telemetry into `raw.position`, the transformation and data quality pipeline was executed to populate `silver.position` and evaluate data quality outcomes.

| Target / View | Count | Notes |
| :--- | :---: | :--- |
| **`silver.position`** | `111,275` | Valid telemetry records enriched with `run_no`, `sim_ts` (`timestamptz`), `geom` (EPSG:4326), and `geom_utm` (EPSG:32637). |
| **`dq.rejected_position`** | `0` | No invalid or malformed records found in the captured raw batch during normal execution. |
| **`dq.summary`** | `0 rows` | Hourly rejection summary grouped by `hour_bucket` and rejection `reason`. |

---

## 2. Quality Rules & Controlled Filter Verification
The pipeline enforces validation checks covering duplicate/repeated `(b_id, dt)` entries, missing values, out-of-range or `(0, 0)` coordinates, late or out-of-order reports, clock skew, unknown bus IDs, and impossible spatial-temporal jumps (`LAG` and `ST_DistanceSphere` over simulated time `sim_ts`), logging rejected rows to `dq.rejected_position (position_id, reason)`.

* **Isolated Filter Test (`BEGIN` / `ROLLBACK`):** A synthetic invalid record (`lt = 999.0`, `ln = 999.0`, `sp = -10.0`) was inserted into `raw.position` inside a transaction and the pipeline was re-run.
* **Verification Result:** `silver.position` remained at `111,275` rows, while `dq.rejected_position` recorded `1` rejected row and `dq.summary` grouped it under `reason = missing_or_invalid_fields` for `hour_bucket = 2026-12-07 10:00:00+00`, followed by `ROLLBACK` to preserve clean state.

---

## 3. 3NF Referential Integrity & Scope Notes
* **Reference Tables (`ref.*`):** Verified across `bus_3nf` (`2,090`), `bus_plan_3nf` (`2,090`), `plan_zone` (`284`), `plan_3nf` (`57`), `zone` (`36`), `office` (`21`), `carrier` (`15`), `company` (`3`), `plan_type` (`2`), and `transport_type` (`1`), linked via foreign keys (`bid` -> `ref.bus_3nf.b_id` and `bus_id_key` -> `ref.bus_plan_3nf.bus_id_key`).
* **Simulator Comparison & Coverage:** `dq.summary` enables comparing hourly rejection counts (`rejected_count`) and failure reasons against simulator (`sim`) fault logs. The `111,275` accepted rows reflect active telemetry during the captured window rather than requiring every one of the `2,090` buses in `ref.bus_3nf` to report in that window.

## 3. 3NF Schema & Referential Integrity
‪<img width="2851" height="3421" alt="mermaid-diagram-2026-12-15-145548" src="https://github.com/user-attachments/assets/34a1bb98-475b-496b-aba0-a41528479d2a" />
‬
