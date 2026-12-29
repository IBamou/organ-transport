import { useEffect, useRef, useState } from "react";
import type { Alert, DashboardState, MonitoredContainer } from "@organ/contracts";
import Chart from "./Chart";
import Commands from "./Commands";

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
          <Commands id={current.id} on={current.latest?.backupOn} commands={state.commands} />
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
