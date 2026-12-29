import { useEffect, useState } from "react";
import type { OrganType, SimulationState } from "@organ/contracts";
import ThemeToggle from "./ThemeToggle";

const API = "http://localhost:3001";
const ORGANS: OrganType[] = ["kidney", "liver", "heart", "lung"];
const LEVELS = ["off", "calm", "normal", "chaos"] as const;
const send = async (path: string, body?: object, method = "POST") => {
  const res = await fetch(API + path, {
    method,
    headers: body ? { "Content-Type": "application/json" } : undefined,
    body: body ? JSON.stringify(body) : undefined,
  });
  if (!res.ok) alert("Request rejected. Check the values you entered.");
};
const FIELDS = [
  ["containerCount", "Containers", 1, 100, ""],
  ["startTemperature", "Starting temperature", -5, 15, "°C"],
  ["targetTemperature", "Target temperature", 0, 10, "°C"],
  ["outsideTemperature", "Outside temperature", -10, 45, "°C"],
  ["sendIntervalSeconds", "Send state every", 1, 60, " s"],
  ["speed", "Simulation speed", 1, 20, "x"],
] as const;
const BASE = { containerCount: 4, startTemperature: 4, targetTemperature: 4, outsideTemperature: 25, sendIntervalSeconds: 5, speed: 10 };
const PRESETS = [
  { name: "Small demo", level: "off", values: BASE },
  { name: "Busy day", level: "normal", values: { ...BASE, containerCount: 20, outsideTemperature: 32 } },
  { name: "Stress test", level: "chaos", values: { ...BASE, containerCount: 60, outsideTemperature: 40, sendIntervalSeconds: 2 } },
] as const;
const SCENARIOS = [
  ["cooling", "Cooling failure on 3"],
  ["network", "Network outage"],
  ["storm", "Alert storm"],
  ["reset", "Fix everything"],
] as const;
const FAULTS = [
  ["lid", "lidOpen", "Open lid", "Close lid", "Lid open"],
  ["cooling", "coolingFailed", "Fail cooling", "Fix cooling", "Cooling failed"],
  ["sensor", "sensorFailed", "Fail sensor", "Fix sensor", "Sensor failed"],
  ["network", "networkDown", "Cut network", "Connect", "Offline"],
] as const;

export default function App() {
  const [state, setState] = useState<SimulationState | null>(null);
  const [organs, setOrgans] = useState<OrganType[]>(ORGANS);
  const [newOrgan, setNewOrgan] = useState<OrganType>("kidney");
  const [form, setForm] = useState<Record<keyof typeof BASE, number>>(BASE);
  const [level, setLevel] = useState<(typeof LEVELS)[number]>("off");

  useEffect(() => {
    let ws: WebSocket;
    let retry: number;
    let closed = false;
    const connect = () => {
      ws = new WebSocket("ws://localhost:3001/ws");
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

  if (!state) return <p className="empty">Connecting to the simulator API...</p>;

  const idle = state.status === "idle";
  const run = async () => {
    await send("/api/simulation/start", { ...form, organTypes: organs });
    await send(`/api/chaos/${level}`);
  };
  const levelButtons = (current: string, pick: (l: (typeof LEVELS)[number]) => void) =>
    LEVELS.map((l) => (
      <button key={l} className={current === l ? "primary" : ""} onClick={() => pick(l)}>{l}</button>
    ));

  return (
    <div className="page">
      <header>
        <h1>Container Simulator</h1>
        <span className={`pill ${state.status}`}>{state.status}</span>
        <span className="push"><ThemeToggle /></span>
      </header>

      {idle ? (
        <div className="setup">
          <h2>Simulation setup</h2>
          <div className="toolbar">
            {PRESETS.map((p) => (
              <button key={p.name} onClick={() => { setForm(p.values); setLevel(p.level); }}>{p.name}</button>
            ))}
          </div>
          {FIELDS.map(([key, label, min, max, unit]) => (
            <label key={key} className="field">
              <span className="row">{label}<b>{form[key]}{unit}</b></span>
              <input type="range" min={min} max={max} value={form[key]}
                onChange={(e) => setForm({ ...form, [key]: Number(e.target.value) })} />
            </label>
          ))}
          <div className="field">
            Organs
            <div className="toolbar">
              {ORGANS.map((o) => (
                <button key={o} className={organs.includes(o) ? "primary" : ""}
                  onClick={() => setOrgans(organs.includes(o) ? organs.filter((x) => x !== o) : [...organs, o])}>
                  {o}
                </button>
              ))}
            </div>
          </div>
          <div className="field">
            Random faults
            <div className="toolbar">{levelButtons(level, setLevel)}</div>
          </div>
          <button className="primary" disabled={!organs.length} onClick={run}>▶ Run simulation</button>
        </div>
      ) : (
        <>
          <div className="toolbar">
            <button onClick={() => send(`/api/simulation/${state.status === "paused" ? "resume" : "pause"}`)}>
              {state.status === "paused" ? "▶ Resume" : "⏸ Pause"}
            </button>
            <button onClick={() => send("/api/simulation/stop")}>⏹ Stop</button>
            <label>
              Speed {state.speed}x
              <input type="range" min="1" max="20" value={state.speed}
                onChange={(e) => send("/api/simulation/settings", { speed: Number(e.target.value) })} />
            </label>
            <label>
              Outside {state.outsideTemperature}°C
              <input type="range" min="-10" max="45" value={state.outsideTemperature}
                onChange={(e) => send("/api/simulation/settings", { outsideTemperature: Number(e.target.value) })} />
            </label>
            <select value={newOrgan} onChange={(e) => setNewOrgan(e.target.value as OrganType)}>
              {ORGANS.map((o) => <option key={o}>{o}</option>)}
            </select>
            <button onClick={() => send("/api/containers", { organType: newOrgan })}>+ Add container</button>
          </div>
          <div className="toolbar">
            <span className="muted">Random faults</span>
            {levelButtons(state.chaos ?? "off", (l) => send(`/api/chaos/${l}`))}
          </div>
          <div className="toolbar">
            <span className="muted">Scenarios</span>
            {SCENARIOS.map(([key, label]) => (
              <button key={key} onClick={() => send(`/api/scenarios/${key}`)}>{label}</button>
            ))}
          </div>
          <div className="grid">
            {state.containers.map((c) => {
              const critical = c.temperature < 2 || c.temperature > 8;
              const active = FAULTS.filter(([, field]) => c[field]);
              return (
                <div key={c.id} className={critical ? "card l2" : active.length ? "card l1" : "card"}>
                  <div className="row">
                    <b>{c.id}</b>
                    <span className="muted organ">{c.organType}</span>
                    <button title="Remove" onClick={() => send(`/api/containers/${c.id}`, undefined, "DELETE")}>✕</button>
                  </div>
                  <div className="temp">{c.temperature.toFixed(1)}°C</div>
                  <div className="tags">
                    {active.map(([key, , , , tag]) => <span key={key} className="badge l1">{tag}</span>)}
                    {c.backupOn && <span className="badge">Backup on</span>}
                  </div>
                  <div className="row muted"><span>Cooling {c.coolingPower}%</span><span>Target {c.targetTemperature}°C</span></div>
                  <progress max="100" value={c.coolingPower} />
                  <div className="muted">Battery {c.battery}%</div>
                  <progress max="100" value={c.battery} />
                  <div className="actions">
                    {FAULTS.map(([key, field, off, on]) => (
                      <button key={key} aria-pressed={c[field]} className={c[field] ? "active" : ""}
                        onClick={() => send(`/api/containers/${c.id}/${key}`)}>
                        {c[field] ? on : off}
                      </button>
                    ))}
                    <button onClick={() => send(`/api/containers/${c.id}/drain`)}>Battery -25%</button>
                    <button onClick={() => send(`/api/containers/${c.id}/recharge`)}>Recharge</button>
                  </div>
                </div>
              );
            })}
          </div>
        </>
      )}
    </div>
  );
}
