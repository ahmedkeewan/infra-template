# Postgres + pgBackRest: WAL archiving runs inside the Postgres container.
# Public or private, never COPY keys into the image.
FROM postgres:17.5
RUN apt-get update \
 && apt-get install -y --no-install-recommends pgbackrest ca-certificates \
 && rm -rf /var/lib/apt/lists/*
