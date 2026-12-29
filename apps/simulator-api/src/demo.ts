import { SimulationEngine } from "./engine";

const engine = new SimulationEngine(
  {
    containerCount: 2,
    organTypes: ["kidney", "liver"],
    startTemperature: 4,
    targetTemperature: 4,
    outsideTemperature: 25,
    sendIntervalSeconds: 5,
    speed: 10,
  },
  (m) => console.log(m.containerId, `seq=${m.seq}`, `${m.temperature}°C`, `cooling=${m.coolingPower}%`),
);

const [first, second] = engine.containers;
const after = (seconds: number, label: string, action: () => void) =>
  setTimeout(() => { console.log(`--- ${label}`); action(); }, seconds * 1000);

engine.start();
after(11, "C-001 cooling failed", () => (first.coolingFailed = true));
after(16, "C-002 network cut", () => (second.networkDown = true));
after(31, "C-002 network restored", () => (second.networkDown = false));
after(46, "done", () => engine.pause());