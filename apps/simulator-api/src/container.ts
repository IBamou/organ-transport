import type { ContainerSnapshot, OrganType, Telemetry } from "@organ/contracts";

const LEAK = 0.0005;
const MAX_COOLING = 0.03;
const BACKUP_AT = 6; // demo value, not a clinical limit
const clamp = (v: number) => Math.min(1, Math.max(0, v));

export class SimContainer {
  lidOpen = false;
  coolingFailed = false;
  backupOn = false;
  private localBackup = false; // switched on by the container itself
  sensorFailed = false;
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
      // Without a sensor, the container cannot correct itself, so it holds steady power
      const correction = this.sensorFailed ? 0 : 0.5 * (this.temperature - this.targetTemperature);
      if (!this.sensorFailed) {
        if (this.temperature > BACKUP_AT && !this.backupOn) {
          this.backupOn = this.localBackup = true;
        } else if (this.localBackup && !this.coolingFailed && !this.lidOpen &&
                   this.temperature <= this.targetTemperature + 0.5) {
          this.backupOn = this.localBackup = false;
        }
      }
      const units = this.battery > 0 ? Number(!this.coolingFailed) + Number(this.backupOn) : 0;
      const capacity = units * MAX_COOLING;
      const output = Math.min(capacity, Math.max(0, (holding + correction) * MAX_COOLING));
      this.coolingPower = capacity ? clamp(output / capacity) : 0;
      this.temperature += leak - output;
      this.battery = Math.max(0, this.battery - 0.002 - 0.004 * this.coolingPower);
    }
  }

  setBackup(on: boolean) {
    if (!on && !this.sensorFailed && this.temperature > BACKUP_AT) return false; // safety first
    this.backupOn = on;
    this.localBackup = false;
    return true;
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
      sensorFailed: this.sensorFailed,
      networkDown: this.networkDown,
      backupOn: this.backupOn,
    };
  }

  report(runId: string, eventTime: Date, speed: number): Telemetry[] {
    const { id, networkDown, temperature, ...rest } = this.getSnapshot();
    this.buffer.push({
      ...rest,
      temperature: this.sensorFailed ? null : temperature,
      containerId: id,
      runId,
      speed,
      seq: ++this.seq,
      eventTime: eventTime.toISOString(),
    });
    if (networkDown) {
      if (this.buffer.length > 1000) this.buffer.shift();
      return [];
    }
    const out = this.buffer.splice(0);
    out.forEach((m, i) => (m.buffered = i < out.length - 1));
    return out;
  }
}
