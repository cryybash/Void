#[ aurora: a tiny job scheduler.
   Jobs run in priority order; failures are retried with backoff. ]#
import std/[heapqueue, strformat, tables, times]

type
  Priority* = enum
    pLow, pNormal, pHigh, pUrgent

  Job* = object
    id*: int
    name*: string
    priority*: Priority
    attempts: int
    due: float

  Scheduler* = ref object
    queue: HeapQueue[Job]
    done: Table[int, Duration]
    maxAttempts = 3

proc `<`(a, b: Job): bool =
  ## Higher priority first, then the earliest due time.
  if a.priority != b.priority: a.priority > b.priority
  else: a.due < b.due

proc newScheduler*(maxAttempts = 3): Scheduler =
  Scheduler(queue: initHeapQueue[Job](), maxAttempts: maxAttempts)

proc submit*(s: Scheduler, name: string, priority = pNormal): int =
  result = s.queue.len + s.done.len + 1
  s.queue.push Job(id: result, name: name, priority: priority, due: epochTime())

proc backoff(attempt: int): float {.inline.} =
  0.25 * float(1 shl attempt)          # 0.25 s, 0.5 s, 1 s...

iterator drain*(s: Scheduler, run: proc (j: Job): bool): Job =
  while s.queue.len > 0:
    var job = s.queue.pop()
    let started = getTime()
    if run(job):
      s.done[job.id] = getTime() - started
      yield job
    elif job.attempts + 1 < s.maxAttempts:
      inc job.attempts
      job.due = epochTime() + backoff(job.attempts)
      s.queue.push job
    else:
      echo &"giving up on {job.name} after {job.attempts + 1} attempts"

when isMainModule:
  let s = newScheduler()
  discard s.submit("index docs", pHigh)
  discard s.submit("send digest")
  discard s.submit("rotate logs", pLow)
  for job in s.drain(proc (j: Job): bool = j.name.len mod 2 == 0 or true):
    echo &"[{job.priority}] {job.name} done in {s.done[job.id].inMilliseconds} ms"
  doAssert s.done.len == 3
