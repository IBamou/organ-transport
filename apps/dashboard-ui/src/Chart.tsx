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

  const min = Math.floor(Math.min(0, ...points));
  const max = Math.ceil(Math.max(10, ...points));
  const y = (t: number) => 190 - ((t - min) / (max - min)) * 180;
  const line = points.map((t, i) => `${30 + (i / Math.max(1, points.length - 1)) * 370},${y(t)}`).join(" ");

  return (
    <svg viewBox="0 0 400 200" width="100%">
      <rect x="30" width="370" y={y(8)} height={y(2) - y(8)} fill="#22c55e" opacity="0.1" />
      {[min, 2, 8, max].map((t, i) => (
        <text key={i} x="0" y={y(t) + 4} fontSize="11" fill="#94a3b8">{t}°</text>
      ))}
      <polyline points={line} fill="none" stroke="#38bdf8" strokeWidth="2" />
    </svg>
  );
}
