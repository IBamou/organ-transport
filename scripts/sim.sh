#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"
UI=apps/simulator-ui/src
API=apps/simulator-api/src
CONTRACTS=packages/contracts/src/index.ts

if ! grep -q "chaos?:" $CONTRACTS; then
  sed -i 's#^export interface SimulationState {#&\n  chaos?: "off" | "calm" | "normal" | "chaos";#' $CONTRACTS
fi

cat > $API/chaos.ts <<'END_CHAOS'
import type { SimContainer } from "./container";

export type Level = "off" | "calm" | "normal" | "chaos";
export type Fault = "lidOpen" | "coolingFailed" | "sensorFailed" | "networkDown";
const FAULTS: Fault[] = ["coolingFailed", "lidOpen", "networkDown", "sensorFailed"];
const CHANCE: Record<Level, number> = { off: 0, calm: 0.03, normal: 0.1, chaos: 0.4 }; // per second
let timed: { c: SimContainer; fault: Fault; left: number }[] = [];

const shuffle = <T>(list: T[]) => [...list].sort(() => Math.random() - 0.5);

function inject(c: SimContainer, fault: Fault, seconds: number) {
  if (c[fault]) return; // already on, perhaps set by the user
  c[fault] = true;
  timed.push({ c, fault, left: seconds });
}

export const forget = (c: SimContainer, fault: Fault) => {
  timed = timed.filter((t) => t.c !== c || t.fault !== fault);
};
export const clear = () => { timed = []; };

export function tick(containers: SimContainer[], level: Level) {
  timed = timed.filter((t) => {
    if (--t.left > 0) return true;
    t.c[t.fault] = false;
    return false;
  });
  if (containers.length && Math.random() < CHANCE[level]) {
    inject(shuffle(containers)[0], shuffle(FAULTS)[0], 20 + Math.random() * 40);
  }
}

export function scenario(name: string, containers: SimContainer[]) {
  const mixed = shuffle(containers);
  if (name === "cooling") mixed.slice(0, 3).forEach((c) => inject(c, "coolingFailed", 90));
  if (name === "network") mixed.slice(0, Math.ceil(mixed.length / 2)).forEach((c) => inject(c, "networkDown", 30));
  if (name === "storm") mixed.slice(0, 8).forEach((c, i) => inject(c, FAULTS[i % FAULTS.length], 60));
  if (name === "reset") {
    clear();
    containers.forEach((c) => {
      FAULTS.forEach((f) => (c[f] = false));
      c.battery = 100;
    });
  }
}
END_CHAOS

cat > $API/server.ts <<'END_SERVER'
import Fastify from "fastify";
import cors from "@fastify/cors";
import websocket from "@fastify/websocket";
import { OrganType, SimulationConfig, type SimulationState } from "@organ/contracts";
import * as chaos from "./chaos";
import { SimulationEngine } from "./engine";
import { onCommand, publishStatus, publishTelemetry } from "./publisher";

const app = Fastify();
await app.register(cors, { origin: "http://localhost:5173", methods: ["GET", "POST", "DELETE"] });
await app.register(websocket);

const Settings = SimulationConfig.pick({ speed: true, outsideTemperature: true }).partial();
const FIELD: Record<string, chaos.Fault> = {
  lid: "lidOpen", cooling: "coolingFailed", sensor: "sensorFailed", network: "networkDown",
};
let engine: SimulationEngine | null = null;
let level: chaos.Level = "off";
const clients = new Set<{ send(data: string): void }>();

const getState = (): SimulationState => ({
  ...(engine?.getState() ?? { status: "idle", outsideTemperature: 25, speed: 1, containers: [] }),
  chaos: level,
});

function broadcast() {
  const state = getState();
  publishStatus({
    status: state.status,
    runId: state.runId,
    speed: state.speed,
    sendIntervalSeconds: engine?.config.sendIntervalSeconds,
    containerIds: state.containers.map((c) => c.id),
  });
  const message = JSON.stringify(state);
  clients.forEach((c) => c.send(message));
}
setInterval(() => {
  if (engine?.status === "running") chaos.tick(engine.containers, level);
  broadcast();
}, 1000);

function reset() {
  engine?.pause();
  engine = null;
  level = "off";
  chaos.clear();
}

app.get("/ws", { websocket: true }, (socket) => {
  clients.add(socket);
  socket.on("close", () => clients.delete(socket));
  socket.send(JSON.stringify(getState()));
});

app.post("/api/simulation/start", async (req, reply) => {
  const parsed = SimulationConfig.safeParse(req.body);
  if (!parsed.success) return reply.status(400).send(parsed.error);
  reset();
  engine = new SimulationEngine(parsed.data, publishTelemetry);
  engine.start();
  broadcast();
  return { ok: true };
});

app.post("/api/simulation/settings", async (req, reply) => {
  const parsed = Settings.safeParse(req.body);
  if (!parsed.success) return reply.status(400).send(parsed.error);
  if (engine) Object.assign(engine.config, parsed.data);
  broadcast();
  return { ok: true };
});

app.post<{ Params: { action: string } }>("/api/simulation/:action", async (req) => {
  if (req.params.action === "pause") engine?.pause();
  if (req.params.action === "resume") engine?.start();
  if (req.params.action === "stop") reset();
  broadcast();
  return { ok: true };
});

app.post<{ Params: { level: string } }>("/api/chaos/:level", async (req, reply) => {
  const next = req.params.level;
  if (next !== "off" && next !== "calm" && next !== "normal" && next !== "chaos") {
    return reply.status(400).send({ error: "Unknown level" });
  }
  level = next;
  broadcast();
  return { ok: true };
});

app.post<{ Params: { name: string } }>("/api/scenarios/:name", async (req) => {
  if (engine) chaos.scenario(req.params.name, engine.containers);
  broadcast();
  return { ok: true };
});

app.post<{ Body: { organType: string } }>("/api/containers", async (req, reply) => {
  const organ = OrganType.safeParse(req.body?.organType);
  if (!organ.success) return reply.status(400).send(organ.error);
  engine?.add(organ.data);
  broadcast();
  return { ok: true };
});

app.delete<{ Params: { id: string } }>("/api/containers/:id", async (req) => {
  engine?.remove(req.params.id);
  broadcast();
  return { ok: true };
});

app.post<{ Params: { id: string; fault: string } }>("/api/containers/:id/:fault", async (req, reply) => {
  const c = engine?.containers.find((x) => x.id === req.params.id);
  if (!c) return reply.status(404).send({ error: "Container not found" });
  const { fault } = req.params;
  const field = FIELD[fault];
  if (field) {
    chaos.forget(c, field);
    c[field] = !c[field];
  }
  if (fault === "drain") c.battery = Math.max(0, c.battery - 25);
  if (fault === "recharge") c.battery = 100;
  broadcast();
  return { ok: true };
});

await app.listen({ port: 3001, host: "0.0.0.0" });
console.log("Simulator API on http://localhost:3001");

onCommand((command) => {
  if (!engine || command.runId !== engine.runId) return null;
  const c = engine.containers.find((x) => x.id === command.containerId);
  if (!c || c.networkDown) return null; // a cut-off container never receives it
  if (Date.parse(command.expiresAt) < Date.now()) return { id: command.id, ok: false };
  const ok = c.setBackup(command.type === "BACKUP_ON");
  broadcast();
  return { id: command.id, ok };
});
END_SERVER

cat > $UI/App.tsx <<'END_APP'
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
END_APP

cp apps/dashboard-ui/src/ThemeToggle.tsx $UI/ThemeToggle.tsx
cp apps/dashboard-ui/src/index.css $UI/index.css
cat >> $UI/index.css <<'END_CSS'
.push { margin-left: auto; }
.card:hover { transform: none; }
.setup { max-width: 480px; margin: auto; display: grid; gap: 16px; background: var(--surface); border: 1px solid var(--border); border-radius: 16px; padding: 24px; box-shadow: var(--shadow); }
.setup .toolbar { margin: 0; gap: 8px; }
.field { display: grid; gap: 6px; font-size: 13px; color: var(--muted); }
.field input { padding: 0; accent-color: var(--accent); }
.field button { text-transform: capitalize; }
.actions { display: grid; grid-template-columns: 1fr 1fr; gap: 6px; margin-top: 8px; }
END_CSS

for app in apps/*; do npx tsc -p "$app"; done
echo "DONE: simulator upgraded"