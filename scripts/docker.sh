#!/usr/bin/env bash
set -e
cd "$(dirname "$0")/.."

cat > .dockerignore <<'END_IGNORE'
**/node_modules
**/dist
.git
scripts
END_IGNORE

cat > Dockerfile <<'END_DOCKERFILE'
FROM node:26-slim AS base
WORKDIR /app
COPY package.json package-lock.json ./
COPY packages/contracts/package.json packages/contracts/
COPY apps/simulator-api/package.json apps/simulator-api/
COPY apps/simulator-ui/package.json apps/simulator-ui/
COPY apps/monitor-api/package.json apps/monitor-api/
COPY apps/dashboard-ui/package.json apps/dashboard-ui/
RUN npm ci
COPY . .

FROM base AS api
USER node

FROM base AS web-build
ARG APP
WORKDIR /app/apps/${APP}
RUN npx vite build

FROM nginx:1.28-alpine AS web
ARG APP
COPY --from=web-build /app/apps/${APP}/dist /usr/share/nginx/html
END_DOCKERFILE

cat > docker-compose.yml <<'END_COMPOSE'
services:
  mosquitto:
    image: eclipse-mosquitto:2
    ports:
      - "127.0.0.1:1883:1883"
    volumes:
      - ./infra/mosquitto.conf:/mosquitto/config/mosquitto.conf:ro
  db:
    image: timescale/timescaledb:latest-pg16
    environment:
      POSTGRES_USER: organ
      POSTGRES_PASSWORD: organ   # local development only
      POSTGRES_DB: organ
    ports:
      - "127.0.0.1:5433:5432"
    volumes:
      - dbdata:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD", "pg_isready", "-h", "127.0.0.1", "-U", "organ", "-d", "organ"]
      interval: 2s
      retries: 30

  # The services below start only with: --profile app
  simulator-api:
    profiles: [app]
    build: { context: ., target: api }
    command: ["npx", "tsx", "apps/simulator-api/src/server.ts"]
    environment:
      MQTT_URL: mqtt://mosquitto:1883
    ports:
      - "127.0.0.1:3001:3001"
    depends_on: [mosquitto]
    restart: on-failure
  monitor-api:
    profiles: [app]
    build: { context: ., target: api }
    command: ["npx", "tsx", "apps/monitor-api/src/server.ts"]
    environment:
      MQTT_URL: mqtt://mosquitto:1883
      DATABASE_URL: postgres://organ:organ@db:5432/organ
    ports:
      - "127.0.0.1:3002:3002"
    depends_on:
      db: { condition: service_healthy }
      mosquitto: { condition: service_started }
    restart: on-failure
  simulator-ui:
    profiles: [app]
    build: { context: ., target: web, args: { APP: simulator-ui } }
    ports:
      - "127.0.0.1:5173:80"
  dashboard-ui:
    profiles: [app]
    build: { context: ., target: web, args: { APP: dashboard-ui } }
    ports:
      - "127.0.0.1:5174:80"

volumes:
  dbdata:
END_COMPOSE

# Pin the database image to the version you are running now
docker compose up -d --wait db
VERSION=$(docker compose exec -T db psql -U organ -d organ -tAc "SELECT extversion FROM pg_extension WHERE extname='timescaledb'")
if [ -n "$VERSION" ]; then
  sed -i "s|timescaledb:latest-pg16|timescaledb:${VERSION}-pg16|" docker-compose.yml
  echo "Database pinned to ${VERSION}-pg16"
fi

if ! grep -q "Run everything with Docker" README.md; then
  cat >> README.md <<'END_README'

## Run everything with Docker
Only Docker is needed. Stop `npm run dev:all` first, as both use the same ports.

    docker compose --profile app up --build     # start
    docker compose --profile app down           # stop

Then open http://localhost:5173 (simulator) and http://localhost:5174 (dashboard).
END_README
fi

docker compose --profile app build
echo "DONE: Docker setup installed"