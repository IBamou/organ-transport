#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"
SRC=apps/dashboard-ui/src

cat > $SRC/ThemeToggle.tsx <<'END_TOGGLE'
import { useEffect, useState } from "react";

const initial = () =>
  localStorage.getItem("theme") ?? (matchMedia("(prefers-color-scheme: light)").matches ? "light" : "dark");

export default function ThemeToggle() {
  const [theme, setTheme] = useState(initial);
  useEffect(() => {
    document.documentElement.dataset.theme = theme;
    localStorage.setItem("theme", theme);
  }, [theme]);
  const dark = theme === "dark";
  const label = dark ? "Switch to light mode" : "Switch to dark mode";
  return (
    <button className="icon" title={label} aria-label={label} onClick={() => setTheme(dark ? "light" : "dark")}>
      <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round">
        {dark ? (
          <>
            <circle cx="12" cy="12" r="4" />
            <path d="M12 2v2M12 20v2M2 12h2M20 12h2M5 5l1.5 1.5M17.5 17.5L19 19M19 5l-1.5 1.5M6.5 17.5L5 19" />
          </>
        ) : (
          <path d="M21 13A9 9 0 1 1 11 3a7 7 0 0 0 10 10z" />
        )}
      </svg>
    </button>
  );
}
END_TOGGLE

if ! grep -q ThemeToggle $SRC/App.tsx; then
  sed -i '1i import ThemeToggle from "./ThemeToggle";' $SRC/App.tsx
  sed -i 's|</nav>|</nav><ThemeToggle />|' $SRC/App.tsx
fi

cat > $SRC/index.css <<'END_CSS'
:root {
  color-scheme: dark;
  --bg: #0a0f1a; --surface: #121a2a; --raised: #1b2538; --border: #26324a;
  --text: #e8edf5; --muted: #8b98ad; --accent: #3b82f6;
  --ok: #22c55e; --warn: #f59e0b; --bad: #ef4444;
  --shadow: 0 1px 3px #0006;
}
:root[data-theme="light"] {
  color-scheme: light;
  --bg: #f4f6fa; --surface: #ffffff; --raised: #eef1f7; --border: #dde3ee;
  --text: #131a28; --muted: #5b677d; --accent: #2563eb;
  --ok: #15803d; --warn: #b45309; --bad: #dc2626;
  --shadow: 0 1px 3px #1b25381a;
}
* { box-sizing: border-box; }
body { margin: 0; padding: 0 24px 40px; background: var(--bg); color: var(--text); font-family: Inter, "Segoe UI", system-ui, sans-serif; line-height: 1.45; }
button, input, select { font: inherit; font-size: 14px; color: inherit; background: var(--surface); border: 1px solid var(--border); border-radius: 10px; padding: 8px 14px; }
button { cursor: pointer; transition: transform .12s, border-color .12s, background .12s; }
button:hover { border-color: var(--accent); }
:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
button.active { background: var(--warn); color: #fff; }
button.primary { background: var(--accent); border-color: var(--accent); color: #fff; }
h1 { font-size: 18px; letter-spacing: -.01em; }
h2 { margin: 0; }
h3 { font-size: 13px; text-transform: uppercase; letter-spacing: .06em; color: var(--muted); }
.page { max-width: 1280px; margin: auto; }
header { display: flex; flex-wrap: wrap; align-items: center; gap: 12px; position: sticky; top: 0; z-index: 2; background: var(--bg); border-bottom: 1px solid var(--border); margin-bottom: 24px; padding: 4px 0; }
nav { display: flex; gap: 4px; margin-left: auto; background: var(--raised); padding: 4px; border-radius: 12px; }
nav a { display: flex; gap: 6px; align-items: center; padding: 6px 14px; border-radius: 9px; color: var(--muted); font-size: 14px; text-decoration: none; }
nav a.on { background: var(--surface); color: var(--text); box-shadow: var(--shadow); }
.icon { display: grid; place-items: center; padding: 9px; }
.row { display: flex; justify-content: space-between; align-items: center; gap: 8px; }
.muted { color: var(--muted); font-size: 13px; }
.organ { text-transform: capitalize; text-align: left; }
.pill, .badge { font-size: 11px; font-weight: 600; padding: 3px 9px; border-radius: 99px; background: var(--raised); text-transform: capitalize; }
.pill.running { background: #15803d; color: #fff; }
.pill.paused, .badge.l1, .toast.l1 { background: #b45309; color: #fff; }
.badge.l2, .toast.l2 { background: #dc2626; color: #fff; }
.badge.l0 { color: var(--ok); }
.tiles { display: grid; grid-template-columns: repeat(auto-fit, minmax(160px, 1fr)); gap: 12px; margin-bottom: 20px; }
.tile { text-align: left; padding: 16px 18px; color: var(--muted); box-shadow: var(--shadow); }
.tile strong { display: block; font-size: 30px; color: var(--text); font-variant-numeric: tabular-nums; }
.tile.l2 strong { color: var(--bad); }
.tile.l1 strong { color: var(--warn); }
.tile.on { border-color: var(--accent); box-shadow: 0 0 0 1px var(--accent); }
.search { width: 100%; max-width: 340px; margin-bottom: 20px; }
.grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(260px, 1fr)); gap: 16px; }
.card { display: flex; flex-direction: column; gap: 8px; align-items: stretch; background: var(--surface); border-radius: 16px; padding: 18px; box-shadow: var(--shadow); }
.card:hover { transform: translateY(-2px); }
.card.l1 { border-color: var(--warn); }
.card.l2, .card.critical { border-color: var(--bad); box-shadow: 0 0 0 1px var(--bad); }
.temp { font-size: 46px; font-weight: 700; letter-spacing: -.03em; font-variant-numeric: tabular-nums; margin-top: 4px; }
.card.l2 .temp, .critical .temp { color: var(--bad); }
.card .temp.stale { color: var(--muted); }
.tags { display: flex; flex-wrap: wrap; gap: 4px; min-height: 20px; }
progress { width: 100%; height: 5px; accent-color: var(--accent); }
.panel { margin-top: 24px; background: var(--surface); border: 1px solid var(--border); border-radius: 16px; padding: 18px; overflow-x: auto; box-shadow: var(--shadow); }
.panel.tile { margin: 0; }
table { width: 100%; border-collapse: collapse; text-align: left; font-size: 14px; }
th { color: var(--muted); font-size: 12px; font-weight: 600; text-transform: uppercase; letter-spacing: .05em; }
th, td { padding: 12px 8px; border-bottom: 1px solid var(--border); }
tbody tr:hover { background: var(--raised); }
.dot { display: inline-block; width: 8px; height: 8px; margin-right: 8px; border-radius: 99px; background: var(--warn); }
.dot.l2 { background: var(--bad); }
.drawer { position: fixed; z-index: 3; top: 0; right: 0; bottom: 0; width: min(440px, 100%); overflow-y: auto; padding: 24px; background: var(--surface); border-left: 1px solid var(--border); box-shadow: -12px 0 32px #0004; }
.item { padding: 10px 0; border-bottom: 1px solid var(--border); }
.toasts { position: fixed; z-index: 4; bottom: 16px; left: 16px; display: grid; gap: 8px; }
.toast { text-align: left; border: none; box-shadow: 0 8px 24px #0004; }
.empty { text-align: center; color: var(--muted); padding: 48px; }
.toolbar { display: flex; flex-wrap: wrap; gap: 12px; align-items: center; margin-bottom: 20px; }
.bar { display: grid; grid-template-columns: 200px 1fr 40px; gap: 10px; align-items: center; margin: 10px 0; font-size: 14px; }
.bar div { background: var(--raised); border-radius: 4px; }
.bar i { display: block; height: 10px; background: var(--accent); border-radius: 4px; }
END_CSS

npx tsc -p apps/dashboard-ui
echo "DONE: theme installed"