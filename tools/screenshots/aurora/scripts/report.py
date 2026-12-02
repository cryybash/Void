"""Weekly report: which jobs fail most, and how long the good runs take."""

from __future__ import annotations

import statistics
from collections import Counter
from dataclasses import dataclass, field


@dataclass
class Run:
    job: str
    ok: bool
    millis: int | None = None
    tags: list[str] = field(default_factory=list)


class Report:
    """Collects runs, then summarises them."""

    def __init__(self, runs: list[Run]):
        self.runs = runs

    @property
    def failures(self) -> Counter[str]:
        return Counter(r.job for r in self.runs if not r.ok)

    def timings(self, job: str) -> dict[str, float]:
        good = [r.millis for r in self.runs if r.ok and r.job == job and r.millis]
        if not good:
            return {}
        return {"median": statistics.median(good), "worst": max(good)}

    def render(self) -> str:
        lines = [f"{len(self.runs)} runs, {sum(self.failures.values())} failed"]
        for job, n in self.failures.most_common(3):
            t = self.timings(job)
            lines.append(f"  {job:<14} {n:>3} failures  median {t.get('median', 0):.0f} ms")
        return "\n".join(lines)


if __name__ == "__main__":
    runs = [Run("index docs", True, 120), Run("index docs", False),
            Run("send digest", True, 40), Run("rotate logs", False)]
    print(Report(runs).render())
