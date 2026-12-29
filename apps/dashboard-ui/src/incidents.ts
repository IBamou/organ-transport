import { useEffect, useMemo, useRef, useState } from "react";
import type { Alert, DashboardState } from "@organ/contracts";

export interface Incident {
  id: string;
  alerts: Alert[];
  critical: boolean;
  since: string;
  temperature: number | null;
  backupOn: boolean;
  needsYou: boolean;
}

// Problems that backup cooling cannot fix
const HUMAN = ["SENSOR_FAULT", "OFFLINE", "LID_OPEN", "LOW_BATTERY"];

export function useIncidents(state: DashboardState | null) {
  const trend = useRef(new Map<string, { t: number; rising: boolean }>());
  return useMemo(() => {
    if (!state) return [];
    const list: Incident[] = [];
    for (const c of state.containers) {
      const previous = trend.current.get(c.id);
      if (c.temperature !== null && c.temperature !== previous?.t) {
        trend.current.set(c.id, { t: c.temperature, rising: previous ? c.temperature > previous.t : false });
      }
      const alerts = state.active.filter((a) => a.container_id === c.id && a.type !== "BACKUP_ACTIVE");
      if (!alerts.length) continue;
      const backupOn = Boolean(c.latest?.backupOn);
      const handled = backupOn && !trend.current.get(c.id)?.rising && !alerts.some((a) => HUMAN.includes(a.type));
      list.push({
        id: c.id,
        alerts,
        critical: alerts.some((a) => a.severity === "critical"),
        since: alerts.map((a) => a.started_at).sort()[0],
        temperature: c.temperature,
        backupOn,
        needsYou: !handled,
      });
    }
    // Critical first, then oldest first, so rows do not jump around
    return list.sort((a, b) => Number(b.critical) - Number(a.critical) || a.since.localeCompare(b.since) || a.id.localeCompare(b.id));
  }, [state]);
}

let audio: AudioContext | undefined;
// Browsers only allow sound after the user has clicked the page
window.addEventListener("pointerdown", () => {
  audio ??= new AudioContext();
  audio.resume();
});

function chime() {
  if (!audio) return;
  const gain = audio.createGain();
  const tone = audio.createOscillator();
  gain.gain.setValueAtTime(0.15, audio.currentTime);
  gain.gain.exponentialRampToValueAtTime(0.001, audio.currentTime + 0.6);
  tone.frequency.setValueAtTime(880, audio.currentTime);
  tone.frequency.setValueAtTime(660, audio.currentTime + 0.2);
  tone.connect(gain).connect(audio.destination);
  tone.start();
  tone.stop(audio.currentTime + 0.6);
}

export function useChime(incidents: Incident[]) {
  const [muted, setMuted] = useState(() => localStorage.getItem("muted") === "yes");
  const lastSeen = useRef(new Map<string, number>());
  useEffect(() => {
    const now = Date.now();
    let ring = false;
    for (const i of incidents.filter((x) => x.needsYou)) {
      // Ring only if this container was not in the list during the last minute
      const acknowledged = i.alerts.every((a) => a.acknowledged_at);
      if (!acknowledged && now - (lastSeen.current.get(i.id) ?? 0) > 60000) ring = true;
      lastSeen.current.set(i.id, now);
    }
    if (ring && !muted) chime();
  }, [incidents, muted]);
  const toggle = () => {
    localStorage.setItem("muted", muted ? "no" : "yes");
    setMuted(!muted);
  };
  return [muted, toggle] as const;
}
