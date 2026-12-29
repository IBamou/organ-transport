#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

cat > apps/dashboard-ui/src/App.tsx <<'EOF'
import { useEffect, useRef, useState } from "react";
import type { Alert, DashboardState, MonitoredContainer } from "@organ/contracts";
import Chart from "./Chart";

const NAMES: Record<string, string> = {
  TEMP_RANGE: "Temperature out of range",
  TEMP_RISING: "Temperature rising",
  COOLING_FAILED: "Cooling failed",
  SENSOR_FAULT: "Sensor fault",
  LID_OPEN: "Lid open",
  LOW_BATTERY: "Low battery",
  OFFLINE: "Connection lost",
};
const LEVELS = ["Healthy", "Warning", "Critical"];
const name = (a: Alert) => (a.past ? "Past: " : "") + (NAMES[a.type] ?? a.type);
const ack = (id: number) => fetch(`http://localhost:3002/api/alerts/${id}/ack`, { method: "POST" });

export default function App() {
  const [state, setState] = useState<DashboardState | null>(null);
  const [toasts, setToasts] = useState<Alert[]>([]);
  const [selected, setSelected] = useState<string>();
  const [filter, setFilter] = useState<number | null>(null);
  const [search, setSearch] = useState("");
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

  const alertsOf = (id: string) => state.active.filter((a) => a.container_id === id);
  const level = (id: string) =>
    alertsOf(id).some((a) => a.severity === "critical") ? 2 : alertsOf(id).length ? 1 : 0;
  const count = (l: number) => state.containers.filter((c) => level(c.id) === l).length;

  const visible = state.containers
    .filter((c) => filter === null || level(c.id) === filter)
    .filter((c) => `${c.id} ${c.latest?.organType ?? ""}`.toLowerCase().includes(search.toLowerCase()))
    .sort((a, b) => level(b.id) - level(a.id) || a.id.localeCompare(b.id));

  const current = state.containers.find((c) => c.id === selected);
  const offline = (id: string) => alertsOf(id).some((a) => a.type === "OFFLINE");
  const stale = (c: MonitoredContainer) => offline(c.id) || c.latest?.sensorFailed;

  const ackButton = (a: Alert) =>
    a.acknowledged_at ? <span className="muted">✓ Acknowledged</span>
      : <button onClick={() => ack(a.id)}>Acknowledge</button>;

  return (
    <div className="page">
      <header>
        <h1>Transport Monitoring</h1>
        <span className={`pill ${state.runStatus}`}>{state.runStatus}</span>
      </header>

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

      <input className="search" placeholder="Search by ID or organ" value={search}
        onChange={(e) => setSearch(e.target.value)} />

      {!visible.length && (
        <p className="empty">{state.containers.length ? "No containers match." : "No active run. Start one in the simulator."}</p>
      )}

      <div className="grid">
        {visible.map((c) => (
          <button key={c.id} className={`card l${level(c.id)}`} onClick={() => setSelected(c.id)}>
            <div className="row"><b>{c.id}</b><span className={`badge l${level(c.id)}`}>{LEVELS[level(c.id)]}</span></div>
            <div className="muted organ">{c.latest?.organType ?? "waiting for data"}</div>
            <div className={stale(c) ? "temp stale" : "temp"}>
              {c.temperature === null ? "--" : `${c.temperature.toFixed(1)}°C`}
            </div>
            <div className="muted">{stale(c) ? "Last known value" : "Current reading"}</div>
            <div className="row muted">
              <span>Battery {c.latest?.battery ?? "--"}%</span><span>{c.secondsSinceSeen}s ago</span>
            </div>
            <progress max="100" value={c.latest?.battery ?? 0} />
            <div className="tags">
              {alertsOf(c.id).map((a) => <span key={a.id} className={`badge l${a.severity === "critical" ? 2 : 1}`}>{name(a)}</span>)}
            </div>
          </button>
        ))}
      </div>

      <section className="panel">
        <h3>Recent alerts</h3>
        <table>
          <thead><tr><th>Time</th><th>Container</th><th>Alert</th><th>State</th><th></th></tr></thead>
          <tbody>
            {state.history.map((a) => (
              <tr key={a.id}>
                <td>{new Date(a.started_at).toLocaleTimeString()}</td>
                <td>{a.container_id}</td>
                <td><span className={`dot l${a.severity === "critical" ? 2 : 1}`} />{name(a)}</td>
                <td>{a.resolved_at ? "Resolved" : "Active"}</td>
                <td>{ackButton(a)}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </section>

      {current && (
        <aside className="drawer">
          <div className="row"><h2>{current.id}</h2><button onClick={() => setSelected(undefined)}>✕ Close</button></div>
          <p className="muted">
            {current.latest?.organType} · Target {current.latest?.targetTemperature ?? "--"}°C ·
            Cooling {current.latest?.coolingPower ?? "--"}%
          </p>
          <Chart id={current.id} />
          <h3>Active alerts</h3>
          {!alertsOf(current.id).length && <p className="muted">None</p>}
          {alertsOf(current.id).map((a) => (
            <div key={a.id} className="row item">
              <span><span className={`dot l${a.severity === "critical" ? 2 : 1}`} />{name(a)}</span>{ackButton(a)}
            </div>
          ))}
        </aside>
      )}

      <div className="toasts">
        {toasts.map((a) => (
          <button key={a.id} className={`toast l${a.severity === "critical" ? 2 : 1}`} onClick={() => setSelected(a.container_id)}>
            <b>{a.container_id}</b> {name(a)}
          </button>
        ))}
      </div>
    </div>
  );
}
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

  const min = Math.floor(Math.min(0, ...points));
  const max = Math.ceil(Math.max(10, ...points));
  const y = (t: number) => 190 - ((t - min) / (max - min)) * 180;
  const line = points.map((t, i) => `${30 + (i / Math.max(1, points.length - 1)) * 370},${y(t)}`).join(" ");

  return (
    <svg viewBox="0 0 400 200" width="100%">
      <rect x="30" width="370" y={y(8)} height={y(2) - y(8)} fill="#22c55e" opacity="0.1" />
      {[min, 2, 8, max].map((t, i) => (
        <text key={i} x="0" y={y(t) + 4} fontSize="11" fill="#94a3b8">{t}°</text>
      ))}
      <polyline points={line} fill="none" stroke="#38bdf8" strokeWidth="2" />
    </svg>
  );
}
EOF

# One shared look for both apps
cat > apps/dashboard-ui/src/index.css <<'EOF'
* { box-sizing: border-box; }
body { margin: 0; padding: 24px; background: #0b1120; color: #e2e8f0; font-family: system-ui, sans-serif; }
button, input, select { font: inherit; font-size: 14px; color: inherit; background: #1e293b; border: 1px solid #334155; border-radius: 8px; padding: 8px 12px; }
button { cursor: pointer; }
button:hover { filter: brightness(1.25); }
button.active { background: #f59e0b; color: #000; }
button.primary { background: #2563eb; border-color: #2563eb; }
h1 { font-size: 22px; }
.page { max-width: 1280px; margin: auto; }
header, .row { display: flex; justify-content: space-between; align-items: center; gap: 8px; }
header { justify-content: flex-start; }
.muted { color: #94a3b8; font-size: 13px; }
.organ { text-transform: capitalize; text-align: left; }
.pill, .badge { font-size: 11px; font-weight: 600; padding: 3px 8px; border-radius: 99px; background: #334155; }
.pill.running { background: #15803d; }
.pill.paused { background: #b45309; }
.badge.l0 { background: #14532d; }
.badge.l1, .toast.l1 { background: #b45309; }
.badge.l2, .toast.l2 { background: #b91c1c; }
.tiles { display: grid; grid-template-columns: repeat(auto-fit, minmax(150px, 1fr)); gap: 12px; margin-bottom: 16px; }
.tile { text-align: left; padding: 14px 16px; }
.tile strong { display: block; font-size: 28px; }
.tile.l2 strong { color: #f87171; }
.tile.l1 strong { color: #fbbf24; }
.tile.l0 strong { color: #4ade80; }
.tile.on { border-color: #38bdf8; }
.search { width: 100%; max-width: 320px; margin-bottom: 16px; }
.grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(260px, 1fr)); gap: 16px; }
.card { display: flex; flex-direction: column; gap: 6px; align-items: stretch; background: #131c2e; border: 1px solid #334155; border-top: 4px solid #22c55e; border-radius: 14px; padding: 16px; }
.card.l1 { border-top-color: #f59e0b; }
.card.l2, .card.critical { border-color: #ef4444; box-shadow: 0 0 18px #ef444440; }
.temp { font-size: 38px; font-weight: 700; margin-top: 8px; }
.temp.stale { color: #64748b; }
.critical .temp { color: #f87171; }
.tags { display: flex; flex-wrap: wrap; gap: 4px; min-height: 20px; }
progress { width: 100%; height: 8px; accent-color: #38bdf8; }
.panel { margin-top: 24px; background: #131c2e; border: 1px solid #334155; border-radius: 14px; padding: 16px; overflow-x: auto; }
table { width: 100%; border-collapse: collapse; text-align: left; font-size: 14px; }
th, td { padding: 8px; border-bottom: 1px solid #1e293b; }
.dot { display: inline-block; width: 8px; height: 8px; margin-right: 8px; border-radius: 99px; background: #f59e0b; }
.dot.l2 { background: #ef4444; }
.drawer { position: fixed; top: 0; right: 0; bottom: 0; width: min(440px, 100%); overflow-y: auto; padding: 24px; background: #111a2b; border-left: 1px solid #334155; box-shadow: -12px 0 32px #0008; }
.item { padding: 8px 0; border-bottom: 1px solid #1e293b; }
.toasts { position: fixed; bottom: 16px; left: 16px; display: grid; gap: 8px; }
.toast { text-align: left; border: none; }
.empty { text-align: center; color: #94a3b8; padding: 40px; }
.setup { max-width: 440px; margin: 32px auto; display: grid; gap: 14px; background: #131c2e; border: 1px solid #334155; border-radius: 14px; padding: 24px; }
.field { display: grid; gap: 4px; font-size: 13px; color: #94a3b8; }
.toolbar { display: flex; flex-wrap: wrap; gap: 12px; align-items: center; margin-bottom: 20px; }
.actions { display: grid; grid-template-columns: 1fr 1fr; gap: 6px; margin-top: 8px; }
EOF

cp apps/dashboard-ui/src/index.css apps/simulator-ui/src/index.css
npx tsc -p apps/dashboard-ui
echo "UI updated."