# Proposal: all four cores on the bare-metal Pi 4

*Status: design only, written 2026-12-05. Nothing here is implemented, and the
port still runs core 0 only.* Claims marked **(check)** come from a source
that hasn't been read for this note, or from one that leaves them open. Stage 1
settles them on QEMU and on the board.

The Pi 4 port ([`ports/rpi4/`](../ports/rpi4/README.md)) uses one of the
BCM2711's four Cortex-A72 cores. `boot.S` parks cores 1-3 and nothing ever
wakes them. The rpi4 build is `FREESTANDING`, which forces `NOTHREADS=1`, so the
engine's threads aren't compiled in. This proposal runs one Prolog thread per
core: the main thread on core 0, as now, and up to three `thread_create/3`
threads on cores 1-3. Each thread keeps its own cooperative tasks.

The short version: waking the cores is a small, well-documented job. The
pthread layer is small because no thread ever has to share a core. The real
hazard is newlib, which keeps C library state that every core would share.

## What it gives

- `thread_create/3`, thread message queues, `with_mutex/2`, `thread_signal/2`
  and the rest work on the board, with real parallelism. CPU-bound parallel
  work can run up to 4x faster, though the shared 1 MiB L2 and the single
  memory bus will keep it below that. One gap: a `thread_signal/2` sent to a
  thread that's waiting for console or network input arrives only once the
  input does (see Devices).
- It suits a few hard threads with many tasks inside each, as in
  `samples/skynet_mixed.pl`. Tasks stay on their thread's core and switch
  cooperatively, as they do hosted.
- A single-threaded program gains nothing. The console and the network stay
  on core 0.

## What it doesn't give

- **No more threads than cores.** At most three threads can be alive besides
  the main one. A fourth `thread_create/3` fails until one of them exits and
  is joined or detached. Running more threads than cores would need a
  scheduler on each core that switches contexts. That's a separate project,
  and it would roughly double the work below.
- **No preemption and no interrupts.** Both are unchanged from today.
- **No migration and no affinity control.** A thread runs on the core it was
  given until it ends.

## Waking the cores

On a real board the GPU firmware's `armstub8` holds cores 1-3 in a spin loop.
Each core polls a 64-bit release slot at `0xd8 + 8*N`: `0xe0`, `0xe8` and
`0xf0` for cores 1-3. When the slot turns non-zero, the core jumps to the
address in it at EL2, with the MMU and caches off and `x0` = 0. The stub has
already set `CPUECTLR_EL1.SMPEN` on every core at EL3, which the A72 needs
before its caches take part in coherency, and it has set `CNTFRQ_EL0`.
This is the Linux spin-table method (`cpu-release-addr` in the device tree).
In `armstub8.S`, core 3's slot at `0xf0` overlaps the stub's magic word, so
it doesn't start out zero. The firmware must clear it before the cores run,
since Linux releases core 3 through the same slot **(check)**.

QEMU's `raspi4b` writes a spin-table stub only for a Linux kernel. Given an
ELF with `-kernel`, which is what `make rpi4-smoke` passes, it starts all four
cores at the ELF entry point. That's the case `boot.S`'s own park loop
catches. The loop's comment says the QEMU board stub holds the cores, but for
an ELF it doesn't. The exception level they start at isn't settled by QEMU's
`boot.c` **(check)**. `boot.S` already handles EL3, EL2 and EL1.

**One release mechanism for both paths.** `boot.S`'s park loop polls the same
slots the firmware uses: `wfe`, load `0xd8 + 8*N`, and if it's zero, wait
again. Under QEMU that relies on the slots starting at zero, which they
should, since nothing is loaded there **(check)**. Whether the firmware or
`boot.S` holds a core, core 0 starts it the same way:

1. Fill that core's boot block with its stack top, its `TPIDR_EL0` value and
   the C entry point.
2. Clean the block to the point of coherency (`dc cvac`, then `dsb sy`). The
   woken core reads it with its caches off, so a value left in core 0's L1 is
   invisible to it. Anything the woken core *writes* with its caches off
   would instead need cleaning and invalidating (`dc civac`), or core 0 could
   later evict a stale line over it. The design avoids that case: the woken
   core writes nothing until its MMU is on.
3. Write the entry address into the slot, clean that line too, then run
   `dsb sy` and `sev`.

**Secondary entry** is a new path in `boot.S`, and it stays in assembly until
the MMU is on. Core 0 turns its MMU on in C, in `rpi4_mmu_init()`, which also
builds the page tables. A secondary can't share that path. A C call would
push onto a stack its caches can't see yet, and the tables mustn't be rebuilt.

- **Exception level:** the same EL3/EL2 drop core 0 takes, factored out so
  both paths share it. If the code is ever entered at EL3 with no armstub, it
  must set `SMPEN` itself, on every core.
- **Basics:** `VBAR_EL1` and `CPACR_EL1.FPEN`.
- **MMU:** turned on in assembly with core 0's tables and the same
  `MAIR_EL1`, `TCR_EL1` and `SCTLR_EL1` values. `mmu.c` has to export what it
  computed rather than keep it to itself.
- **Stack:** SP from the boot block, and only now that the core's caches are
  on.
- **TLS:** `TPIDR_EL0` from the boot block (see below).
- **Timer:** the generic timer's event stream in `CNTKCTL_EL1`. It's a per-core
  register, so without it the core's `wfe` never wakes on its own.
- **Then C:** `rpi4_core_main(core)`, which idles until it's handed a thread.

Until a core's MMU is on, it takes no locks, uses no stack, and only reads
its own boot block. Exclusive loads and stores to non-cacheable memory aren't
guaranteed to work between cores.

## Thread-local storage

With threads on, `pl_thread_local` (`src/allocator.h`) becomes
`_Thread_local`. The engine has 17 such variables, including `g_unwinding`,
`g_running`, `g_self_thread`, `g_max_depth` and the allocator's stripe
choice. A static AArch64 executable uses local-exec TLS: a variable's address
is `TPIDR_EL0`, plus a 16-byte thread control block, plus the variable's
offset. So the port needs:

- `.tdata` and `.tbss` output sections in `rpi4.ld`, with start and end
  symbols. There are none today, since nothing is thread-local.
- One block per core, core 0 included, set up before any engine code runs:
  16 bytes, then a copy of `.tdata`, then `.tbss` zeroed, aligned as the TLS
  segment requires. `TPIDR_EL0` points at the start of the block.
- A fresh copy of the template each time a core starts a new thread. The
  block belongs to the core, but a new thread mustn't inherit the last one's
  values.

## The pthread shim

The shim lives in a new `ports/rpi4/pthread.c` with its own `pthread.h`.
newlib's declarations are gated on `_POSIX_THREADS`, which bare-metal newlib
leaves undefined **(check)**. The engine calls 21 pthread functions, and
with one thread per core each one is small:

| Engine calls | Shim |
| --- | --- |
| `pthread_create`, `pthread_attr_*` | Take a free core, `malloc` a stack of the requested size (`THREAD_STACK_SIZE`, 8 MiB), and hand the core the routine. Return `EAGAIN` if no core is free |
| `pthread_join`, `pthread_detach` | Wait on the thread's done flag. The core returns to the pool once its thread has ended and been joined or detached |
| `pthread_self`, `pthread_equal` | The current core's thread record |
| `pthread_mutex_*`, including the recursive type and `trylock` | A spinlock on `LDAXR`/`STLXR`. A waiter goes through the shared wait below, and unlock runs `sev`. A recursive mutex also records its owner and a count |
| `pthread_cond_timedwait`, `broadcast`, `init` | A sequence counter. A waiter releases the mutex and goes through the shared wait until the counter moves or the deadline passes. `broadcast` bumps the counter and runs `sev` |
| `pthread_once` | An atomic state word |
| `pthread_kill(t, SIGUSR2)`, `pthread_cancel` | Return 0, since there are no signals to send. `alert_thread()` sets `t->alerted` before the kill. A thread waiting on its condition variable is woken by `resume_thread()`'s broadcast, but a thread waiting in a device read isn't (see Devices) |

Once threads are on, `bif_threads.c`, `bif_tasks.c`, `query.c` and `bif_os.c`
also call `nanosleep`, `usleep`, `sched_yield` and `clock_gettime`. These go to
`tpl_platform_idle_until()` and the monotonic clock.

The A72 implements ARMv8.0, so it has no LSE atomics. C11 atomics compile to
exclusive load/store loops, and the build must not assume ARMv8.1.

**Every wait goes through `tpl_platform_idle_until()`**, the shim's own
included: mutexes, condition variables and joins. On core 0 that function
still services the devices through `rpi4_board_idle()`, and on cores 1-3 it
only sleeps. This matters because `with_mutex/2` can hold a mutex for a
whole goal, and the main thread can sit in `thread_join/2` for as long as a
worker runs. If those waits used a bare `wfe`, core 0 would stop reading the
network, and after about 384 µs the receive ring would start dropping frames.
The sleep itself is today's: `wfe` with the timer event stream, in slices of
about 151 µs, so a missed `sev` costs only latency.

## Engine changes

They're small, but `bif_threads.c` has never been built freestanding. It
contains no `TPL_FREESTANDING` guard at all, so expect compile errors beyond
this list.

- **`GNUmakefile`:** a `RPI4_SMP=1` opt-in, like `RPI4_NET=1`. It drops
  `NOTHREADS=1` for the rpi4 build only and adds the shim. It has to set
  `-DUSE_THREADS=1` without `-pthread`. The existing `ifndef NOTHREADS` block
  adds both, and bare-metal GCC rejects `-pthread` as an unrecognised option
  (tested with Homebrew's `aarch64-elf-gcc`).
- **`bif_threads.c`:**
  - Exclude `alert_thread()`'s `sigaction`/`pthread_kill` block with
    `!TPL_FREESTANDING`.
  - Stop `cancel_and_join()` starting a joiner thread, since there's no core
    to spare for it. It should wait on the thread directly, up to its
    deadline.
- **`prolog.c`:** `detect_cpu_count_performance()` sets the
  `cpu_count_performance` flag to 1 on every freestanding build. An SMP build
  should report its core count through a platform hook.
- **Failed `thread_create/3`:** when every core is busy, this raises
  `system_error(pthread_create)` today. `resource_error(threads)` would say
  more. That's an open question below.
- **`docs/freestanding-design.md`:** its feature table has threads off for
  freestanding builds. Update it when this lands.

## newlib's shared state

This is the real hazard. Bare-metal newlib keeps what it treats as per-thread
state in one `struct _reent`, reached through the global `_impure_ptr`. Shared
between cores, it breaks more than `errno`:

- **`errno`:** the parser checks for `ERANGE` after `strtod`
  (`parser.c` around line 4630), and another core can overwrite it in between.
- **Float conversion:** `strtod`, and `snprintf` with `%g` or `%.17g`, both
  allocate bignums from the shared `_reent`'s free list (`_Balloc`), with no
  lock. The parser and the writer call them for every float, and `print.c`
  even reads its own output back with `strtod` to find the shortest form.
  Two cores reading or writing floats at once would corrupt that list, and
  nothing would report it.
- **`malloc`:** newlib calls `__malloc_lock` and `__malloc_unlock` around the
  heap. They do nothing until the port defines them as a recursive lock.

There are two ways out:

1. **A newlib with thread-local reentrancy.** Recent newlib can be configured
   so that `_reent`'s members are `_Thread_local` **(check: the option's name
   and the first version with it)**. They would then be per-core through the
   TLS blocks above. Before anything else, check whether the Arm toolchain's
   prebuilt newlib has it. If it doesn't, we'd have to build newlib ourselves,
   which adds a step to CI and to every developer's setup.
2. **Keep the shared `_reent`.** Define our own per-core `__errno()`, which
   wins over libc's at static link time. Then serialise the conversions at
   the link rather than at each call site. `-Wl,--wrap=strtod`, together with
   `snprintf`, `vsnprintf` and the rest of that family, sends every call in
   the engine through a wrapper that takes one lock. The call sites are
   spread over `parser.c`, `print.c`, `bif_format.c`, `bif_streams.c` and
   `bif_csv.c`, and a list of them would go stale. This is cheap, but it's
   only safe if the wrapped set is complete. Get the `libc.a` members the
   image pulls in from a link map (`-Wl,-Map`), and check each for `_REENT`
   use: `rand`, `strtok`, `localtime`, `setlocale` and the like.

Recommendation: check option 1 in stage 2. If the stock toolchain lacks it,
take option 2 with the link-map audit. CI downloads the stock Arm toolchain,
and a newlib of our own would be a cost we pay forever.

## Devices

Every device is polled, and every driver was written for one caller.

- **Console:** two locks, not one. The read call doesn't return until a
  whole line is in, and it echoes each keystroke as it goes. A single lock
  over reads and writes would be held for as long as the toplevel waits at
  `?-`, and no other thread could print. Instead:
  - a write lock around `tpl_platform_console_write()`, covering the UART and
    the framebuffer, so each call's output stays whole, as it does hosted;
  - the echo inside the line assembly takes the write lock one character at
    a time;
  - a read lock around `tpl_platform_console_read()` guards its line buffer
    while a line is assembled.
- **Network:**
  - `g_net` and the static `payload` buffer in `bif_net_stack.c` are shared,
    so one lock covers `net_poll()` and the `net_*` builtins.
  - Idle servicing (`rpi4_board_idle()`, which calls `net_stack_service()`)
    runs on core 0 only, so idle cores don't compete for the stack.
  - A thread on another core that calls `net_udp_recv/5` still polls, under
    the lock.
- **Alerts in device waits:** the console's line assembly and
  `net_udp_recv/5`'s wait loop never look at `t->alerted`. A `thread_signal/2`
  sent to a thread waiting there arrives only with the input or the timeout.
  Hosted, `SIGUSR2` makes the read return `EINTR`. The fix is a hook those
  loops call to ask whether the current thread has been alerted, and an early
  return that the stream layer treats like `EINTR`. Until then, it's a
  documented limit.
- **GPIO:** `gpio_mode/2` read-modify-writes a `GPFSEL` register, so it needs
  a lock. Writes to `GPSET` and `GPCLR` are atomic in hardware.
- **Faults:** `fault.c` should name the core that faulted and write its report
  without taking the console lock, which the faulting core may hold.
- **`halt`:** it drains the UART and parks core 0, while the other cores keep
  running, since there's no interrupt to stop them. It should set a flag that
  their idle loops check. Under the QEMU smoke test, the semihosting exit ends
  them all anyway.

## Stacks

Each thread gets 8 MiB from `malloc`. The heap ends at `0x1fe00000`
(`rpi4.ld`), which leaves it about 500 MiB, so three stacks are no strain.
None has a guard page. `mmu.c` maps RAM in 1 GiB and 2 MiB blocks, so a C
stack overflow corrupts memory instead of faulting. That's already true of
core 0, whose stack grows down into the BSS that holds the page tables. A
guard page would mean splitting the stack's 2 MiB block into 4 KiB pages,
which is a later improvement.

## Testing

- **Local tools:** this needs the Arm GNU toolchain
  (`brew install --cask gcc-aarch64-embedded`) and QEMU 9 or newer
  (`brew install qemu`). As of 2026-12-05 neither is installed on the
  development Mac. Homebrew's `aarch64-elf-gcc` is there, but it has no
  newlib.
- **QEMU on Apple silicon is the meaningful test.** QEMU's `raspi4b` always
  has four cores. On an Apple silicon host, multi-threaded TCG runs the guest
  cores in parallel on weakly ordered hardware, so the shim's barriers are
  really exercised. CI's x86-64 runner is strongly ordered and can hide a
  missing barrier, so treat CI as the regression test.
- **A smoke program for `RPI4_SMP=1`:**
  - a boot marker from each core;
  - three computing threads, then joined;
  - a counter under a heavily contended mutex;
  - message ping-pong between threads;
  - a fourth `thread_create/3` that fails, then succeeds after a join;
  - threads parsing and printing floats at the same time, with the results
    checked. This is the newlib hazard.
- **On the board:** the same program, then again with `RPI4_NET=1` while the
  Mac pings the board and the main thread waits in `thread_join/2`. Also, a
  worker printing while the toplevel waits at `?-`.

## Staging

Each stage ends in something checkable.

| Stage | Adds | Proves | Needs |
| --- | --- | --- | --- |
| 1 | Release slots polled by the park loop, secondary entry, per-core MMU, stack, TLS block and event stream, `rpi4_core_main`, and a minimal spinlock so the markers don't interleave | Each core prints its marker, under QEMU and on the board | The local tools; one card swap |
| 2 | The shim, the `RPI4_SMP=1` build, the newlib decision, the engine `#ifdef`s | The smoke program passes under QEMU | Stage 1 |
| 3 | Separate console read and write locks, the other device locks, servicing on core 0 only, the alert hook, the `halt` flag | Threads, console and network together on the board | Stage 2; the Ethernet cable |
| 4 | A CI job that builds and boots the SMP smoke image | Regression coverage | Stage 2 |

Estimate: about 800-1,200 new lines, mostly under `ports/rpi4/`. Stage 2
should pass under QEMU after 2-3 days of work. The board then needs an
afternoon and 2-4 card swaps.

## Risks

| Risk | Severity | Mitigation |
| --- | --- | --- |
| Shared newlib state | High, and silent: wrong floats or a corrupt heap, only under load | Decide in stage 2; the smoke program races float conversions |
| A boot block, release slot or early stack write out of step with core 0's cache | High on hardware, invisible under QEMU | `dc cvac` and `dsb sy` before `sev`; secondaries stay in assembly with no stack until their MMU is on; the first thing stage 1 checks on the board |
| A wait on core 0 that doesn't service the devices | High with networking: frames dropped while the main thread waits | Every wait, the shim's included, goes through `tpl_platform_idle_until()` |
| A lock held while waiting for input | High: every other thread's output stops | Separate console read and write locks |
| A build flag the bare-metal compiler rejects | Low, and immediate | `USE_THREADS` without `-pthread` |
| `SMPEN` unset | High, and silent | The armstub sets it on every core; `boot.S` must too if it's ever entered at EL3 |
| A missing barrier in the shim | Medium | Acquire/release exclusives; run QEMU on Apple silicon |
| Debugging four cores with no debugger | Medium | Fault reports name the core; boot markers per core |
| A C stack overflow on any core | Medium, as on core 0 today | A known limit; guard pages later |
| QEMU and the firmware starting cores differently | Low | One release mechanism serves both |

## Open questions

- Should `RPI4_SMP=1` stay opt-in, or become the default once it's proven? The
  default image is also CI's acceptance image.
- When every core is busy, should a fourth `thread_create/3` raise
  `resource_error(threads)` or `system_error`, or wait for a free core?
- The Pi 5 ([freestanding-rpi5.md](freestanding-rpi5.md)) has four A76 cores,
  but its firmware is said to start them through PSCI rather than a spin
  table **(check)**. The shim and the newlib work would carry over to it; the
  wake-up would not.

## Sources

- Raspberry Pi
  [`armstubs/armstub8.S`](https://github.com/raspberrypi/tools/blob/master/armstubs/armstub8.S):
  the spin-table slots at `0xd8 + 8*N`, the release at EL2 with `x0` = 0,
  and `SMPEN` and `CNTFRQ_EL0` set on every core.
- QEMU
  [`hw/arm/boot.c`](https://gitlab.com/qemu-project/qemu/-/blob/master/hw/arm/boot.c)
  and
  [`hw/arm/raspi.c`](https://gitlab.com/qemu-project/qemu/-/blob/master/hw/arm/raspi.c):
  a non-Linux ELF starts every core at its entry, and the spin-table stub
  is written only for Linux.
- Linux
  [arm64 booting](https://docs.kernel.org/arch/arm64/booting.html): the
  spin-table enable method.
- Arm Cortex-A72 Technical Reference Manual: `CPUECTLR_EL1.SMPEN`.
