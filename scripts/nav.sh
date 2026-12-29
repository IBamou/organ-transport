#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

# Backend: endpoints for the Alerts and Analytics pages
node <<'EOF'
const fs = require("fs");
const file = "apps/monitor-api/src/server.ts";
let code = fs.readFileSync(file, "utf8");
if (!code.includes("/api/analytics")) {
  const marker = "await app.listen(";
  if (!code.includes(marker)) throw new Error("Could not patch server.ts");
  const routes = `app.get("/api/alerts", async () => (await db.query("SELECT * FROM alerts ORDER BY id DESC LIMIT 200")).rows);

app.get("/api/runs", async () => (await db.query(
  "SELECT run_id, min(received_at) AS started FROM telemetry GROUP BY run_id ORDER BY started DESC LIMIT 20",
)).rows);

app.get<{ Params: { runId: string } }>("/api/analytics/:runId", async (req) => {
  const id = [req.params.runId];
  const containerStats = await db.query(\`
    WITH r AS (
      SELECT container_id, temperature, event_time,
             lead(event_time) OVER (PARTITION BY container_id ORDER BY event_time) AS next_time
      FROM telemetry WHERE run_id = $1)
    SELECT container_id, min(temperature)::float AS min, avg(temperature)::float AS avg, max(temperature)::float AS max,
           COALESCE(sum(EXTRACT(EPOCH FROM next_time - event_time))
             FILTER (WHERE temperature < 2 OR temperature > 8), 0)::float AS seconds_out
    FROM r GROUP BY container_id ORDER BY container_id\`, id);
  const alerts = await db.query("SELECT type AS label, count(*)::int AS count FROM alerts WHERE run_id = $1 GROUP BY type ORDER BY count DESC", id);
  const commands = await db.query("SELECT status AS label, count(*)::int AS count FROM commands WHERE run_id = $1 GROUP BY status", id);
  return { containers: containerStats.rows, alerts: alerts.rows, commands: commands.rows };
});

`;
  code = code.replace(marker, () => routes + marker);
  fs.writeFileSync(file, code);
}
EOF

cd apps/dashboard-ui/src

cat > shared.tsx <<'EOF'
import { useEffect, useState } from "react";
import type { Alert } from "@organ/contracts";

export const API = "http://localhost:3002";

const NAMES: Record<string, string> = {
  TEMP_RANGE: "Temperature out of range",
  TEMP_RISING: "Temperature rising",
  COOLING_FAILED: "Cooling failed",
  SENSOR_FAULT: "Sensor fault",
  LID_OPEN: "Lid open",
  LOW_BATTERY: "Low battery",
  OFFLINE: "Connection lost",
  BACKUP_ACTIVE: "Backup cooling on",
};
export const typeName = (type: string) => NAMES[type] ?? type;
export const alertName = (a: Alert) => (a.past ? "Past: " : "") + typeName(a.type);
export const levelOf = (a: Alert) => (a.severity === "critical" ? 2 : 1);

export function AckButton({ alert }: { alert: Alert }) {
  if (alert.acknowledged_at) return <span className="muted">✓ Acknowledged</span>;
  return <button onClick={() => fetch(`${API}/api/alerts/${alert.id}/ack`, { method: "POST" })}>Acknowledge</button>;
}

export function usePoll<T>(path: string) {
  const [data, setData] = useState<T>();
  useEffect(() => {
    let live = true;
    setData(undefined);
    const load = () =>
      fetch(API + path)
        .then((r) => (r.ok ? r.json() : Promise.reject()))
        .then((d: T) => live && setData(d))
        .catch(() => {});
    load();
    const timer = setInterval(load, 2000);
    return () => { live = false; clearInterval(timer); };
  }, [path]);
  return data;
}
EOF

cat > Containers.tsx <<'EOF'
import { useState } from "react";
import type { DashboardState } from "@organ/contracts";
import Chart from "./Chart";
import Commands from "./Commands";
import { AckButton, alertName, levelOf } from "./shared";

const LEVELS = ["Healthy", "Warning", "Critical"];

interface Props {
  state: DashboardState;
  selected?: string;
  onSelect: (id?: string) => void;
}

export default function Containers({ state, selected, onSelect }: Props) {
  const [filter, setFilter] = useState<number | null>(null);
  const [search, setSearch] = useState("");

  const alertsOf = (id: string) => state.active.filter((a) => a.container_id === id);
  const level = (id: string) => Math.max(0, ...alertsOf(id).map(levelOf));
  const count = (l: number) => state.containers.filter((c) => level(c.id) === l).length;
  const visible = state.containers
    .filter((c) => filter === null || level(c.id) === filter)
    .filter((c) => `${c.id} ${c.latest?.organType ?? ""}`.toLowerCase().includes(search.toLowerCase()))
    .sort((a, b) => level(b.id) - level(a.id) || a.id.localeCompare(b.id));
  const current = state.containers.find((c) => c.id === selected);

  return (
    <>
      <div className="tiles">
        <button className={filter === null ? "tile on" : "tile"} onClick={() => setFilter(null)}>
          <strong>{state.containers.length}</strong>All containers
        </button>
        {[2, 1, 0].map((l) => (
          <button key={l} className={`tile l${l} ${filter === l ? "on" : ""}`} onClick={() => setFilter(l)}>
            <strong>{count(l)}</strong>{LEVELS[l]}
          </button>
        ))}
      </div>

      <input className="search" placeholder="Search by ID or organ" value={search} onChange={(e) => setSearch(e.target.value)} />

      {!visible.length && (
        <p className="empty">{state.containers.length ? "No containers match." : "No active run. Start one in the simulator."}</p>
      )}

      <div className="grid">
        {visible.map((c) => {
          const stale = c.latest?.sensorFailed || alertsOf(c.id).some((a) => a.type === "OFFLINE");
          return (
            <button key={c.id} className={`card l${level(c.id)}`} onClick={() => onSelect(c.id)}>
              <div className="row"><b>{c.id}</b><span className={`badge l${level(c.id)}`}>{LEVELS[level(c.id)]}</span></div>
              <div className="muted organ">{c.latest?.organType ?? "waiting for data"}</div>
              <div className={stale ? "temp stale" : "temp"}>{c.temperature === null ? "--" : `${c.temperature.toFixed(1)}°C`}</div>
              <div className="muted">{stale ? "Last known value" : "Current reading"}</div>
              <div className="row muted"><span>Battery {c.latest?.battery ?? "--"}%</span><span>{c.secondsSinceSeen}s ago</span></div>
              <progress max="100" value={c.latest?.battery ?? 0} />
              <div className="muted">
                {alertsOf(c.id).length ? `${alertsOf(c.id).length} active alert(s)` : "No active alerts"}
              </div>
            </button>
          );
        })}
      </div>

      {current && (
        <aside className="drawer">
          <div className="row"><h2>{current.id}</h2><button onClick={() => onSelect(undefined)}>✕ Close</button></div>
          <p className="muted">
            {current.latest?.organType} · Target {current.latest?.targetTemperature ?? "--"}°C · Cooling {current.latest?.coolingPower ?? "--"}%
          </p>
          <Chart id={current.id} />
          <Commands id={current.id} on={current.latest?.backupOn} commands={state.commands} />
          <h3>Active alerts</h3>
          {!alertsOf(current.id).length && <p className="muted">None</p>}
          {alertsOf(current.id).map((a) => (
            <div key={a.id} className="row item">
              <span><span className={`dot l${levelOf(a)}`} />{alertName(a)}</span><AckButton alert={a} />
            </div>
          ))}
        </aside>
      )}
    </>
  );
}
EOF

cat > Alerts.tsx <<'EOF'
import { useState } from "react";
import type { Alert } from "@organ/contracts";
import { AckButton, alertName, levelOf, usePoll } from "./shared";

export default function Alerts() {
  const alerts = usePoll<Alert[]>("/api/alerts");
  const [status, setStatus] = useState("all");
  const [severity, setSeverity] = useState("all");
  const [search, setSearch] = useState("");

  if (!alerts) return <p className="empty">Loading alerts...</p>;

  const rows = alerts
    .filter((a) => status === "all" || (status === "active") === !a.resolved_at)
    .filter((a) => severity === "all" || a.severity === severity)
    .filter((a) => a.container_id.toLowerCase().includes(search.toLowerCase()));

  return (
    <section className="panel">
      <div className="toolbar">
        <select value={status} onChange={(e) => setStatus(e.target.value)}>
          <option value="all">All states</option><option value="active">Active</option><option value="resolved">Resolved</option>
        </select>
        <select value={severity} onChange={(e) => setSeverity(e.target.value)}>
          <option value="all">All severities</option><option value="critical">Critical</option><option value="warning">Warning</option>
        </select>
        <input placeholder="Container ID" value={search} onChange={(e) => setSearch(e.target.value)} />
        <span className="muted">{rows.length} shown (latest 200, all runs)</span>
      </div>
      <table>
        <thead><tr><th>Event time</th><th>Container</th><th>Alert</th><th>State</th><th></th></tr></thead>
        <tbody>
          {rows.map((a) => (
            <tr key={a.id}>
              <td>{new Date(a.started_at).toLocaleTimeString()}</td>
              <td>{a.container_id}</td>
              <td><span className={`dot l${levelOf(a)}`} />{alertName(a)}</td>
              <td>{a.resolved_at ? "Resolved" : "Active"}</td>
              <td><AckButton alert={a} /></td>
            </tr>
          ))}
        </tbody>
      </table>
    </section>
  );
}
EOF

cat > Analytics.tsx <<'EOF'
import { useState } from "react";
import { typeName, usePoll } from "./shared";

interface Count { label: string; count: number }
interface Stats {
  containers: { container_id: string; min: number | null; avg: number | null; max: number | null; seconds_out: number }[];
  alerts: Count[];
  commands: Count[];
}

const degrees = (v: number | null) => (v === null ? "--" : `${v.toFixed(1)}°C`);

function Bars({ title, data, label }: { title: string; data: Count[]; label: (s: string) => string }) {
  const max = Math.max(1, ...data.map((d) => d.count));
  return (
    <section className="panel">
      <h3>{title}</h3>
      {!data.length && <p className="muted">None</p>}
      {data.map((d) => (
        <div key={d.label} className="bar">
          <span>{label(d.label)}</span>
          <div><i style={{ width: `${(d.count / max) * 100}%` }} /></div>
          <b>{d.count}</b>
        </div>
      ))}
    </section>
  );
}

export default function Analytics() {
  const runs = usePoll<{ run_id: string; started: string }[]>("/api/runs");
  const [choice, setChoice] = useState("");
  const runId = choice || runs?.[0]?.run_id;
  const stats = usePoll<Stats>(`/api/analytics/${runId ?? "none"}`);

  if (!runs || !stats) return <p className="empty">Loading analytics...</p>;
  if (!runs.length) return <p className="empty">No data yet. Start a run in the simulator.</p>;

  const total = (list: Count[]) => list.reduce((sum, d) => sum + d.count, 0);
  const affected = stats.containers.filter((c) => c.seconds_out > 0).length;

  return (
    <>
      <div className="toolbar">
        <select value={choice} onChange={(e) => setChoice(e.target.value)}>
          <option value="">Latest run</option>
          {runs.map((r) => <option key={r.run_id} value={r.run_id}>{new Date(r.started).toLocaleString()}</option>)}
        </select>
      </div>

      <div className="tiles">
        <div className="panel tile"><strong>{stats.containers.length}</strong>Containers</div>
        <div className="panel tile"><strong>{affected}</strong>Went out of range</div>
        <div className="panel tile"><strong>{total(stats.alerts)}</strong>Alerts</div>
        <div className="panel tile"><strong>{total(stats.commands)}</strong>Commands</div>
      </div>

      <section className="panel">
        <h3>Temperature by container</h3>
        <table>
          <thead><tr><th>Container</th><th>Min</th><th>Average</th><th>Max</th><th>Time out of range (simulated)</th></tr></thead>
          <tbody>
            {stats.containers.map((c) => (
              <tr key={c.container_id}>
                <td>{c.container_id}</td>
                <td>{degrees(c.min)}</td>
                <td>{degrees(c.avg)}</td>
                <td>{degrees(c.max)}</td>
                <td>{Math.floor(c.seconds_out / 60)}m {Math.round(c.seconds_out % 60)}s</td>
              </tr>
            ))}
          </tbody>
        </table>
      </section>

      <Bars title="Alerts by type" data={stats.alerts} label={typeName} />
      <Bars title="Commands by result" data={stats.commands} label={(s) => s} />
    </>
  );
}
EOF

cat > App.tsx <<'EOF'
import { useEffect, useRef, useState } from "react";
import type { Alert, DashboardState } from "@organ/contracts";
import Alerts from "./Alerts";
import Analytics from "./Analytics";
import Containers from "./Containers";
import { alertName, levelOf } from "./shared";

const PAGES = [["containers", "Containers"], ["alerts", "Alerts"], ["analytics", "Analytics"]];
const currentPage = () => location.hash.replace("#/", "") || "containers";

export default function App() {
  const [state, setState] = useState<DashboardState | null>(null);
  const [page, setPage] = useState(currentPage);
  const [selected, setSelected] = useState<string>();
  const [toasts, setToasts] = useState<Alert[]>([]);
  const lastAlertId = useRef<number | null>(null);

  useEffect(() => {
    const onHash = () => setPage(currentPage());
    window.addEventListener("hashchange", onHash);
    return () => window.removeEventListener("hashchange", onHash);
  }, []);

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
        if (previous === null) return;
        const fresh = next.history.filter((a) => a.id > previous);
        if (!fresh.length) return;
        setToasts((t) => [...fresh, ...t].slice(0, 4));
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

  if (!state) return <p className="empty">Connecting to the monitoring service...</p>;

  const open = (id: string) => { setSelected(id); location.hash = "#/containers"; };

  return (
    <div className="page">
      <header>
        <h1>Transport Monitoring</h1>
        <span className={`pill ${state.runStatus}`}>{state.runStatus}</span>
        <nav>
          {PAGES.map(([key, label]) => (
            <a key={key} href={`#/${key}`} className={page === key ? "on" : ""}>
              {label}
              {key === "alerts" && state.active.length > 0 && <span className="badge l2">{state.active.length}</span>}
            </a>
          ))}
        </nav>
      </header>

      {page === "alerts" ? <Alerts />
        : page === "analytics" ? <Analytics />
        : <Containers state={state} selected={selected} onSelect={setSelected} />}

      <div className="toasts">
        {toasts.map((a) => (
          <button key={a.id} className={`toast l${levelOf(a)}`} onClick={() => open(a.container_id)}>
            <b>{a.container_id}</b> {alertName(a)}
          </button>
        ))}
      </div>
    </div>
  );
}
EOF

if ! grep -q "nav a" index.css; then
cat >> index.css <<'EOF'

header { flex-wrap: wrap; margin-bottom: 20px; border-bottom: 1px solid #334155; padding-bottom: 8px; }
nav { display: flex; gap: 4px; margin-left: auto; }
nav a { display: flex; gap: 6px; align-items: center; padding: 8px 14px; border-radius: 8px; color: #94a3b8; text-decoration: none; }
nav a.on { background: #1e293b; color: #fff; }
.bar { display: grid; grid-template-columns: 200px 1fr 40px; gap: 10px; align-items: center; margin: 8px 0; font-size: 14px; }
.bar div { background: #1e293b; border-radius: 4px; }
.bar i { display: block; height: 10px; background: #38bdf8; border-radius: 4px; }
EOF
fi

cd ../../..
for app in apps/*; do echo "Checking $app"; npx tsc -p "$app"; done
echo "Navigation added."