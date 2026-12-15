# Hajj-fleet-pulse
CEN2901 Data Engineering Project - Section 2, Group 5

### 1. Download & Place Files in Exact Paths 

After downloading the project files, place each file in its exact path before running any commands:

* **DDL files (`01...`, `02...`, `03...`):** place inside `hajj-fleet-pulse/sql/ddl/`
* **Data quality & transformation pipeline (`dq_pipeline.sql` and any follow-up transform SQL files):** place inside `hajj-fleet-pulse/sql/transform/`
* **Ingestion & reference Python scripts (`ingester.py`, `load_reference.py`, and `requirements.txt`):** place inside `hajj-fleet-pulse/ingest/`
-
-
-
                                                                                                  بعدين نكتب باقي خطوات التشغيل هنا بعد milestone3,4  

-
-
-

### 2. Start Services & Install Dependencies

1. Start the project containers (`hajj-fleet-pulse-db-1` and `hajj-fleet-pulse-sim-1`) from the repository root:

```powershell
docker compose up -d

