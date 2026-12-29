import { useEffect, useState } from "react";
import type { Alert } from "@organ/contracts";

export const API = "http://localhost:3002";

const NAMES: Record<string, string> = {
  TEMP_RANGE: "Temperature out of range",
  TEMP_RISING: "Temperature rising",
  COOLING_FAILED: "Cooling failed",
  SENSOR_FAULT: "Sensor fault",
  LID_OPEN: "Lid open",
  LOW_BATTERY: "Low battery",
  OFFLINE: "Connection lost",
  BACKUP_ACTIVE: "Backup cooling on",
};
export const typeName = (type: string) => NAMES[type] ?? type;
export const alertName = (a: Alert) => (a.past ? "Past: " : "") + typeName(a.type);
export const levelOf = (a: Alert) => (a.severity === "critical" ? 2 : 1);

export function AckButton({ alert }: { alert: Alert }) {
  if (alert.acknowledged_at) return <span className="muted">✓ Acknowledged</span>;
  return <button onClick={() => fetch(`${API}/api/alerts/${alert.id}/ack`, { method: "POST" })}>Acknowledge</button>;
}

export function usePoll<T>(path: string) {
  const [data, setData] = useState<T>();
  useEffect(() => {
    let live = true;
    setData(undefined);
    const load = () =>
      fetch(API + path)
        .then((r) => (r.ok ? r.json() : Promise.reject()))
        .then((d: T) => live && setData(d))
        .catch(() => {});
    load();
    const timer = setInterval(load, 2000);
    return () => { live = false; clearInterval(timer); };
  }, [path]);
  return data;
}
