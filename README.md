# blood-flow
This is a first attempt to add flows to the Blood Language.
This includes green threads over non-blocking I/O so we can do things similar to a language I love, Kotlin.

Any constructive comments appreciated.

Trait-based and service-based green threads (`pkg/green`), a readiness reactor for non-blocking I/O
(`pkg/green/reactor`), and cold Flow-style streams (`pkg/flow`) inspired by Kotlin Flow.

Built and tested with **Blood 0.0.28** on Linux x86-64. Blood is pre-alpha; APIs here will change with the language.


## Fn-pointer Flow operators (primary Flow API)

With a Blood compiler built from `lseinc/blood@shareable-closures` (commit `8604877`, which treats
capture-free `fn(...)` values as `Portable + Shareable + Scoped`), `pkg/flow` supports plain
function-pointer operators directly on `Flow<T, S>` without per-operator trait structs:

- `map(fn(move T) -> U)`
- `filter(fn(T) -> bool)`
- `map_ctx(fn(move green.Ctx, move T) -> U)` — receives live `Ctx` (`id`, `worker`, `step`; OS thread id is never stored)
- `on_each(fn(T) -> ())`, `on_each_ctx(fn(green.Ctx, T, LogSink) -> ())` — pushes `LogRecord`s into a value-level `LogSink`; the worker loop drains them into `std.Log` immediately after each step on the same worker thread
- `try_map(fn(move T) -> std.Result<U, E>)` and `catch_err(fn(move E) -> U)` — errors flow as `Result` values down the pipeline
- `take(n)`, `buffer(capacity)`, `on_workers(pool_size)`, `to_list()`, `fold(init, fn(move A, move T) -> A)`, `collect(collector)`

The runtime never logs on its own; only records pushed by user `on_each_ctx` lambdas are emitted.
Existing trait-struct operators remain available via `map_op`, `filter_op`, `on_each_op`, and
`fold_op`, and `green.TaskStep` / `green.StatePort` remain intact.

### Patched compiler setup

The durable patched compiler + `std-store` on this box live at `/workspace/blood-patched/`.
Use `tools/patched-blood.sh` to build or invoke it:

```sh
./tools/patched-blood.sh --build   # builds from /workspace/blood (lseinc/blood@shareable-closures)
./tools/patched-blood.sh check
./tools/patched-blood.sh test
./tools/patched-blood.sh build examples.hundred_items_fn.main -o /tmp/hundred_items_fn && /tmp/hundred_items_fn
```

Note: stock Blood 0.0.28 rejects fn-pointer Flow pipelines with `no impl of Shareable` because
`TyNode.Fn` is `CrossingNode.One` in 0.0.28.

## Package layout

```
workspace.blood                 members: pkg/**, examples
pkg/green/
  package.blood                 package "green"
  context.blood                 Ctx, Ctx.log_*, WithThread, LineLog, Console
  runtime.blood                 GreenTask, Step, run_green, spawn, park/wake
  service.blood                 TaskStep service, StatePort, run_service, ServiceReport, WorkerStat
  scope.blood                   Scope, ScopeBody, ScopeLog, DelayStep, non-blocking delay
  runtime_tests.blood
  service_tests.blood
  scope_tests.blood
  reactor/
    reactor.blood               Reactor, Waiter, poll_once, wait, reactive read / write
    poller.blood                PollerThread and run_green_io
    reactor_tests.blood
    poller_tests.blood
pkg/flow/
  package.blood                 package "flow", depends on green
  flow.blood                    Flow pipelines and trait operators
  flow_tests.blood
examples/
  package.blood                 package "examples"
  green_flow.blood              runnable flow demo (default binary)
  hundred_items.blood           100 concurrent green tasks logging live via std.Log
  hundred_items_fn.blood        100 items through a fn-pointer Flow on 4 workers
  countdown.blood               Kotlin coroutineScope/launch/delay 100-task countdown (~2.7s on 4 workers)
```

## Build and test

```sh
export PATH="$HOME/.blood/bin:$PATH"   # blood 0.0.28; needs Clang 16+
blood check                            # from the repo root
blood test                             # all tests in the workspace
blood lint pkg/green pkg/flow examples
cd examples && blood build && ./green_flow
```

`blood build` must run inside a member package (the root is a workspace without its own
`package.blood`). A file's namespace must match its path, e.g. `examples/green_flow.blood`
declares `namespace examples.green_flow`.

## Examples

Build and run the flow demo:

```sh
cd examples && blood build && ./green_flow
```

Build and run the Kotlin-style 100-task countdown demo (non-blocking `Scope` + `delay`):

```sh
./tools/patched-blood.sh build examples.countdown.main -o /tmp/countdown && /tmp/countdown
```

Launches 100 green tasks on a 4-worker pool with `delay(3000 - i * 300)` ms (`i >= 10` clamp to 0
and complete immediately; tasks `9..1` wake at 0.3s..2.7s in reverse order without blocking any OS
worker thread), then logs `Liftoff!` through `std.Log` from `main` under `green.Console`.
`green.LineLog` supplies the date-time, worker, and thread id; the example appends the elapsed
time to each message. `ScopeLog.now_ns` gives each task step its monotonic start time.

```
2026-12-31T16:29:30.880820283Z | worker 0 | thread 140576932427392 | Countdown: 11 after 0.000s
...
2026-12-31T16:29:31.181022976Z | worker 1 | thread 140576922920576 | Countdown: 9 after 0.300s
...
2026-12-31T16:29:33.580936308Z | worker 1 | thread 140576922920576 | Countdown: 1 after 2.700s
2026-12-31T16:29:33.582973562Z | worker main | thread 140576944429440 | Liftoff! after 2.702s
```

Build and run the 100-item green-thread tracing demo:

```sh
cd examples && blood build examples.hundred_items.main -o hundred_items && ./hundred_items
```

The second demo runs 100 green tasks on a pool of 4 workers. Each task owns its own state,
`Item { item, value }`. Step 1 logs and yields back to the shared ready queue so tasks interleave
and migrate across workers; step 2 computes `value = item * 2`, logs it, and finishes. The final
states come back in `report.states`. Every log line is emitted
immediately from the worker thread running the step through Blood's `std.Log` service using the
default `green.LineLog` format:

```
2026-12-31T06:37:12.822054341Z | worker 0 | thread 125433 | item 0 start
2026-12-31T06:37:12.822079423Z | worker 2 | thread 125431 | item 2 start
2026-12-31T06:37:12.822566551Z | worker 1 | thread 125434 | item 93 value 186
2026-12-31T06:37:12.822568044Z | worker 2 | thread 125431 | item 99 value 198
```

A summary at the end shows total steps, migrations across workers, and per-worker step counts.

### Minimal setup

`main` provides one bundle plus the task layer:

```blood
let port = green.StatePort.new<Item>()
let report = provide { green.Console, ProcessItems(port) } {
    green.run_service<Item>(4, move tasks, port)
}
green.StatePort.release<Item>(move port)
```

- `green.Console` is a composite layer: `std.tasks.PoolTasks`, `std.Log.Null`, and `LineLog`.
- The bundle cannot be installed by the library itself. A non-entry function may provide a layer
  only if it already holds that service: "cannot provide layer `std.tasks.PoolTasks` in a
  non-entry function without holding its service". So `main` provides the bundle.
- **`StatePort`** passes each task's own state between the runtime and the step layer. Before a
  step, the runtime takes that task's state out of the task's slot and puts it in the port's slot
  for the worker running the step; the layer reads and changes it with `StatePort.with(port, ctx, ...)`,
  and after the step the runtime puts it back. The port stays in `main` and is passed to the step
  layer because it is generic over the
  task state type. `Ctx` is not generic, a generic service (`service S<T>`) is
  `syntax_error: expected '{', found '<'`, and a generic service operation is
  `not_built_yet: service`, so nothing non-generic can hand the port or the state to the layer.
  The layer also borrows the port while it is provided, so the runtime cannot take and release it
  inside the run ("cannot mutate or move `port` while a view of it is still live").
- Create the port with `green.StatePort.new<T>()`, without a size. Each `run_service` call sizes
  it to its own `pool_size` and clears it when the run ends. A port can be reused by sequential
  runs; if a second run starts on a port that is still in use, that run traps.
- To override logging, provide the pieces instead of `Console`, as in the file example below.

Thread ids appear only in the log lines, where they are read at the moment each line is written.

## Design

### Green threads

Many lightweight tasks are multiplexed onto a fixed, configurable pool of OS threads.

- **Pure trait tasks (`GreenTask` + `run_green`)**: a task is a struct implementing
  `trait GreenTask { fn step(mut s: Self, ctx: Ctx) -> Step }`. Its fields are its continuation.
  Tasks are **stackless state machines**: `step` does a bounded amount of work and returns
  `Step.Yield`, `Step.Park { fd, writable }`, or `Step.Done`.
- **Capability-bearing service tasks (`TaskStep` + `run_service`)**: Blood trait impls are
  strictly pure and cannot declare `needs`. To let task code call `std.Log` (or other shareable
  services) directly from the worker thread running the step, `green.TaskStep` is a `shareable
  service { fn step(ctx: Ctx) -> Step; }`. User code implements a `layer` with `needs { std.Log }`
  and runs it with `green.run_service<T>(pool_size, move tasks, port)`.
- **Per-task state on the service path.** Each value in `tasks` becomes one green task that owns
  that value. The runtime keeps it in the task's slot and, before each step, lends it to the
  `StatePort<T>` slot of the worker running the step. The step layer holds the same port and
  reaches the state with `StatePort.with(port, ctx, { mut s => ... })`, keyed by `ctx.worker`.
  It traps if that worker holds no lent state, so calling it outside a step fails instead of hanging. Changes persist across `Yield` steps, and the final states are
  returned in `ServiceReport.states` in task-id order. `ctx.id` is only an opaque tracing id.
  A step can start another task with `StatePort.spawn(port, move state)`.
- **Why a port instead of `TaskStep<T>`.** Blood 0.0.28 cannot declare a generic service
  (`pub shareable service TaskStep<T>` is `syntax_error: expected '{', found '<'`) or a generic
  service operation (`fn step<T>(mut state: T, ctx: Ctx)` is `not_built_yet: service`), and a
  service operation takes no type arguments. So `step` cannot receive `mut state: T` directly.
- Both runners start exactly `pool_size` worker threads with one
  `std.tasks.for_n_unordered(pool_size, pool_size)`. There is no `fork` per task.
- The ready queue is a shared `Channel<u64>` of task ids. A worker receives an id, steps that
  task, and either re-enqueues it (`Yield`), leaves it parked (`Park`), or decrements the live
  count (`Done`). When the live count reaches zero the ready queue is closed and workers exit.
- Each task lives in its own slot behind its own `Mutex`, so steps of different tasks run in
  parallel. The table lock is held only to look up a slot.
- `Handle.spawn` adds a task before or while the scheduler runs. `Handle.wake` re-enqueues a
  parked task. A wake that arrives before the task finishes parking is remembered.
- Dispatch uses trait methods or shareable services, not stored function pointers. Blood rejects
  runtime function values inside parallel callbacks (`worker_violation`: captures must be `Shareable`).

### Execution context and `std.Log` tracing

Every dispatched step receives a `green.Ctx` populated by the runtime on the worker thread:

- `ctx.id`: task id (`0..count`)
- `ctx.worker`: pool worker index (`0..pool_size`)
- `ctx.step`: 1-based step number for this task

`Ctx` provides convenience helpers (`ctx.log_info(msg)`, `ctx.log_debug(msg)`, `ctx.log(level, target, msg)`,
`ctx.log_with(level, target, msg, extra_fields)`) that emit immediately to `std.Log` with
structured fields `task`, `worker`, and `step`. `Ctx` carries no thread id: thread ids are
never stored, they are read when a log entry is created.

`green.LineLog` is a `std.Log` layer (`needs { std.Log, std.sys.Stdio, std.sys.Clock }`) that
formats each event on the calling thread as `date-time | worker N | thread TID | message` and
forwards it to the underlying `std.Log` layer. It takes the worker index from the event's `worker`
field and reads the thread id itself while formatting the line. Records without a `worker` field,
such as those logged directly from `main`, are rendered with `worker main`. It also
adds `.Uint("os_thread", tid)` to the forwarded event.

`green.WithThread` is a small `std.Log` layer (`needs { std.Log }`) that does only that:
on each `emit`, `begin_span`, and `end_span` it appends
`.Uint("os_thread", tid)` before forwarding. Use it when you do not want `LineLog`'s stdout lines
but still want sinks such as `log.File` or an otel sink to record the thread id.

The thread id in every log line and `os_thread` field is the OS thread handle from Blood's runtime.

#### Swapping logging backends via `provide`

Because task code only depends on `std.Log`, you can swap or stack any Blood `pkg/log` or
`pkg/otel` backend at the composition root without changing task code:

- **Log to a JSONL file (`pkg/log` `log.File`)** — add `Dep { name: "log" }` and `.Fs` to
  `package.blood`, then replace (or stack with) `green.LineLog`:

```blood
provide {
    std.tasks.PoolTasks,
    std.Log.Null,
    log.File(log.File.Config { path: "trace.jsonl", min_level: .Info }),
    green.WithThread,
    ProcessItems(port),
} {
    green.run_service<Item>(4, move tasks, port)
}
```

  Layers later in the `provide` list wrap the ones before them, so `green.WithThread` sits above
  `log.File(...)` and the file receives each event with `os_thread` added at emit time.
  `green.LineLog` adds the same field, so stacking `green.LineLog` above `log.File(...)` writes
  both the human-readable lines to stdout and structured JSONL (with `worker`, `os_thread`,
  `task`, `step` fields) to disk. Without `WithThread` or `LineLog`, file records carry
  `task`, `worker`, and `step` but no thread id.

- **Export to OpenTelemetry (`pkg/otel/http` `otel.http.LogSink`)** — put `std.Log.Null` and
  `http.Client` in an outer `provide`, and wire `otel.http.LogSink` in an inner `provide` (or
  via `otel.http.with_worker`) so every `ctx.log_*` event and any `std.Log.with_span` attributes
  are exported over OTLP without modifying task steps.

### Flow

Operators are trait structs that carry their own state:

- `Mapper<T, U>`, `Predicate<T>`, `Each<T>`, `Expander<T, U>`, `Folder<A, T>`, `Collector<T>`.
- Pipelines are nested generic structs (`MapOp`, `FilterOp`, `TakeOp`, `EachOp`, `FlatMapOp`)
  implementing `Source<T>`. They are lazy and cold: nothing runs until `collect`, `to_list`, or `fold`.
- `collect` starts two green tasks, a producer and a collector, connected by a bounded channel
  (`buffer(n)`, default 64). The producer yields when the channel is full; the collector yields
  when it is empty. `on_workers(pool_size)` sets the pool size. The collector state is returned to the caller.
- One scheduler run holds one task type, so producer and collector are variants of `FlowTask`.

### Reactor

A task parks by returning `Step.Park { fd, writable }`. The scheduler records the park and
pushes a `ParkReq` to the reactor. A dedicated poller thread (`PollerThread`) waits with
`std.sys.Poll` and wakes the task through a type-erased `Waker`, which re-enqueues its id into
the ready queue. `run_green_io` starts the poller around a scheduler run. Descriptors are raw
fd numbers; the reactor never closes them.

## Limitations

- Tasks are stackless state machines. Blood has no native stackful fibers outside the VM
  (`std.tasks.fiber_yield` is a no-op natively), so a task cannot suspend inside nested calls.
- Operators are trait structs, not capturing lambdas. Capturing closures cannot be stored, and
  function pointers cannot cross into worker callbacks.
- `map` and `flat_map` often need the pipeline type written on a binding, because Blood does not
  infer every operator type argument from the result alone.
- Flow element types must be `Clone + Storable + Portable`. Pipeline sources must be `Discard`.
- A trait `GreenTask.step` cannot declare `needs` (Blood trait impls are strictly pure). Use the
  `green.TaskStep` service + `green.run_service` when task steps need `std.Log` or other
  shareable services.
- `flat_map` expands each value into a `Vec` when that value is pulled, rather than streaming a nested flow lazily.
- Spawn while running works through `Handle.spawn`. If every task has already finished, the ready
  queue is closed and a late spawn is not picked up.
- The reactor is level-triggered and tested on Linux with Unix socket pairs. io_uring is not used.
- Lint reports advice (`unmarked_copy`, one `shadowed_param`) on pre-existing files and exits 0.

---
Copyright 2026, Lucas Software Engineering, Inc.
