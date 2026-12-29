#!/usr/bin/env bash
set -e
mkdir -p apps/simulator-api/src apps/simulator-ui/src packages/contracts/src

cat > package.json <<'EOF'
{
  "name": "organ-transport",
  "private": true,
  "workspaces": ["packages/*", "apps/*"],
  "scripts": {
    "demo": "tsx apps/simulator-api/src/demo.ts",
    "dev:simulator": "concurrently \"npm run dev -w simulator-api\" \"npm run dev -w simulator-ui\""
  },
  "devDependencies": { "concurrently": "^9", "tsx": "^4", "typescript": "^5", "@types/node": "^20" }
}
EOF

cat > packages/contracts/src/index.ts <<'EOF'
import { z } from "zod";

export const OrganType = z.enum(["kidney", "liver", "heart", "lung"]);
export type OrganType = z.infer<typeof OrganType>;

export const SimulationConfig = z.object({
  containerCount: z.number().int().min(1).max(100),
  organTypes: z.array(OrganType).min(1),
  startTemperature: z.number(),
  targetTemperature: z.number(),
  outsideTemperature: z.number(),
  sendIntervalSeconds: z.number().int().min(1),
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
  temperature: z.number(),
  targetTemperature: z.number(),
  coolingPower: z.number(),
  battery: z.number(),
  lidOpen: z.boolean(),
  coolingFailed: z.boolean(),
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

cat > apps/simulator-api/package.json <<'EOF'
{
  "name": "simulator-api",
  "version": "0.1.0",
  "type": "module",
  "scripts": { "dev": "tsx watch src/server.ts" },
  "dependencies": {
    "@organ/contracts": "*",
    "fastify": "^5",
    "@fastify/cors": "^10",
    "@fastify/websocket": "^11"
  }
}
EOF

cat > apps/simulator-api/src/container.ts <<'EOF'
import type { OrganType, Telemetry, ContainerSnapshot } from "@organ/contracts";

const LEAK = 0.0005;
const MAX_COOLING = 0.03;
const clamp = (v: number, min: number, max: number) => Math.min(max, Math.max(min, v));

export class SimContainer {
  lidOpen = false;
  coolingFailed = false;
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
      const correction = 0.5 * (this.temperature - this.targetTemperature);
      const canCool = !this.coolingFailed && this.battery > 0;
      this.coolingPower = canCool ? clamp(holding + correction, 0, 1) : 0;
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
      networkDown: this.networkDown,
    };
  }

  report(runId: string, eventTime: Date, speed: number): Telemetry[] {
    const { id, networkDown, ...reading } = this.getSnapshot();
    this.buffer.push({ ...reading, containerId: id, runId, speed, seq: ++this.seq, eventTime: eventTime.toISOString() });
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
import type { SimulationConfig, SimulationState, Telemetry } from "@organ/contracts";
import { SimContainer } from "./container";

export class SimulationEngine {
  readonly runId = randomUUID();
  readonly containers: SimContainer[];
  status: "running" | "paused" = "paused";
  private simTime = Date.now();
  private ticks = 0;
  private timer?: NodeJS.Timeout;

  constructor(public config: SimulationConfig, private onTelemetry: (m: Telemetry) => void) {
    this.containers = Array.from({ length: config.containerCount }, (_, i) =>
      new SimContainer(
        `C-${String(i + 1).padStart(3, "0")}`,
        config.organTypes[i % config.organTypes.length],
        config.startTemperature,
        config.targetTemperature,
      ),
    );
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
import { SimulationConfig, type SimulationState } from "@organ/contracts";
import { SimulationEngine } from "./engine";

const app = Fastify();
await app.register(cors, { origin: "http://localhost:5173" });
await app.register(websocket);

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

app.post<{ Params: { id: string; fault: string } }>("/api/containers/:id/:fault", async (req, reply) => {
  const c = engine?.containers.find((x) => x.id === req.params.id);
  if (!c) return reply.status(404).send({ error: "Container not found" });
  const { fault } = req.params;
  if (fault === "lid") c.lidOpen = !c.lidOpen;
  if (fault === "cooling") c.coolingFailed = !c.coolingFailed;
  if (fault === "network") c.networkDown = !c.networkDown;
  if (fault === "battery") c.battery = Math.max(0, c.battery - 25);
  broadcast();
  return { ok: true };
});

await app.listen({ port: 3001, host: "0.0.0.0" });
console.log("Simulator API on http://localhost:3001");
EOF

cat > apps/simulator-ui/package.json <<'EOF'
{
  "name": "simulator-ui",
  "version": "0.1.0",
  "private": true,
  "type": "module",
  "scripts": { "dev": "vite" },
  "dependencies": { "@organ/contracts": "*", "react": "^18", "react-dom": "^18" },
  "devDependencies": { "@types/react": "^18", "@types/react-dom": "^18", "@vitejs/plugin-react": "^4", "vite": "^5" }
}
EOF

cat > apps/simulator-ui/vite.config.ts <<'EOF'
import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

export default defineConfig({ plugins: [react()], server: { port: 5173, strictPort: true, host: true } });
EOF

cat > apps/simulator-ui/index.html <<'EOF'
<!doctype html>
<html lang="en">
  <head><meta charset="UTF-8" /><title>Container Simulator</title></head>
  <body><div id="root"></div><script type="module" src="/src/main.tsx"></script></body>
</html>
EOF

cat > apps/simulator-ui/src/index.css <<'EOF'
body { background: #0f172a; color: #f8fafc; font-family: system-ui, sans-serif; padding: 20px; }
.grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(240px, 1fr)); gap: 16px; }
.card { background: #1e293b; border: 2px solid #334155; border-radius: 12px; padding: 16px; }
.card.critical { border-color: #ef4444; }
.temp { font-size: 32px; font-weight: bold; }
button, input { padding: 6px 10px; margin: 4px; border-radius: 6px; border: 1px solid #475569; }
button { cursor: pointer; }
label { display: block; margin-bottom: 8px; }
EOF

cat > apps/simulator-ui/src/main.tsx <<'EOF'
import ReactDOM from "react-dom/client";
import App from "./App";
import "./index.css";

ReactDOM.createRoot(document.getElementById("root")!).render(<App />);
EOF

cat > apps/simulator-ui/src/App.tsx <<'EOF'
import { useEffect, useState } from "react";
import type { SimulationState } from "@organ/contracts";

const API = "http://localhost:3001";
const post = (path: string, body?: object) =>
  fetch(API + path, {
    method: "POST",
    headers: body ? { "Content-Type": "application/json" } : undefined,
    body: body ? JSON.stringify(body) : undefined,
  });

export default function App() {
  const [state, setState] = useState<SimulationState | null>(null);
  const [form, setForm] = useState({ containerCount: 4, targetTemperature: 4, outsideTemperature: 25, speed: 10 });

  useEffect(() => {
    const ws = new WebSocket("ws://localhost:3001/ws");
    ws.onmessage = (e) => setState(JSON.parse(e.data));
    return () => ws.close();
  }, []);

  if (!state) return <p>Connecting to the simulator API... (refresh if this stays)</p>;

  const run = () =>
    post("/api/simulation/start", {
      ...form,
      startTemperature: form.targetTemperature,
      organTypes: ["kidney", "liver", "heart", "lung"],
      sendIntervalSeconds: 5,
    });

  if (state.status === "idle") {
    return (
      <div>
        <h1>Simulation Setup</h1>
        {Object.entries(form).map(([key, value]) => (
          <label key={key}>
            {key}
            <input type="number" value={value} onChange={(e) => setForm({ ...form, [key]: Number(e.target.value) })} />
          </label>
        ))}
        <button onClick={run}>▶ Run Simulation</button>
      </div>
    );
  }

  return (
    <div>
      <h1>Simulator ({state.status})</h1>
      <button onClick={() => post(`/api/simulation/${state.status === "paused" ? "resume" : "pause"}`)}>
        {state.status === "paused" ? "Resume" : "Pause"}
      </button>
      <button onClick={() => post("/api/simulation/stop")}>Stop</button>
      <div className="grid">
        {state.containers.map((c) => (
          <div key={c.id} className={c.temperature < 2 || c.temperature > 8 ? "card critical" : "card"}>
            <b>{c.id}</b> {c.organType}
            <div className="temp">{c.temperature.toFixed(2)}°C</div>
            <div>Cooling {c.coolingPower}% · Battery {c.battery}%</div>
            <button onClick={() => post(`/api/containers/${c.id}/lid`)}>{c.lidOpen ? "Close lid" : "Open lid"}</button>
            <button onClick={() => post(`/api/containers/${c.id}/cooling`)}>{c.coolingFailed ? "Fix cooling" : "Fail cooling"}</button>
            <button onClick={() => post(`/api/containers/${c.id}/network`)}>{c.networkDown ? "Connect" : "Cut network"}</button>
            <button onClick={() => post(`/api/containers/${c.id}/battery`)}>Battery -25%</button>
          </div>
        ))}
      </div>
    </div>
  );
}
EOF

echo "Files created."