import type { CommandRecord } from "@organ/contracts";

export default function Commands({ id, on, commands }: { id: string; on?: boolean; commands: CommandRecord[] }) {
  const type = on ? "BACKUP_OFF" : "BACKUP_ON";
  const mine = commands.filter((c) => c.container_id === id).slice(0, 5);

  return (
    <>
      <h3>Backup cooling: {on ? "ON" : "off"}</h3>
      <button className="primary"
        onClick={() => fetch(`http://localhost:3002/api/containers/${id}/commands/${type}`, { method: "POST" })}>
        Turn backup {on ? "off" : "on"}
      </button>
      {mine.map((c) => (
        <div key={c.id} className="row item">
          <span>{new Date(c.created_at).toLocaleTimeString()} · {c.type} ({c.source})</span>
          <b>{c.status}</b>
        </div>
      ))}
    </>
  );
}
