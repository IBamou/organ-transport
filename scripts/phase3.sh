#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"
mkdir -p apps/monitor-api/src

cat > docker-compose.yml <<'EOF'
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
volumes:
  dbdata:
EOF

# Mark replayed (buffered) readings so B can tell old data from live data
node <<'EOF'
const fs = require("fs");
function patch(file, find, replace) {
  const code = fs.readFileSync(file, "utf8");
  if (code.includes("buffered")) return;
  if (!code.includes(find)) throw new Error(`Could not patch ${file}`);
  fs.writeFileSync(file, code.replace(find, () => replace));
}
patch("packages/contracts/src/index.ts",
  "  sensorFailed: z.boolean(),\n});",
  "  sensorFailed: z.boolean(),\n  buffered: z.boolean().optional(),\n});");
patch("apps/simulator-api/src/container.ts",
  "return this.buffer.splice(0);",
  "const out = this.buffer.splice(0);\n    out.forEach((m, i) => (m.buffered = i < out.length - 1));\n    return out;");

const pkg = JSON.parse(fs.readFileSync("package.json", "utf8"));
pkg.scripts["dev:monitor"] = "npm run dev -w monitor-api";
pkg.scripts["dev:all"] = 'concurrently "npm run dev:simulator" "npm run dev:monitor"';
fs.writeFileSync("package.json", JSON.stringify(pkg, null, 2) + "\n");
EOF

cat > apps/monitor-api/package.json <<'EOF'
{
  "name": "monitor-api",
  "version": "0.1.0",
  "type": "module",
  "scripts": { "dev": "tsx watch src/server.ts" },
  "dependencies": { "@organ/contracts": "*", "fastify": "^5", "mqtt": "^5", "pg": "^8" },
  "devDependencies": { "@types/pg": "^8" }
}
EOF

cat > apps/monitor-api/src/db.ts <<'EOF'
import pg from "pg";

export const db = new pg.Pool({
  connectionString: process.env.DATABASE_URL ?? "postgres://organ:organ@localhost:5433/organ",
});

export async function initDb() {
  await db.query(`
    CREATE EXTENSION IF NOT EXISTS timescaledb;
    CREATE TABLE IF NOT EXISTS telemetry (
      event_time timestamptz NOT NULL,
      received_at timestamptz NOT NULL DEFAULT now(),
      run_id text NOT NULL,
      container_id text NOT NULL,
      seq int NOT NULL,
      temperature real,
      data jsonb NOT NULL,
      UNIQUE (run_id, container_id, seq, event_time)
    );
    SELECT create_hypertable('telemetry', 'event_time', if_not_exists => TRUE);
    CREATE TABLE IF NOT EXISTS alerts (
      id serial PRIMARY KEY,
      run_id text NOT NULL,
      container_id text NOT NULL,
      type text NOT NULL,
      severity text NOT NULL,
      past boolean NOT NULL DEFAULT false,
      started_at timestamptz NOT NULL,
      resolved_at timestamptz
    );
  `);
  // Live state is rebuilt on startup, so close anything left open
  await db.query("UPDATE alerts SET resolved_at = GREATEST(now(), started_at) WHERE resolved_at IS NULL");
}
EOF

cat > apps/monitor-api/src/monitor.ts <<'EOF'
import type { SimulationStatusMessage, Telemetry } from "@organ/contracts";
import { db } from "./db";

interface Container {
  id: string;
  lastSeen: number;
  lastSeq: number;
  latest?: Telemetry;
  temperature?: number;
  open: Set<string>;
  pastAlertId?: number;
}

export const containers = new Map<string, Container>();
let run: SimulationStatusMessage | undefined;

const outOfRange = (t: number) => t < 2 || t > 8;

async function setAlert(c: Container, type: string, severity: string, active: boolean, at: Date) {
  if (active === c.open.has(type)) return; // no change
  if (active) {
    await db.query(
      "INSERT INTO alerts (run_id, container_id, type, severity, started_at) VALUES ($1,$2,$3,$4,$5)",
      [run!.runId, c.id, type, severity, at],
    );
    c.open.add(type);
    console.log(`🚨 ${severity.toUpperCase()} ${c.id} ${type}`);
  } else {
    await db.query(
      `UPDATE alerts SET resolved_at = GREATEST($4::timestamptz, started_at)
       WHERE run_id=$1 AND container_id=$2 AND type=$3 AND resolved_at IS NULL`,
      [run!.runId, c.id, type, at],
    );
    c.open.delete(type);
    console.log(`✅ resolved ${c.id} ${type}`);
  }
}

async function closeContainer(c: Container) {
  for (const type of [...c.open]) await setAlert(c, type, "", false, new Date());
  containers.delete(c.id);
}

export async function onStatus(next: SimulationStatusMessage) {
  if (run && run.runId !== next.runId) {
    for (const c of [...containers.values()]) await closeContainer(c);
  }
  const resumed = run?.status === "paused" && next.status === "running";
  run = next.status === "idle" ? undefined : next;

  for (const c of [...containers.values()]) {
    if (!next.containerIds.includes(c.id)) await closeContainer(c);
    else if (resumed) c.lastSeen = Date.now();
  }
  for (const id of next.containerIds) {
    if (!containers.has(id)) containers.set(id, { id, lastSeen: Date.now(), lastSeq: 0, open: new Set() });
  }
}

export async function onTelemetry(t: Telemetry) {
  const c = containers.get(t.containerId);
  if (!c || t.runId !== run?.runId) return;

  const saved = await db.query(
    `INSERT INTO telemetry (event_time, run_id, container_id, seq, temperature, data)
     VALUES ($1,$2,$3,$4,$5,$6) ON CONFLICT DO NOTHING`,
    [t.eventTime, t.runId, t.containerId, t.seq, t.temperature, t],
  );
  if (!saved.rowCount) return; // duplicate

  const at = new Date(t.eventTime);
  c.lastSeen = Date.now();
  await setAlert(c, "OFFLINE", "critical", false, new Date());

  // Old data: record the excursion as history, never as a live alert
  if (t.buffered) {
    if (t.temperature === null || !outOfRange(t.temperature)) return;
    if (c.pastAlertId) {
      await db.query("UPDATE alerts SET resolved_at=$2 WHERE id=$1", [c.pastAlertId, at]);
    } else {
      const res = await db.query(
        `INSERT INTO alerts (run_id, container_id, type, severity, past, started_at, resolved_at)
         VALUES ($1,$2,'TEMP_RANGE','critical',true,$3,$3) RETURNING id`,
        [t.runId, c.id, at],
      );
      c.pastAlertId = res.rows[0].id;
      console.log(`🕘 PAST INCIDENT ${c.id} temperature was out of range while offline`);
    }
    return;
  }

  if (t.seq <= c.lastSeq) return;
  c.pastAlertId = undefined;
  c.lastSeq = t.seq;
  c.latest = t;

  await setAlert(c, "SENSOR_FAULT", "critical", t.sensorFailed, at);
  await setAlert(c, "COOLING_FAILED", "warning", t.coolingFailed, at);
  await setAlert(c, "LID_OPEN", "warning", t.lidOpen, at);
  await setAlert(c, "LOW_BATTERY", "warning", t.battery < 20, at);

  // With no sensor the temperature is unknown, so leave temperature alerts as they are
  if (t.temperature !== null) {
    const rising = c.temperature !== undefined && t.temperature >= c.temperature;
    await setAlert(c, "TEMP_RANGE", "critical", outOfRange(t.temperature), at);
    await setAlert(c, "TEMP_RISING", "warning", t.temperature > 6 && t.temperature <= 8 && rising, at);
    c.temperature = t.temperature;
  }
}

export async function checkOffline() {
  if (run?.status !== "running") return;
  const limit = (run.sendIntervalSeconds ?? 5) * 3000;
  for (const c of containers.values()) {
    if (Date.now() - c.lastSeen > limit) await setAlert(c, "OFFLINE", "critical", true, new Date());
  }
}
EOF

cat > apps/monitor-api/src/server.ts <<'EOF'
import Fastify from "fastify";
import mqtt from "mqtt";
import { Telemetry } from "@organ/contracts";
import { db, initDb } from "./db";
import { checkOffline, containers, onStatus, onTelemetry } from "./monitor";

await initDb();

// Handle one thing at a time, in arrival order
let queue: Promise<unknown> = Promise.resolve();
const enqueue = (job: () => Promise<unknown>) => {
  queue = queue.then(job).catch((err) => console.error(err.message));
};

const client = mqtt.connect(process.env.MQTT_URL ?? "mqtt://localhost:1883");
client.on("connect", () => {
  client.subscribe(["simulation/status", "containers/+/telemetry"], { qos: 1 });
  console.log("Monitor connected to MQTT");
});
client.on("error", (err) => console.error("MQTT error:", err.message));
client.on("message", (topic, payload) => {
  enqueue(async () => {
    const message = JSON.parse(payload.toString());
    if (topic === "simulation/status") return onStatus(message);
    const parsed = Telemetry.safeParse(message);
    if (parsed.success) return onTelemetry(parsed.data);
    console.warn("Invalid message on", topic);
  });
});
setInterval(() => enqueue(checkOffline), 1000);

const app = Fastify();
app.get("/api/containers", async () =>
  [...containers.values()].map((c) => ({ id: c.id, alerts: [...c.open], latest: c.latest })),
);
app.get("/api/alerts", async () => (await db.query("SELECT * FROM alerts ORDER BY id DESC LIMIT 100")).rows);
await app.listen({ port: 3002, host: "0.0.0.0" });
console.log("Monitor API on http://localhost:3002");
EOF

npm install
docker compose up -d --wait
echo "Phase 3 ready."