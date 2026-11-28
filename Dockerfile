# The SweepLine batch worker: the simulation plus the queue worker, in one image.
#
#   docker build -t sweepline-worker .
#   docker run --rm -e AZURE_STORAGE_CONNECTION_STRING="..." sweepline-worker
#
# Each container start takes one job from the queue, runs it, stores the result and exits.

FROM node:22-slim

# SweepLine commit to build. Pinned so the simulation never changes under us,
# and part of every result's name (results/<first 7 chars>/<case>/<seed>.json).
ARG SIM_REF=dab316d3e4ae80fd096c95afefe9ecd24e99bb9b

# git to fetch the code; ca-certificates so git trusts GitHub's HTTPS certificate.
# Clearing the apt cache keeps the image smaller.
RUN apt-get update \
 && apt-get install -y --no-install-recommends git ca-certificates \
 && rm -rf /var/lib/apt/lists/*

# ---- The simulation, in /app/sim ----
WORKDIR /app/sim

# Fetch exactly that commit, without the repo's full history.
RUN git init -q \
 && git remote add origin https://github.com/bilal-feroz/SweepLine.git \
 && git fetch -q --depth 1 origin ${SIM_REF} \
 && git checkout -q FETCH_HEAD

# Install the exact dependency versions from package-lock.json.
RUN npm ci --no-audit --no-fund

# ---- The worker, in /app/worker ----
WORKDIR /app/worker

# Package files first, code second: if only the code changes, Docker reuses the
# cached npm ci layer and the rebuild takes seconds.
COPY package.json package-lock.json ./
# --omit=dev skips TypeScript and type definitions (only needed to check code). tsx stays: it runs the worker.
RUN npm ci --omit=dev --no-audit --no-fund
COPY src ./src

# SIM_DIR tells the worker where the simulation is; SIM_REF which version it is.
ENV NODE_ENV=production SIM_DIR=/app/sim SIM_REF=${SIM_REF}

# Don't run as root. The official Node image includes a "node" user.
USER node

CMD ["node", "--import", "tsx", "src/worker.ts"]
