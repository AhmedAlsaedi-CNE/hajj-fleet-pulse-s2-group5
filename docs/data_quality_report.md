# Data-Quality Report — Hajj Fleet Pulse (Group 5)

**Pipeline:** `sql/transform/dq_pipeline.sql` moves every row of `raw.position` either to `silver.position` or to `dq.rejected_position(position_id, reason)`. Rules are checked in the order below; a row gets the **first** reason that matches. `dq.summary` counts rejections per rule per hour.

**Test data:** no shared simulator was provided, so the rules were run on one full, unattended run of the local simulator with the course fault profile (`/config/course.json`, speed factor 30), 117,921 raw rows. Ground truth = the simulator's fault log (`/logs/faults.jsonl`) for the same run.

## Rules and thresholds

| # | Rule (`reason`) | Rejects a row when | Why this threshold |
|---|---|---|---|
| 1 | `missing_or_invalid_fields` | `b_id`, `st`, `dt`, `lt`, `ln`, `sp` or `ang` is NULL, or `sp` ∉ [0, 220] km/h, or `ang` ∉ [0, 360] | A row without them cannot be placed in time or space |
| 2 | `unknown_bus_id` | `b_id` is not in `ref.bus_3nf` (the `/buses` list) | No plan to compare it with |
| 3 | `zero_or_out_of_range_coords` | invalid or (0, 0) coordinates, or outside lat 15–33°, lon 34–56° | Box around Saudi Arabia; (0, 0) is a known GPS failure value |
| 4 | `duplicate_or_repeated_bus_dt` | same (`b_id`, `st`, `dt`, `lt`, `ln`), or same (`b_id`, run, `dt`); the first arrival is kept | One device cannot take two fixes at the same instant |
| 5 | `skewed_clock` | device ahead of server by > 30 s (`st − dt < −30 s`), or the bus has ≥ 3 reports and ≥ 50 % of them have `|st − dt| ≥ 60 s` | Normal `st − dt` is about 0.5 s; a constant large offset on most reports of one bus is a clock error, not delay |
| 6 | `late_record` | `st − dt > 30 s` | 60× the normal send delay |
| 7 | `missing_sim_ts` | no run (`windowStart`) at or before `dt`, so `sim_ts` cannot be computed | Needed for every time-based step |
| 8 | `out_of_order_or_non_increasing_ts` | in **arrival order** (`position_id`), `sim_ts` is not later than the latest `sim_ts` already received for that bus and run | Arrival order shows what came late; sorting by `sim_ts` first would hide it |
| 9 | `impossible_jump` | implied speed (`ST_DistanceSphere` / Δ`sim_ts`) > 180 km/h on **both** the leg in and the leg out of a point while the bypass leg is ≤ 180 km/h, or > 180 km/h on the leg in (not right after a jump) | Buses do not exceed ~120 km/h; 180 leaves room for GPS noise. Checking both legs rejects the jump point but not the good point after it |

Speeds use simulated time (`sim_ts`); with wall-clock `dt` every speed would be `speedFactor` times too high.

## Results vs injected faults

| Injected fault | Injected | Rule | Rejected | Share |
|---|---:|---|---:|---:|
| `duplicate` | 1,198 | 4 | 1,177 | 98 % |
| `out_of_order` | 1,178 | 8 | 1,086 | 92 % |
| `late` | 237 | 6 | 309 | 130 % |
| `clock_skew` | 5 buses | 5 | 230 rows (all rows of those buses) | 5 / 5 buses |
| `gps_jump` | 234 | 9 | 222 | 95 % |
| `null_field` | 206 | 1 | 208 | 101 % |
| `zero_island` | 145 | 3 | 143 | 99 % |
| `unknown_bus` | 119 | 2 | 116 | 97 % |
| **Total** | | | **3,491** (3.0 % of 117,921) | |

`silver.position` keeps 114,430 rows (117,921 − 3,491).

## Findings

- **Every injected fault type is caught.** The first version caught 0 out-of-order rows (it sorted by `sim_ts` before comparing) and 0 skewed clocks; fixing both raised rejections from 2,030 to 3,491.
- **False positives on jumps removed.** Checking only the leg *in* rejected 381 rows for 234 jumps, because the good point after a jump also looks like a jump. Checking both legs gives 222.
- **`late_record` over-rejects by ~72 rows.** Likely rows that are both late and out of order, counted under `late` because rule 6 runs first. To be checked row by row.
- **Skewed clocks remove whole buses.** All 230 rows of the 5 skewed buses are rejected, so they have no trajectory (51 buses without data = 46 `no_show` + 5). Alternative: estimate each bus's constant offset and correct `dt` instead of rejecting.
- **Limits.** The comparison is by counts per type; a row-level match (fault log joined to `raw.position` on `bId` and `dt`) would give exact precision and recall per rule.
