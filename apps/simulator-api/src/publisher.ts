import mqtt from "mqtt";
import type { SimulationStatusMessage, Telemetry } from "@organ/contracts";

const client = mqtt.connect(process.env.MQTT_URL ?? "mqtt://localhost:1883");
client.on("connect", () => console.log("MQTT connected"));
client.on("error", (err) => console.error("MQTT error:", err.message || err));

export function publishTelemetry(t: Telemetry) {
  client.publish(`containers/${t.containerId}/telemetry`, JSON.stringify(t), { qos: 1 });
}

let lastStatus = "";

export function publishStatus(status: SimulationStatusMessage) {
  const payload = JSON.stringify(status);
  if (payload === lastStatus) return; // only publish changes
  lastStatus = payload;
  client.publish("simulation/status", payload, { qos: 1, retain: true });
}

import { Command, type Ack } from "@organ/contracts";

export function onCommand(handler: (command: Command) => Ack | null) {
  client.subscribe("containers/+/commands", { qos: 1 });
  client.on("message", (_topic, payload) => {
    let json: unknown;
    try { json = JSON.parse(payload.toString()); } catch { return; }
    const parsed = Command.safeParse(json);
    if (!parsed.success) return;
    const ack = handler(parsed.data);
    if (ack) client.publish(`containers/${parsed.data.containerId}/acks`, JSON.stringify(ack), { qos: 1 });
  });
}
