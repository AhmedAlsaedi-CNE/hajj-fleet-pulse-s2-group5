# Fault-Injection Test Results

End-to-end run of the pipeline on data with injected faults. No shared simulator was provided, so this local run with the course fault profile is the run all results in `docs/report.pdf` come from.

## Setup

| Item | Value |
|---|---|
| Date | 2026-12-17 |
| Simulator | Local copy, course fault profile (`SIM_CONFIG_FILE=/config/course.json`) |
| Speed factor | 30 (`SIM_SPEED_FACTOR=30`), reports every 2 s wall clock on average (`REPORT_MEAN_SEC=2`) |
| Run | One full run (run 2), all 57 plans, 2,044 buses reporting |
| Pipeline | README steps 2.1 to 2.7 on a clean database (`docker compose down -v`) |
| Ground truth | Simulator fault log `/logs/faults.jsonl`, filtered to this run (`wall_ms >= windowStart`) |

How the injected counts were extracted:

```powershell
@'
import json, collections
c = collections.Counter()
for line in open('/logs/faults.jsonl'):
    r = json.loads(line)
    if r['wall_ms'] >= <windowStart of the run> - 5000:
        c[r['fault']] += 1
for k, v in c.most_common():
    print(f"{k:20} {v}")
'@ | docker exec -i hajj-fleet-pulse-sim-1 python -
```


## Milestone 1: Ingestion

| Check | Result |
|---|---|
| Records in `raw.position` | 117,921 |
| Ingester survived faulty data (nulls, duplicates, jumps, unknown buses) | Yes, ran from start to `finished=True` without crashing |
| Run captured from first record to end | Yes |

## Milestone 2: Data quality rules

Rows rejected by `sql/transform/dq_pipeline.sql`, compared with the faults the simulator injected in the same run.

| Injected fault | Injected | Rule | Rejected (old pipeline) | Rejected (new pipeline, 17 Dec) |
|---|---:|---|---:|---:|
| `duplicate` | 1,198 | `duplicate_or_repeated_bus_dt` | 1,176 | **1,177** |
| `out_of_order` | 1,178 | `out_of_order_or_non_increasing_ts` | 0 | **1,086** |
| `late` | 237 | `late_record` | 76 | **309** |
| `clock_skew` | 5 buses | `skewed_clock` | 0 | **230 rows** (all reports of the skewed buses) |
| `gps_jump` | 234 | `impossible_jump` | 381 | **222** |
| `null_field` | 206 | `missing_or_invalid_fields` | 138 | **208** |
| `zero_island` | 145 | `zero_or_out_of_range_coords` | 143 | **143** |
| `unknown_bus` | 119 | `unknown_bus_id` | 116 | **116** |
| **Total rejected** | | | 2,030 | **3,491** |

Check: 117,921 raw − 114,430 silver = 3,491 rejected.

Findings:

- **Out of order**: the old rule sorted by `sim_ts` and then compared with the previous `sim_ts`, which can never fail. The new rule orders by arrival (`position_id`) and compares device time with the latest earlier arrival: 0 → 1,086 of 1,178.
- **Skewed clock**: the new rule flags a bus when at least half of its reports have `|st − dt| ≥ 60 s`. All reports of the 5 skewed buses are rejected (230 rows), so these buses have no clean data.
- **GPS jump**: the old rule also rejected the report after each jump (381 for 234 jumps). The new rule only rejects an isolated point whose incoming and outgoing speeds are both impossible while the bypass speed is normal: 222 of 234, false positives removed.
- **Late**: threshold lowered from 1 h to 30 s (76 → 309). 309 is above the 237 injected; part of the difference is probably records that are both late and out of order. Open point: check overlap with the fault log by `(bId, dt)`.
- Count comparisons only show the totals match; a row-level comparison (join the fault log to `raw.position` on `bId` and `dt`) would give exact precision and recall per rule.

## Milestone 3: Trajectories and zone events

| Check | Result |
|---|---|
| Trajectories (`mob.bus_run`) | 2,039, SRID 32637 |
| Buses without any clean data | 51 = 46 injected `no_show` + 5 skewed-clock buses |
| Trajectories split at gaps (threshold 10 min) | 7 |
| Injected tracker `dropout` faults in this run | 56, each 2 min wall clock = 60 min simulated |
| Dropouts visible as gaps (bus was moving) | 7, all 7 split, matched by bus id |
| False splits at 10 min | 0 (a 5 min threshold would add 9 false splits of 300–360 s) |
| Straight-line distance avoided across gaps | 45.6 km |
| Zone visits (raw periods → merged visits → stops ≥ 30 s) | 13,969 → 11,544 → 8,940 |
| Trip status | 1,632 complete, 235 no pickup stop, 112 no drop-off stop, 60 never reached pickup, 51 no data |
| Complete trips that did not pass their own gate | 16 (simulator injected 36 `wrong_entrance` in this run) |

Gap distribution used to choose the threshold (simulated seconds between consecutive reports of a bus):

| mean | p50 | p90 | p99 | p999 | max |
|---:|---:|---:|---:|---:|---:|
| 64.3 | 60 | 120 | 180 | 240 | 3,720 |

## Behaviour faults (not data-quality rejects)

| Injected | Count | Where it shows |
|---|---:|---|
| `no_show` | 46 | `mob.bus_trip_status` = `no_data` |
| `wrong_entrance` | 36 | `mob.bus_trip_status.used_gate = false` |
| `late_departure` | 130 | Milestone 4 (departure times) |
| `off_route` | 201 | Not checked yet (compare with `path_geom`) |
| `dropout` | 56 | Trajectory gaps (Milestone 3) |

## Note

These numbers come from one full local run at speed factor 30 with the course fault profile. The same README steps can be run against a shared simulator if one is provided.
