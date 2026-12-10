# VocaDB Albums Pipeline

Scrapes Vocaloid albums from [VocaDB](https://vocadb.net), cleans them and loads them into PostgreSQL, orchestrated daily by Apache Airflow.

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
```

## Running the pipeline
Requirements: Docker with Docker Compose (DVC is optional, see below).

1. Create `.env` from the template and replace every `change_me`:
   ```bash
   cp .env.example .env
   openssl rand -hex 16   # use for POSTGRES_PASSWORD / VOCADB_DB_PASSWORD (same value) and in SQL_ALCHEMY_CONN
   openssl rand -hex 32   # use for AIRFLOW__WEBSERVER__SECRET_KEY
   ```
   Set `AIRFLOW_UID` to the output of `id -u`.

2. Build and start everything:
   ```bash
   docker compose up -d --build
   ```
   The first build takes a few minutes (Chromium is installed into the Airflow image).

#### Troubleshooting
   If `airflow-init` fails with `PermissionError`, the `logs/` or `data/` folder is owned by root (Docker creates missing mount folders as root) or `AIRFLOW_UID` does not match `id -u`. Fix the ownership and start again:
   ```bash
   docker compose down
   sudo chown -R $(id -u):$(id -g) logs data
   docker compose up -d
   ```

3. Open http://localhost:8080 (login from `_AIRFLOW_WWW_USER_USERNAME` / `_AIRFLOW_WWW_USER_PASSWORD` in `.env`, `admin` / `admin` by default). The DAG `vocadb_albums_pipeline` is unpaused on startup and immediately runs once. To start another run:
   ```bash
   docker compose exec airflow-scheduler airflow dags trigger vocadb_albums_pipeline
   ```

4. Check the result:
   ```bash
   docker compose exec airflow-scheduler airflow dags list-runs -d vocadb_albums_pipeline
   docker compose exec postgres psql -U airflow -d vocadb_albums -c "SELECT COUNT(*) FROM albums;"
   ```

Stop with `docker compose down` (add `-v` to also delete the database).

### Running steps manually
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
- task logs in `logs/dag_id=vocadb_albums_pipeline/`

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
