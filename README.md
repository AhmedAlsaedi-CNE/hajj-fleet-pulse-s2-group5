# Hajj-fleet-pulse
CEN2901 Data Engineering Project - Section 2, Group 5

## 1. Download & Place Files in Exact Paths 

### Before running any commands, make sure the following tools/files are installed and running on your machine:

1. Docker Desktop (installed and running in the background so docker and docker compose are available)
2. Python 3 (with pip)
3. Git
4. Download and extract ([hajj-fleet-pulse-student-basic-1.0.0 (1).zip](https://github.com/user-attachments/files/36396796/hajj-fleet-pulse-student-basic-1.0.0.1.zip)) to get the hajj-fleet-pulse/ base folder.

## After downloading the project main file, place each file in its exact path before running any commands:
#### **note**: All project files are already organized on the `main` branch relative to the project root (`hajj-fleet-pulse-s2-group5/`)
* **DDL files (`01...`, `02...`, `03...`):** place inside `hajj-fleet-pulse/sql/ddl/`
* **Data quality & transformation pipeline (`dq_pipeline.sql` and any follow-up transform SQL files):** place inside `hajj-fleet-pulse/sql/transform/`
* **Ingestion & reference Python scripts (`ingester.py`, `load_reference.py`, and `requirements.txt`):** place inside `hajj-fleet-pulse/ingest/`
-
-
-

## 2. Start Services & Install Dependencies
Before running the commands below, open **PowerShell** inside the `hajj-fleet-pulse` project folder:

- **From File Explorer:** Open the `hajj-fleet-pulse` folder, right-click empty space inside it, and select **Open in Terminal** (or **Open PowerShell window here**).
  
### 2.1: Start the project containers (`hajj-fleet-pulse-db-1` and `hajj-fleet-pulse-sim-1`) from the repository root:
   **Note:** Make sure **Docker Desktop** is open and running before running the command below; otherwise `docker compose` will fail to connect to the Docker daemon.
   
after running the Docker, at `PowerShell`
```PowerShell
docker compose up -d
```
* Check: Both containers show an Up status.

### 2.2: Install the Python dependencies for ingestion and reference loading:

at `PowerShell`
```PowerShell
pip install -r ingest\requirements.txt
```
* Check: Installation completes without errors.

### 2.3: Run each DDL script in order against the `transit` database:

at `PowerShell`
```powershell
Get-Content sql\ddl\01_raw_and_ref.sql -Raw | docker exec -i hajj-fleet-pulse-db-1 psql -U student -d transit -v ON_ERROR_STOP=1
```
```powershell
Get-Content sql\ddl\02_3nf_schema.sql -Raw | docker exec -i hajj-fleet-pulse-db-1 psql -U student -d transit -v ON_ERROR_STOP=1
```
```powershell
Get-Content sql\ddl\03_silver_and_dq.sql -Raw | docker exec -i hajj-fleet-pulse-db-1 psql -U student -d transit -v ON_ERROR_STOP=1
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
"SELECT count(*) AS plans_raw FROM ref.plans; SELECT count(*) AS buses_raw FROM ref.buses; SELECT count(*) AS bus_plans_raw FROM ref.bus_plans; SELECT count(*) AS zones_cnt FROM ref.zone; SELECT count(*) AS bus_3nf_cnt FROM ref.bus_3nf;" | docker exec -i hajj-fleet-pulse-db-1 psql -U student -d transit
```
* Check: Reference, 3NF, and zone tables are populated.

### 2.5: Ingest Raw Data

#### 2.5.1: Run the first command to ingest raw data from the simulator into the database.

at `PowerShell`
```powershell
python ingest\ingester.py
```
* Note:`ingester.py` keeps running in a loop and may repeat status logs like `Simulator status saved (running=False, finished=True)` instead of exiting automatically.
<img width="1243" height="142" alt="image" src="https://github.com/user-attachments/assets/14e8e0d4-eb0b-42aa-bfbe-9ff4fef4a598" />

* Press `Ctrl + C` in PowerShell to stop it once ingestion finishes (or `open a new PowerShell window/tab`), then run the check command..
  
#### 2.5.2: `Once the first command finishes or is stopped`, run the second command to check the row counts in raw.position, raw.sim_status and raw.load_audit.

at `PowerShell`
```
"SELECT count(*) AS pos_cnt FROM raw.position; SELECT count(*) AS status_cnt FROM raw.sim_status; SELECT count(*) AS audit_cnt FROM raw.load_audit;" | docker exec -i hajj-fleet-pulse-db-1 psql -U student -d transit
```
* Check: Rows are recorded in raw.position, raw.sim_status, and raw.load_audit.

### 2.6: Data Quality & Transformation

#### 2.6.1: Run the first command to clean, validate, and transform raw positions into `silver.position` and log rejected rows into `dq.rejected_position`.

at `PowerShell`
```
Get-Content sql\transform\dq_pipeline.sql -Raw | docker exec -i hajj-fleet-pulse-db-1 psql -U student -d transit -v ON_ERROR_STOP=1
```
* Note: dq_pipeline.sql processes and validates raw rows, so give it time to finish before running the check query.

#### 2.6.2: Once the first command finishes, run the second command to check the row counts in `silver.position` and `dq.rejected_position`, and `inspect dq.summary`

  at `PowerShell`
  ```
"SELECT count(*) AS silver_cnt FROM silver.position; SELECT count(*) AS rejected_cnt FROM dq.rejected_position; SELECT * FROM dq.summary LIMIT 20;" | docker exec -i hajj-fleet-pulse-db-1 psql -U student -d transit
  ```
* Check: Valid rows are loaded into silver.position, invalid rows are recorded in dq.rejected_position, and dq.summary returns hourly rejection counts by reason.




