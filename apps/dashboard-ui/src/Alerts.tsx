import { useState } from "react";
import type { Alert } from "@organ/contracts";
import type { Incident } from "./incidents";
import { AckButton, API, alertName, levelOf, typeName, usePoll } from "./shared";

const PAGE_SIZE = 20;
const QUICK = [["all", "All"], ["critical", "Critical"], ["warning", "Warning"], ["unack", "Unacknowledged"]];
const degrees = (v: number | null) => (v === null ? "--" : `${v.toFixed(1)}°C`);

function Group({ title, items, onOpen }: { title: string; items: Incident[]; onOpen: (id: string) => void }) {
  const ack = (i: Incident) =>
    i.alerts.filter((a) => !a.acknowledged_at).forEach((a) => fetch(`${API}/api/alerts/${a.id}/ack`, { method: "POST" }));
  return (
    <section className="panel group">
      <h3>{title} ({items.length})</h3>
      {!items.length && <p className="muted">Nothing here</p>}
      {items.map((i) => (
        <div key={i.id} className={`incident l${i.critical ? 2 : 1}`}>
          <button onClick={() => onOpen(i.id)}>{i.id}</button>
          <b>{degrees(i.temperature)}</b>
          <span className="chips">
            {i.alerts.map((a) => <span key={a.id} className={`badge l${levelOf(a)}`}>{typeName(a.type)}</span>)}
            {i.backupOn && <span className="badge">Backup on</span>}
          </span>
          <span className="muted">since {new Date(i.since).toLocaleTimeString()}</span>
          {i.alerts.every((a) => a.acknowledged_at)
            ? <span className="muted">✓ Acknowledged</span>
            : <button onClick={() => ack(i)}>Acknowledge</button>}
        </div>
      ))}
    </section>
  );
}

export default function Alerts({ incidents, onOpen }: { incidents: Incident[]; onOpen: (id: string) => void }) {
  const alerts = usePoll<Alert[]>("/api/alerts");
  const [filter, setFilter] = useState({ quick: "all", status: "all", type: "all", minutes: 0, search: "" });
  const [page, setPage] = useState(0);
  const change = (next: Partial<typeof filter>) => { setFilter({ ...filter, ...next }); setPage(0); };

  const all = alerts ?? [];
  const rows = all
    .filter((a) => filter.quick === "all" || (filter.quick === "unack" ? !a.acknowledged_at : a.severity === filter.quick))
    .filter((a) => filter.status === "all" || (filter.status === "active") === !a.resolved_at)
    .filter((a) => filter.type === "all" || a.type === filter.type)
    .filter((a) => !filter.minutes || Date.now() - Date.parse(a.started_at) < filter.minutes * 60000)
    .filter((a) => a.container_id.toLowerCase().includes(filter.search.toLowerCase()));
  const pages = Math.max(1, Math.ceil(rows.length / PAGE_SIZE));
  const current = Math.min(page, pages - 1);

  return (
    <>
      <Group title="Needs you" items={incidents.filter((i) => i.needsYou)} onOpen={onOpen} />
      <Group title="System is handling it" items={incidents.filter((i) => !i.needsYou)} onOpen={onOpen} />
      <section className="panel">
        <h3>History</h3>
        <div className="toolbar">
          {QUICK.map(([key, label]) => (
            <button key={key} className={filter.quick === key ? "primary" : ""} onClick={() => change({ quick: key })}>{label}</button>
          ))}
          <select value={filter.status} onChange={(e) => change({ status: e.target.value })}>
            <option value="all">All states</option><option value="active">Active</option><option value="resolved">Resolved</option>
          </select>
          <select value={filter.type} onChange={(e) => change({ type: e.target.value })}>
            <option value="all">All types</option>
            {[...new Set(all.map((a) => a.type))].map((t) => <option key={t} value={t}>{typeName(t)}</option>)}
          </select>
          <select value={filter.minutes} onChange={(e) => change({ minutes: Number(e.target.value) })}>
            <option value={0}>Any time</option><option value={15}>Last 15 min</option><option value={60}>Last hour</option><option value={1440}>Last 24 hours</option>
          </select>
          <input placeholder="Container ID" value={filter.search} onChange={(e) => change({ search: e.target.value })} />
        </div>
        <table>
          <thead><tr><th>Event time</th><th>Container</th><th>Alert</th><th>State</th><th></th></tr></thead>
          <tbody>
            {rows.slice(current * PAGE_SIZE, (current + 1) * PAGE_SIZE).map((a) => (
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
        <div className="row pager">
          <span className="muted">{alerts ? `${rows.length} alerts` : "Loading..."}</span>
          <span className="row">
            <button disabled={current === 0} onClick={() => setPage(current - 1)}>Previous</button>
            <span className="muted">Page {current + 1} of {pages}</span>
            <button disabled={current >= pages - 1} onClick={() => setPage(current + 1)}>Next</button>
          </span>
        </div>
      </section>
    </>
  );
}
