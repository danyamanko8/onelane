# How Onelane works

Every change of the queue is one Lua script ([lib/onelane/lua](../lib/onelane/lua)). Redis runs scripts one at a time,
so a script sees the whole state and no worker can get in between. There are no locks to take in the right order and
none to forget.

## The life of a job

```mermaid
stateDiagram-v2
    [*] --> pending: perform_async
    [*] --> scheduled: perform_in
    scheduled --> pending: due
    pending --> processing: claim
    pending --> expired: too late
    processing --> completed
    processing --> scheduled: failed
    processing --> dead: gave up
    processing --> pending: worker lost
    dead --> pending: retry
    completed --> [*]
    expired --> [*]
```

## Lanes without scanning

The simple way to respect lanes is to walk the queue until a job with free lanes is found. It works until ten thousand
jobs wait for one lane and every worker walks past all of them.

Onelane keeps a sorted set for each lane, ordered by the number a job got when it was enqueued. A job is **ready** when
it is first in all its lanes and none of them is held. Ready jobs are in the set of their queue, and a worker takes the
first one.

```mermaid
flowchart LR
    subgraph lanes [Lane sets]
        A["account:1 → #4, #5, #9"]
        B["account:2 → #6"]
    end
    subgraph ready [Ready set of the queue]
        R["#4, #6, #7"]
    end
    A -- first --> R
    B -- first --> R
    N["#7, no lane"] --> R
    R -- claim --> W[Worker]
```

Only two events can make a job ready: it enters an empty lane, or the job before it leaves. Both look at the first job
of the lanes involved, so the cost barely depends on how many jobs wait.

An older job can return to a lane after a newer one became ready, for example when a worker hands it back. That is why
a claim checks the lanes once more. The newer job is put aside and offered again when its turn comes.

## Leases

A claimed job stays in Redis together with a lease and a random token. The worker renews the lease three times within
its length. When it stops doing so, any other worker finds the job and puts it back into its old place.

Completing a job takes the token. A worker that lost its lease holds an old one, so it cannot complete or fail the job
of the new owner. Leases use the clock of Redis, so the clocks of the workers do not matter.

A recovered run counts as an attempt. A job that kills its worker every time ends up dead instead of going round
forever.

## Rate limits

The starts of a limiter are a sorted set with the time of each one. A job over the limit leaves the ready set for the
waiting set of its limiter, and comes back when the oldest start is out of the window. Waiting jobs take no threads and
no attempts. The window slides, so there is no burst of twice the limit on the border of two periods.

## Batches

The jobs of a batch are stored in one `MULTI` together with their number. Each finished job lowers the number, and the
last one enqueues the job given as `on_success`, in the same script. An expired job counts as finished, a dead one does
not. A batch is forgotten after 30 days without progress, the time a dead job is kept.

## Cron

Every worker looks at the schedule once a second. The id of a periodic job is made from the schedule and the time of
the tick, and a job whose id exists is a duplicate. So no leader has to be elected: every worker may enqueue a tick and
only the first one succeeds. A tick that came while no worker was running is not made up for.

## Lost connections

Servers and load balancers close connections that were idle, for example while a job ran for ten minutes. A command that
meets a closed connection is repeated on a new one. Repeating is safe, because the id of a job can be stored only once
and its token settles it only once.

A claim is the exception. Its answer may be lost after Redis has already given the job away, and a repeated claim would
take a second one. So a claim is not repeated, and the lost job comes back when its lease ends.

## Shutdown

| Signal | What the worker does |
|---|---|
| `TERM`, `INT` | Takes no new jobs, waits up to `shutdown_timeout`, hands back what is still running and exits with 0. |
| `TSTP` | Finishes the running jobs and takes no new ones. |
| `USR2` | Goes on after `TSTP`. |

## Keys in Redis

All keys start with `{namespace}:`, so they live in one slot of a cluster.

| Key | Type | Contents |
|---|---|---|
| `job:<id>` | hash | The job. Kept for a day after its end, a dead one for 30 days. |
| `pending`, `scheduled`, `processing`, `dead` | sorted set | Jobs by status, scored by sequence, start time, end of the lease and time of death. |
| `lane:<lane>` | sorted set | Waiting jobs of a lane. |
| `ready:<queue>` | sorted set | Jobs that can start now. |
| `limited:<limiter>`, `starts:<limiter>` | sorted set | Jobs over the limit, and recent starts. |
| `batch:<id>` | hash | Jobs left and the one to enqueue after them. |
