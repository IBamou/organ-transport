import type { SimulationStatusMessage, Telemetry } from "@organ/contracts";
import { db } from "./db";

interface Container {
  id: string;
  lastSeen: number;
  lastSeq: number;
  latest?: Telemetry;
  temperature?: number;
  open: Set<string>;
  pastAlertId?: number;
}

export const containers = new Map<string, Container>();
let run: SimulationStatusMessage | undefined;

const outOfRange = (t: number) => t < 2 || t > 8;

async function setAlert(c: Container, type: string, severity: string, active: boolean, at: Date) {
  if (active === c.open.has(type)) return; // no change
  if (active) {
    await db.query(
      "INSERT INTO alerts (run_id, container_id, type, severity, started_at) VALUES ($1,$2,$3,$4,$5)",
      [run!.runId, c.id, type, severity, at],
    );
    c.open.add(type);
    console.log(`🚨 ${severity.toUpperCase()} ${c.id} ${type}`);
  } else {
    await db.query(
      `UPDATE alerts SET resolved_at = GREATEST($4::timestamptz, started_at)
       WHERE run_id=$1 AND container_id=$2 AND type=$3 AND resolved_at IS NULL`,
      [run!.runId, c.id, type, at],
    );
    c.open.delete(type);
    console.log(`✅ resolved ${c.id} ${type}`);
  }
}

async function closeContainer(c: Container) {
  for (const type of [...c.open]) await setAlert(c, type, "", false, new Date());
  containers.delete(c.id);
}

export async function onStatus(next: SimulationStatusMessage) {
  if (run && run.runId !== next.runId) {
    for (const c of [...containers.values()]) await closeContainer(c);
  }
  const resumed = run?.status === "paused" && next.status === "running";
  run = next.status === "idle" ? undefined : next;

  for (const c of [...containers.values()]) {
    if (!next.containerIds.includes(c.id)) await closeContainer(c);
    else if (resumed) c.lastSeen = Date.now();
  }
  for (const id of next.containerIds) {
    if (!containers.has(id)) containers.set(id, { id, lastSeen: Date.now(), lastSeq: 0, open: new Set() });
  }
}

export async function onTelemetry(t: Telemetry) {
  const c = containers.get(t.containerId);
  if (!c || t.runId !== run?.runId) return;

  const saved = await db.query(
    `INSERT INTO telemetry (event_time, run_id, container_id, seq, temperature, data)
     VALUES ($1,$2,$3,$4,$5,$6) ON CONFLICT DO NOTHING`,
    [t.eventTime, t.runId, t.containerId, t.seq, t.temperature, t],
  );
  if (!saved.rowCount) return; // duplicate

  const at = new Date(t.eventTime);
  c.lastSeen = Date.now();
  await setAlert(c, "OFFLINE", "critical", false, new Date());

  // Old data: record the excursion as history, never as a live alert
  if (t.buffered) {
    if (t.temperature === null || !outOfRange(t.temperature)) return;
    if (c.pastAlertId) {
      await db.query("UPDATE alerts SET resolved_at=$2 WHERE id=$1", [c.pastAlertId, at]);
    } else {
      const res = await db.query(
        `INSERT INTO alerts (run_id, container_id, type, severity, past, started_at, resolved_at)
         VALUES ($1,$2,'TEMP_RANGE','critical',true,$3,$3) RETURNING id`,
        [t.runId, c.id, at],
      );
      c.pastAlertId = res.rows[0].id;
      console.log(`🕘 PAST INCIDENT ${c.id} temperature was out of range while offline`);
    }
    return;
  }

  if (t.seq <= c.lastSeq) return;
  c.pastAlertId = undefined;
  c.lastSeq = t.seq;
  c.latest = t;

  await setAlert(c, "SENSOR_FAULT", "critical", t.sensorFailed, at);
  await setAlert(c, "COOLING_FAILED", "warning", t.coolingFailed, at);
  await setAlert(c, "LID_OPEN", "warning", t.lidOpen, at);
  await setAlert(c, "LOW_BATTERY", "warning", t.battery < 20, at);
  await setAlert(c, "BACKUP_ACTIVE", "warning", Boolean(t.backupOn), at);

  // With no sensor the temperature is unknown, so leave temperature alerts as they are
  if (t.temperature !== null) {
    const rising = c.temperature !== undefined && t.temperature >= c.temperature;
    await setAlert(c, "TEMP_RANGE", "critical", outOfRange(t.temperature), at);
    await setAlert(c, "TEMP_RISING", "warning", t.temperature > 6 && t.temperature <= 8 && rising, at);
    c.temperature = t.temperature;
  }
}

export async function checkOffline() {
  if (run?.status !== "running") return;
  const limit = (run.sendIntervalSeconds ?? 5) * 3000;
  for (const c of containers.values()) {
    if (Date.now() - c.lastSeen > limit) await setAlert(c, "OFFLINE", "critical", true, new Date());
  }
}

export const getRun = () => run;
