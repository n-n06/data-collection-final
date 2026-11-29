# itch.io Games Pipeline

## Website
https://itch.io/games/top-rated — itch.io's indie game catalogue. The browse page is rendered with JavaScript and loads more games via infinite scroll. The scraper walks the top-rated list for 10 genres.

## Structure
```
airflow_dag.py         Airflow DAG: scrape -> clean -> load (@daily)
src/scraper.py         Playwright (headless Chromium) scraper -> data/raw_games.json
src/cleaner.py         pandas cleaning -> data/clean_games.csv
src/loader.py          upsert into PostgreSQL table `games`
sql/schema.sql         table schema
docker/init-db.sql     creates the `itch` database next to Airflow's metadata DB
analysis/analysis.ipynb
```

## Run with Airflow (Docker)
```bash
echo "AIRFLOW_UID=$(id -u)" > .env
docker compose up -d --build
```
UI: http://localhost:8080 (admin / admin). The DAG `itch_games_pipeline` is unpaused on start and triggers one run.

```bash
docker compose exec airflow-scheduler airflow dags trigger itch_games_pipeline
docker compose exec postgres psql -U airflow -d itch -c "SELECT COUNT(*) FROM games;"
```

## Run scraping manually
Inside the container:
```bash
docker compose exec airflow-scheduler python -m src.scraper
docker compose exec airflow-scheduler python -m src.cleaner
docker compose exec airflow-scheduler python -m src.loader
```
Locally (Postgres from compose must be running):
```bash
pip install -r requirements.txt && playwright install chromium
python -m src.scraper && python -m src.cleaner && python -m src.loader
```

## Analysis
```bash
pip install -r analysis/requirements.txt
jupyter notebook analysis/analysis.ipynb
```

## Expected output
- `data/raw_games.json` — ~720 raw records
- `data/clean_games.csv` — 500+ unique games
- PostgreSQL table `games` in database `itch`
