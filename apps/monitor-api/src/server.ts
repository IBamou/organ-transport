import Fastify from "fastify";
import mqtt from "mqtt";
import { Telemetry } from "@organ/contracts";
import { db, initDb } from "./db";
import { checkOffline, containers, onStatus, onTelemetry } from "./monitor";

await initDb();

// Handle one thing at a time, in arrival order
let queue: Promise<unknown> = Promise.resolve();
const enqueue = (job: () => Promise<unknown>) => {
  queue = queue.then(job).catch((err) => console.error(err.message));
};

const client = mqtt.connect(process.env.MQTT_URL ?? "mqtt://localhost:1883");
client.on("connect", () => {
  client.subscribe(["simulation/status", "containers/+/telemetry"], { qos: 1 });
  console.log("Monitor connected to MQTT");
});
client.on("error", (err) => console.error("MQTT error:", err.message));
client.on("message", (topic, payload) => {
  enqueue(async () => {
    const message = JSON.parse(payload.toString());
    if (topic === "simulation/status") return onStatus(message);
    const parsed = Telemetry.safeParse(message);
    if (parsed.success) return onTelemetry(parsed.data);
    console.warn("Invalid message on", topic);
  });
});
setInterval(() => enqueue(checkOffline), 1000);

const app = Fastify();
app.get("/api/containers", async () =>
  [...containers.values()].map((c) => ({ id: c.id, alerts: [...c.open], latest: c.latest })),
);
app.get("/api/alerts", async () => (await db.query("SELECT * FROM alerts ORDER BY id DESC LIMIT 100")).rows);
await app.listen({ port: 3002, host: "0.0.0.0" });
console.log("Monitor API on http://localhost:3002");
