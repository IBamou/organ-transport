#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"

node <<'EOF'
const fs = require("fs");
function patch(file, marker, find, replace) {
  const code = fs.readFileSync(file, "utf8");
  if (code.includes(marker)) return;
  if (!code.includes(find)) throw new Error(`Could not patch ${file}: ${find}`);
  fs.writeFileSync(file, code.replace(find, () => replace));
}

const container = "apps/simulator-api/src/container.ts";
patch(container, "const BACKUP_AT", "const MAX_COOLING = 0.03;",
  "const MAX_COOLING = 0.03;\nconst BACKUP_AT = 6; // demo value, not a clinical limit");
patch(container, "private localBackup", "  backupOn = false;",
  "  backupOn = false;\n  private localBackup = false; // switched on by the container itself");
patch(container, "this.temperature > BACKUP_AT && !this.backupOn", "      const units =",
`      if (!this.sensorFailed) {
        if (this.temperature > BACKUP_AT && !this.backupOn) {
          this.backupOn = this.localBackup = true;
        } else if (this.localBackup && !this.coolingFailed && !this.lidOpen &&
                   this.temperature <= this.targetTemperature + 0.5) {
          this.backupOn = this.localBackup = false;
        }
      }
      const units =`);
patch(container, "setBackup(on", "  getSnapshot()",
`  setBackup(on: boolean) {
    if (!on && !this.sensorFailed && this.temperature > BACKUP_AT) return false; // safety first
    this.backupOn = on;
    this.localBackup = false;
    return true;
  }

  getSnapshot()`);

patch("apps/simulator-api/src/server.ts", "c.setBackup(",
  `c.backupOn = command.type === "BACKUP_ON";
  broadcast();
  return { id: command.id, ok: true };`,
  `const ok = c.setBackup(command.type === "BACKUP_ON");
  broadcast();
  return { id: command.id, ok };`);

patch("apps/monitor-api/src/monitor.ts", '"BACKUP_ACTIVE"',
  '  await setAlert(c, "LOW_BATTERY", "warning", t.battery < 20, at);',
  '  await setAlert(c, "LOW_BATTERY", "warning", t.battery < 20, at);\n  await setAlert(c, "BACKUP_ACTIVE", "warning", Boolean(t.backupOn), at);');

patch("apps/dashboard-ui/src/App.tsx", "BACKUP_ACTIVE:",
  '  OFFLINE: "Connection lost",',
  '  OFFLINE: "Connection lost",\n  BACKUP_ACTIVE: "Backup cooling on",');
EOF

for app in apps/*; do echo "Checking $app"; npx tsc -p "$app"; done
echo "Local backup added."