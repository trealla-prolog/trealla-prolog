# A garbage collector for Trealla: feasibility

**Status:** a study, 2026-12-01. The collector it argues for is now built on
`gc`, on by default, as described in `docs/gc-design.md`. The test it has to pass is
chen's Rail Cube solver (<https://chen.cat/prolog/railcube/>, `rail-cube2.pl`
run as published with `?- run.`), which has to run in constant memory, as it
does under SWI. SWI is the only system tried on Rail Cube whose memory stays
flat.

## Verdict

**Feasible on the `global-vars` branch, but not on main without making
everything movable.**

- **On `global-vars`,** Rail Cube's frames, slots and main heap stop growing
  after the first second. Only three things keep growing: the global heap, the
  global store and the trail. All three can be collected: the global heap is
  written in one place, and only slots and the occasional instruction cell hold
  raw pointers into it.
- **Rail Cube's search runs above a fixed floor of choicepoints**, laid down
  before the search starts. A collector that only collects above the newest
  choicepoint therefore reaches all of its garbage. It doesn't have to remap
  choicepoints, which is the hardest part of a full collector.
- **On main,** frames, slots, the trail and the main heap all grow. A collector
  that compacts frames and leaves the heap in place (section 8 of the old TCO
  report) still loses about 10 MB/s to the heap. Making the heap movable as
  well means a collector over every structure the engine has.

**The mark-only test says go** (de-risking step 3, 2026-12-02): on Rail Cube
about 0.04% of the region is live at each mark, and a mark takes 1-4 ms.

The cost is the work needed to make `global-vars` ready to merge, plus a
collector of about the same size. Expect roughly three to five weeks in all.
The main risk is wrong answers with no crash if a root is missed, and there is
a way to test for that before anything moves.

## The problem, measured

All figures are from this Mac. Main is at `2e4347c2`. `global-vars` is at
`37ddd934`, built in a scratch copy. SWI is 11.1.0-52, and Scryer is the build
in `~/scryer-prolog`. Memory is RSS sampled once a second, or the physical
footprint from `top` where noted. A watchdog killed each run at 3 GB.

**Rail Cube, `?- run.`:**

| | 1 s | 4 s | 7 s | 9 s | 30 s |
|---|---|---|---|---|---|
| main | 338 MB | 1,946 MB | 3,499 MB (killed) | | |
| `global-vars` | 315 MB | 1,795 MB | 2,304 MB | 3,754 MB (killed) | |
| SWI | 178 MB | 206 MB | 206 MB | 206 MB | 206 MB |

- **Rates.** Main grows at about 500 MB/s and `global-vars` at about 430 MB/s.
- **Scryer's footprint** goes up and down in a sawtooth: peaks of 226, 534 and
  1,036 MB at 5, 11 and 22 s, troughs of 91, 141 and 126 MB in between, and
  731 MB and rising when it was stopped at 30 s. Where its drops come from was
  not looked into.
- **SWI's own collector** ran 177 times in 30 s, reclaimed 18.0 GB, and spent
  2.56 s of 29.98 s CPU doing it (8.5%). It left 23.4 MB live on the global
  stack after the last collection.

**Before the search starts, with the tables built:**

| | footprint | inside |
|---|---|---|
| main | 178 MB | 131,370 frames, 794,315 slots, 1,314,193 heap cells |
| `global-vars` | 264 MB | 80,004 frames, 466,651 slots, 56,533 heap cells; the tables went to the global heap |
| SWI | 169 MB | 21.5 MB live global stack |

**Inside Trealla, high-water marks after 1 s and 4 s of `run`:**

| | frames | slots | trail | main heap (cells) |
|---|---|---|---|---|
| main, 1 s | 493,793 | 4,364,211 | 468,480 | 2,357,496 |
| main, 4 s | 4,291,855 | 41,025,437 | 2,095,309 | 3,610,785 |
| `global-vars`, 1 s | 80,528 | 470,726 | 549,773 | 947,740 |
| `global-vars`, 4 s | 80,528 | 470,726 | 6,029,474 | 947,740 |

On `global-vars` only the trail moves between 1 s and 4 s. The global heap and
store don't appear in `statistics/2`. At 4 s the trail accounts for about
100 MB. The rest of the growth past the 264 MB held before the search, about
1.4 GB, is the global heap and store.

**How the search runs.** `rc_best_node/5` is a branch-and-bound search with
the best result threaded through deterministic recursion. Each step builds a
`node/8` out of `rc_extend/4`'s clause variables. Live choicepoints:

- **Table residue.** Building the tables leaves 40,002 choicepoints, one per
  empty leaf of the lookup trees. `rc_tree_n(0, ...)` matches both clauses, and
  the second fails only on `N > 0`, so one tree over 1,000 pairs leaves 1,001.
- **Before the search.** `run/0` leaves 142 more before the search begins.
- **During the search,** at most one more: the condition of the if-then-else in
  `rc_best_choices/6`. These counts come from a scratch copy that samples
  `statistics(choices, _)` every 20,000th call. It always showed 40,144 at
  `rc_best_node/5`, and 40,145 inside `rc_extend/4`.

So nothing the search allocates is below a choicepoint for longer than one
`rc_extend/4` call.

**The same shape in miniature.** A loop that builds a 1,000-element list,
measures it and drops it, 400 or 4,000 times, by peak footprint:

| | 400 | 4,000 |
|---|---|---|
| main | 75 MB | 672 MB |
| `global-vars` | 64 MB | 466 MB (4 frames, 4,004,001 trail entries) |
| main, failure-driven (`forall/2`) | | 7 MB |
| SWI | 7 MB | 11 MB |
| ECLiPSe | 17 MB | 17 MB |
| Ciao | 19 MB | 19 MB |
| XSB | 12 MB | 12 MB |
| BinProlog | 17 MB | 29 MB |
| Scryer | 25 MB | 57 MB (99 MB at 8,000) |
| CxProlog | 66 MB | 514 MB |
| GNU | 29 MB | global stack overflow at its fixed 100 MB |

Main keeps about 168 bytes per list cell made. `global-vars` keeps about 112:

- a three-cell copy, 72 bytes;
- a global slot, 24 bytes;
- a trail entry, 16 bytes.

## Why Trealla keeps it

Trealla shares structure: a term is a clause's skeleton plus the frame holding
its variables. Frames are freed only from the top of the stack.

- A binding into an older variable pins the frame it refers into (fix 1).
- The old TCO report's simulation (section 7) found 99.9% of the frames in
  recursive workloads dead, and every one of them stranded below a live frame,
  so no top-of-stack recovery can free them.

`global-vars` (fix 2) copies a term that escapes into an older variable out to
a global heap and a global store, and drops finished runs of frames. That is
why its frames, slots and main heap stay flat. The global heap, store and
trail, though, are freed only by backtracking, and Rail Cube's search never
backtracks past its floor. That is the review's problem 4: the branch moves the
leak rather than removing it.

## Route A: a collector on main

This is what section 8 of the old report audited: compact frames and slots, and
renumber frame indices.

- **Frame indices to rewrite:** `val_ctx` in slots and in every heap cell,
  trail entries, `f->prev`, each choicepoint's `cur_ctx`, `key_ctx` and `fp`,
  and the query's `ball`, `cont`, `variable_names` and `suspect`.
- **Slot pointers to repoint when slot storage moves:** `f->slots` and
  `f->ovf`, the choicepoint copies, `q->st.sp`, and the trail's layout entries,
  which hold slot pointers in `attrs`.
- **The heap stays where it is,** because raw `cell *` pointers into it are held
  in too many places: instruction pointers in frames, choicepoints and the
  query (assigned in 27 places), `ret_instr` continuations, keys and attribute
  lists.

Rail Cube shows why that isn't enough. Main's heap grew from 2.36M to 3.61M
cells between 1 s and 4 s, about 10 MB/s or 36 GB an hour, so frames alone
don't bound it.

- **A heap that can move as well** means a full collector over frames, slots,
  heap and trail, with every one of those pointer holders enumerated. That is
  the largest version of this job, and the one the old report advised against.
- **Its pause cost was measured:** a simulated stop-the-world collection of chess
  took 97 ms, 72 ms of it marking 696k live frames.

## Route B: `global-vars` plus a collector for the global region

**What makes it tractable.** The three structures that grow on `global-vars`
can each be collected:

- **The global heap** is written only by `escape_block()` (`src/unify.c`).
  Copies link to one another only through global slots, never by an embedded
  pointer. The branch chose that so term walkers keep working, but it also
  means raw pointers into the global heap come only from:
  - slot cells;
  - the occasional INDIRECT in a main-heap instruction sequence, such as
    findall's in `bif_predicates.c:273`.

  Both can be found at a goal boundary, so the global heap can move.
- **The global store** is addressed as `(frame 1–20, var_num)`, like any
  variable, so its slots can be renumbered.
- **The trail.** Entries above the floor that name a variable newer than the
  floor do nothing.

**The collector, in enough detail to cost it:**

1. **When.** It runs only at the goal-dispatch point in `start()`, where no
   builtin is mid-call, once global growth passes a threshold.
   - Each query collects its own region. Threads, engines, tasks and subqueries
     each have their own `q`, so no thread ever waits on another's collection.
   - It must not run while a young choicepoint holds the floor up; if one does,
     it waits for the next goal boundary. Rail Cube reaches such a point at
     every `rc_best_node/5` call. Inside `rc_extend/4` the condition's barrier
     is the newest choicepoint, and the region above it is small.
2. **What.** The global heap above the newest choicepoint's
   `ghp_num`/`ghp` mark, and store slots above its `g_used`.
   - Nothing below the mark moves, so no choicepoint is remapped.
   - Every choicepoint's saved state predates the region, so the
     `key`/`c` union in `run_state` never has to be read. Reading it costs
     16 bytes a choicepoint (old report, section 7).
3. **Roots:**
   - every frame's slots below `fp` (all frames below `fp` are intact, and on
     Rail Cube that is 80k frames);
   - main-heap cells up to `hp`, scanned in a line, since every cell carries its
     own tag (948k cells on Rail Cube);
   - trail entries above the floor's `tp`, as the remembered set for older
     slots bound into the region;
   - the query's `ball`, `cont`, `variable_names`, `suspect` and `st.key`;
   - the malloc'd stores: global variables per computation, `bb_*`, attribute
     lists, undo items and findall queues.
4. **Mark** with a bitmap per page and an explicit stack, cell by cell, so a
   consumed list prefix is freed while its tail stays.
5. **Slide** within each page, finding new positions by counting mark bits.
   - Global variables are renumbered in order, so `compare/3`'s order is kept.
   - Dead reference-counted cells are released, as `trim_gheap()` already does.
   - Empty pages and store chunks are freed.
6. **Tidy the trail** above the floor. Separately, add an HB test to
   `needs_trail()`: today every global binding is trailed, because frames 1–20
   are always below `fp`, and one allocated after the newest choicepoint need
   not be. Rail Cube's 6M trail entries at 4 s are probably mostly these, plus
   bindings made inside conditions, which outlive the cut.

**What it should give on Rail Cube.**

- **Held:** the tables, which take `global-vars` to 264 MB before the search,
  plus about 40 MB of live frames, slots and main heap, plus the live search
  path, plus whatever growth the trigger allows between collections.
- **Expected:** flat at roughly 300–550 MB, depending on the threshold, against
  SWI's 206 MB.
- **Pause:** each collection marks the live set, about 2–3M cells including the
  main-heap scan. A few ms at one or two collections a second is low single
  digits of CPU, against SWI's 8.5%. None of this is measured yet; the
  mark-only step below measures it.

**What `global-vars` itself costs**, from the 2026-11-14 trial merge:
- chess: +3.6% instructions, +3% cycles, 849 MB down to 755 MB;
- the `giso` parse: 507 MB down to 131 MB, +5% instructions;
- a variable that moved prints as `_G<n>`, and after a collection those names
  change.

## What has to happen to `global-vars` first

- **Catch up with main.** Done on 2026-12-01 (`e559784d`, `047dc12b`) and again
  on 2026-12-02 with v3.15.62 (`eaa35075`). Full Logtalk on `b086e1f6` matches
  main's run name by name. Eyelet hasn't been run. Any new subquery set-up must
  start at `FIRST_STACK_FRAME`.
- **An explicit stack in `escape_cells()`.** Done (`02b1879b`): terms a million
  levels deep escape.
- **The stale-reference detector,** run over the suite, misc, Logtalk and
  Eyelet. Still open. The mark-only collector's poisoning (de-risking step 3)
  covers the global region, not frames.
- **CI on every platform.** The branch was pushed on 2026-12-02 and built
  everywhere: 19 jobs passed, Linux 32-bit and s390x included. RV32 and macOS
  were cancelled by runner trouble, as they were on main that day.
- **Attributes.** Done (`b086e1f6`). Since #1189 the hooks undo only attributed
  bindings, so plain variables move whatever else is attributed. An attributed
  variable stays in its frame and pins it, and the loop that took 100,015 frames
  after one `dif/2` runs in 8.

## Risks

- **A missed root gives wrong answers, not a crash.** Mitigations:
  - **A mark-only phase first.** Mark, then poison the unmarked cells with a
    sentinel tag and assert on it in `deref()`/`get_slot()`. A missed root then
    crashes before anything moves.
  - **A stress mode** that collects at every safe point. Under ASan it slides
    into fresh pages and frees the old ones, so a stale pointer is a
    use-after-free.
  - **Asserts:**
    - no choicepoint's retry state points above its own mark (a builtin that
      builds a term on redo and saves it in its choicepoint would break the
      region argument);
    - `st.key` and `instr` never point into the global heap.
- **Every place that keeps a term outside the heaps needs an audit:** global
  variables, `bb_*`, attributes, undo items, findall queues, tabling, engines,
  delimited continuations, FFI callbacks and the embedding API's `pl_term`
  handles. The last are already invalidated by `pl_redo`, and collection
  happens only inside it.
- **Two memory models.** The pinning path stays for attribute code and runs
  less often, so it gets tested less.
- **Programs with a long-lived choicepoint in the middle** gain little from
  collecting above the newest choicepoint. Full collections would remap
  choicepoint marks through the same position count and read the `run_state`
  union. They are not needed for Rail Cube.

## Effort

A rough estimate, three to five weeks:

- **`global-vars` catch-up and the review's items:** 1–2 weeks. The merge is
  the uncertain part.
- **The HB trail test:** half a day. It can be measured on Rail Cube by itself.
- **The collector:** 1–1.5 weeks.
  - root enumeration and mark-only with poisoning;
  - slide, store renumbering and fix-ups;
  - trail tidying, trigger policy;
  - `garbage_collect/0`, a `gc` flag and `statistics(garbage_collection, _)`
    as in SWI;
  - perhaps 1,000–1,500 lines with the debug modes.
- **Validation:** about a week. Suite, misc, ASan, stress mode, Logtalk,
  Eyelet, chess, `giso` and Rail Cube.
- **Attributes taking part:** not included, and the least understood item.

## De-risking before deciding

1. **Merge main into a scratch copy of `global-vars`,** then run the suite and
   misc. Check that Rail Cube's frames, slots and main heap still stay flat on
   current main.
   - **Done 2026-12-01,** against main at `2e4347c2`. It is committed on
     `global-vars` as the merge `e559784d` and the fix `047dc12b`, and not
     pushed.
   - **Conflicts:** the query struct (main's spare heap page beside the global
     heap fields), `commit_frame()` (the branch's tail-call copy plus main's
     `!q->run_hook`; `head_trailed_new_frame()` is gone), and the deleted TCO
     report, left deleted.
   - **Two fixes:**
     - `query_create_callback()` now starts at `FIRST_STACK_FRAME`.
     - `trim_gheap()` now breaks at `a->num < q->st.ghp_num`. Main's `3090e6e8`
       fixed the same off-by-one in the main heap's trims but could not reach
       this branch-only function.
   - **Results:** `make test` 752/752 and `make misc` 98/98. On Rail Cube,
     frames (80,528), slots (470,726) and main heap (947,643 cells) are
     unchanged between 1 s and 4 s; the trail goes from 0.49M to 5.31M.
   - **The review's two problems remain:** a term 100,000 levels deep still
     exits 139, and one `dif/2` still takes the accumulator loop from 7 frames
     to 100,015.
2. **The HB trail test,** measured on Rail Cube's trail.
   - **Done 2026-12-01** (`85e04a3e`): at 30,000 nodes the trail fell from
     5.15M entries to 1.14M, peak RSS from 1,072 to 973 MB.
3. **A mark-only collector on Rail Cube.** It gives the live set and the mark
   time at real safe points, which decide go or no-go, and it exercises the
   root list with poisoning.
   - **Done 2026-12-02, on `gc`: go.** `gc_mark_region()` in `src/heap.c` marks
     from frames, the main heap, the trail above the floor, global variables,
     choicepoint undo cells and the query's own pointers, and frees nothing. It
     is off unless `TPL_GC_CELLS` (a mark per that many global heap cells) or
     `TPL_GC_EVERY` (every Nth goal) is set; `TPL_GC_TRACE` and `TPL_GC_STATS`
     report, `TPL_GC_POISON` overwrites what is unmarked, and a `-DGC_DEBUG`
     build checks for it in `deref()`.
   - **Rail Cube at 30,000 nodes,** a mark per million cells, at the last one:
     the global heap holds 16.6M cells (397 MB), 14.3M of them above the
     40,144-choicepoint floor and about 6,300 live (0.04%). Of the store's 7.4M
     slots (178 MB), 7.0M are above the floor and about 3,400 live. About
     2.3M cells below the floor, the tables, stay the same from mark to mark.
     So some 510 MB of the 973 MB peak is dead at each mark, and a collector
     should hold Rail Cube near 460 MB.
   - **Mark time** is 1-7 ms, mean 3.8, nearly all the root scan: 80k frames,
     470k slots, 76k heap cells and the trail, which reaches 845k entries
     untidied. At a mark per million cells, about 8 a second, that is 2-5% of
     the CPU, and tidying the trail takes most of the trail's share away.
   - **When to mark.** A young choicepoint, the condition inside
     `rc_extend/4`, holds the region to a few hundred cells at most goals. A
     due mark therefore waits for a goal where the region is at least half the
     trigger; on Rail Cube that is every `rc_best_node/5` call.
   - **The trigger must grow with the live set.** `tests/misc/put_chars_backpressure.pl`
     keeps an 8M-element list live, and a mark per 10,000 cells made 959 marks
     of 40 ms in 20 s.
   - **Poisoning.** Rail Cube's output is identical with every unmarked region
     cell and slot overwritten, and leaving out the frame roots aborts it.
     Leaving out the heap, trail or global-variable roots doesn't, so Rail Cube
     doesn't exercise them. The suite, with a poisoned mark at every goal (every
     97th or 50,000th for the deepest 23 tests), found one missed root: an
     attributed region slot that only the trail names, which
     `'$list_attributed'/2` and the toplevel's residual goals read by position.
     A trailed region slot is now kept when it is, through any refs, an unbound
     attributed variable, as `'$list_attributed'/2` lists. Keeping every
     trailed region slot instead took Rail Cube's live share from 1% to 28%:
     bindings made inside a condition stay on the trail after its cut. In
     poison mode what the other trailed slots reach is spared too, uncounted,
     since the real collector would tidy those entries away. All 757 tests and
     95 of 98 misc tests then pass poisoned; the other three time out under the
     extra marks and pass without them.
   - **Nor while a hook is open:** `'$undo_trail'/2` holds the bindings it took
     back in a malloc'd `bind_state` that no root reaches.
   - **For the real collector:** `any_attributed()` sweeps every slot of every
     frame below `fp`, global chunks included, so freed slots must be zeroed.

## Open questions

1. Are `global-vars`' costs acceptable as the base: +3–4% on chess and
   `_G<n>` names?
2. Collect only above the newest choicepoint, or support full collections from
   the start?
3. Must attributes take part before anything lands, or can that follow?
4. Trigger and controls: SWI's `garbage_collect/0`, `gc` flag and statistics
   keys, or Trealla's own?
