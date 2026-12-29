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
              <div className="muted organ">{c.latest?.organType ?? "waiting for data"}{c.latest?.backupOn ? " · backup on" : ""}</div>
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
