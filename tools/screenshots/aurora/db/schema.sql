-- Jobs and their runs. One row per attempt keeps the retry history.
CREATE TABLE IF NOT EXISTS jobs (
    id          SERIAL PRIMARY KEY,
    name        TEXT NOT NULL,
    priority    SMALLINT NOT NULL DEFAULT 1 CHECK (priority BETWEEN 0 AND 3),
    created_at  TIMESTAMP NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS runs (
    id          SERIAL PRIMARY KEY,
    job_id      INTEGER NOT NULL REFERENCES jobs (id) ON DELETE CASCADE,
    attempt     INTEGER NOT NULL,
    ok          BOOLEAN NOT NULL DEFAULT false,
    millis      INTEGER,
    error       TEXT
);

CREATE INDEX runs_by_job ON runs (job_id, attempt);

/* The slowest successful jobs of the last day. */
SELECT j.name, max(r.millis) AS worst, count(*) AS attempts
FROM jobs j
JOIN runs r ON r.job_id = j.id
WHERE r.ok = true AND j.created_at > now() - INTERVAL '1 day'
GROUP BY j.name
HAVING count(*) > 1
ORDER BY worst DESC
LIMIT 10;
