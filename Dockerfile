# GoblinDock — single-container Proxmox control panel (FastAPI + worker + SPA).
# Base pinned by digest for reproducibility (python:3.13-slim at build time).
FROM python:3.13-slim@sha256:8ecf205d1da0963036b80808e1d91b2a92c6eb305ecf9e663b5b4934e33d0f1f AS base

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_NO_CACHE_DIR=1 \
    GOBLINDOCK_DATA_DIR=/data

# ca-certificates for TLS; openssh-client because ansible shells out to `ssh` to
# reach VMs; libnss-wrapper fakes a passwd entry for the arbitrary runtime uid so
# ssh doesn't bail with "No user exists for uid". SPA libs are committed under
# web/vendor (no build-time downloads).
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates openssh-client libnss-wrapper \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

COPY requirements.txt .
# --require-hashes: refuse to install anything whose artifact hash isn't pinned in
# requirements.txt (supply-chain integrity — a compromised index can't swap a wheel).
RUN pip install --no-cache-dir --require-hashes -r requirements.txt

# Use the hash-locked Ansible distribution for collections without depending on
# Galaxy at build time. Keep only the blocks' collections and their shared library.
COPY collections/requirements.txt ./collections/requirements.txt
RUN pip install --no-cache-dir --require-hashes --no-deps --only-binary=:all: \
        --target /tmp/bundle -r collections/requirements.txt \
    && dest=/usr/share/ansible/collections/ansible_collections \
    && mkdir -p "$dest/ansible" "$dest/community" \
    && for collection in ansible/posix community/general community/docker \
        community/postgresql community/library_inventory_filtering_v1; do \
        mv "/tmp/bundle/ansible_collections/$collection" "$dest/$collection" || exit 1; \
    done \
    && rm -rf /tmp/bundle

# Application + static SPA (React is vendored under web/vendor — no CDN).
COPY app ./app
COPY web ./web
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh

# Non-root by default. Runtime can override the uid (compose `user:`) to match a
# bind-mounted /data + SSH key on the host. /home/appuser is world-writable so an
# overridden uid still has a writable HOME (ssh/ansible scratch space).
RUN useradd -r -u 10001 -m -d /home/appuser appuser \
    && mkdir -p /data \
    && chown -R appuser:appuser /data /app \
    && chmod -R a+rX /app \
    && chmod 0777 /home/appuser \
    && chmod +x /usr/local/bin/docker-entrypoint.sh
USER appuser

# Build identity for the admin Health page (CI passes "<ref>@<sha>"; empty for
# local builds). ARG after USER keeps it out of every cached layer above.
ARG GOBLINDOCK_BUILD=""
ENV HOME=/home/appuser \
    GOBLINDOCK_BUILD=$GOBLINDOCK_BUILD

VOLUME ["/data"]
EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s \
    CMD python -c "import urllib.request,sys; sys.exit(0) if urllib.request.urlopen('http://127.0.0.1:8080/healthz').status==200 else sys.exit(1)" || exit 1

ENTRYPOINT ["docker-entrypoint.sh"]
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8080"]
