# Hajj-fleet-pulse
CEN2901 Data Engineering Project - Section 2, Group 5

## 1. Download & Place Files in Exact Paths 

After downloading the project files, place each file in its exact path before running any commands:

* **DDL files (`01...`, `02...`, `03...`):** place inside `hajj-fleet-pulse/sql/ddl/`
* **Data quality & transformation pipeline (`dq_pipeline.sql` and any follow-up transform SQL files):** place inside `hajj-fleet-pulse/sql/transform/`
* **Ingestion & reference Python scripts (`ingester.py`, `load_reference.py`, and `requirements.txt`):** place inside `hajj-fleet-pulse/ingest/`
-
-
-

## 2. Start Services & Install Dependencies

### 2.1: Start the project containers (`hajj-fleet-pulse-db-1` and `hajj-fleet-pulse-sim-1`) from the repository root:
   
at `PowerShell`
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
Get-Content sql\ddl\02_3nf_schema.sql -Raw | docker exec -i hajj-fleet-pulse-db-1 psql -U student -d transit -v ON_ERROR_STOP=1
Get-Content sql\ddl\03_silver_and_dq.sql -Raw | docker exec -i hajj-fleet-pulse-db-1 psql -U student -d transit -v ON_ERROR_STOP=1
```
* Check: Every command exits with no ERROR.

