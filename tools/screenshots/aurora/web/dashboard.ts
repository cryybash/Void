// Live dashboard: polls the scheduler and renders a status table.
import { formatDistance } from "./time";

type Status = "queued" | "running" | "done" | "failed";

interface Job {
  readonly id: number;
  name: string;
  status: Status;
  startedAt?: Date;
  millis?: number;
}

const POLL_MS = 2_000;
const badge: Record<Status, string> = {
  queued: "…", running: "▶", done: "✓", failed: "✗",
};

export class Dashboard {
  private jobs = new Map<number, Job>();
  private timer?: ReturnType<typeof setInterval>;

  constructor(private readonly root: HTMLElement, private api = "/api/jobs") {}

  async refresh(): Promise<void> {
    const res = await fetch(this.api, { headers: { accept: "application/json" } });
    if (!res.ok) throw new Error(`scheduler said ${res.status}`);
    const list: Job[] = await res.json();
    for (const job of list) this.jobs.set(job.id, job);
    this.render();
  }

  start(): void {
    this.timer = setInterval(() => this.refresh().catch(console.error), POLL_MS);
  }

  stop(): void {
    clearInterval(this.timer);
  }

  private render(): void {
    const rows = [...this.jobs.values()]
      .sort((a, b) => a.id - b.id)
      .map((j) => `<tr><td>${badge[j.status]}</td><td>${j.name}</td>` +
                  `<td>${j.millis ?? "-"} ms</td></tr>`);
    this.root.innerHTML = `<table>${rows.join("")}</table>`;
  }
}
