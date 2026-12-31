# blood-flow
This is a first attempt to add flows to the Blood Language.
This includes green threads over non-blocking I/O so we can do things similar to a language I love, Kotlin.

Any constructive comments appreciated.

First pass: cooperative green threads (`pkg/green`), a readiness reactor for non-blocking I/O
(`pkg/green/reactor`), and cold Flow-style streams (`pkg/flow`) inspired by Kotlin Flow.

Built and tested with **Blood 0.0.28** (release build of `anomalyco/blood` v0.0.28) on Linux x86-64.
Blood is pre-alpha; APIs here will change with the language.

## Package layout

```
workspace.blood                 members: pkg/**, examples
pkg/green/
  package.blood                 package "green"
  runtime.blood                 GreenRuntime, Task, Step, spawn / yield / park / wake / drive
  runtime_tests.blood
  reactor/
    reactor.blood               Reactor, Waiter, poll_once, wait, reactive read / write
    poller.blood                PollerThread: dedicated poller OS thread
    reactor_tests.blood
    poller_tests.blood
pkg/flow/
  package.blood                 package "flow", depends on green
  flow.blood                    Flow<T>, Emitter, Sender, builders and operators
  flow_tests.blood
examples/
  package.blood                 package "examples"
  green_flow.blood              runnable demo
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

## Design

### Relevant Blood primitives

| Need | What Blood has | Where |
|---|---|---|
| OS threads | `std.sys.Thread.spawn(move arg, entry)`; `arg` must be `Portable`, entry cannot capture | `std/sys/thread.blood` |
| Structured concurrency | `std.tasks` `scope`/`fork`/`all`/`race`, `CancelToken`, `PoolTasks` | `std/tasks.blood`, `docs/guide/concurrency.md` |
| Channels | `std.sync.Channel<T>` linear MPMC, bounded or unbounded, `try_send`/`try_recv`/`recv_timeout`; `Sink.share` | `std/sync/channel.blood` |
| Sharing across threads | `std.sync.Shared<T>` (atomic RC), `Mutex`, `Atomic` | `std/sync/shared.blood` |
| Readiness polling | `std.sys.Poll` service: epoll on Linux, kqueue on macOS; `Poller.waker` / `Waker.wake` | `std/sys/poll.blood` |
| io_uring | `std.sys.Uring` (socket accept/recv/send, poll) | `std/sys/uring.blood` |
| Non-blocking sockets | `std.sys.Net.set_nonblocking`, `std.sys.Unix.pair_nonblocking`, `recv_upto`, `send_from`; `IoKind.WouldBlock` | `std/sys/net.blood`, `std/sys/unix.blood`, `std/sys.blood` |
| Iterators | `std.Iter<T>`; lazy closure-holding iterator structs are blocked while closures are second-class | `std/iter.blood` |
| Fibers | `std.tasks.fiber_*` exist only for the VM test engine; native `fiber_yield` is a no-op | `std/tasks.blood` |

Two language limits shape everything below:

1. **Closures that capture cannot be stored.** Only capture-free `fn(T) -> R` values can live in
   struct fields (`skills/blood/references/language.md`, Closures). There are no trait objects.
2. **Function pointers cannot cross threads.** `fn` values are not `Portable` or `Shareable`, and
   cannot be borrowed into a `fork` (`worker_violation`). Verified with small probes.

### `green.GreenRuntime`

- Shared ready queue: `Shared<Channel<u64>>` of task ids. Task bodies live in a table owned by the
  runtime on the owner thread.
- `GreenRuntime.new(width)` sets the pool width (minimum 1). `start()` spawns `width` OS threads.
  Each pool thread loops: receive an id from the ready queue, forward it to an execute queue.
- `spawn(step, state)` stores a task and enqueues its id. A task is an explicit state machine:
  `step: fn(u64) -> StepResult`, where the `u64` state is its continuation.
- A step returns `.Done`, `.Yield` (continuation re-enqueued on the ready queue) or `.Park { fd }`.
- `drive()` runs on the owner thread: it pops ids (from the execute queue when the pool runs) and
  runs one step each, until nothing is runnable or every task is done or parked.
- `wake(id)` unparks and re-enqueues a task.
- `shutdown()` sends STOP to each pool thread, joins them and releases the channels.

Pool threads multiplex scheduling, not execution: because of limit 2, stored task bodies can only
be called on the thread that owns the runtime.

### `green.reactor`

- `Reactor.open()` opens a `std.sys.Poller`.
- `Reactor.wait(fd, interest, task)` records a `Waiter` and registers/modifies the fd.
- `Reactor.poll_once(timeout)` waits and returns the ids of tasks whose fds became ready.
- `read` / `write` do one non-blocking `recv_upto` / `send_from`; on `WouldBlock` they register the
  task with `Reactor.wait` and return `.Parked`, so the task returns `Step.Park`.
- `PollerThread.start()` moves a reactor onto a dedicated OS thread. The owner sends
  `Cmd.Park` / `Cmd.Stop` through a shared channel; the thread polls (5 ms slices) and posts ready
  task ids to a wake channel that the owner drains with `drain_wakes`.

### `flow.Flow<T>` and Kotlin Flow mapping

| Kotlin | blood-flow | Notes |
|---|---|---|
| cold `Flow<T>` | `Flow<T>` = source + stored stages | reruns on every terminal call |
| `flow { emit(x) }` | `flow(producer_fn)` with `Emitter.emit` | producer must be capture-free to be stored and rerun |
| `flowOf(...)`, `emptyFlow()` | `flow_of(items)`, `empty()` | |
| `collect { }` | `Flow.collect(collector)` | values pass through a bounded `Channel` of `capacity` |
| `map`, `filter` | `map_fn`, `filter_fn` (lazy, capture-free `fn`); `map`, `filter` (eager, any closure, may change type) | see limitations |
| `take`, `drop` | `take`, `drop` (lazy) | |
| `flatMapConcat` | `flat_map` (eager) | |
| `onEach` | `on_each_fn` (lazy), `on_each` (eager) | |
| `fold`, `reduce`, `count`, `toList` | `fold`, `reduce`, `count`, `to_list` | |
| `buffer(n)` | `buffer(capacity)` | sets channel capacity |
| `channelFlow` | `channel_flow(capacity, producer)` with `Sender.send` | producer runs inline; see limitations |
| `flowOn`, `conflate`, `SharedFlow`, `StateFlow`, `catch` | not in this pass | |

## Limitations

- **No stackful fibers or continuations natively.** A green task cannot suspend in the middle of
  arbitrary code; it is a state machine whose continuation is a `u64`.
- **Task bodies run on the owner thread.** Pool threads only move task ids between queues, because
  `fn` pointers cannot be sent to or shared with other threads.
- **Capturing closures cannot be stored.** Lazy operators (`*_fn`) accept only capture-free
  functions. The eager `map`/`filter`/`flat_map`/`on_each` accept capturing closures but run
  immediately and materialize a list, so their closure side effects happen before collection.
- **Backpressure is partial.** `collect` uses a bounded channel, but producer and collector are
  interleaved on one thread: the producer fills the channel up to its bound, the collector drains
  it, repeat. Nothing suspends.
- **`channel_flow`** records emissions in an unbounded buffer on the calling thread.
- **Reactor** registers raw fd numbers and never owns descriptors; it is level-triggered and
  tested on Linux with Unix socket pairs. io_uring is not used.
- `drive()` sleeps 1 ms at a time (up to 50 ms) while waiting for pool threads to forward ids.
- Lint: the poller-thread test really sleeps (`sleep_in_test`).

## Next steps

1. Cancellation tokens for tasks and collectors.
2. `flowOn` / concurrent `buffer` once Blood can move task bodies across threads, or with a
   design where producers are enum-dispatched library code.
3. `SharedFlow` / `StateFlow` on `Shared<Mutex<...>>` plus channels.
4. Error channels (`catch`, `onCompletion`) using `fails` on collectors.

---
Copyright 2026, Lucas Software Engineering, Inc.
