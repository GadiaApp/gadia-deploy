# syntax=docker/dockerfile:1
# Built by scripts/build.sh, which gives the "api" and "frontend" sources.

FROM oven/bun:1.5.0@sha256:01967713f1169462f5d7a800801b3371a1061262bb44b9425a9049cee5d8eed8 AS bun

FROM node:24-trixie-slim@sha256:fc3d17e5f2086c620cceb5410af6a7b1e44e6e3079865fbd991101784c896fe6 AS node

# Makes the letters
FROM ghcr.io/typst/typst:0.15.1@sha256:032e292249bcd378480cc7c142cfa324b63ef8aadeb88d7e7230320c4c9c422f AS typst

FROM node AS builder
COPY --from=bun /usr/local/bin/bun /usr/local/bin/bun
WORKDIR /src

FROM builder AS frontend
COPY --from=frontend-source package.json bun.lock ./
RUN bun install --frozen-lockfile
COPY --from=frontend-source . .
RUN bun run build

FROM builder AS api
COPY --from=api-source package.json bun.lock ./
RUN bun install --frozen-lockfile
COPY --from=api-source . .
# The tests are compiled with the rest, and their sources are public
RUN bun run build && rm -rf build/tests && find build -name '*.map' -delete

FROM builder AS dependencies
COPY --from=api-source package.json bun.lock ./
RUN bun install --frozen-lockfile --production

FROM node
ARG APP_VERSION
LABEL org.opencontainers.image.title="Gadia" \
  org.opencontainers.image.version="$APP_VERSION" \
  org.opencontainers.image.source="https://github.com/GadiaApp/gadia-deploy" \
  org.opencontainers.image.licenses="AGPL-3.0-only"
ENV NODE_ENV=production \
  HOST=0.0.0.0 \
  PORT=3333 \
  TZ=Europe/Paris \
  LOG_LEVEL=info \
  DB_PORT=5432 \
  LIMITER_STORE=database \
  STORAGE_DISK=local \
  STORAGE_PATH=/data/files \
  APP_VERSION=$APP_VERSION

# Never used here, and with their own security flaws
RUN rm -rf /usr/local/lib/node_modules /opt/yarn-* \
  /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack /usr/local/bin/yarn /usr/local/bin/yarnpkg

# A new volume takes the owner of this folder
RUN install -d -o node -g node /data /data/files
WORKDIR /app
COPY --from=typst /bin/typst /usr/local/bin/typst
ADD --chmod=644 --checksum=sha256:62c7a1e35f56406896d7aa7ca52d0cc0d272ac022b5d2796e7d6905db8a3636a \
  https://raw.githubusercontent.com/typst/typst/v0.15.1/LICENSE /usr/local/share/doc/typst/LICENSE
ADD --chmod=644 --checksum=sha256:1778244777547c281b6f5fa9fc0c18ab21f8d4491c803f64e09046800f5fcb26 \
  https://raw.githubusercontent.com/typst/typst/v0.15.1/NOTICE /usr/local/share/doc/typst/NOTICE
COPY --from=dependencies /src/node_modules ./node_modules
COPY --from=api /src/build ./
COPY --from=api-source LICENSE ./
COPY --from=frontend /src/dist/gadia/browser ./public
COPY --from=frontend /src/dist/gadia/3rdpartylicenses.txt ./public/licenses.txt
# The command and its files belong to this version: "gadia update" takes them here
COPY --from=deploy-source cli /usr/local/share/gadia/cli
COPY --from=deploy-source compose /usr/local/share/gadia/compose
COPY --from=deploy-source systemd /usr/local/share/gadia/systemd
COPY keys.mjs /usr/local/lib/gadia/
COPY --chmod=755 entrypoint.sh /usr/local/bin/gadia-entrypoint

# The exact sources, as the licence asks. At the end, to keep the cache.
ARG DEPLOY_REVISION
ARG API_REVISION
ARG FRONTEND_REVISION
LABEL org.opencontainers.image.revision="$DEPLOY_REVISION" \
  app.gadia.api.revision="$API_REVISION" \
  app.gadia.frontend.revision="$FRONTEND_REVISION"

USER node
VOLUME /data
EXPOSE 3333
ENTRYPOINT ["gadia-entrypoint"]
CMD ["web"]
