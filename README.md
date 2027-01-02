# blood-flow
This is a first attempt to add flows to the Blood Language.
This includes green threads over non-blocking I/O so we can do things similar to a language I love, Kotlin.

Any constructive comments appreciated.

Trait-based green threads (`pkg/green`), a readiness reactor for non-blocking I/O
(`pkg/green/reactor`), and cold Flow-style streams (`pkg/flow`) inspired by Kotlin Flow.

Built and tested with **Blood 0.0.28** on Linux x86-64. Blood is pre-alpha; APIs here will change with the language.

## Package layout

```
workspace.blood                 members: pkg/**, examples
pkg/green/
  package.blood                 package "green"
  runtime.blood                 GreenTask, Step, run_green, spawn, park/wake
  runtime_tests.blood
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
  hundred_items.blood           100 concurrent green tasks with live thread output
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

Build and run the 100-item green-thread demo:

```sh
cd examples && blood build examples.hundred_items.main -o hundred_items && ./hundred_items
```

The second demo processes 100 items as green tasks on a pool of 4 workers. Each item yields twice.
As the tasks run, main prints one line per step with the item number, pool worker index and real
Linux OS thread id (from libc gettid, declared as FFI by the examples package). A summary at the
end shows how much work each worker did.

## Design

### Green threads

Many lightweight tasks are multiplexed onto a fixed, configurable pool of OS threads.

- A task is a struct implementing `trait GreenTask { fn step(mut s: Self, ctx: Ctx) -> Step }`.
  Its fields are its continuation. Tasks are **stackless state machines**: `step` does a bounded
  amount of work and returns `Step.Yield`, `Step.Park { fd, writable }`, or `Step.Done`.
- `run_green(pool_size, initial)` starts exactly `pool_size` worker threads with one
  `std.tasks.for_n_unordered(pool_size, pool_size)`. There is no `fork` per task.
- The ready queue is a shared `Channel<u64>` of task ids. A worker receives an id, steps that
  task, and either re-enqueues it (`Yield`), leaves it parked (`Park`), or decrements the live
  count (`Done`). When the live count reaches zero the ready queue is closed and workers exit.
- Each task lives in its own slot behind its own `Mutex`, so steps of different tasks run in
  parallel. The table lock is held only to look up a slot.
- `Handle.spawn` adds a task before or while the scheduler runs. `Handle.wake` re-enqueues a
  parked task. A wake that arrives before the task finishes parking is remembered.
- Dispatch uses trait methods, not stored function pointers. Blood rejects runtime function
  values inside parallel callbacks (`worker_violation`: captures must be `Shareable`).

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
- A trait `step` cannot declare `needs`, so a task cannot call `std.sys.Net` directly unless the
  package declares the `.Net` capability. The poller test parks on a socket fd and lets the
  poller observe readiness; the reactor's own read/write helpers still perform the I/O.
- `flat_map` expands each value into a `Vec` when that value is pulled, rather than streaming a nested flow lazily.
- Spawn while running works through `Handle.spawn`. If every task has already finished, the ready
  queue is closed and a late spawn is not picked up.
- The reactor is level-triggered and tested on Linux with Unix socket pairs. io_uring is not used.
- Lint reports advice (`unmarked_copy`, one `shadowed_param`) and exits 0.

---
Copyright 2026, Lucas Software Engineering, Inc.
