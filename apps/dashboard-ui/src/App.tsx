import { useEffect, useState } from "react";
import type { DashboardState } from "@organ/contracts";
import Alerts from "./Alerts";
import Analytics from "./Analytics";
import Containers from "./Containers";
import ThemeToggle from "./ThemeToggle";
import { useChime, useIncidents } from "./incidents";

const PAGES = [["containers", "Containers"], ["alerts", "Alerts"], ["analytics", "Analytics"]];
const currentPage = () => location.hash.replace("#/", "") || "containers";

export default function App() {
  const [state, setState] = useState<DashboardState | null>(null);
  const [page, setPage] = useState(currentPage);
  const [selected, setSelected] = useState<string>();
  const incidents = useIncidents(state);
  const [muted, toggleSound] = useChime(incidents);
  const urgent = incidents.filter((i) => i.needsYou).length;

  useEffect(() => {
    const onHash = () => setPage(currentPage());
    window.addEventListener("hashchange", onHash);
    return () => window.removeEventListener("hashchange", onHash);
  }, []);

  useEffect(() => {
    let ws: WebSocket;
    let retry: number;
    let closed = false;
    const connect = () => {
      ws = new WebSocket("ws://localhost:3002/ws");
      ws.onmessage = (e) => setState(JSON.parse(e.data));
      ws.onclose = () => {
        if (closed) return;
        setState(null);
        retry = window.setTimeout(connect, 1000);
      };
    };
    connect();
    return () => { closed = true; clearTimeout(retry); ws.close(); };
  }, []);

  if (!state) return <p className="empty">Connecting to the monitoring service...</p>;

  const open = (id: string) => { setSelected(id); location.hash = "#/containers"; };
  const quiet = { ...state, active: state.active.filter((a) => a.type !== "BACKUP_ACTIVE") };

  return (
    <div className="page">
      <header>
        <h1>Transport Monitoring</h1>
        <span className={`pill ${state.runStatus}`}>{state.runStatus}</span>
        <nav>
          {PAGES.map(([key, label]) => (
            <a key={key} href={`#/${key}`} className={page === key ? "on" : ""}>
              {label}
              {key === "alerts" && urgent > 0 && <span className="badge l2">{urgent}</span>}
            </a>
          ))}
        </nav>
        <button onClick={toggleSound}>{muted ? "🔇 Muted" : "🔊 Sound"}</button>
        <ThemeToggle />
      </header>
      {page === "alerts" ? <Alerts incidents={incidents} onOpen={open} />
        : page === "analytics" ? <Analytics />
        : <Containers state={quiet} selected={selected} onSelect={setSelected} />}
      {page !== "alerts" && urgent > 0 && (
        <div className="toasts">
          <button className="toast l2" onClick={() => (location.hash = "#/alerts")}>
            {urgent === 1 ? "1 container needs" : `${urgent} containers need`} your attention
          </button>
        </div>
      )}
    </div>
  );
}
