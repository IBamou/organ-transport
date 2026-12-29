import { randomUUID } from "node:crypto";
import type { MqttClient } from "mqtt";
import type { Ack, Command, CommandRecord, Telemetry } from "@organ/contracts";
import { db } from "./db";
import { containers, getRun } from "./monitor";

const pending = new Map<string, { containerId: string; type: Command["type"]; sentAt: number }>();
const autoOn = new Set<string>(); // backups that the system itself switched on

export async function initCommands() {
  await db.query(`CREATE TABLE IF NOT EXISTS commands (
    id text PRIMARY KEY, run_id text NOT NULL, container_id text NOT NULL,
    type text NOT NULL, source text NOT NULL, status text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now())`);
  await db.query("UPDATE commands SET status='timeout' WHERE status='sent'");
}

export async function sendCommand(
  client: MqttClient, containerId: string, type: Command["type"], source: CommandRecord["source"],
) {
  const runId = getRun()?.runId;
  if (!runId || !containers.has(containerId)) return;
  if ([...pending.values()].some((p) => p.containerId === containerId)) return; // one at a time

  const command: Command = {
    id: randomUUID(), runId, containerId, type,
    expiresAt: new Date(Date.now() + 10_000).toISOString(),
  };
  await db.query(
    "INSERT INTO commands (id, run_id, container_id, type, source, status) VALUES ($1,$2,$3,$4,$5,'sent')",
    [command.id, runId, containerId, type, source],
  );
  pending.set(command.id, { containerId, type, sentAt: Date.now() });
  if (source === "auto" && type === "BACKUP_ON") autoOn.add(`${runId}/${containerId}`);
  if (source === "manual") autoOn.delete(`${runId}/${containerId}`);
  client.publish(`containers/${containerId}/commands`, JSON.stringify(command), { qos: 1 });
  console.log(`📤 ${source} ${type} -> ${containerId}`);
}

export async function onAck(ack: Ack) {
  const command = pending.get(ack.id);
  if (!command) return;
  pending.delete(ack.id);
  await db.query("UPDATE commands SET status=$2 WHERE id=$1", [ack.id, ack.ok ? "applied" : "rejected"]);
  const latest = containers.get(command.containerId)?.latest;
  if (ack.ok && latest) latest.backupOn = command.type === "BACKUP_ON";
  console.log(`📥 ${command.containerId} ${command.type} ${ack.ok ? "applied" : "rejected"}`);
}

export async function expireCommands() {
  for (const [id, command] of pending) {
    if (Date.now() - command.sentAt < 10_000) continue;
    pending.delete(id);
    await db.query("UPDATE commands SET status='timeout' WHERE id=$1", [id]);
    console.log(`⌛ no answer from ${command.containerId}`);
  }
}

export async function autoStabilize(client: MqttClient, t: Telemetry) {
  if (t.buffered || t.temperature === null || t.runId !== getRun()?.runId) return;
  if (t.temperature > 6 && !t.backupOn) {
    await sendCommand(client, t.containerId, "BACKUP_ON", "auto");
  } else if (
    t.backupOn && autoOn.has(`${t.runId}/${t.containerId}`) &&
    !t.coolingFailed && !t.lidOpen && t.temperature <= t.targetTemperature + 0.5
  ) {
    await sendCommand(client, t.containerId, "BACKUP_OFF", "auto");
  }
}
