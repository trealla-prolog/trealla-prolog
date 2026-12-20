# Global variables: copying a term out of its frame when it escapes

**Status: built** on branch `global-vars`, off `store-pins`. Designed 2026-09-27; the design
below is kept as written, and **As built** records where the build departed from it, and why.

## As built

**Escaping alone frees nothing in `giso`; dropping finished frames is what does.**

| `giso` parse, `g64000` | peak frames | RSS |
|---|---|---|
| `store-pins` | 1,578,785 | 530 MB |
| escapes only | 1,519,504 | 572 MB |
| escapes and dropped frames | 4,413 | 145 MB |

When a callee's call is the last goal of its clause, `push_frame()` points the callee's return straight at the caller's
caller. The frame in between is never returned through, so it is never recovered, and it strands every frame below it.
DCG rules that recurse after a cut, such as `digits//1`, build such chains. `drop_frames()` handles them in
`resume_frame()`. When a frame returns, everything above it is finished with, and so is every frame between it and its
caller. Those were called past, not returned into. The run is freed, stopping at:

- the first frame that is pinned;
- the newest choicepoint's `fp`, since a choicepoint may resume into anything below it.

Its slots go only when they lie together at the top of the current page, as a frame below may have put an overflow run
among them. Dropping is only safe because escapes are copied out: nothing older points into the run. It is off while
attributes or a residue scan are about.

**Escaped terms go to a global heap of their own, not under a floor on the main heap.** Builtins pair the terms they
build with whatever context they had to hand. `msort/2` returned a list paired with its input's context, which was a
copy's, while the list's elements were refs into the caller's frame. Trusting that context left a dangling ref. So:

- a term on the main heap is copied whatever its context says;
- a clause term is copied only when it belongs to a younger stack frame;
- a copy is never copied again, since it is off the main heap and paired with the store.

With copies in a heap of their own, frames wind the main heap back freely, and the global heap is trimmed only on
backtracking, to the mark `run_state` saves. `KEPT_CTX` pairs copies with frame 1, not frame 0: the printer takes a
cycle closing inside a term paired with frame 0 to be a query variable, and printed `S = z(f(S))`.

**A bound variable's value goes into a fresh global slot.** Moving the variable itself would be wrong under a
choicepoint: backtracking frees the slot and leaves the frame's reference dangling. Where no choicepoint outlives the
frame, the frame's slot is rewritten to point at the copy, so a later escape shares it rather than copying again.
`test1138`'s `p3`, two answers sharing one cyclic tail, needed that. Elsewhere, a memo within the escape keeps sharing
and cycles intact: eight entries inline, then a skiplist. Chess makes 1.28M escapes of about 3 cells each, and a skiplist
per escape was measurable.

**A head that fails after escaping rolls back** `g_used` and the global heap to its clause choicepoint in `match_head()`.

**Four latent bugs, now exercised, were fixed on the way.**

- `reuse_frame()` moved values into the reused frame without clearing where they came from. A stale trail entry naming
  the new frame's old index then released a counted value a second time. Loading Logtalk hit this. Released and
  moved-from slots holding counted values are now zeroed, as `trim_frame()` leaves them.
- Recovery wound `hp` back without trimming. The next allocation went into a later page than the mark named, and a
  tail call's trim later freed a live continuation there. Logtalk's `threads/blackboard` and `buffer` hit this. Winding
  back across a page now trims.
- Backtracking restored a frame's slot counts from its layout entries even for frames it was discarding. An entry from
  an earlier call at that index gave the current one counts its slots didn't have, and the next entries indexed off the
  slot page. Logtalk's `mcp_server` hit this. Layout entries for discarded frames are now skipped.
- `read_term/3` unified the term last and without dereferencing it. When the term was just a variable, an option had
  already bound it, and the unification rebound it. With `variables([a])` this is wrong on `main` too; here a
  `variables(V)` list escaping its frame moved the variable away. Logtalk's `term_io` hit this. Regression test:
  `tests/sundry/read_term_bare_var.pl`.

**Copies are made by structure, not cell by cell.** A list in a clause keeps its full size only in its first cell;
each later `'.'/2` on its spine says 3, however big its head. Copying a tail taken from such a list as `num_cells`
cells took a stray head functor and whatever followed. Eyelet's `quine-mccluskey.pl` hit this: its minimality check
answered `true` and then `false` forever. `escape_cells()` now walks the term, stepping along lists by their heads, into
a per-query scratch buffer, sets the spine's sizes, and moves the result to the global heap. Regression test:
`tests/sundry/escape_list_tail.pl`.

**The cost.** A choicepoint grows from 192 to 208 bytes (`g_used`, `ghp`, `ghp_num`); a frame stays at 72.

**What it gains.** Peaks from `statistics/0`, with RSS:

| | `main` | `store-pins` | `global-vars` |
|---|---|---|---|
| `giso` parse: frames | 2,002,812 | 1,578,785 | 4,413 |
| `giso` parse: slots | 8,570,398 | 7,702,567 | 25,347 |
| `giso` parse: trail | 5,092,898 | 4,276,151 | 519,804 |
| `giso` parse: RSS | 588 MB | 530 MB | 145 MB |
| `giso` parse: instructions | 16.91G | 16.80G | 17.52G |
| chess: frames | 2,470,497 | 2,407,109 | 1,215,503 |
| chess: slots | 18,463,967 | 18,083,663 | 10,022,254 |
| chess: trail | 3,539,763 | 3,508,072 | 3,507,682 |
| chess: RSS | 912 MB | 897 MB | 784 MB |
| chess: instructions | 94.21G | 94.26G | 96.88G |

`statistics/0`'s heap figure counts only the main heap. Escaped copies now go to the global heap, which it doesn't
report, so chess's heap peak falling from 593,865 cells to 817 isn't a saving; RSS is the honest total.

The `giso` parse is also faster: 0.74 s against 0.92 s on `store-pins`. Chess searches identically, and takes 3.97 s
against 3.80 s. Its cost is its 1.28M escapes: copies where a pin was a flag. Escaping only outside choicepoints
brought chess to +1.3% but lost `giso` most of its gain (1.2M frames), so it was dropped. A loop calling a DCG
100,000 times and accumulating its results goes from 700,004 frames to 100,054, and with step 7 to 10.

**Step 7: a run of vetoed tail calls copies instead.** Head unification can bind the callee's variables to a term in
the caller's clause (`pin_query`) or to one of the caller's variables (the head rule). Either refers into the frame a
tail call would reuse, so either vetoed the call, and a loop passing an accumulator kept a frame per iteration. Where
the veto is all that stops it, `globalize_tail_call()` now copies what the new frame's slots refer to there out, as any
escape does, and the frame is reused. Two things shaped it:

- **The copy is a full escape.** Copying only what is in the current frame, and sharing what lies below it, lost list
  elements: `push_frame()` routes returns past the frames of the calls before, so nothing keeps them, and
  `drop_frames()` frees them.
- **It waits for a run.** A copy costs more than a frame that returning soon frees. Chess vetoes 683,297 tail calls,
  nearly all one-offs, and copying every one cost 0.8% for no fewer frames. So a frame counts the vetoed tail calls in
  a row that led to it (`tail_vetoes`, in spare bits, so a frame stays 72 bytes), and the fifth in a row copies. Chess
  makes no copies. Short runs are kept out of `commit_frame()`'s TCO checks altogether: letting them in cost chess
  0.6% by itself, as the compiler stopped inlining `is_last_call()`.

`tests/sundry/tco_tail_copy.pl` runs an accumulator, a difference list and terms holding unbound variables 100,000
deep each: 8 frames at most, where each took about 100,000. Chess is unchanged (96.55G instructions against 96.59G,
both after main's v3.12.6), and so is the `giso` parse (4,413 frames, 145 MB).

A shared term still goes into a copy through a global slot. Putting it in directly saved chess 48 MB, but term walkers
such as `is_cyclic_term()` follow a variable in an argument, not an indirect term there, and with it quads failed
`tests/sundry/write_term_tail_name.pl`.

**Still open:**

- An unbound attributed variable moves only when its attributes name nothing of its frame but itself; otherwise a
  term holding one pins its frame, and a tail call over the current frame's own is not made (see "What stays
  pinned"). One its hooks are running for does move.
- A moved variable prints as `_G<n>`. The two tests whose output that renamed now name their variables.

## The problem

After fix 1, every pin that remains records a real reference: something
older now points into a frame. Three rules in `set_var()` set them:

- **`pin_v`** - an older variable is bound to a term built in a younger frame.
- **`pin_cur`** - a variable older than the current frame is bound to a
  compound. The compound may be a heap term whose interior points into the
  current frame.
- **the attributed var-var case** - a plain older variable is bound to a
  younger attributed one.

Frames are freed only from the top, so a pinned frame strands every frame
below it until backtracking. That is `giso`'s parse on `store-pins`: 1,578,785
frames and 531 MB, against 39 MB under SWI. The escapes are ordinary DCG
output: `digits([D|T]) --> digit(D), digits(T)` binds the caller's list tail
to `[D|T]`, a term whose variables live in the callee's frame.

The cause is structure sharing. A term built from a clause body is the
clause's skeleton plus the frame index that holds its variables, so a term
that outlives its frame takes the frame with it. The WAM never pins an
environment: structures are built on the heap, and a variable that must
outlive its environment is moved to the heap first (`put_unsafe_value`).
DEC-10 Prolog shared structure as Trealla does, and kept such variables in a
global frame that only backtracking reclaims.

## The idea

When a term escapes, copy it onto the heap. Move the unbound variables it
reaches into a **global variable store**: frame slots that only backtracking
reclaims. The original slots become refs to the moved variables. Nothing then
refers into the frame, so it is recovered or reused as usual.

What escapes then costs heap cells and global slots, not frames. Both are held
until backtracking, like the WAM's heap without a collector. In `giso` that is
about the parse's live output, near the 844 MB the failure-driven parse holds
in total, against 6.47 GB now on `g512000`.

One invariant makes it work. **Neither a kept copy nor a global variable ever
refers into a stack frame.** Kept copies and global variables refer only to
global variables, other kept copies, frame 0, and ground clause terms. So:

- binding a global variable is itself an escape, and goes through the same
  copy;
- a kept copy never has to be walked again, because everything it reaches is
  already permanent;
- recovering a stack frame never has to ask who holds it.

## Where the global variables live

A variable is a `(ctx, var_num)` pair resolved by `get_frame()` and
`get_slot()`, and both are hot. The store has to fit that model without a
test in either. It also has to grow without moving: pointers into slots are
held everywhere (`deref()` returns them), so storage that moves means a
use-after-free wherever one is held across a growth.

**Reserved chunk frames.** Frame indices 1 to R become the store, and the
stack starts at R+1:

- chunk k is frame k, whose run is its own malloc'd block of 1024 << (k-1)
  slots, allocated on first use. Its `initial_slots` and `actual_slots` are
  the chunk size, so `get_slot()` works unchanged;
- R = 20 gives about a billion global variables, and the chunk frames sit in
  frame page 0, which exists already;
- `q->st.g_used`, in `run_state`, counts what is allocated. Global variable n
  lives in chunk `floor(log2(n/1024 + 1)) + 1`, at the offset left over.

Index order does the rest. Frame 0 (the query's own frame) is older than the
store, and the store is older than every stack frame:

- `unify_internal()` binds the younger variable to the older, so a stack
  variable is bound to a global one and never the reverse;
- `needs_trail()` trails every global binding while a choicepoint exists. That
  is more than needed for variables allocated since the newest choicepoint,
  and harmless;
- `compare/3` orders variables by `(ctx, var_num)`, which stays a total order.

What reserving indices touches:

- `execute()` and the two subquery set-ups start `fp` at R+1 instead of 1;
- `statistics(frames)`, `max_frames` and `hw_frames` report `fp - R`, so
  `test0101` and its kind keep their numbers;
- unused chunk frames keep `slots`/`ovf` at the first page's start, as all
  unused frames must;
- `layout_frame0()` only rewrites pointers into the first page, so the chunks,
  being malloc'd, are left alone.

Two things in the code assume few slots per frame, and a chunk breaks both:

- **`get_ordered_slot_num()` is `ctx * 100 + var_num`.** It already collides
  for any frame over 100 slots, and a chunk has thousands. It is the key
  `copy_term`'s renaming (`accum_slot()` in `src/heap.c`) maps each variable
  by, so a collision merges two variables. That is a live bug on `main`, and
  a fix of its own there:

  ```prolog
  t :- length(L, 150), p(L).
  p(L) :- Y = _, copy_term(L-Y, L2-Y2), term_variables(L2-Y2, Vs), length(Vs, N), write(N), nl.
  ```

  This prints 150 on `main` and 151 under SWI: `Y`'s copy is one of the
  list's. Make the key a 64-bit `(ctx << 32) | var_num`.
- **`slot_index()`, which names variables when printing, finds a slot by
  walking the slot pages.** A chunk slot is on none of them, so every global
  variable would print with the same name. Name them `_G<n>` instead - still a
  valid variable, which matters because goal expansion prints its result and
  parses it back.

## Copying on escape

`globalize(q, v, v_ctx)` returns the cell to store in place of `v`:

1. **Clone `v` onto the heap with `clone_term_to_heap()`.** It already
   dereferences bound variables, turns unbound ones into refs carrying their
   frame, shares reference-counted cells, and handles cycles. Two additions:
   - stop at a **kept copy**, a compound whose functor cell carries a new
     `FLAG_INTERNED_KEPT` (bit 6 is free), and refer to it instead of copying;
   - refer to a ground term that is not on the heap (a clause term) instead of
     copying it, as the pins already do.
2. **Walk the clone's cells** (they are contiguous). For each ref, dereference
   it. If that gives an unbound variable in a stack frame:
   - allocate a global slot;
   - move the variable's contents there, attributes included;
   - bind the frame slot to a ref to the global slot, trailing it as
     `needs_trail()` says;
   - point the clone's ref at the global slot.
   A second ref to the same variable dereferences to the global slot already,
   so it needs no map.
3. **Flag every compound functor cell in the clone as kept.** Raise the heap
   floor to the new `hp`.

In `set_var()`, where `pin_v` or `pin_cur` would fire, and the value is not a
ground clause term: `v = globalize(...)`, then bind as usual. In the var-var
case, move the younger attributed variable to the store and bind to that.
`pin_query` and the head rule stay as they are, vetoes of a tail call.

The stores from fix 1 become the same operation without the copy step.
`do_put_atts()` and `bb_b_put` already hold a malloc'd clone, so they run
step 2 over it and pin nothing.

`set_var()` must globalize *before* it takes `slot *e`, since the move writes
other slots. The store only appends, so `e` itself cannot move.

## The heap floor

A kept copy sits above the heap mark of every frame that was live when it was
made, and recovering any of them winds `hp` back past it. So `run_state` gains
a floor, `hp_floor_num`/`hp_floor`:

- `resume_frame()` and `reuse_frame()` wind `hp` back to the higher of the
  frame's mark and the floor;
- backtracking restores the floor with the rest of `run_state`, so a copy
  made after a choicepoint goes on backtracking, as its bindings do.

The heap is then not reclaimed on return below the last escape. Today's pins
keep that heap as well, and the frames with it.

With `g_used`, that is 12 more bytes of `run_state`, which every choicepoint
copies. `docs/deferred-choicepoint.md` measured an extra whole push at +0.5
to +0.9% on chess, so expect around 0.1%.

## Backtracking

`q->st = ch->st` restores `g_used` and the floor. The trail restores every
global variable bound, and every frame slot bound by a move. Global slots
past the restored `g_used` are dead, and are zeroed when handed out again.
The heap is trimmed back to the restored `hp` as today.

## What stays pinned

- **Attributed variables.** A move is a binding, and `'$undo_trail'/2` takes
  back an attributed variable's bindings while its hooks run: it would leave
  the frame's variable and the global one as two unbound variables where
  there is one. So an escape that meets an unbound attributed variable leaves
  it in its frame and pins that frame, copying the rest of the term as usual,
  unless no residue mark is open and its attributes refer to nothing of its
  frame or younger ones but itself. Then it moves (`move_attributed()`): its
  attributes go in a malloc'd copy, since `copy_term` can leave them on the
  frame's heap, the copy's references to the variable name the global slot,
  the variables of older frames it names escape as any others do (left by
  index, a tail call reusing such a frame changed what the attribute named),
  and the global slot is trailed with no attributes, as `put_atts/2` trails
  one, so the toplevel's residue scan still finds it and no hook takes it for
  a binding. Under a choicepoint, which a clause's is while its head is
  matched, the frame's slot is trailed too, with its attributes and
  `TRAIL_MOVE_BIT` set in the entry's `attrs`: backtracking puts the variable
  back as it was, and `'$undo_trail'/2` passes the entry over. A
  `p(X) :- freeze(Y, true), X = f(Y)` loop, or `bb_get/2` of a value with
  attributes through its wrapper, kept two frames a call (2.5 GB at 1M) and
  now keeps none; `frozen/2` and `copy_term/3`, through `term_attvars_/3`'s
  head, kept three or four (4 GB at 1M) and now keep none. A tail-call copy that meets one
  of the current frame's that cannot move gives up the tail call. The var-var
  case moves the younger attributed variable by the same rule, else pins its
  frame.
  Plain variables move whatever else is attributed: since #1189 the hooks
  undo no other binding. Until 2026-12-02 any attribute set `q->attrs_used`
  and pinned everything for the rest of the query (7 frames became 100,015
  after one `dif/2`); an attributed variable's binding is now trailed by
  `set_var()` itself, the only thing the hooks read back, and frames are
  dropped except while a hook is open (`q->hook_tp`).
  The variable a hook runs for does move: `'$undo_trail'/2` unbinds a
  frame's one in a fresh global slot, binding its own slot to that, and
  `'$redo_trail'/1` binds the global one, moving or copying out what that
  binding names in frames first (`bind_global()`): put back as it was, it
  named the frame by index, and two attributed variables unified and
  returned read whatever took the frame next. The goals the hooks return, copied
  out holding it, then pin nothing: a `dif(X, a), X = b` loop kept a frame a
  turn (1,000,018 at N=1,000,000, 1.9 GB), and now keeps 8 (430 MB). The
  attribute itself still names the frame slot, so the global slot goes with
  the goals. Moving every variable as it takes its first attribute instead
  was tried: its own attribute then keeps the global slot as long as the
  undo item holding that attribute, the query, and a `when/2` loop grew
  from 473 MB to 720 MB.
  A value `get_atts/2` (or `put_atts(V, -foo(X))`) gives out of the
  attribute block goes with its variable's context, not the empty slot's
  leftover one, usually 0 and so taken for permanent: an escape shared the
  block's term as it was, and once the frame went, the variables it names
  by index read the next call's slots. A cut moving the frame down copies
  such a value out of its slots too (`names_by_index()`), as the move
  leaves it naming the frame's old place.
- **Residue scans.** `'$list_attributed'/2` reads trail entries by frame
  index, so `add_trail()` keeps pinning while `q->residue_used` is set.
- **Tabling's own pin** in `src/bif_tabling.c`.
- **The tail-call vetoes** (`q->no_tco`). A later step could move the unsafe
  variable, or copy the skeleton argument, instead of refusing - the WAM's
  `put_unsafe_value` and `put_structure`. That is left until the rest is
  measured.

## Risks

- **A missed escape route gives silent wrong answers.** Keep fix 1's
  stale-reference detector as a debug switch: at every recovery and reuse,
  scan live slots, the terms they point to, and attribute lists for refs into
  the frame being freed. Add the store and kept copies to that scan. Run the
  suite, misc and the probes under it.
- **Variable identity changes on a move.** Anything holding `(ctx, var_num)`
  across a unification reaches the global variable through the ref left
  behind, so `==` and dereferencing agree. Printed names of moved variables
  change (`_G<n>`), and a dozen expected files that hardcode variable names
  will need regenerating, as the report already warns.
- **Copying cost.** Each escape copies its term once, and the kept flag stops
  it being copied again. Chess makes `pin_v`/`pin_cur` bindings too, and may
  slow down. Accept at up to +2% of chess instructions; otherwise look at
  where it copies.
- **Heap growth in escape-heavy deterministic code** until backtracking. It
  is bounded by what escapes, which is less than today's pinned frames plus
  their heap.

## Plan

1. **Reserve the chunk frames.** Allocate `g_used` and the chunks, move `fp`
   to R+1, adjust the statistics, name global variables `_G<n>`, and widen
   `get_ordered_slot_num()`. Nothing uses the store yet, so the suite must
   pass unchanged.
2. **The heap floor**, in `run_state`, `resume_frame()` and `reuse_frame()`.
   Still a no-op until something sets it.
3. **`globalize()`** and its use in `set_var()`. Attributes fall back to pins.
4. **The stores** run step 2 of the copy instead of pinning.
5. **Check** with the detector on; the suite, misc, `store_pins` and
   `tco_accumulator`; Logtalk's `examples/threads`.
6. **Measure** the `giso` parse on `g64000`, chess instructions and the
   accumulator loops, against `store-pins`.
7. **Only then** consider moving unsafe variables at a tail call instead of
   vetoing it.

## Alternatives considered

- **Frame 0 as the store.** It is the oldest and never recovered, but it grows
  through `create_vars()` into an overflow run at the top of the slot stack.
  That breaks the stack order recovery relies on. `layout_frame0()` can move
  it, but only before anything points into the page.
- **One store that grows by `realloc()`.** It moves, and slot pointers are
  held across unification: `deref()` returns them, and builtins keep them.
- **True heap variables**, with storage in a heap cell as in the WAM. Every
  ref would need a pointer form, and a trail entry would have to name a cell.
  That touches `deref()`, `get_slot()`, `undo_me()`, printing and
  `compare/3`, against the few places the chunk frames touch.
- **Moving variables into the older frame itself.** Growing a frame other than
  the top one puts its overflow run above younger frames' slots. `trim_frame()`
  then frees the wrong run.
- **A collector.** Section 9 of the report says no, and this gets most of
  what a collector would, with no pauses and no renumbering.
