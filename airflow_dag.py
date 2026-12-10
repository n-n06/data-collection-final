import logging
from datetime import datetime, timedelta

from airflow import DAG
from airflow.operators.python import PythonOperator

from src.cleaner import clean
from src.loader import load
from src.scraper import scrape

log = logging.getLogger(__name__)


def scrape_task():
    path = scrape()
    log.info("scraping finished: %s", path)
    return path


def clean_task(ti):
    path = clean(ti.xcom_pull(task_ids="scrape"))
    log.info("cleaning finished: %s", path)
    return path


def load_task(ti):
    total = load(ti.xcom_pull(task_ids="clean"))
    log.info("loading finished, %d rows in albums table", total)


default_args = {
    "owner": "airflow",
    "retries": 2,
    "retry_delay": timedelta(minutes=5),
}

with DAG(
    dag_id="vocadb_albums_pipeline",
    default_args=default_args,
    start_date=datetime(2026, 11, 29, 0, 0, 0),
    schedule="@daily",
    catchup=False, # run backfills
    max_active_runs=1,
    tags=["vocadb", "scraping"],
) as dag:
    scrape_op = PythonOperator(task_id="scrape", python_callable=scrape_task, execution_timeout=timedelta(minutes=30))
    clean_op = PythonOperator(task_id="clean", python_callable=clean_task)
    load_op = PythonOperator(task_id="load", python_callable=load_task)

    scrape_op >> clean_op >> load_op
