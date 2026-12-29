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
