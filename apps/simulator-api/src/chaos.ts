import type { SimContainer } from "./container";

export type Level = "off" | "calm" | "normal" | "chaos";
export type Fault = "lidOpen" | "coolingFailed" | "sensorFailed" | "networkDown";
const FAULTS: Fault[] = ["coolingFailed", "lidOpen", "networkDown", "sensorFailed"];
const CHANCE: Record<Level, number> = { off: 0, calm: 0.03, normal: 0.1, chaos: 0.4 }; // per second
let timed: { c: SimContainer; fault: Fault; left: number }[] = [];

const shuffle = <T>(list: T[]) => [...list].sort(() => Math.random() - 0.5);

function inject(c: SimContainer, fault: Fault, seconds: number) {
  if (c[fault]) return; // already on, perhaps set by the user
  c[fault] = true;
  timed.push({ c, fault, left: seconds });
}

export const forget = (c: SimContainer, fault: Fault) => {
  timed = timed.filter((t) => t.c !== c || t.fault !== fault);
};
export const clear = () => { timed = []; };

export function tick(containers: SimContainer[], level: Level) {
  timed = timed.filter((t) => {
    if (--t.left > 0) return true;
    t.c[t.fault] = false;
    return false;
  });
  if (containers.length && Math.random() < CHANCE[level]) {
    inject(shuffle(containers)[0], shuffle(FAULTS)[0], 20 + Math.random() * 40);
  }
}

export function scenario(name: string, containers: SimContainer[]) {
  const mixed = shuffle(containers);
  if (name === "cooling") mixed.slice(0, 3).forEach((c) => inject(c, "coolingFailed", 90));
  if (name === "network") mixed.slice(0, Math.ceil(mixed.length / 2)).forEach((c) => inject(c, "networkDown", 30));
  if (name === "storm") mixed.slice(0, 8).forEach((c, i) => inject(c, FAULTS[i % FAULTS.length], 60));
  if (name === "reset") {
    clear();
    containers.forEach((c) => {
      FAULTS.forEach((f) => (c[f] = false));
      c.battery = 100;
    });
  }
}
