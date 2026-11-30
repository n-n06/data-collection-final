# itch.io Games Pipeline

Scrapes indie games from [itch.io](https://itch.io/games/top-rated), cleans them and loads them into PostgreSQL, orchestrated daily by Apache Airflow.

## Website
itch.io is an indie game marketplace. Its browse pages are rendered with JavaScript and load more games through infinite scroll. The scraper uses headless Chromium (Playwright) to scroll the top-rated list of 10 genres and collects title, author, genre, price, discount, rating, rating count and supported platforms.

## Structure
```
airflow_dag.py           Airflow DAG: scrape -> clean -> load (@daily, 2 retries)
src/scraper.py           Playwright scraper        -> data/raw_games.json
src/cleaner.py           pandas cleaning           -> data/clean_games.csv
src/loader.py            upsert into table `games`
sql/schema.sql           table schema
docker/init-db.sql       creates the scraped data database
docker-compose.yml       Postgres + Airflow (webserver, scheduler)
analysis/analysis.ipynb  analysis of the cleaned dataset
```

## Running the pipeline
Requirements: Docker with Docker Compose.

1. Create `.env` from the template and replace every `change_me`:
   ```bash
   cp .env.example .env
   openssl rand -hex 16   # use for POSTGRES_PASSWORD / ITCH_IO_DB_PASSWORD (same value) and in SQL_ALCHEMY_CONN
   openssl rand -hex 32   # use for AIRFLOW__WEBSERVER__SECRET_KEY
   ```
   Set `AIRFLOW_UID` to the output of `id -u`.

2. Build and start everything:
   ```bash
   docker compose up -d --build
   ```
   The first build takes a few minutes (Chromium is installed into the Airflow image).

3. Open http://localhost:8080 (login `admin` / `admin`). The DAG `itch_games_pipeline` is unpaused on startup and immediately runs once. To start another run:
   ```bash
   docker compose exec airflow-scheduler airflow dags trigger itch_games_pipeline
   ```

4. Check the result:
   ```bash
   docker compose exec airflow-scheduler airflow dags list-runs -d itch_games_pipeline
   docker compose exec postgres psql -U airflow -d itch_io_games -c "SELECT COUNT(*) FROM games;"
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
- `data/raw_games.json` — ~720 raw records (72 per genre)
- `data/clean_games.csv` — ~540 unique games after cleaning
- table `games` in the `itch_io_games` database with the same rows
- task logs in `logs/dag_id=itch_games_pipeline/`

## Analysis
The notebook reads `clean_games.csv` from its working directory. In Google Colab, upload `data/clean_games.csv` via the Files panel and run all cells. Locally:
```bash
pip install -r analysis/requirements.txt
cp data/clean_games.csv analysis/
jupyter notebook analysis/analysis.ipynb
```
