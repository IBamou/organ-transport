import { useEffect, useState } from "react";
import type { OrganType, SimulationState } from "@organ/contracts";

const API = "http://localhost:3001";
const ORGANS: OrganType[] = ["kidney", "liver", "heart", "lung"];

const send = async (path: string, body?: object, method = "POST") => {
  const res = await fetch(API + path, {
    method,
    headers: body ? { "Content-Type": "application/json" } : undefined,
    body: body ? JSON.stringify(body) : undefined,
  });
  if (!res.ok) alert("Request rejected. Check the values you entered.");
};

const FIELDS = [
  ["containerCount", "Containers (1-100)"],
  ["startTemperature", "Starting temperature °C"],
  ["targetTemperature", "Target temperature °C (0-10)"],
  ["outsideTemperature", "Outside temperature °C (-10 to 45)"],
  ["sendIntervalSeconds", "Send state every (seconds)"],
  ["speed", "Simulation speed (1-20)"],
] as const;

export default function App() {
  const [state, setState] = useState<SimulationState | null>(null);
  const [organs, setOrgans] = useState<OrganType[]>(ORGANS);
  const [newOrgan, setNewOrgan] = useState<OrganType>("kidney");
  const [form, setForm] = useState({
    containerCount: 4,
    startTemperature: 4,
    targetTemperature: 4,
    outsideTemperature: 25,
    sendIntervalSeconds: 5,
    speed: 10,
  });

  useEffect(() => {
    let ws: WebSocket;
    let retry: number;
    let closed = false;
    const connect = () => {
      ws = new WebSocket("ws://localhost:3001/ws");
      ws.onmessage = (e) => setState(JSON.parse(e.data));
      ws.onclose = () => {
        if (closed) return;
        setState(null);
        retry = window.setTimeout(connect, 1000);
      };
    };
    connect();
    return () => {
      closed = true;
      clearTimeout(retry);
      ws.close();
    };
  }, []);

  if (!state) return <p>Connecting to the simulator API...</p>;

  if (state.status === "idle") {
    return (
      <div className="setup">
        <h1>Simulation Setup</h1>
        {FIELDS.map(([key, label]) => (
          <label key={key} className="field">
            {label}
            <input
              type="number"
              value={form[key]}
              onChange={(e) =>
                setForm({ ...form, [key]: Number(e.target.value) })
              }
            />
          </label>
        ))}
        <div>
          {ORGANS.map((o) => (
            <label key={o}>
              <input
                type="checkbox"
                checked={organs.includes(o)}
                onChange={() =>
                  setOrgans(
                    organs.includes(o)
                      ? organs.filter((x) => x !== o)
                      : [...organs, o],
                  )
                }
              />
              {o}{" "}
            </label>
          ))}
        </div>
        <button
          className="primary"
          disabled={!organs.length}
          onClick={() =>
            send("/api/simulation/start", { ...form, organTypes: organs })
          }
        >
          ▶ Run Simulation
        </button>
      </div>
    );
  }

  return (
    <div>
      <h1>
        Container Simulator <small>({state.status})</small>
      </h1>
      <div className="toolbar">
        <button
          onClick={() =>
            send(
              `/api/simulation/${state.status === "paused" ? "resume" : "pause"}`,
            )
          }
        >
          {state.status === "paused" ? "▶ Resume" : "⏸ Pause"}
        </button>
        <button onClick={() => send("/api/simulation/stop")}>⏹ Stop</button>
        <label>
          Speed {state.speed}x
          <input
            type="range"
            min="1"
            max="20"
            value={state.speed}
            onChange={(e) =>
              send("/api/simulation/settings", {
                speed: Number(e.target.value),
              })
            }
          />
        </label>
        <label>
          Outside {state.outsideTemperature}°C
          <input
            type="range"
            min="-10"
            max="45"
            value={state.outsideTemperature}
            onChange={(e) =>
              send("/api/simulation/settings", {
                outsideTemperature: Number(e.target.value),
              })
            }
          />
        </label>
        <select
          value={newOrgan}
          onChange={(e) => setNewOrgan(e.target.value as OrganType)}
        >
          {ORGANS.map((o) => (
            <option key={o}>{o}</option>
          ))}
        </select>
        <button
          onClick={() => send("/api/containers", { organType: newOrgan })}
        >
          + Add container
        </button>
      </div>

      <div className="grid">
        {state.containers.map((c) => {
          const critical = c.temperature < 2 || c.temperature > 8;
          const fault = (name: string) =>
            send(`/api/containers/${c.id}/${name}`);
          const toggle = (
            name: string,
            on: boolean,
            offText: string,
            onText: string,
          ) => (
            <button className={on ? "active" : ""} onClick={() => fault(name)}>
              {on ? onText : offText}
            </button>
          );
          return (
            <div key={c.id} className={critical ? "card critical" : "card"}>
              <div className="row">
                <b>
                  {c.id} · {c.organType}
                </b>
                <button
                  title="Remove"
                  onClick={() =>
                    send(`/api/containers/${c.id}`, undefined, "DELETE")
                  }
                >
                  ✕
                </button>
              </div>
              <div className="temp">{c.temperature.toFixed(2)}°C</div>
              <div>Target {c.targetTemperature}°C</div>
              <div>Cooling {c.coolingPower}%{c.backupOn ? " · BACKUP ON" : ""}</div>
              <progress max="100" value={c.coolingPower} />
              <div>Battery {c.battery}%</div>
              <progress max="100" value={c.battery} />
              <div className="actions">
                {toggle("lid", c.lidOpen, "Open lid", "Close lid")}
                {toggle(
                  "cooling",
                  c.coolingFailed,
                  "Fail cooling",
                  "Fix cooling",
                )}
                {toggle("sensor", c.sensorFailed, "Fail sensor", "Fix sensor")}
                {toggle("network", c.networkDown, "Cut network", "Connect")}
                <button onClick={() => fault("drain")}>Battery -25%</button>
                <button onClick={() => fault("recharge")}>Recharge</button>
              </div>
            </div>
          );
        })}
      </div>
    </div>
  );
}
