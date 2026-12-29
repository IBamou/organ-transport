#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"
SRC=apps/dashboard-ui/src

cat > $SRC/incidents.ts <<'END_INCIDENTS'
import { useEffect, useMemo, useRef, useState } from "react";
import type { Alert, DashboardState } from "@organ/contracts";

export interface Incident {
  id: string;
  alerts: Alert[];
  critical: boolean;
  since: string;
  temperature: number | null;
  backupOn: boolean;
  needsYou: boolean;
}

// Problems that backup cooling cannot fix
const HUMAN = ["SENSOR_FAULT", "OFFLINE", "LID_OPEN", "LOW_BATTERY"];

export function useIncidents(state: DashboardState | null) {
  const trend = useRef(new Map<string, { t: number; rising: boolean }>());
  return useMemo(() => {
    if (!state) return [];
    const list: Incident[] = [];
    for (const c of state.containers) {
      const previous = trend.current.get(c.id);
      if (c.temperature !== null && c.temperature !== previous?.t) {
        trend.current.set(c.id, { t: c.temperature, rising: previous ? c.temperature > previous.t : false });
      }
      const alerts = state.active.filter((a) => a.container_id === c.id && a.type !== "BACKUP_ACTIVE");
      if (!alerts.length) continue;
      const backupOn = Boolean(c.latest?.backupOn);
      const handled = backupOn && !trend.current.get(c.id)?.rising && !alerts.some((a) => HUMAN.includes(a.type));
      list.push({
        id: c.id,
        alerts,
        critical: alerts.some((a) => a.severity === "critical"),
        since: alerts.map((a) => a.started_at).sort()[0],
        temperature: c.temperature,
        backupOn,
        needsYou: !handled,
      });
    }
    // Critical first, then oldest first, so rows do not jump around
    return list.sort((a, b) => Number(b.critical) - Number(a.critical) || a.since.localeCompare(b.since) || a.id.localeCompare(b.id));
  }, [state]);
}

let audio: AudioContext | undefined;
// Browsers only allow sound after the user has clicked the page
window.addEventListener("pointerdown", () => {
  audio ??= new AudioContext();
  audio.resume();
});

function chime() {
  if (!audio) return;
  const gain = audio.createGain();
  const tone = audio.createOscillator();
  gain.gain.setValueAtTime(0.15, audio.currentTime);
  gain.gain.exponentialRampToValueAtTime(0.001, audio.currentTime + 0.6);
  tone.frequency.setValueAtTime(880, audio.currentTime);
  tone.frequency.setValueAtTime(660, audio.currentTime + 0.2);
  tone.connect(gain).connect(audio.destination);
  tone.start();
  tone.stop(audio.currentTime + 0.6);
}

export function useChime(incidents: Incident[]) {
  const [muted, setMuted] = useState(() => localStorage.getItem("muted") === "yes");
  const lastSeen = useRef(new Map<string, number>());
  useEffect(() => {
    const now = Date.now();
    let ring = false;
    for (const i of incidents.filter((x) => x.needsYou)) {
      // Ring only if this container was not in the list during the last minute
      const acknowledged = i.alerts.every((a) => a.acknowledged_at);
      if (!acknowledged && now - (lastSeen.current.get(i.id) ?? 0) > 60000) ring = true;
      lastSeen.current.set(i.id, now);
    }
    if (ring && !muted) chime();
  }, [incidents, muted]);
  const toggle = () => {
    localStorage.setItem("muted", muted ? "no" : "yes");
    setMuted(!muted);
  };
  return [muted, toggle] as const;
}
END_INCIDENTS

cat > $SRC/Alerts.tsx <<'END_ALERTS'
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
END_ALERTS

cat > $SRC/App.tsx <<'END_APP'
import { useEffect, useState } from "react";
import type { DashboardState } from "@organ/contracts";
import Alerts from "./Alerts";
import Analytics from "./Analytics";
import Containers from "./Containers";
import ThemeToggle from "./ThemeToggle";
import { useChime, useIncidents } from "./incidents";

const PAGES = [["containers", "Containers"], ["alerts", "Alerts"], ["analytics", "Analytics"]];
const currentPage = () => location.hash.replace("#/", "") || "containers";

export default function App() {
  const [state, setState] = useState<DashboardState | null>(null);
  const [page, setPage] = useState(currentPage);
  const [selected, setSelected] = useState<string>();
  const incidents = useIncidents(state);
  const [muted, toggleSound] = useChime(incidents);
  const urgent = incidents.filter((i) => i.needsYou).length;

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
      ws.onmessage = (e) => setState(JSON.parse(e.data));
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
  const quiet = { ...state, active: state.active.filter((a) => a.type !== "BACKUP_ACTIVE") };

  return (
    <div className="page">
      <header>
        <h1>Transport Monitoring</h1>
        <span className={`pill ${state.runStatus}`}>{state.runStatus}</span>
        <nav>
          {PAGES.map(([key, label]) => (
            <a key={key} href={`#/${key}`} className={page === key ? "on" : ""}>
              {label}
              {key === "alerts" && urgent > 0 && <span className="badge l2">{urgent}</span>}
            </a>
          ))}
        </nav>
        <button onClick={toggleSound}>{muted ? "🔇 Muted" : "🔊 Sound"}</button>
        <ThemeToggle />
      </header>
      {page === "alerts" ? <Alerts incidents={incidents} onOpen={open} />
        : page === "analytics" ? <Analytics />
        : <Containers state={quiet} selected={selected} onSelect={setSelected} />}
      {page !== "alerts" && urgent > 0 && (
        <div className="toasts">
          <button className="toast l2" onClick={() => (location.hash = "#/alerts")}>
            {urgent === 1 ? "1 container needs" : `${urgent} containers need`} your attention
          </button>
        </div>
      )}
    </div>
  );
}
END_APP

sed -i 's/ORDER BY id DESC LIMIT 200"/ORDER BY id DESC LIMIT 1000"/' apps/monitor-api/src/server.ts

if ! grep -q "backup on" $SRC/Containers.tsx; then
  sed -i 's|{c.latest?.organType ?? "waiting for data"}|&{c.latest?.backupOn ? " · backup on" : ""}|' $SRC/Containers.tsx
fi

if ! grep -q "\.incident" $SRC/index.css; then
  cat >> $SRC/index.css <<'END_CSS'
.group { margin: 0 0 16px; }
.incident { display: grid; grid-template-columns: 110px 70px 1fr auto auto; gap: 12px; align-items: center; padding: 10px 12px; margin-top: 8px; background: var(--raised); border-radius: 10px; border-left: 4px solid var(--warn); }
.incident.l2 { border-left-color: var(--bad); }
.chips { display: flex; flex-wrap: wrap; gap: 6px; }
.pager { margin-top: 12px; }
button:disabled { opacity: .4; cursor: default; }
END_CSS
fi

for app in apps/*; do npx tsc -p "$app"; done
echo "DONE: incidents installed"