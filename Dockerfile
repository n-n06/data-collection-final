FROM apache/airflow:2.10.5-python3.12

ENV PLAYWRIGHT_BROWSERS_PATH=/opt/playwright

COPY requirements.txt /requirements.txt
RUN pip install --no-cache-dir -r /requirements.txt

USER root
RUN PYTHONPATH=/home/airflow/.local/lib/python3.12/site-packages python -m playwright install --with-deps chromium \
    && chmod -R a+rX /opt/playwright \
    && rm -rf /var/lib/apt/lists/*
USER airflow
