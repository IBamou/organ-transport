#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"
mkdir -p apps/dashboard-ui/src

# Shared types for the dashboard
if ! grep -q "DashboardState" packages/contracts/src/index.ts; then
cat >> packages/contracts/src/index.ts <<'EOF'

export interface Alert {
  id: number;
  container_id: string;
  type: string;
  severity: "critical" | "warning";
  past: boolean;
  started_at: string;
  resolved_at: string | null;
  acknowledged_at: string | null;
}

export interface MonitoredContainer {
  id: string;
  temperature: number | null;
  secondsSinceSeen: number;
  latest: Telemetry | null;
}

export interface DashboardState {
  runStatus: SimulationState["status"];
  containers: MonitoredContainer[];
  active: Alert[];
  history: Alert[];
}
EOF
fi

if ! grep -q "getRun" apps/monitor-api/src/monitor.ts; then
  printf '\nexport const getRun = () => run;\n' >> apps/monitor-api/src/monitor.ts
fi

cat > apps/monitor-api/src/server.ts <<'EOF'
import Fastify from "fastify";
import cors from "@fastify/cors";
import websocket from "@fastify/websocket";
import mqtt from "mqtt";
import { Telemetry, type DashboardState } from "@organ/contracts";
import { db, initDb } from "./db";
import { checkOffline, containers, getRun, onStatus, onTelemetry } from "./monitor";

await initDb();
await db.query("ALTER TABLE alerts ADD COLUMN IF NOT EXISTS acknowledged_at timestamptz");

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

async function getState(): Promise<DashboardState> {
  const active = await db.query("SELECT * FROM alerts WHERE resolved_at IS NULL ORDER BY id DESC");
  const history = await db.query("SELECT * FROM alerts ORDER BY id DESC LIMIT 30");
  return {
    runStatus: getRun()?.status ?? "idle",
    containers: [...containers.values()].map((c) => ({
      id: c.id,
      temperature: c.temperature ?? null,
      secondsSinceSeen: Math.round((Date.now() - c.lastSeen) / 1000),
      latest: c.latest ?? null,
    })),
    active: active.rows,
    history: history.rows,
  };
}

const app = Fastify();
await app.register(cors, { origin: "http://localhost:5174" });
await app.register(websocket);

const clients = new Set<{ send(data: string): void }>();
app.get("/ws", { websocket: true }, (socket) => {
  clients.add(socket);
  socket.on("close", () => clients.delete(socket));
});
setInterval(async () => {
  if (!clients.size) return;
  try {
    const message = JSON.stringify(await getState());
    clients.forEach((c) => c.send(message));
  } catch (err) {
    console.error("Broadcast failed:", err);
  }
}, 1000);

app.get("/api/state", getState);

app.post<{ Params: { id: string } }>("/api/alerts/:id/ack", async (req) => {
  await db.query("UPDATE alerts SET acknowledged_at = now() WHERE id = $1", [Number(req.params.id)]);
  return { ok: true };
});

app.get<{ Params: { id: string } }>("/api/containers/:id/history", async (req) => {
  const res = await db.query(
    `SELECT event_time, temperature FROM telemetry
     WHERE run_id = $1 AND container_id = $2 AND temperature IS NOT NULL
     ORDER BY event_time DESC LIMIT 120`,
    [getRun()?.runId ?? "", req.params.id],
  );
  return res.rows.reverse();
});

await app.listen({ port: 3002, host: "0.0.0.0" });
console.log("Monitor API on http://localhost:3002");
EOF

cat > apps/dashboard-ui/package.json <<'EOF'
{
  "name": "dashboard-ui",
  "version": "0.1.0",
  "private": true,
  "type": "module",
  "scripts": { "dev": "vite" },
  "dependencies": { "@organ/contracts": "*", "react": "^18", "react-dom": "^18" },
  "devDependencies": { "@types/react": "^18", "@types/react-dom": "^18", "@vitejs/plugin-react": "^6", "vite": "^8" }
}
EOF

cp apps/simulator-ui/tsconfig.json apps/dashboard-ui/tsconfig.json

cat > apps/dashboard-ui/vite.config.ts <<'EOF'
import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

export default defineConfig({ plugins: [react()], server: { port: 5174, strictPort: true } });
EOF

cat > apps/dashboard-ui/index.html <<'EOF'
<!doctype html>
<html lang="en">
  <head><meta charset="UTF-8" /><title>Transport Monitoring</title></head>
  <body><div id="root"></div><script type="module" src="/src/main.tsx"></script></body>
</html>
EOF

cat > apps/dashboard-ui/src/main.tsx <<'EOF'
import ReactDOM from "react-dom/client";
import App from "./App";
import "./index.css";

ReactDOM.createRoot(document.getElementById("root")!).render(<App />);
EOF

cat > apps/dashboard-ui/src/Chart.tsx <<'EOF'
import { useEffect, useState } from "react";

export default function Chart({ id }: { id: string }) {
  const [points, setPoints] = useState<number[]>([]);

  useEffect(() => {
    let current = true;
    setPoints([]);
    const load = () =>
      fetch(`http://localhost:3002/api/containers/${id}/history`)
        .then((r) => r.json())
        .then((rows: { temperature: number }[]) => current && setPoints(rows.map((r) => r.temperature)))
        .catch(() => {});
    load();
    const timer = setInterval(load, 2000);
    return () => { current = false; clearInterval(timer); };
  }, [id]);

  const min = Math.min(0, ...points);
  const max = Math.max(10, ...points);
  const y = (t: number) => 190 - ((t - min) / (max - min)) * 180;
  const line = points.map((t, i) => `${(i / Math.max(1, points.length - 1)) * 600},${y(t)}`).join(" ");

  return (
    <div className="panel">
      <h3>{id} temperature (limits 2°C and 8°C)</h3>
      <svg viewBox="0 0 600 200" width="100%">
        {[2, 8].map((t) => <line key={t} x1="0" x2="600" y1={y(t)} y2={y(t)} stroke="#ef4444" strokeDasharray="6" />)}
        <polyline points={line} fill="none" stroke="#38bdf8" strokeWidth="2" />
      </svg>
    </div>
  );
}
EOF

cat > apps/dashboard-ui/src/App.tsx <<'EOF'
import { useEffect, useRef, useState } from "react";
import type { Alert, DashboardState } from "@organ/contracts";
import Chart from "./Chart";

const ack = (id: number) => fetch(`http://localhost:3002/api/alerts/${id}/ack`, { method: "POST" });

export default function App() {
  const [state, setState] = useState<DashboardState | null>(null);
  const [toasts, setToasts] = useState<Alert[]>([]);
  const [selected, setSelected] = useState<string>();
  const lastAlertId = useRef<number | null>(null);

  useEffect(() => {
    let ws: WebSocket;
    let retry: number;
    let closed = false;
    const connect = () => {
      ws = new WebSocket("ws://localhost:3002/ws");
      ws.onmessage = (e) => {
        const next: DashboardState = JSON.parse(e.data);
        setState(next);
        const previous = lastAlertId.current;
        lastAlertId.current = Math.max(previous ?? 0, ...next.history.map((a) => a.id));
        if (previous === null) return; // don't notify old alerts on page load
        const fresh = next.history.filter((a) => a.id > previous);
        if (!fresh.length) return;
        setToasts((t) => [...fresh, ...t].slice(0, 5));
        window.setTimeout(() => setToasts((t) => t.filter((a) => !fresh.some((f) => f.id === a.id))), 6000);
      };
      ws.onclose = () => {
        if (closed) return;
        setState(null);
        retry = window.setTimeout(connect, 1000);
      };
    };
    connect();
    return () => { closed = true; clearTimeout(retry); ws.close(); };
  }, []);

  if (!state) return <p>Connecting to the monitoring service...</p>;

  const alertsOf = (id: string) => state.active.filter((a) => a.container_id === id);
  const rank = (id: string) =>
    alertsOf(id).some((a) => a.severity === "critical") ? 2 : alertsOf(id).length ? 1 : 0;
  const sorted = [...state.containers].sort((a, b) => rank(b.id) - rank(a.id) || a.id.localeCompare(b.id));

  return (
    <div>
      <h1>Transport Monitoring <small>({state.runStatus})</small></h1>
      <p>{state.containers.length} containers · {state.active.length} active alerts</p>

      <div className="toasts">
        {toasts.map((a) => (
          <div key={a.id} className={`toast ${a.severity}`}>
            {a.past ? "Past incident: " : ""}{a.container_id} {a.type}
          </div>
        ))}
      </div>

      {!state.containers.length && <p>No active run. Start one in the simulator.</p>}
      <div className="grid">
        {sorted.map((c) => (
          <div key={c.id} className={`card level${rank(c.id)}`} onClick={() => setSelected(c.id)}>
            <b>{c.id} {c.latest?.organType}</b>
            <div className="temp">
              {c.temperature === null || c.latest?.sensorFailed ? "--" : `${c.temperature.toFixed(2)}°C`}
            </div>
            {c.latest?.sensorFailed && <div>Last known: {c.temperature?.toFixed(2) ?? "none"}°C</div>}
            <div>Battery {c.latest?.battery ?? "?"}%</div>
            <div>Last seen {c.secondsSinceSeen}s ago</div>
            {alertsOf(c.id).map((a) => <span key={a.id} className={`tag ${a.severity}`}>{a.type}</span>)}
          </div>
        ))}
      </div>

      {selected && state.containers.some((c) => c.id === selected) && <Chart id={selected} />}

      <div className="panel">
        <h3>Recent alerts</h3>
        <table>
          <thead><tr><th>Container</th><th>Alert</th><th>Severity</th><th>State</th><th></th></tr></thead>
          <tbody>
            {state.history.map((a) => (
              <tr key={a.id}>
                <td>{a.container_id}</td>
                <td>{a.type}{a.past ? " (past)" : ""}</td>
                <td>{a.severity}</td>
                <td>{a.resolved_at ? "resolved" : "active"}</td>
                <td>{a.acknowledged_at ? "✓ acknowledged" : <button onClick={() => ack(a.id)}>Acknowledge</button>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
}
EOF

cat > apps/dashboard-ui/src/index.css <<'EOF'
body { background: #0b1120; color: #f8fafc; font-family: system-ui, sans-serif; padding: 20px; }
button { cursor: pointer; padding: 4px 10px; border-radius: 6px; border: 1px solid #475569; background: #334155; color: #fff; }
.grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(220px, 1fr)); gap: 16px; }
.card, .panel { background: #1e293b; border: 2px solid #334155; border-radius: 12px; padding: 16px; }
.card { cursor: pointer; }
.card.level1 { border-color: #f59e0b; }
.card.level2 { border-color: #ef4444; box-shadow: 0 0 16px #ef444455; }
.panel { margin-top: 20px; }
.temp { font-size: 32px; font-weight: bold; margin: 8px 0; }
.tag { display: inline-block; font-size: 11px; padding: 2px 8px; border-radius: 99px; margin: 6px 4px 0 0; }
.critical { background: #b91c1c; }
.warning { background: #b45309; }
.toasts { position: fixed; top: 16px; right: 16px; display: grid; gap: 8px; }
.toast { padding: 12px 16px; border-radius: 8px; font-weight: bold; }
table { width: 100%; text-align: left; border-collapse: collapse; }
td, th { padding: 6px; border-bottom: 1px solid #334155; }
EOF

node <<'EOF'
const fs = require("fs");
const pkg = JSON.parse(fs.readFileSync("package.json", "utf8"));
pkg.scripts["dev:dashboard"] = "npm run dev -w dashboard-ui";
pkg.scripts["dev:all"] = 'concurrently "npm run dev:simulator" "npm run dev:monitor" "npm run dev:dashboard"';
fs.writeFileSync("package.json", JSON.stringify(pkg, null, 2) + "\n");
EOF

npm install @fastify/cors @fastify/websocket -w monitor-api
npm install
docker compose up -d --wait
echo "Phase 4 ready."