import pg from "pg";

export const db = new pg.Pool({
  connectionString: process.env.DATABASE_URL ?? "postgres://organ:organ@localhost:5433/organ",
});

export async function initDb() {
  await db.query(`
    CREATE EXTENSION IF NOT EXISTS timescaledb;
    CREATE TABLE IF NOT EXISTS telemetry (
      event_time timestamptz NOT NULL,
      received_at timestamptz NOT NULL DEFAULT now(),
      run_id text NOT NULL,
      container_id text NOT NULL,
      seq int NOT NULL,
      temperature real,
      data jsonb NOT NULL,
      UNIQUE (run_id, container_id, seq, event_time)
    );
    SELECT create_hypertable('telemetry', 'event_time', if_not_exists => TRUE);
    CREATE TABLE IF NOT EXISTS alerts (
      id serial PRIMARY KEY,
      run_id text NOT NULL,
      container_id text NOT NULL,
      type text NOT NULL,
      severity text NOT NULL,
      past boolean NOT NULL DEFAULT false,
      started_at timestamptz NOT NULL,
      resolved_at timestamptz
    );
  `);
  // Live state is rebuilt on startup, so close anything left open
  await db.query("UPDATE alerts SET resolved_at = GREATEST(now(), started_at) WHERE resolved_at IS NULL");
}
