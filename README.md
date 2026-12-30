# Organ Transport Monitoring

A simulation of monitoring containers used for inter-hospital organ transport.
There are no real containers, and the temperature thresholds are demo values, not clinical limits.

## What it does

- **Simulator:** creates virtual containers that send their state, with manual faults, random faults and scenarios.
- **Monitor:** stores the data, raises alerts and sends backup cooling commands.
- **Dashboard:** container cards, grouped incidents, alert history and analytics.

Containers also switch on backup cooling themselves. The monitor is a second line of defence.

## Architecture

    Simulator API  <-- MQTT (Mosquitto) -->  Monitor API --> TimescaleDB
          |                                       |
    Simulator UI                             Dashboard UI

## Quick start (Docker only)

    docker compose --profile app up --build

| App           | URL                   |
| ------------- | --------------------- |
| Simulator     | http://localhost:5173 |
| Dashboard     | http://localhost:5174 |
| Simulator API | http://localhost:3001 |
| Monitor API   | http://localhost:3002 |

Stop with Ctrl+C, then:

    docker compose --profile app down

## Development

Requires Node.js 22.12 or newer (developed with v26) and Docker.
On Windows, use Docker Desktop with WSL2.

    npm ci                   # first time only
    docker compose up -d     # MQTT broker and database
    npm run dev:all          # APIs and web apps, with live reload

Stop with Ctrl+C, then `docker compose down`.

Do not run the Docker app and `npm run dev:all` at the same time, as they use the same ports.

## Try it

1. Open the simulator, choose **Busy day** and click **Run simulation**.
2. Open the dashboard and click once on the page to allow sound.
3. In the simulator, click **Alert storm**.
4. On the dashboard, open **Alerts** to see what needs you and what the system is handling.

## Troubleshooting

**Port already in use (EADDRINUSE):** stop the Docker app, or kill old development servers:

    docker compose --profile app down
    fuser -k 3001/tcp 3002/tcp 5173/tcp 5174/tcp

**View Docker logs:**

    docker compose --profile app logs --tail 30

**Delete all stored data:**

    docker compose --profile app down -v

## Project layout

    apps/simulator-api    container simulation
    apps/simulator-ui     simulator controls
    apps/monitor-api      alerts, commands, storage
    apps/dashboard-ui     monitoring dashboard
    packages/contracts    shared types and validation
    infra/                broker configuration
    scripts/              old one-time installers (do not rerun)

## Type check

    for app in apps/*; do npx tsc -p "$app"; done

## Limitations

Local development only: the MQTT broker allows anonymous access, the database password is a default,
and the APIs have no authentication.
