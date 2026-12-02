# The global-region collector: design

**Status:** a design for review, 2026-12-03, on `gc` at `2ae5dfe1`. Nothing in it
is built yet. It extends the mark-only collector (`gc_mark_region()` in
`src/heap.c`). The case for it is in `docs/gc-feasibility.md`.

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
- global variable values;
- choicepoint undo cells;
- `q->ball`, `cont`, `variable_names`, `suspect` and `st.key`.

**The trail rule depends on whether the trail will be tidied:**

- **Tidy mode** (no residue mark open). A trailed region slot is a root only if,
  through refs, it is an unbound attributed variable. That is what
  `'$list_attributed'/2` and the toplevel's `dump_attvars_/1` list.
  - Each entry above the floor is classed keep or drop during marking, while
    nothing has moved, and the results go in a bitmap.
  - Kept: entries naming old global slots, frames below the floor's `fp`, or an
    attributed variable as above, plus frame-layout entries.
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
  `nb_setval/2` and the blackboard. With a poisoned mark at every goal, the suite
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

## Order of one collection

1. Mark, classing each trail entry keep or drop.
2. Give up if anything odd turned up or memory ran out.
3. Plan the heap runs and the slot prefix counts.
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
