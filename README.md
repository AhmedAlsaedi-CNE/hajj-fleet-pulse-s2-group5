# Hajj-fleet-pulse
CEN2901 Data Engineering Project - Section 2, Group 5

## 1. Download & Extract Project Files

### make sure the following tools/files are ready on your machine:

1. Docker Desktop (installed and running in the background so docker and docker compose are available)
2. Python 3 (with pip).
3. Git
4. **Project archive** ([hajj-fleet-pulse-se2-group5.zip](https://github.com/user-attachments/files/36516832/hajj-fleet-pulse-se2-group5.zip)) downloaded and extracted
* **Make sure to extract `hajj-fleet-pulse-se2-group5.zip` to get the project folder. All project files are **`already placed in their required paths`** you do not need to move them manually**
- If you only want to view or inspect a single file directly without extracting the archive, you can browse it in the `main` branch of the `hajj-fleet-pulse-se2-group5` repository.

## 2. Start Services & Install Dependencies
Before running the commands below, open **PowerShell** inside the `hajj-fleet-pulse-se2-group5` project folder:

- **From File Explorer:** go to the `hajj-fleet-pulse-se2-group5` folder, right-click; **Open in Terminal** (or **Open PowerShell window here**).
  
### 2.1: Start the project containers (`hajj-fleet-pulse-db-1` and `hajj-fleet-pulse-sim-1`) from the repository root:

✅ If your PowerShell prompt already shows the project path (like the image below), **you do not need to run `cd`**:
<img width="1458" height="123" alt="image" src="https://github.com/user-attachments/assets/bd117057-b8bb-4c4e-9102-6e4bcbe81c68" />


⚠️ If your terminal is **not** in that folder (for example, after extracting a `.zip` archive), navigate into the inner `hajj-fleet-pulse-se2-group5` directory (where `docker-compose.yml` is located) before running `docker compose` commands:

  at `PowerShell`
```PowerShell
  cd hajj-fleet-pulse-se2-group5
```

   **Note:** Make sure **Docker Desktop** is open and running before running the command below; otherwise `docker compose` will fail to connect to the Docker daemon.
   
#### Step 1: Clean up old containers and data

at `PowerShell`
```powershell
docker compose down -v
```
**Warning:** this **deletes the project's database data**. Run it for the first setup or a full reset.

#### Start the containers

at `PowerShell`
```powershell
docker compose up -d
docker compose up -d --force-recreate sim
```

#### Check the status

at `PowerShell`
```powershell
docker compose ps
docker compose exec sim printenv SIM_CONFIG_FILE
```

Expected output 
<img width="1887" height="565" alt="image" src="https://github.com/user-attachments/assets/5d35f8ed-1b23-4702-85e9-cf2e252701ef" />



### 2.2: Install the Python dependencies for ingestion and reference loading:

at `PowerShell`
```PowerShell
pip install -r ingest\requirements.txt
```
* Check: Installation completes without errors.

### 2.3: Run each DDL script in order against the `transit` database:

at `PowerShell`
```powershell
Get-Content sql\ddl\01_raw_and_ref.sql -Raw | docker exec -i hajj-fleet-pulse-se2-group5-db-1 psql -U student -d transit -v ON_ERROR_STOP=1

```
```powershell
Get-Content sql\ddl\02_3nf_schema.sql -Raw | docker exec -i hajj-fleet-pulse-se2-group5-db-1 psql -U student -d transit -v ON_ERROR_STOP=1

```
```powershell
Get-Content sql\ddl\03_silver_and_dq.sql -Raw | docker exec -i hajj-fleet-pulse-se2-group5-db-1 psql -U student -d transit -v ON_ERROR_STOP=1
```
* Check: Every command exits with no ERROR.

### 2.4: Load Reference & 3NF Data

#### 2.4.1: Run the first command to load the reference data, `3NF` tables, and zones into the database. Wait for it to finish before running the second command:
   
at `PowerShell`
```powershell
python ingest\load_reference.py
```
* Note: load_reference.py takes some time to finish, wait for it before running the check query.

#### 2.4.2:  `Once the first command finishes`, run the second command to check the row counts across the reference, 3NF, and zone tables:

at `PowerShell`
```powershell
"SELECT count(*) AS plans_raw FROM ref.plans; SELECT count(*) AS buses_raw FROM ref.buses; SELECT count(*) AS bus_plans_raw FROM ref.bus_plans; SELECT count(*) AS zones_cnt FROM ref.zone; SELECT count(*) AS bus_3nf_cnt FROM ref.bus_3nf;" | docker exec -i hajj-fleet-pulse-se2-group5-db-1 psql -U student -d transit
```
* Check: Reference, 3NF, and zone tables are populated.

### 2.5: Ingest Raw Data

#### 2.5.1: Run the first command to ingest raw data from the simulator into the database.

at `PowerShell`
```powershell
python ingest\ingester.py
```
* **Note** : ingester.py runs in a continuous loop, periodically logging simulator status (such as running=True, finished=False during active streaming, or running=False, finished=True if a previous run has already completed) and inserting incoming batches instead of exiting automatically.
<img width="1125" height="762" alt="image" src="https://github.com/user-attachments/assets/73e3bbd2-b1a1-4ca5-aeb1-16cf0af34f61" />




- Press `Ctrl + C` in PowerShell to stop it once you have collected enough records (or open a new PowerShell window/tab).

#### 2.5.2: Run the check command to verify row counts in `raw.position`, `raw.sim_status`, and `raw.load_audit`.

at `PowerShell`
```
"SELECT count(*) AS pos_cnt FROM raw.position; SELECT count(*) AS status_cnt FROM raw.sim_status; SELECT count(*) AS audit_cnt FROM raw.load_audit;" | docker exec -i hajj-fleet-pulse-se2-group5-db-1  psql -U student -d transit
```
* Check: Rows are recorded in raw.position, raw.sim_status, and raw.load_audit.

 #### 2.5.3: Row-count report and load audit (Milestone 1 deliverable, read-only)
```powershell
Get-Content sql\checks\m1_row_count_report.sql -Raw | docker exec -i hajj-fleet-pulse-se2-group5-db-1 psql -U student -d transit
```
* Check: records per minute vs `activeBuses * 60 / meanSec` (= activeBuses / 5 per second at the default 5 s), `rows_in_audit` equals `rows_in_raw`, and no ingestion gaps while the run was active.

### 2.6: Data Quality & Transformation

#### 2.6.1: Run the first command to clean, validate, and transform raw positions into `silver.position` and log rejected rows into `dq.rejected_position`.

at `PowerShell`
```
Get-Content sql\transform\dq_pipeline.sql -Raw | docker exec -i hajj-fleet-pulse-se2-group5-db-1  psql -U student -d transit -v ON_ERROR_STOP=1
```
* Note: dq_pipeline.sql processes and validates raw rows, so give it time to finish before running the check query.

#### 2.6.2: Once the first command finishes, run the second command to check the row counts in `silver.position` and `dq.rejected_position`, and `inspect dq.summary`

  at `PowerShell`
  ```
"SELECT count(*) AS silver_cnt FROM silver.position; SELECT count(*) AS rejected_cnt FROM dq.rejected_position; SELECT * FROM dq.summary LIMIT 20;" | docker exec -i hajj-fleet-pulse-se2-group5-db-1  psql -U student -d transit
  ```
* Check: Valid rows are loaded into silver.position, invalid rows are recorded in dq.rejected_position, and dq.summary returns hourly rejection counts by reason.
  
#### 2.6.3: Verify that all schemas, tables, and views exist across `raw`, `ref`, `silver`, and `dq`:
at `PowerShell`
```powershell
"SELECT table_schema, table_name, table_type FROM information_schema.tables WHERE table_schema IN ('raw', 'ref', 'silver', 'dq') ORDER BY table_schema, table_name;" | docker exec -i hajj-fleet-pulse-se2-group5-db-1  psql -U student -d transit
```
- Check: Expected tables and `dq.summary` view appear in the output without missing objects.






### 2.7: Trajectories & Zone Events

#### 2.7.1: Gap analysis (read-only, justifies the 10-minute gap threshold)
```powershell
Get-Content sql\checks\m3_00_gap_analysis.sql -Raw | docker exec -i hajj-fleet-pulse-se2-group5-db-1  psql -U student -d transit
```

#### 2.7.2: Build trajectories (`mob.bus_run`)
```powershell
Get-Content sql\transform\04_trajectories.sql -Raw | docker exec -i hajj-fleet-pulse-se2-group5-db-1  psql -U student -d transit -v ON_ERROR_STOP=1
```

#### 2.7.3: Zone events (`mob.zone_area`, `mob.zone_visit`, `mob.bus_zone_summary`, `mob.bus_trip_status`)
```powershell
Get-Content sql\transform\05_zone_events.sql -Raw | docker exec -i hajj-fleet-pulse-se2-group5-db-1  psql -U student -d transit -v ON_ERROR_STOP=1
```
* Check: one trajectory per bus that reported (2044 in a full run) in SRID 32637, and every bus (2090) appears in `mob.bus_trip_status`.

#### 2.7.4: Zone diagnostics (optional, read-only, run AFTER 2.7.3)
```powershell
Get-Content sql\checks\m3_01_zone_diagnostics.sql -Raw | docker exec -i hajj-fleet-pulse-se2-group5-db-1  psql -U student -d transit
```
* Explains the stop threshold (30 s) and the gate check: gate vs pickup distance, dwell times, speed inside zones.

### 2.8: Speed Analysis & Index Performance

Make sure Milestone 3 is completed before running the following commands.

#### 2.8.1: Calculate bus and transport plan average speeds

at `PowerShell`

```powershell
Get-Content sql\analytics\06_speed_analysis.sql -Raw | docker exec -i hajj-fleet-pulse-se2-group5-db-1  psql -U student -d transit -v ON_ERROR_STOP=1
```

* Check: `analytics.bus_speed` and `analytics.plan_speed` views are created, and the five slowest transport plans and zone stop statistics are displayed.

#### 2.8.2: Run index performance benchmarks

at `PowerShell`

```powershell
Get-Content sql\analytics\07_index_performance.sql -Raw | docker exec -i hajj-fleet-pulse-se2-group5-db-1  psql -U student -d transit -v ON_ERROR_STOP=1
```

* Check: Execution plans before and after indexing, execution times, index creation times, and index sizes are displayed.


## AI tools used

As allowed by the course rules, the team used AI assistants. Every team member reviewed the code and can explain every line we submit.

| Tool | Used for |
|---|---|
| Claude (Anthropic) | Milestone 3: `04_trajectories.sql`, `05_zone_events.sql` and the checks in `sql/checks/m3_*`, including choosing and validating the gap threshold and zone margins against the simulator fault log. Milestone 1: `m1_row_count_report.sql`. Docs: `data_quality_report.md` and `fault_test_results.md`. Final report and its cover (`docs/report.pdf`). Guidance for running the stack and testing with the course fault profile. |
| ChatGPT (OpenAI) | Milestone 1: `ingester.py` and `load_reference.py`. Milestone 2: the 3NF schema (`sql/ddl/`), the ER diagram and `dq_pipeline.sql`. Milestone 4: `06_speed_analysis.sql` and `07_index_performance.sql`. |
