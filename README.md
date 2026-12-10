# VocaDB Albums Pipeline

Scrapes Vocaloid albums from [VocaDB](https://vocadb.net), cleans them and loads them into PostgreSQL, orchestrated daily by Apache Airflow.

## Quick setup (recommended)
The only requirement is **Docker** (Docker Desktop on Windows/macOS, Docker Engine on Linux). Everything else runs in containers.

Run one script from the project folder:

**Linux / macOS**
```bash
git clone https://github.com/n-n06/data-collection-final.git
cd data-collection-final
bash scripts/setup.sh
```

**Windows (PowerShell)**
```powershell
git clone https://github.com/n-n06/data-collection-final.git
cd data-collection-final
powershell -ExecutionPolicy Bypass -File scripts\setup.ps1
```

The script does every step automatically:
1. checks that Docker and Docker Compose are installed and starts Docker if it is not running
2. creates `.env` from `.env.example` (or adds missing settings to an existing one) and checks that it is consistent
3. sets `AIRFLOW_UID` to your user id (50000 on Windows)
4. creates `logs/` and `data/` and fixes their owner if needed
5. picks free ports if 8080 or 5432 are already used
6. builds the image and starts PostgreSQL + Airflow (`docker compose up -d --build`, 5-10 minutes the first time)
7. checks that both databases exist
8. waits until the Airflow UI, the scheduler and the DAG are ready
9. waits for the first DAG run and checks that the `albums` table has data

At the end it prints a green **SETUP COMPLETE** banner with the Airflow URL. If anything goes wrong, it stops with a red **SETUP FAILED** banner that says which step failed and how to fix it.

| Setting | Value |
|---|---|
| Airflow UI | http://localhost:8080 (the script prints the port if it had to change it) |
| Airflow login | `admin` / `admin` |
| PostgreSQL | `localhost:5432`, user `airflow`, password `airflow` |

Options: `--reset` / `-Reset` deletes the containers and the database first (fresh start), `--no-wait` / `-NoWait` skips waiting for the first DAG run. Running the script again is safe.

Stop everything with `docker compose down` (add `-v` to also delete the database).

> During presentation, I used catchup=True to enable backfills, but since running it now would cause >10 DAG runs, I set it to False 

### Manual setup (alternative)
```bash
cp .env.example .env                       # the default values work as they are
sed -i "s/^AIRFLOW_UID=.*/AIRFLOW_UID=$(id -u)/" .env   # on macOS: sed -i ''  ; on Windows: AIRFLOW_UID=50000
mkdir -p logs data
docker compose up -d --build
```
Then open http://localhost:8080 and log in with `admin` / `admin`. The DAG `vocadb_albums_pipeline` is unpaused on startup and runs immediately. If `airflow-init` fails with `PermissionError`, run `sudo chown -R $(id -u):$(id -g) logs data` and start again.

### Useful commands
```bash
docker compose exec airflow-scheduler airflow dags trigger vocadb_albums_pipeline      # start another run
docker compose exec airflow-scheduler airflow dags list-runs -d vocadb_albums_pipeline # list runs
docker compose exec postgres psql -U airflow -d vocadb_albums -c "SELECT COUNT(*) FROM albums;"
```

## Website
VocaDB is a community database of Vocaloid and other voice-synthesizer music. Its search page is a JavaScript single-page app: the album table is rendered in the browser and pages are switched with the pagination buttons without reloading the page. The scraper uses headless Chromium (Playwright) to open the album search sorted by total rating, reads the table and clicks **Next** until 300 albums are collected. For each album it collects the name, English name, producers, vocalists, disc type, release date, event, rating and number of votes.

## Structure
```
airflow_dag.py           Airflow DAG: scrape -> clean -> load (@daily, 2 retries)
src/scraper.py           Playwright scraper        -> data/raw_albums.json
src/cleaner.py           pandas cleaning           -> data/clean_albums.csv
src/loader.py            upsert into table `albums`
sql/schema.sql           table schema
docker/init-db.sql       creates the scraped data database
docker-compose.yml       Postgres + Airflow (webserver, scheduler)
analysis/analysis.ipynb  analysis of the cleaned dataset
scripts/setup.sh         one-command setup for Linux / macOS
scripts/setup.ps1        one-command setup for Windows
```

## Running steps manually
Each step can be run on its own inside the container:
```bash
docker compose exec airflow-scheduler python -m src.scraper
docker compose exec airflow-scheduler python -m src.cleaner
docker compose exec airflow-scheduler python -m src.loader
```

## Expected output
- `data/raw_albums.json` — 300 raw records (30 pages × 10 albums)
- `data/clean_albums.csv` — 300 unique albums after cleaning
- table `albums` in the `vocadb_albums` database with the same rows
- task logs in `logs/dag_id=vocadb_albums_pipeline/run_id=.../task_id=.../attempt=1.log` (committed to the repo as proof of the runs; `:` in run ids is replaced with `-` so the paths are valid on Windows)

## Data versioning (DVC)
`data/clean_albums.csv` is versioned with [DVC](https://dvc.org) instead of git: git only stores the small pointer file `data/clean_albums.csv.dvc`, and the CSV versions live in the local DVC cache (`.dvc/cache`).

DVC is optional and only used locally (no remote is configured). The pipeline does not depend on it: a fresh clone has no CSV, and the first DAG run creates it.

Save a new version after a pipeline run:
```bash
dvc status                    # shows if the CSV changed
dvc add data/clean_albums.csv
git add data/clean_albums.csv.dvc
git commit -m "update dataset"
```

List and restore versions:
```bash
git log --oneline -- data/clean_albums.csv.dvc
git checkout <commit> -- data/clean_albums.csv.dvc && dvc checkout data/clean_albums.csv
git checkout HEAD -- data/clean_albums.csv.dvc && dvc checkout data/clean_albums.csv   # back to latest
```

## Analysis
The notebook reads `clean_albums.csv` from its working directory (the file is created by the pipeline in `data/`). In Google Colab, upload `data/clean_albums.csv` via the Files panel and run all cells. Locally:
```bash
pip install -r analysis/requirements.txt
cp data/clean_albums.csv analysis/
jupyter notebook analysis/analysis.ipynb
```
