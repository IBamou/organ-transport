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
