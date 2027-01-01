# The global-region collector: design

**Status:** built on `gc`, 2026-12-03, in `src/gc.c`, which replaces the
mark-only collector. It is on by default: the `gc` flag or `tpl --nogc` turns
it off. Where the build differs from the design, and what it measured, is under "As
built" at the end. The case for it is in `docs/gc-feasibility.md`.

## What a collection does

At a goal boundary, once enough global heap has been used since the last
collection, the collector:

1. marks what is reachable in the region, as the mark-only collector already does;
2. decides, before writing anything, whether it can move anything, and if it
   can't, stops there;
3. works out where each live run of global heap cells and each live global slot
   goes;
4. rewrites every pointer and variable reference into the region;
5. tidies the trail above the floor;
6. slides cells and slots down, releases the dead ones, and frees emptied pages.

**The region** is the same as for the mark-only collector:

- the global heap above the newest choicepoint's `ghp_num`/`ghp` mark;
- global slots from its `g_used` up;
- now also the trail above its `tp`.

Nothing below the floor moves, so no choicepoint is ever touched.

## When it runs

**Where:** only in the trap block of `start_()`, as now.

**Skipped when:**

- **A hook is open** (`q->hook_tp`), as now. It is also skipped when one is
  pending (`q->run_hook`). Hooks run straight after the goal that set them, so
  that shouldn't happen, but the test is cheap.
- **A residue mark is open** (`residue_depth` or `residue_sticky`), but only for
  trail tidying. The rest still runs: see "Marking".
- **The query shares a global-variable store it doesn't own.** A subquery under
  a thread, engine or task shares its parent's store (`gvar_home()`). Values set
  by `b_setval/2` hold references that belong to another query's global store,
  so rewriting them through this query's forwarding would corrupt them. The rule
  is: collect only when `gvar_home(q)` is `q`'s own store.
- **Marking hit something it can't move:** an instruction pointer into the region
  (`f->instr`, `q->st.instr`). It counts these as odd today and has never seen
  one. It also gives up if it runs out of memory.

**Trigger.** The trigger is proportional to what survives:

- After a collection leaves L live cells, the next one is due after
  max(`TPL_GC_CELLS`, 2·L) more global heap cells.
- A task uses 1/1024 of `TPL_GC_CELLS` in place of it, 976 cells by default. A
  thread can run hundreds of tasks, and at the full trigger each would keep up
  to a million cells of garbage: samples/fireflies.pl's 684 tasks grew without
  levelling off.
- It is never less than what the collection's roots scan read: every frame's
  slots, the heap's cells and the trail above the floor. The scan costs that
  however little is live, so a task holding a 1M-cell term on its heap
  otherwise rescanned it every 976 cells, 100 times slower than without the
  share. A collection that gives up only raises the trigger this way.
- It is then deferred until the region holds at least half that, which is the
  existing deferral rule.
- `tests/misc/put_chars_backpressure.pl` keeps an 8M-element list live, so it
  would collect about every 16M cells, not every 10,000.

## Marking

**One walker for both passes.** The root walk becomes one walker with two modes,
mark and fix. The set that gets marked and the set that gets rewritten then
can't drift apart.

**Roots,** unchanged from the mark-only collector:

- the slots of frame 0 and frames `FIRST_STACK_FRAME` to `fp-1`, with the
  contents of their attribute lists;
- the main heap up to each page's `idx`;
- trail entries above the floor, and the old global slots they name (the
  remembered set);
- global variable values (as built, only those the query's own `b_setval/2` and
  `bb_b_put/2` calls stored: see "Where it differs");
- choicepoint undo cells, but for those on the newest undo list (see "Undo cells");
- `q->ball`, `cont`, `variable_names`, `suspect` and `st.key`.

**The trail rule depends on whether the trail will be tidied:**

- **Tidy mode** (no residue mark open). A trailed region slot is a root only if,
  through refs, it is an unbound attributed variable. That is what
  `'$list_attributed'/2` and the toplevel's `dump_attvars_/1` list.
  - Each entry above the floor is classed keep or drop during marking, while
    nothing has moved, and the results go in a bitmap.
  - Kept: entries naming old global slots, frames below the floor's `fp`, or an
    attributed variable as above, plus frame-layout entries. Of those kept only
    for an attributed variable, one a slot is enough for the listing, so a loop
    that puts attributes on one variable keeps one entry, not one a `put_atts/2`.
  - Dropped: entries naming other region slots, or frames at or above the floor's
    `fp`. Backtracking to the floor discards those anyway.
- **Residue mode.** `'$mark_start'/1` has handed out trail positions as Prolog
  integers, so the trail stays as it is. Every trailed region slot is then a
  root, as the poison pass treats them now. That costs memory only inside
  `call_residue_vars/2` and quads.

## Where things go

**Global heap.**

- **How it slides.** Region pages are taken oldest first. Each run of marked
  cells slides down to the first place it fits.
- **Runs stay on one page.** A run never straddles a page boundary. One that
  doesn't fit in the room left on the destination page starts the next page.
- **Moving.** The destination never overtakes the source, so `memmove` does each
  run.
- **Runs, not terms, are the unit.** An INDIRECT can point at a subterm in the
  middle of a copy (`escape_value()` shares one), and that pointer moves with
  its run.
- **Forwarding** is a table of (source start, length, destination) per run, in
  source order, searched by bisection. Rail Cube has a few thousand live runs
  per collection. Per-page prefix counts won't do, because a run can move to an
  earlier page.

**Global slots.**

- **New index.** A live slot's new index is g_lo plus the number of live slots
  before it, from a prefix popcount over the slot bitmap with one count per
  64-bit word.
- **Order is kept,** so `compare/3`'s order of variables holds, and lists already
  sorted stay sorted.
- **Printed names change.** A variable printed as `_G<n>` may get a different n
  after a collection.

**Trail.** Kept entries close up in order. An old position p becomes `floor_tp`
plus the number of kept entries before p.

## What gets rewritten

**Rules for one cell:**

- **A REF** whose `val_ctx` is global and whose index is in the region is
  renumbered to the slot's new chunk and `var_num`.
- **An INDIRECT** whose `val_ptr` is in a region page is forwarded. Its
  `val_ctx` stays as it is: for a copy it is `KEPT_CTX`, a pairing, not a
  variable.
- **Non-REF variable cells.** Copies only ever use REFs for variables
  (`escape_var()` calls `make_ref()`), so a non-REF variable cell never names a
  global slot. A `GC_DEBUG` build checks that in every holder it walks.

**Each holder is visited exactly once.** Renumbering can't be applied twice, as a
new index lies inside the old range.

| holder | how it is visited once |
|---|---|
| frame slots | the frame loop |
| main heap | a linear scan |
| live region heap cells | walking the bitmap, before they move |
| live region slots | the same, before they move |
| old global slots the trail names | a bitmap over `[0, g_lo)`, however many entries name one |
| attribute lists, undo cells, global variable values | a pointer set. One attribute list can hang off a slot's `val_attrs`, a trail entry's `attrs` and a choicepoint's undo list at once. |
| `q->ball`, `cont`, `variable_names`, `suspect`, `st.key` | forwarded if they point into a live run |
| kept trail entries naming region slots | renumbered |
| `f->tp` for frames below `fp`, and `q->st.tp` | remapped through the trail position map |

**Left alone:**

- **Choicepoints** are all at or below the floor, and their saved state predates
  the region. A `GC_DEBUG` check asserts that no choicepoint's `st.key` or `st.c`
  points into a region page.
- **The global heap below the floor** is copies, which never change and are older
  than every region slot.
- **`b_setval/2`'s undo items** hold no cells. `gvar_undo()` only deletes the
  entry that shadows the old value.
- **Copies made with fresh variables:** findall queues, tabling answers,
  `nb_setval/2` and `bb_put/2`. (The design said "the blackboard", but
  `bb_b_put/2` shares the term's variables, as `b_setval/2` does: see "Where it
  differs".) With a poisoned mark at every goal, the suite
  never read the region through one.

## Releasing

- **Counted values.** Dead region cells and slots that hold counted values
  (strings, bigints) are unshared before anything overwrites them, as
  `trim_gheap()` does. Live ones move with their single count.
- **Freed slots are zeroed,** from the new `g_used` up to the old one, because
  `any_attributed()` sweeps whole chunks.
- **Emptied pages.** Global heap pages left empty are freed.
  - `q->st.ghp_num` and `ghp` then follow the last page kept, so
    `trim_gheap()` on backtracking works as before.
  - Page `base`, used only by statistics, is recomputed.
- **Store chunks are kept,** not freed. Freeing a 12 MB chunk and callocing it
  again at every collection costs more than it saves. The cost is that chunks
  stay at their high-water size (question 4).

## Undo cells

Each `put_atts/2` mallocs a new attribute list and hands it to an undo item, which
frees it on backtracking. So does `import_term()`, for a tabled answer or a
blackboard value with attributes, unified into a variable. A deterministic loop
never backtracks, so those piled up: a 1M `dif(X, a), X = b` loop took 410 MB, and
1M calls of a completed tabled predicate 581 MB.

- **Candidates.** The lists on the newest undo list (the newest choicepoint's, or
  the query's when there is none) were made since that choicepoint, so only what
  a collection scans can refer to them. They are not roots. Older lists stay
  roots, as before.
- **Interior pointers.** `get_atts/2` unifies straight into a list, so a slot or
  cell can point into the middle of one. Marking looks up each pointer that is
  not into the region among the candidates, sorted by address, and marks the
  whole list. So does code: a frame's `instr` or `q->st.instr` running a goal a
  hook took from a list. A list reached from a cell is queued and walked from the
  drain, not by recursion.
- **Freeing.** After step 2, a candidate marking did not reach is unlinked from
  its undo list and freed with its item. Nothing refers to it, so fixing never
  meets it.
- **Trigger.** A list counts towards `gc_alloc` as heap cells do, with a few more
  for its undo item, and the newest undo list counts in the region size the
  deferral rule checks. Otherwise a loop doing only `put_atts/2` never collects.
- **The contract.** `undo_on_backtrack(q, c, UNDO_CELLS)` is only for cells that
  nothing but what a collection scans refers to. Every caller was checked: an
  imported copy is unified into a variable, or its cells copied out (a moded
  join's goal, an exception's ball image, a trie's keys, which are cells by
  value), and a blackboard value's attributes hang off its variables'
  `val_attrs`.

## Order of one collection

1. Mark, classing each trail entry keep or drop.
2. Give up if anything odd turned up or memory ran out.
3. Plan the heap runs and the slot prefix counts, and free the undo cells marking
   did not reach.
4. Rewrite every holder. Region cells and slots are fixed in place.
5. Close up the trail, and remap `f->tp` and `q->st.tp`.
6. Unshare dead cells and slots.
7. Slide the cells, move the slots, and zero the freed slots.
8. Free empty pages; set `ghp`, `ghp_num` and `g_used`; set the next trigger.

Nothing is written before step 4, so steps 1–3 can give up and leave the query
exactly as it was.

## Controls

**As in SWI:**

- `garbage_collect/0` collects now, unless a hook is open.
- A `gc` flag, `true` or `false`.
- `statistics(garbage_collection, [Count, Freed, Time, Left])`. SWI 11.1 gives
  `[0,0,0,0]` at start-up.

**Environment knobs stay for testing:** `TPL_GC_CELLS`, `TPL_GC_EVERY`,
`TPL_GC_POISON`, `TPL_GC_TRACE` and `TPL_GC_STATS`.

**A new `TPL_GC_FRESH` knob** slides into newly allocated pages and frees every
old region page. It also poisons the vacated tail of the floor's page. A pointer
that was missed then reads freed memory, which ASan reports, or reads poison,
which a `GC_DEBUG` build catches.

## Testing

- **Stress.** Run the suite and misc with a collection at every goal (every 97th
  or 50,000th for the deepest tests), under `TPL_GC_FRESH`, in `GC_DEBUG` and
  ASan builds.
- **Rail Cube.** Output must be identical. Memory is measured over 30 s, against
  SWI's 206 MB.
- **With collection off:** suite, misc, chess and `giso` unchanged. The trap is
  already there, and costs one test per goal only while it's armed.
- **Logtalk.** A full run with collection on, which is yours to run.

## Expected results

**Rail Cube memory:**

- 264 MB held before the search starts;
- plus the trigger's allowance, 24 MB at a collection per million cells;
- plus a live set of a few thousand cells.

So I expect it to stay flat at 300–460 MB. The mark-only figures pointed to
about 460 MB, before trail tidying.

**Pauses:** marks took 1–7 ms. Sliding a few thousand cells adds little, and a
tidied trail makes the root scan shorter.

**Size:** roughly 500–800 lines on top of the mark-only collector. That covers
the walker refactor, planning, fix-up, trail tidying, sliding, the controls and
the debug modes.

## Limits that remain

- **Only above the newest choicepoint.** A long-lived choicepoint partway up
  keeps everything above it.
- **It needs `global-vars`.** On main, frames and the main heap grow, and this
  collector doesn't touch them.
- **Attributed variables still stay in their frames,** as they do since
  `b086e1f6`.

## Questions for review

1. Once it's validated, should collection be on by default, or opt-in through the
   flag for a release first?
2. Is the default trigger right: a million cells (24 MB), or twice the live set
   if that's more?
3. Are SWI's names for the controls right?
4. Should store chunks stay at their high-water size, or should chunks above
   twice the live slots be freed?

## As built

Built on `gc`, 2026-12-03: `src/gc.c`, about 1,000 lines, in place of the
mark-only collector's 460 in `heap.c`. The review settled the questions above:

- opt-in through the flag, for a release first. After the measurements below,
  that changed on the same day: on by default, off through the flag or
  `tpl --nogc`;
- the trigger as proposed;
- SWI's names;
- store chunks kept at their high-water size.

Merged into main with `global-vars` and released as v4.0.0 on 2026-12-03.

### Where it differs from the design

- **Turning it off.** It is on by default. `set_prolog_flag(gc, false)` or
  `tpl --nogc` turns it off, and then `alloc_gheap()` doesn't count and nothing
  else runs. The flag is a byte of its own rather than a bitfield, since every
  thread reads it. `TPL_GC_CELLS` and `TPL_GC_EVERY` tune collection but don't
  override the flag. The "off" columns below were measured with the flag off.
- **`statistics/0`** prints a line for the query's collections: count, bytes
  freed, seconds and bytes left. It prints "Garbage collection off" when the
  flag is off.
- **Subqueries.** The rule is "not in a subquery", meaning `q->parent` is set and
  the query is neither a task nor an engine. It isn't "not where `gvar_home()` is
  someone else's". A subquery refers to its parent's frames by index as well as
  sharing its global variables, and a task or an engine has its own of both.
- **`garbage_collect/0`** collects at the next goal, however small the region,
  and only while the flag is on.
- **Moving pays only when enough is dead.**
  - If marking finds less than a quarter of the region's cells dead, and less
    than a quarter of its slots, nothing is planned or moved.
  - The trail is still tidied, which needs no forwarding as no slot moves.
  - Chess is the case for this: 99.9% of its region is live. Its second
    collection took 145 ms moving everything, and takes 68 ms without moving.
  - Stress runs (`TPL_GC_EVERY`) always move.
- **The mark stack drains as the roots are scanned,** every 4,096 entries, so it
  holds what one root reaches rather than what all of them do. With every root
  pushed before draining, chess peaked 28 MB above its collector-off run. Now
  it is level.
- **The fix pass visits only the trail entries kept,** through the keep bitmap.
- **Waiting for the region.**
  - The design kept the mark-only rule: once a collection is due, look at every
    goal until the region is half the trigger. That cost chess about 1G
    instructions (2%) while a young choicepoint held its region small.
  - Now a collection that has to wait records the choice stack's height.
    `pop_choice()` wakes it only when the stack drops below that height. A
    retry puts its choice back, so its wake costs two compares.
  - Failing that, it looks again after another eighth of the trigger's cells.
  - Looking only on allocation was tried and lost Rail Cube's collections
    (933 MB). It allocates almost only under a short-lived choicepoint, so the
    region is nearly always small at that moment.
- **Stored values are found through the query's undo items,** found in a review
  of the built collector:
  - The design's roots took every value in `gvar_home(q)`. But a query nested
    in another on the same thread isn't a subquery and shares the thread's
    store: a directive run by `consult/1` or `load_text/2` from a running goal,
    as `logtalk_load/1` does. Its collection renumbered the outer query's
    `b_setval/2` references as its own slots, so after it the outer value named
    an unrelated variable.
  - `bb_b_put/2` values share their variables too, and weren't roots at all.
    After a collection, the stored term named a renumbered slot.
  - Both stores are shared, so the roots are now the values the query's own
    `b_setval/2` and `bb_b_put/2` undo items name. A global variable is matched
    by its id. A blackboard entry is matched by the value the undo item records,
    under the lock, and only while it is still stored. One another query stored
    at the same address since would pass for this query's, which takes two
    queries racing on one key.
  - The same review found that `call_with_inference_limit/3`'s builtins reset
    `q->goal_trap` without the collector's terms. Stress runs then stopped
    collecting after the first limit, and a due collection waited for the next
    allocation. All of them now set it from `goal_trap_armed()`.
  - `tests/sundry/gc_collect.pl` and `gc_every_limit.sh` check all three.
- **`TPL_GC_SKIP` is gone.** It left roots out of the mark-only collector to
  check that poisoning would catch a missed one, which is settled.
- **`TPL_GC_TRACE`** prints each collection's phase times: roots and mark
  together, fix, trail and move.

### What it measured

**Stress.**

- With a collection forced every 97 goals, poisoned, onto fresh pages, in a
  `-O2 -DGC_DEBUG` build, every suite test passes. The three deepest are
  collected every 50,000 goals. An earlier build at a collection per goal
  passed all but 29 of 757, which ran out of time.
- **Forced runs always move, so they skip the not-moved path and the waiting.**
  With a 1,000-cell trigger, which takes both, the same build passes all 693,
  poisoned, onto fresh pages.
- **Exceptions:**
  - `gc_collect`'s "off" check, while `TPL_GC_EVERY` still overrode the flag.
    Now it doesn't, so the check holds;
  - the `test1099*` files when run in parallel: `library(quads)` wrote a fixed
    `tmp.quads-input` then (each run has its own file now). Run one at a time,
    they passed.
- ASan at every 97 goals reported nothing, though 16 tests ran out of time.
- **Misc at every 97 goals** passes, except three that run out of time:
  - `task_cancel` and `put_chars_backpressure` go quadratic when forced. Each
    collection rescans a main heap that `aggregate_all/3` grows, or an
    8M-element list. They pass at every 1,000 and 100,000 goals.
  - `igraph_bindings` passes alone, in six minutes.

**Rail Cube** (stopped at 30,000 nodes):

- output identical;
- 928 MB down to 251 MB;
- 23 collections, 152 ms in all, the longest 8.4 ms;
- 7% of the region live on average;
- `max_trails` 1.14M down to 321k.

As published, with the collector on, it holds 319 MB for the first 15 s and
244 MB after, without growing, over 30 s, against SWI's 206 MB. That is the
bottom of the 300–460 MB expected, or below it.

**Instructions retired and peak memory,** best of two runs, against the commit
before (`48d369e0`):

| | `48d369e0` | off | on |
|---|---|---|---|
| chess | 57.05G, 756 MB | 57.19G (+0.25%), 756 MB | 59.09G (+3.6%), 757 MB |
| Rail Cube, 30k nodes | 74.41G, 928 MB | 74.39G, 928 MB | 76.44G (+2.7%), 251 MB |
| `giso_07` | 68.61G, 208 MB | 68.69G (+0.1%), 207 MB | 68.77G (+0.2%), 181 MB |
| `giso_10` | 459.0G, 1,869 MB | 459.0G, 1,868 MB | 460.3G (+0.3%), 864 MB |

Cycles move with the instructions, except for chess with the collector off and
`giso_10` with it on, where they are level. Wall time on `giso_10` is about 22 s
in all three. SWI 11.1 runs it in 5.7 s, 101.5G instructions and 648 MB.

- **With it off,** chess's 0.25% is the compare in `pop_choice()`. Before it
  was added, the two builds matched.
- **With it on, chess pays for two collections** of 31 and 68 ms. Each finds
  99.9% live, so it tidies the trail and moves nothing. With the trigger set so
  high that it never fires, the count is 57.19G against 57.18G, so counting
  allocations costs nothing measurable.

**Pauses.** They follow the live set and the trail, not the garbage:

- Rail Cube's longest was 8.4 ms.
- Chess's 68 ms was 2.7M live cells, 1.6M slots and 2.5M trail entries.

**The full Rail Cube search at v4.0.0** (`b073e60c`), stopped by its own
one-hour time limit:

- 319 MB at 10 s, then 177 MB, then flat at 158 MB from the third minute to the
  end, with one core busy throughout;
- no better track than the saved 42 within the hour;
- `max_choices` 40,152, `max_trails` 320,889, `max_frames` 80,529, `max_heap`
  947,630.

Five traced minutes of the same search:

- 2,168 collections, about 7 a second, none given up and every one moved;
- 14.5 s of 299.5 s CPU in collections, 4.9%. SWI holds 206 MB on the published
  search, with 177 collections in 30 s taking 8.5% of its CPU;
- pauses of 6.7 ms on average, 6.6 median, 9.1 at the 99th percentile and 17.5
  at most;
- a region of 658k cells on average, under 1% live (6.3k cells, 3.1k slots);
- per collection: roots 1.8 ms, which includes most of the marking as the mark
  stack drains during the scan, the final mark 0.05, fix 1.3, trail 0.13 and
  move 3.4.

## Future work

Ideas recorded after v4.0.0, roughly in order of value. None has been started.

**Likely gaps**

- **The trigger can't be tuned without an environment.** Only `TPL_GC_CELLS`
  sets it, and the default is a million cells, 24 MB at 24 bytes a cell on
  64-bit. A due collection also waits until the region is half the trigger.
  - Bare-metal ports have no environment, and the ESP32-S3 has 8 MB of PSRAM,
    so the region there probably can't reach half the trigger before memory
    runs out. Not tried on a board.
  - WASM is the same, since its environment isn't passed through.
  - A flag for the trigger, with a smaller default on freestanding targets,
    would cover both.
- **No collector stress in CI.** It is on by default, and its bugs show only
  when a collection lands at the wrong goal. Every stress run so far
  (`TPL_GC_EVERY`, poison, fresh pages, ASan) was local, 64-bit and macOS. A CI
  job running `tests/run.sh` at `TPL_GC_EVERY=97`, on the 32-bit x86 runner as
  well, would catch regressions from later engine changes. Under stress,
  `make test` stalls on `samples/oom`, hence `tests/run.sh` with a 64 MB stack.
- **No test that memory stays bounded.** `gc_collect.pl` checks results, not
  growth. A deterministic loop with a bound on global-heap cells, read through
  `statistics/2`, would make a broken trigger fail a test instead of leaking
  quietly.

**Cheaper collections**

- **Moving and the roots dominate a pause.** With under 1% live in Rail Cube,
  moving takes 3.4 ms and the root scan, marking included, 1.8 ms.
  - Moving that little points at a per-page or per-slot cost, such as
    renumbering a third of a million slots. Pages with nothing live could be
    freed without sliding.
  - The root scan revisits all ~80k frames. Skipping frames older than the last
    collection needs a record of bindings made in them since, a write barrier:
    the trail only covers variables older than the newest choicepoint.
  - Together these might halve both the pauses and the 4.9%.
- **Collections that free nothing.** Chess pays 3.6% more instructions for two
  collections that each find 99.9% live, of 31 and 68 ms. Growing the trigger
  faster after a collection that frees little would trim that.

**Larger projects**

- **Below the newest choicepoint.** The main limit left (see "Limits that
  remain"). Garbage under a choicepoint that stays open is never reclaimed: a
  missing cut, or a JSON parse whose choicepoints hold 2.4M frames. Collecting
  there means rewriting the choicepoints' heap, slot and trail marks, the full
  collector of the WAM literature.
- **Atom garbage collection.** `new_atom()` only ever appends to the global atom
  table, so a program that makes atoms from fresh text in a loop, through
  `atom_concat/3` or `atom_codes/2`, grows whatever this collector does. SWI
  collects atoms.

**Small items**

- **Subqueries never collect.** Portray hooks under `write_term/2,3`, the
  toplevel's answer printing and FFI callbacks run as subqueries, which are
  skipped. That is harmless while they are short, but a long Prolog computation
  inside a GSL or nlopt callback would grow without bound. Worth a line in the
  README.
- **`unifiable/3`'s extra equation.** Since `global-vars`, an escape's move from
  its frame to the global store shows as an auxiliary equation:
  `[_G0=h(_G1),_2=_G1]` where SWI gives `[G=h(K)]`. It is a valid unifier, but
  noisier. Not rechecked since.

**Outside the code**

- The `gc` and `global-vars` branches on origin are fully merged.
- Release notes or a Show and tell post could carry the Rail Cube numbers: flat
  at 158 MB for an hour against SWI's 206 MB, and 4.9% of CPU in collections
  against SWI's 8.5%.
