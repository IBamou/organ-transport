import Fastify from "fastify";
import cors from "@fastify/cors";
import websocket from "@fastify/websocket";
import { OrganType, SimulationConfig, type SimulationState } from "@organ/contracts";
import { SimulationEngine } from "./engine";
import { publishStatus, publishTelemetry } from "./publisher";

const app = Fastify();
await app.register(cors, { origin: "http://localhost:5173", methods: ["GET", "POST", "DELETE"] });
await app.register(websocket);

const Settings = SimulationConfig.pick({ speed: true, outsideTemperature: true }).partial();

let engine: SimulationEngine | null = null;
const clients = new Set<{ send(data: string): void }>();

const getState = (): SimulationState =>
  engine?.getState() ?? { status: "idle", outsideTemperature: 25, speed: 1, containers: [] };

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

import { onCommand } from "./publisher";

onCommand((command) => {
  if (!engine || command.runId !== engine.runId) return null;
  const c = engine.containers.find((x) => x.id === command.containerId);
  if (!c || c.networkDown) return null; // a cut-off container never receives it
  if (Date.parse(command.expiresAt) < Date.now()) return { id: command.id, ok: false };
  const ok = c.setBackup(command.type === "BACKUP_ON");
  broadcast();
  return { id: command.id, ok };
});
