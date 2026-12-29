import Fastify from "fastify";
import cors from "@fastify/cors";
import websocket from "@fastify/websocket";
import mqtt from "mqtt";
import { Telemetry, type DashboardState } from "@organ/contracts";
import { db, initDb } from "./db";
import { autoStabilize, expireCommands, initCommands, onAck, sendCommand } from "./commander";
import { checkOffline, containers, getRun, onStatus, onTelemetry } from "./monitor";

await initDb();
await initCommands();
await db.query("ALTER TABLE alerts ADD COLUMN IF NOT EXISTS acknowledged_at timestamptz");

let queue: Promise<unknown> = Promise.resolve();
const enqueue = (job: () => Promise<unknown>) => {
  queue = queue.then(job).catch((err) => console.error(err.message));
};

const client = mqtt.connect(process.env.MQTT_URL ?? "mqtt://localhost:1883");
client.on("connect", () => {
  client.subscribe(["simulation/status", "containers/+/telemetry", "containers/+/acks"], { qos: 1 });
  console.log("Monitor connected to MQTT");
});
client.on("error", (err) => console.error("MQTT error:", err.message));
client.on("message", (topic, payload) => {
  enqueue(async () => {
    const message = JSON.parse(payload.toString());
    if (topic === "simulation/status") return onStatus(message);
    if (topic.endsWith("/acks")) return onAck(message);
    const parsed = Telemetry.safeParse(message);
    if (parsed.success) {
      await onTelemetry(parsed.data);
      return autoStabilize(client, parsed.data);
    }
    console.warn("Invalid message on", topic);
  });
});
setInterval(() => enqueue(checkOffline), 1000);
setInterval(() => enqueue(expireCommands), 1000);

async function getState(): Promise<DashboardState> {
  const active = await db.query("SELECT * FROM alerts WHERE resolved_at IS NULL ORDER BY id DESC");
  const history = await db.query("SELECT * FROM alerts ORDER BY id DESC LIMIT 30");
  const commands = await db.query("SELECT * FROM commands WHERE run_id = $1 ORDER BY created_at DESC LIMIT 100", [getRun()?.runId ?? ""]);
  return {
    commands: commands.rows,
    runStatus: getRun()?.status ?? "idle",
    containers: [...containers.values()].map((c) => ({
      id: c.id,
      temperature: c.temperature ?? null,
      secondsSinceSeen: Math.round((Date.now() - c.lastSeen) / 1000),
      latest: c.latest ?? null,
    })),
    active: active.rows,
    history: history.rows,
  };
}

const app = Fastify();
await app.register(cors, { origin: "http://localhost:5174" });
await app.register(websocket);

const clients = new Set<{ send(data: string): void }>();
app.get("/ws", { websocket: true }, (socket) => {
  clients.add(socket);
  socket.on("close", () => clients.delete(socket));
});
setInterval(async () => {
  if (!clients.size) return;
  try {
    const message = JSON.stringify(await getState());
    clients.forEach((c) => c.send(message));
  } catch (err) {
    console.error("Broadcast failed:", err);
  }
}, 1000);

app.get("/api/state", getState);

app.post<{ Params: { id: string; type: string } }>("/api/containers/:id/commands/:type", async (req, reply) => {
  const { id, type } = req.params;
  if (type !== "BACKUP_ON" && type !== "BACKUP_OFF") return reply.status(400).send({ error: "Unknown command" });
  enqueue(() => sendCommand(client, id, type, "manual"));
  return { ok: true };
});

app.post<{ Params: { id: string } }>("/api/alerts/:id/ack", async (req) => {
  await db.query("UPDATE alerts SET acknowledged_at = now() WHERE id = $1", [Number(req.params.id)]);
  return { ok: true };
});

app.get<{ Params: { id: string } }>("/api/containers/:id/history", async (req) => {
  const res = await db.query(
    `SELECT event_time, temperature FROM telemetry
     WHERE run_id = $1 AND container_id = $2 AND temperature IS NOT NULL
     ORDER BY event_time DESC LIMIT 120`,
    [getRun()?.runId ?? "", req.params.id],
  );
  return res.rows.reverse();
});

app.get("/api/alerts", async () => (await db.query("SELECT * FROM alerts ORDER BY id DESC LIMIT 1000")).rows);

app.get("/api/runs", async () => (await db.query(
  "SELECT run_id, min(received_at) AS started FROM telemetry GROUP BY run_id ORDER BY started DESC LIMIT 20",
)).rows);

app.get<{ Params: { runId: string } }>("/api/analytics/:runId", async (req) => {
  const id = [req.params.runId];
  const containerStats = await db.query(`
    WITH r AS (
      SELECT container_id, temperature, event_time,
             lead(event_time) OVER (PARTITION BY container_id ORDER BY event_time) AS next_time
      FROM telemetry WHERE run_id = $1)
    SELECT container_id, min(temperature)::float AS min, avg(temperature)::float AS avg, max(temperature)::float AS max,
           COALESCE(sum(EXTRACT(EPOCH FROM next_time - event_time))
             FILTER (WHERE temperature < 2 OR temperature > 8), 0)::float AS seconds_out
    FROM r GROUP BY container_id ORDER BY container_id`, id);
  const alerts = await db.query("SELECT type AS label, count(*)::int AS count FROM alerts WHERE run_id = $1 GROUP BY type ORDER BY count DESC", id);
  const commands = await db.query("SELECT status AS label, count(*)::int AS count FROM commands WHERE run_id = $1 GROUP BY status", id);
  return { containers: containerStats.rows, alerts: alerts.rows, commands: commands.rows };
});

await app.listen({ port: 3002, host: "0.0.0.0" });
console.log("Monitor API on http://localhost:3002");
