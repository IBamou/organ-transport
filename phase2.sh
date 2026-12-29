#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

if ! docker info >/dev/null 2>&1; then
  echo "Docker is not reachable. Start Docker Desktop and enable WSL integration for Ubuntu."
  exit 1
fi

mkdir -p infra

cat > infra/mosquitto.conf <<'EOF'
listener 1883
allow_anonymous true
EOF

cat > docker-compose.yml <<'EOF'
services:
  mosquitto:
    image: eclipse-mosquitto:2
    ports:
      - "127.0.0.1:1883:1883"
    volumes:
      - ./infra/mosquitto.conf:/mosquitto/config/mosquitto.conf:ro
EOF

# Add the status message type (only once)
if ! grep -q "SimulationStatusMessage" packages/contracts/src/index.ts; then
cat >> packages/contracts/src/index.ts <<'EOF'

export interface SimulationStatusMessage {
  status: SimulationState["status"];
  runId?: string;
  speed: number;
  sendIntervalSeconds?: number;
  containerIds: string[];
}
EOF
fi

cat > apps/simulator-api/src/publisher.ts <<'EOF'
import mqtt from "mqtt";
import type { SimulationStatusMessage, Telemetry } from "@organ/contracts";

const client = mqtt.connect(process.env.MQTT_URL ?? "mqtt://localhost:1883");
client.on("connect", () => console.log("MQTT connected"));
client.on("error", (err) => console.error("MQTT error:", err.message || err));

export function publishTelemetry(t: Telemetry) {
  client.publish(`containers/${t.containerId}/telemetry`, JSON.stringify(t), { qos: 1 });
}

let lastStatus = "";

export function publishStatus(status: SimulationStatusMessage) {
  const payload = JSON.stringify(status);
  if (payload === lastStatus) return; // only publish changes
  lastStatus = payload;
  client.publish("simulation/status", payload, { qos: 1, retain: true });
}
EOF

# Connect the publisher to the existing server
node <<'EOF'
const fs = require("fs");
const file = "apps/simulator-api/src/server.ts";
let code = fs.readFileSync(file, "utf8");

if (!code.includes("./publisher")) {
  const edit = (find, replace) => {
    if (!code.includes(find)) throw new Error("Could not find in server.ts: " + find);
    code = code.replace(find, () => replace);
  };

  edit(
    'import { SimulationEngine } from "./engine";',
    'import { SimulationEngine } from "./engine";\nimport { publishStatus, publishTelemetry } from "./publisher";',
  );
  edit(
    "const message = JSON.stringify(getState());",
    `const state = getState();
  publishStatus({
    status: state.status,
    runId: state.runId,
    speed: state.speed,
    sendIntervalSeconds: engine?.config.sendIntervalSeconds,
    containerIds: state.containers.map((c) => c.id),
  });
  const message = JSON.stringify(state);`,
  );
  edit("() => {}); // MQTT comes in Phase 2", "publishTelemetry);");
  fs.writeFileSync(file, code);
}
EOF

npm install mqtt -w simulator-api
docker compose up -d
echo "Phase 2 ready."