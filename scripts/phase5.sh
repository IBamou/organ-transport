#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

node <<'EOF'
const fs = require("fs");
function patch(file, marker, find, replace) {
  const code = fs.readFileSync(file, "utf8");
  if (code.includes(marker)) return;
  if (!code.includes(find)) throw new Error(`Could not patch ${file}: ${find}`);
  fs.writeFileSync(file, code.replace(find, () => replace));
}
const contracts = "packages/contracts/src/index.ts";
patch(contracts, "backupOn: z.", "  buffered: z.boolean().optional(),",
  "  buffered: z.boolean().optional(),\n  backupOn: z.boolean().optional(),");
patch(contracts, "backupOn: boolean", "  networkDown: boolean;", "  networkDown: boolean;\n  backupOn: boolean;");
patch(contracts, "commands: CommandRecord[]", "  history: Alert[];", "  history: Alert[];\n  commands: CommandRecord[];");

if (!fs.readFileSync(contracts, "utf8").includes("export const Command ")) {
  fs.appendFileSync(contracts, `
export const Command = z.object({
  id: z.string(),
  runId: z.string(),
  containerId: z.string(),
  type: z.enum(["BACKUP_ON", "BACKUP_OFF"]),
  expiresAt: z.string().datetime(),
});
export type Command = z.infer<typeof Command>;

export interface Ack {
  id: string;
  ok: boolean;
}

export interface CommandRecord {
  id: string;
  container_id: string;
  type: Command["type"];
  source: "auto" | "manual";
  status: "sent" | "applied" | "rejected" | "timeout";
  created_at: string;
}
`);
}

// Simulator: backup cooling unit
const container = "apps/simulator-api/src/container.ts";
patch(container, "backupOn = false", "  coolingFailed = false;", "  coolingFailed = false;\n  backupOn = false;");
patch(container, "const capacity", `      const canCool = !this.coolingFailed && this.battery > 0;
      this.coolingPower = canCool ? clamp(holding + correction) : 0;
      this.temperature += leak - this.coolingPower * MAX_COOLING;`,
`      const units = this.battery > 0 ? Number(!this.coolingFailed) + Number(this.backupOn) : 0;
      const capacity = units * MAX_COOLING;
      const output = Math.min(capacity, Math.max(0, (holding + correction) * MAX_COOLING));
      this.coolingPower = capacity ? clamp(output / capacity) : 0;
      this.temperature += leak - output;`);
patch(container, "backupOn: this.backupOn", "      networkDown: this.networkDown,",
  "      networkDown: this.networkDown,\n      backupOn: this.backupOn,");

patch("apps/simulator-ui/src/App.tsx", "BACKUP ON", "<div>Cooling {c.coolingPower}%</div>",
  '<div>Cooling {c.coolingPower}%{c.backupOn ? " · BACKUP ON" : ""}</div>');

const ui = "apps/dashboard-ui/src/App.tsx";
patch(ui, 'from "./Commands"', 'import Chart from "./Chart";',
  'import Chart from "./Chart";\nimport Commands from "./Commands";');
patch(ui, "<Commands ", "<Chart id={current.id} />",
  "<Chart id={current.id} />\n          <Commands id={current.id} on={current.latest?.backupOn} commands={state.commands} />");
EOF

# Simulator: receive commands and acknowledge them
if ! grep -q "onCommand" apps/simulator-api/src/publisher.ts; then
cat >> apps/simulator-api/src/publisher.ts <<'EOF'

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
EOF

cat >> apps/simulator-api/src/server.ts <<'EOF'

import { onCommand } from "./publisher";

onCommand((command) => {
  if (!engine || command.runId !== engine.runId) return null;
  const c = engine.containers.find((x) => x.id === command.containerId);
  if (!c || c.networkDown) return null; // a cut-off container never receives it
  if (Date.parse(command.expiresAt) < Date.now()) return { id: command.id, ok: false };
  c.backupOn = command.type === "BACKUP_ON";
  broadcast();
  return { id: command.id, ok: true };
});
EOF
fi

cat > apps/monitor-api/src/commander.ts <<'EOF'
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
EOF

node <<'EOF'
const fs = require("fs");
const file = "apps/monitor-api/src/server.ts";
let code = fs.readFileSync(file, "utf8");
if (!code.includes("./commander")) {
  const edit = (find, replace) => {
    if (!code.includes(find)) throw new Error("Could not patch monitor server.ts: " + find);
    code = code.replace(find, () => replace);
  };
  edit('import { db, initDb } from "./db";',
    'import { db, initDb } from "./db";\nimport { autoStabilize, expireCommands, initCommands, onAck, sendCommand } from "./commander";');
  edit("await initDb();", "await initDb();\nawait initCommands();");
  edit('"containers/+/telemetry"]', '"containers/+/telemetry", "containers/+/acks"]');
  edit("const parsed = Telemetry.safeParse(message);",
    'if (topic.endsWith("/acks")) return onAck(message);\n    const parsed = Telemetry.safeParse(message);');
  edit("if (parsed.success) return onTelemetry(parsed.data);",
    "if (parsed.success) {\n      await onTelemetry(parsed.data);\n      return autoStabilize(client, parsed.data);\n    }");
  edit("setInterval(() => enqueue(checkOffline), 1000);",
    "setInterval(() => enqueue(checkOffline), 1000);\nsetInterval(() => enqueue(expireCommands), 1000);");
  edit("  return {\n    runStatus",
    '  const commands = await db.query("SELECT * FROM commands WHERE run_id = $1 ORDER BY created_at DESC LIMIT 100", [getRun()?.runId ?? ""]);\n  return {\n    commands: commands.rows,\n    runStatus');
  edit('app.get("/api/state", getState);',
    `app.get("/api/state", getState);

app.post<{ Params: { id: string; type: string } }>("/api/containers/:id/commands/:type", async (req, reply) => {
  const { id, type } = req.params;
  if (type !== "BACKUP_ON" && type !== "BACKUP_OFF") return reply.status(400).send({ error: "Unknown command" });
  enqueue(() => sendCommand(client, id, type, "manual"));
  return { ok: true };
});`);
  fs.writeFileSync(file, code);
}
EOF

cat > apps/dashboard-ui/src/Commands.tsx <<'EOF'
import type { CommandRecord } from "@organ/contracts";

export default function Commands({ id, on, commands }: { id: string; on?: boolean; commands: CommandRecord[] }) {
  const type = on ? "BACKUP_OFF" : "BACKUP_ON";
  const mine = commands.filter((c) => c.container_id === id).slice(0, 5);

  return (
    <>
      <h3>Backup cooling: {on ? "ON" : "off"}</h3>
      <button className="primary"
        onClick={() => fetch(`http://localhost:3002/api/containers/${id}/commands/${type}`, { method: "POST" })}>
        Turn backup {on ? "off" : "on"}
      </button>
      {mine.map((c) => (
        <div key={c.id} className="row item">
          <span>{new Date(c.created_at).toLocaleTimeString()} · {c.type} ({c.source})</span>
          <b>{c.status}</b>
        </div>
      ))}
    </>
  );
}
EOF

for app in apps/*; do echo "Checking $app"; npx tsc -p "$app"; done
docker compose up -d --wait
echo "Phase 5 ready."