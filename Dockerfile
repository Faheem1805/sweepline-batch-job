# Container that runs one SweepLine simulation case.
#   docker build -t sweepline-sim .
#   docker run --rm -e CASE=reference -e SEED=1000 -v "$PWD/out:/out" sweepline-sim

FROM node:22-slim

# SweepLine commit to build. Pinned so the simulation never changes under us,
# and part of every result's name later on.
ARG SIM_REF=dab316d3e4ae80fd096c95afefe9ecd24e99bb9b

# git to fetch the code; ca-certificates so git trusts GitHub's HTTPS certificate.
# Clearing the apt cache keeps the image smaller.
RUN apt-get update \
 && apt-get install -y --no-install-recommends git ca-certificates \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /app/sim

# Fetch exactly that commit, without the repo's full history.
RUN git init -q \
 && git remote add origin https://github.com/bilal-feroz/SweepLine.git \
 && git fetch -q --depth 1 origin ${SIM_REF} \
 && git checkout -q FETCH_HEAD

# Install the exact dependency versions from package-lock.json.
RUN npm ci --no-audit --no-fund

# Default job; override with -e at run time. SIM_REF is kept so the
# running container knows which simulation version it is.
ENV CASE=reference SEED=1000 SIM_REF=${SIM_REF}

# Run one case and write <case>-<seed>.json into /out.
CMD ["sh", "-c", "mkdir -p /out && node --import tsx scripts/study-case.ts case=$CASE seed=$SEED out=/out/$CASE-$SEED.json"]
