
# Milestone 4: Speed Analysis and Index Performance

## Objective

Analyze bus travel speeds, identify the five slowest
transport plans, and evaluate database index performance.

## Dataset

- Total GPS records: 154,000
- Registered buses: 2,090
- Analyzed bus trajectories: 2,044
- Transport plans: 57
- Total traveled distance: 63,853.3 km
- Completed trips: 1,917

## Part 1: Speed Analysis

File: 06_speed_analysis.sql

Average speed was calculated by dividing trajectory
distance by observed duration, excluding tracking gaps.

Two analytical views were created:

- analytics.bus_speed
- analytics.plan_speed

### Results

- Minimum bus average speed: 14.82 km/h
- Maximum bus average speed: 62.83 km/h

### Five Slowest Transport Plans

| Plan ID (shortened) | Buses | Average Speed (km/h) |
|---|---:|---:|
| 3fd4851c | 18 | 16.05 |
| b353a07d | 21 | 16.65 |
| 8a8d01e9 | 22 | 16.67 |
| f43c4008 | 30 | 20.31 |
| ca9818c7 | 31 | 21.29 |

The average entrance stop duration for these plans
ranged from 3.95 to 5.34 minutes.

Entrance delays may contribute to lower average speeds,
but further analysis is required to establish causation.

## Part 2: Index Performance

File: 07_index_performance.sql

An isolated benchmark table was created to evaluate
index performance without modifying existing team tables.

Three queries were tested using:

EXPLAIN (ANALYZE, BUFFERS)

### Benchmark Results

| Query | Before (ms) | After (ms) | Time Reduction |
|---|---:|---:|---:|
| Bus and run lookup | 6.434 | 0.056 | 99.13% |
| Spatial search within 200 m | 467.561 | 17.160 | 96.33% |
| Speed greater than 5 | 18.955 | 18.231 | 3.82% |

### Index Creation Costs

| Index | Creation Time (ms) | Size (kB) |
|---|---:|---:|
| B-tree: bus and run | 80.665 | 6128 |
| GiST: spatial geometry | 150.782 | 6248 |
| B-tree: speed | 58.251 | 3408 |
| Total | 289.698 | 15784 |

## Findings

- The bus lookup query was approximately 115 times faster.
- The spatial query was approximately 27 times faster.
- The speed query continued to use a parallel sequential
  scan because most records satisfied the condition.
- Index effectiveness depends on query selectivity.
- Indexes require additional storage and creation time.
- Execution times represent a single benchmark run
  and may vary between executions.

## Execution Order

1. Complete Milestones 1, 2, and 3.
2. Execute 06_speed_analysis.sql.
3. Execute 07_index_performance.sql.

## Conclusion

Milestone 4 successfully generated bus and plan speed
metrics and demonstrated the benefits and limitations
of database indexing using simulated Hajj fleet data.
