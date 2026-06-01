# Portable image for the bq-observatory Streamlit dashboard.
# The data plane (ingestion/detection) is serverless BigQuery scheduled queries — see
# RUNBOOK.md; this image hosts ONLY the dashboard. Runs identically via `docker run` on a VM
# or on Cloud Run. No gcloud SDK is installed — `cli` remediations are display-only in-app.
FROM python:3.12-slim

ENV PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PORT=8080

WORKDIR /app

# Dependencies first (layer caching).
COPY requirements.txt .
RUN pip install -r requirements.txt

# App code + the config/sql it reads at runtime. Paths are resolved via __file__, so the
# working directory does not matter.
COPY app/ ./app/
COPY config/ ./config/
COPY sql/ ./sql/
COPY .streamlit/ ./.streamlit/

# Non-root runtime user with a home dir. On a non-GCP host you can supply credentials by
# mounting your ADC to /home/appuser/.config/gcloud (see deploy/run-docker.sh).
RUN useradd --create-home --uid 1000 appuser && chown -R appuser:appuser /app
USER appuser

EXPOSE 8080
# Shell form so ${PORT} (set by Cloud Run) is expanded at runtime; bind all interfaces.
CMD streamlit run app/streamlit_app.py --server.port=${PORT} --server.address=0.0.0.0
