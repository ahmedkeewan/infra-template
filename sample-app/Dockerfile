FROM python:3.13-slim
# curl is for the compose healthcheck.
RUN apt-get update && apt-get install -y --no-install-recommends curl && rm -rf /var/lib/apt/lists/* \
 && pip install --no-cache-dir "psycopg[binary]>=3.2,<4"
WORKDIR /app
COPY app.py .
USER nobody
CMD ["python", "app.py", "api"]
