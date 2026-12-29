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
