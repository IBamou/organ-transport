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
  buffered: z.boolean().optional(),
  backupOn: z.boolean().optional(),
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
  backupOn: boolean;
}

export interface SimulationState {
  chaos?: "off" | "calm" | "normal" | "chaos";
  status: "idle" | "running" | "paused";
  runId?: string;
  outsideTemperature: number;
  speed: number;
  containers: ContainerSnapshot[];
}

export interface SimulationStatusMessage {
  status: SimulationState["status"];
  runId?: string;
  speed: number;
  sendIntervalSeconds?: number;
  containerIds: string[];
}

export interface Alert {
  id: number;
  container_id: string;
  type: string;
  severity: "critical" | "warning";
  past: boolean;
  started_at: string;
  resolved_at: string | null;
  acknowledged_at: string | null;
}

export interface MonitoredContainer {
  id: string;
  temperature: number | null;
  secondsSinceSeen: number;
  latest: Telemetry | null;
}

export interface DashboardState {
  runStatus: SimulationState["status"];
  containers: MonitoredContainer[];
  active: Alert[];
  history: Alert[];
  commands: CommandRecord[];
}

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
