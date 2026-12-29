import { useEffect, useState } from "react";

export default function Chart({ id }: { id: string }) {
  const [points, setPoints] = useState<number[]>([]);

  useEffect(() => {
    let current = true;
    setPoints([]);
    const load = () =>
      fetch(`http://localhost:3002/api/containers/${id}/history`)
        .then((r) => r.json())
        .then((rows: { temperature: number }[]) => current && setPoints(rows.map((r) => r.temperature)))
        .catch(() => {});
    load();
    const timer = setInterval(load, 2000);
    return () => { current = false; clearInterval(timer); };
  }, [id]);

  const min = Math.min(0, ...points);
  const max = Math.max(10, ...points);
  const y = (t: number) => 190 - ((t - min) / (max - min)) * 180;
  const line = points.map((t, i) => `${(i / Math.max(1, points.length - 1)) * 600},${y(t)}`).join(" ");

  return (
    <div className="panel">
      <h3>{id} temperature (limits 2°C and 8°C)</h3>
      <svg viewBox="0 0 600 200" width="100%">
        {[2, 8].map((t) => <line key={t} x1="0" x2="600" y1={y(t)} y2={y(t)} stroke="#ef4444" strokeDasharray="6" />)}
        <polyline points={line} fill="none" stroke="#38bdf8" strokeWidth="2" />
      </svg>
    </div>
  );
}
