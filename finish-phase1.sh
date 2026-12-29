#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

cat > packages/contracts/src/index.ts <<'EOF'
import { z } from "zod";

export const OrganType = z.enum(["kidney", "liver", "heart", "lung"]);
export type OrganType = z.infer<typeof OrganType>;

export const SimulationConfig = z.object({
  containerCount: z.number().int().min(1).max(100),
  organTypes: z.array(OrganType).min(1),
  startTemperature: z.number().min(-20).max(40),
  targetTemperature: z.number().min(0).max(10),
  outsideTemperature: z.number().min(-10).max(45),
  sendIntervalSeconds: z.number().int().min(1).max(60),
  speed: z.number().int().min(1).max(20),
});
export type SimulationConfig = z.infer<typeof SimulationConfig>;

export const Telemetry = z.object({
  runId: z.string(),
  containerId: z.string(),
  organType: OrganType,
  seq: z.number().int(),
  eventTime: z.string().datetime(),
  speed: z.number(),
  temperature: z.number().nullable(), // null when the sensor has failed
  targetTemperature: z.number(),
  coolingPower: z.number(),
  battery: z.number(),
  lidOpen: z.boolean(),
  coolingFailed: z.boolean(),
  sensorFailed: z.boolean(),
});
export type Telemetry = z.infer<typeof Telemetry>;

export interface ContainerSnapshot {
  id: string;
  organType: OrganType;
  temperature: number;
  targetTemperature: number;
  coolingPower: number;
  battery: number;
  lidOpen: boolean;
  coolingFailed: boolean;
  sensorFailed: boolean;
  networkDown: boolean;
}

export interface SimulationState {
  status: "idle" | "running" | "paused";
  runId?: string;
  outsideTemperature: number;
  speed: number;
  containers: ContainerSnapshot[];
}
EOF

cat > apps/simulator-api/src/container.ts <<'EOF'
import type { ContainerSnapshot, OrganType, Telemetry } from "@organ/contracts";

const LEAK = 0.0005;
const MAX_COOLING = 0.03;
const clamp = (v: number) => Math.min(1, Math.max(0, v));

export class SimContainer {
  lidOpen = false;
  coolingFailed = false;
  sensorFailed = false;
  networkDown = false;
  battery = 100;
  coolingPower = 0;
  private seq = 0;
  private buffer: Telemetry[] = [];

  constructor(
    readonly id: string,
    readonly organType: OrganType,
    public temperature: number,
    public targetTemperature: number,
  ) {}

  step(seconds: number, outside: number) {
    for (let i = 0; i < seconds; i++) {
      const leak = LEAK * (this.lidOpen ? 5 : 1) * (outside - this.temperature);
      const holding = (LEAK * (outside - this.targetTemperature)) / MAX_COOLING;
      // Without a sensor, the container cannot correct itself, so it holds steady power
      const correction = this.sensorFailed ? 0 : 0.5 * (this.temperature - this.targetTemperature);
      const canCool = !this.coolingFailed && this.battery > 0;
      this.coolingPower = canCool ? clamp(holding + correction) : 0;
      this.temperature += leak - this.coolingPower * MAX_COOLING;
      this.battery = Math.max(0, this.battery - 0.002 - 0.004 * this.coolingPower);
    }
  }

  getSnapshot(): ContainerSnapshot {
    return {
      id: this.id,
      organType: this.organType,
      temperature: Number(this.temperature.toFixed(2)),
      targetTemperature: this.targetTemperature,
      coolingPower: Math.round(this.coolingPower * 100),
      battery: Math.round(this.battery),
      lidOpen: this.lidOpen,
      coolingFailed: this.coolingFailed,
      sensorFailed: this.sensorFailed,
      networkDown: this.networkDown,
    };
  }

  report(runId: string, eventTime: Date, speed: number): Telemetry[] {
    const { id, networkDown, temperature, ...rest } = this.getSnapshot();
    this.buffer.push({
      ...rest,
      temperature: this.sensorFailed ? null : temperature,
      containerId: id,
      runId,
      speed,
      seq: ++this.seq,
      eventTime: eventTime.toISOString(),
    });
    if (networkDown) {
      if (this.buffer.length > 1000) this.buffer.shift();
      return [];
    }
    return this.buffer.splice(0);
  }
}
EOF

cat > apps/simulator-api/src/engine.ts <<'EOF'
import { randomUUID } from "node:crypto";
import type { OrganType, SimulationConfig, SimulationState, Telemetry } from "@organ/contracts";
import { SimContainer } from "./container";

export class SimulationEngine {
  readonly runId = randomUUID();
  containers: SimContainer[] = [];
  status: "running" | "paused" = "paused";
  private nextId = 1;
  private simTime = Date.now();
  private ticks = 0;
  private timer?: NodeJS.Timeout;

  constructor(public config: SimulationConfig, private onTelemetry: (m: Telemetry) => void) {
    for (let i = 0; i < config.containerCount; i++) {
      this.add(config.organTypes[i % config.organTypes.length]);
    }
  }

  add(organType: OrganType) {
    if (this.containers.length >= 100) return;
    const id = `C-${String(this.nextId++).padStart(3, "0")}`;
    const { startTemperature, targetTemperature } = this.config;
    this.containers.push(new SimContainer(id, organType, startTemperature, targetTemperature));
  }

  remove(id: string) {
    this.containers = this.containers.filter((c) => c.id !== id);
  }

  start() {
    this.status = "running";
    this.timer ??= setInterval(() => this.tick(), 1000);
  }

  pause() {
    this.status = "paused";
    clearInterval(this.timer);
    this.timer = undefined;
  }

  getState(): SimulationState {
    return {
      status: this.status,
      runId: this.runId,
      outsideTemperature: this.config.outsideTemperature,
      speed: this.config.speed,
      containers: this.containers.map((c) => c.getSnapshot()),
    };
  }

  private tick() {
    const { speed, outsideTemperature, sendIntervalSeconds } = this.config;
    this.simTime += speed * 1000;
    this.ticks++;
    for (const c of this.containers) {
      c.step(speed, outsideTemperature);
      if (this.ticks % sendIntervalSeconds === 0) {
        c.report(this.runId, new Date(this.simTime), speed).forEach(this.onTelemetry);
      }
    }
  }
}
EOF

cat > apps/simulator-api/src/server.ts <<'EOF'
import Fastify from "fastify";
import cors from "@fastify/cors";
import websocket from "@fastify/websocket";
import { OrganType, SimulationConfig, type SimulationState } from "@organ/contracts";
import { SimulationEngine } from "./engine";

const app = Fastify();
await app.register(cors, { origin: "http://localhost:5173", methods: ["GET", "POST", "DELETE"] });
await app.register(websocket);

const Settings = SimulationConfig.pick({ speed: true, outsideTemperature: true }).partial();

let engine: SimulationEngine | null = null;
const clients = new Set<{ send(data: string): void }>();

const getState = (): SimulationState =>
  engine?.getState() ?? { status: "idle", outsideTemperature: 25, speed: 1, containers: [] };

function broadcast() {
  const message = JSON.stringify(getState());
  clients.forEach((c) => c.send(message));
}
setInterval(broadcast, 1000);

app.get("/ws", { websocket: true }, (socket) => {
  clients.add(socket);
  socket.on("close", () => clients.delete(socket));
  socket.send(JSON.stringify(getState()));
});

app.post("/api/simulation/start", async (req, reply) => {
  const parsed = SimulationConfig.safeParse(req.body);
  if (!parsed.success) return reply.status(400).send(parsed.error);
  engine?.pause();
  engine = new SimulationEngine(parsed.data, () => {}); // MQTT comes in Phase 2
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
  if (req.params.action === "stop") {
    engine?.pause();
    engine = null;
  }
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
  if (fault === "lid") c.lidOpen = !c.lidOpen;
  if (fault === "cooling") c.coolingFailed = !c.coolingFailed;
  if (fault === "sensor") c.sensorFailed = !c.sensorFailed;
  if (fault === "network") c.networkDown = !c.networkDown;
  if (fault === "drain") c.battery = Math.max(0, c.battery - 25);
  if (fault === "recharge") c.battery = 100;
  broadcast();
  return { ok: true };
});

await app.listen({ port: 3001, host: "0.0.0.0" });
console.log("Simulator API on http://localhost:3001");
EOF

cat > apps/simulator-ui/src/App.tsx <<'EOF'
import { useEffect, useState } from "react";
import type { OrganType, SimulationState } from "@organ/contracts";

const API = "http://localhost:3001";
const ORGANS: OrganType[] = ["kidney", "liver", "heart", "lung"];

const send = async (path: string, body?: object, method = "POST") => {
  const res = await fetch(API + path, {
    method,
    headers: body ? { "Content-Type": "application/json" } : undefined,
    body: body ? JSON.stringify(body) : undefined,
  });
  if (!res.ok) alert("Request rejected. Check the values you entered.");
};

const FIELDS = [
  ["containerCount", "Containers (1-100)"],
  ["startTemperature", "Starting temperature °C"],
  ["targetTemperature", "Target temperature °C (0-10)"],
  ["outsideTemperature", "Outside temperature °C (-10 to 45)"],
  ["sendIntervalSeconds", "Send state every (seconds)"],
  ["speed", "Simulation speed (1-20)"],
] as const;

export default function App() {
  const [state, setState] = useState<SimulationState | null>(null);
  const [organs, setOrgans] = useState<OrganType[]>(ORGANS);
  const [newOrgan, setNewOrgan] = useState<OrganType>("kidney");
  const [form, setForm] = useState({
    containerCount: 4, startTemperature: 4, targetTemperature: 4,
    outsideTemperature: 25, sendIntervalSeconds: 5, speed: 10,
  });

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

  if (!state) return <p>Connecting to the simulator API...</p>;

  if (state.status === "idle") {
    return (
      <div className="setup">
        <h1>Simulation Setup</h1>
        {FIELDS.map(([key, label]) => (
          <label key={key} className="field">
            {label}
            <input type="number" value={form[key]} onChange={(e) => setForm({ ...form, [key]: Number(e.target.value) })} />
          </label>
        ))}
        <div>
          {ORGANS.map((o) => (
            <label key={o}>
              <input type="checkbox" checked={organs.includes(o)}
                onChange={() => setOrgans(organs.includes(o) ? organs.filter((x) => x !== o) : [...organs, o])} />
              {o}{" "}
            </label>
          ))}
        </div>
        <button className="primary" disabled={!organs.length}
          onClick={() => send("/api/simulation/start", { ...form, organTypes: organs })}>
          ▶ Run Simulation
        </button>
      </div>
    );
  }

  return (
    <div>
      <h1>Container Simulator <small>({state.status})</small></h1>
      <div className="toolbar">
        <button onClick={() => send(`/api/simulation/${state.status === "paused" ? "resume" : "pause"}`)}>
          {state.status === "paused" ? "▶ Resume" : "⏸ Pause"}
        </button>
        <button onClick={() => send("/api/simulation/stop")}>⏹ Stop</button>
        <label>Speed {state.speed}x
          <input type="range" min="1" max="20" value={state.speed}
            onChange={(e) => send("/api/simulation/settings", { speed: Number(e.target.value) })} />
        </label>
        <label>Outside {state.outsideTemperature}°C
          <input type="range" min="-10" max="45" value={state.outsideTemperature}
            onChange={(e) => send("/api/simulation/settings", { outsideTemperature: Number(e.target.value) })} />
        </label>
        <select value={newOrgan} onChange={(e) => setNewOrgan(e.target.value as OrganType)}>
          {ORGANS.map((o) => <option key={o}>{o}</option>)}
        </select>
        <button onClick={() => send("/api/containers", { organType: newOrgan })}>+ Add container</button>
      </div>

      <div className="grid">
        {state.containers.map((c) => {
          const critical = c.temperature < 2 || c.temperature > 8;
          const fault = (name: string) => send(`/api/containers/${c.id}/${name}`);
          const toggle = (name: string, on: boolean, offText: string, onText: string) => (
            <button className={on ? "active" : ""} onClick={() => fault(name)}>{on ? onText : offText}</button>
          );
          return (
            <div key={c.id} className={critical ? "card critical" : "card"}>
              <div className="row">
                <b>{c.id} · {c.organType}</b>
                <button title="Remove" onClick={() => send(`/api/containers/${c.id}`, undefined, "DELETE")}>✕</button>
              </div>
              <div className="temp">{c.temperature.toFixed(2)}°C</div>
              <div>Target {c.targetTemperature}°C</div>
              <div>Cooling {c.coolingPower}%</div>
              <progress max="100" value={c.coolingPower} />
              <div>Battery {c.battery}%</div>
              <progress max="100" value={c.battery} />
              <div className="actions">
                {toggle("lid", c.lidOpen, "Open lid", "Close lid")}
                {toggle("cooling", c.coolingFailed, "Fail cooling", "Fix cooling")}
                {toggle("sensor", c.sensorFailed, "Fail sensor", "Fix sensor")}
                {toggle("network", c.networkDown, "Cut network", "Connect")}
                <button onClick={() => fault("drain")}>Battery -25%</button>
                <button onClick={() => fault("recharge")}>Recharge</button>
              </div>
            </div>
          );
        })}
      </div>
    </div>
  );
}
EOF

cat > apps/simulator-ui/src/index.css <<'EOF'
body { background: #0f172a; color: #f8fafc; font-family: system-ui, sans-serif; padding: 20px; }
button, input, select { padding: 6px 10px; border-radius: 6px; border: 1px solid #475569; }
button { cursor: pointer; background: #334155; color: #f8fafc; }
button.active { background: #f59e0b; color: #000; }
button.primary { background: #3b82f6; }
.setup { max-width: 420px; margin: auto; display: grid; gap: 12px; }
.field { display: grid; gap: 4px; }
.toolbar { display: flex; flex-wrap: wrap; gap: 12px; align-items: center; margin-bottom: 20px; }
.grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(260px, 1fr)); gap: 16px; }
.card { background: #1e293b; border: 2px solid #334155; border-radius: 12px; padding: 16px; }
.card.critical { border-color: #ef4444; box-shadow: 0 0 16px #ef444455; }
.row { display: flex; justify-content: space-between; align-items: center; }
.temp { font-size: 34px; font-weight: bold; margin: 8px 0; color: #4ade80; }
.critical .temp { color: #f87171; }
progress { width: 100%; }
.actions { display: grid; grid-template-columns: 1fr 1fr; gap: 6px; margin-top: 12px; }
EOF

echo "Phase 1 files updated."