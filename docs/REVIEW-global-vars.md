# Review: copying escaping terms out of frames (fix 2 and step 7)

This reviews branch `global-vars` at `91696750`, against main at v3.12.6, on 2026-09-27. The branch holds fix 1
(`store-pins`), fix 2 (the global store and global heap, and `drop_frames()`) and step 7 (tail-call copies). How they
work is in `docs/DESIGN-global-vars.md`; why they were needed is in section 10 of `docs/tco-then-branch-report.md`.

## Verdict

**The approach is right, but the branch isn't ready to merge.** Copying a term out of its frame when it escapes into an
older variable is the WAM's split between local and global storage, which every mature Prolog uses. It pays off on the
workload it was built for. But it can crash where main doesn't, and its correctness rests on tests that have already
missed things.

## What it bought

| | main | `global-vars` |
|---|---|---|
| `giso` parse: peak frames | 2.0M | 4,413 |
| `giso` parse: memory | 588 MB | 145 MB |
| `giso` parse: time | not measured (0.92 s on `store-pins`) | 0.74 s |
| chess: peak frames | 2.47M | 1.22M |
| chess: memory | 871 MB | 750 MB |
| chess: instructions | 95.07G | 96.55G (+1.6%) |
| chess: wall time | ~3.9 s | ~3.9 s |

Main's `giso` figures and chess frames come from the design doc's table; the rest were measured on v3.12.6.

The work also flushed out seven bugs, now fixed on main whatever happens to the branch:

- goal-expansion renamed-variable numbering (v3.12.1);
- `copy_term` merging variables once a frame had over 100 slots (v3.12.2);
- `write_term`'s `variable_names` not naming a bound `_` (v3.12.3);
- `read_term` rebinding a term that was only a variable (v3.12.4);
- backtracking restoring slot counts for frames it discards, recovery winding the heap across pages without trimming,
  and tail calls leaving counted values behind (all v3.12.6).

## Problems

1. **It can crash where main doesn't.** `escape_cells()` recurses in C once per level of a non-list term; only list
   spines are walked in a loop. A term 100,000 levels deep that escapes in one go overflows the C stack (exit 139;
   ASan reports a stack overflow in `escape_cells()`). Main handles the same case at 1,000,000 levels. See the first
   probe below.
2. **Correctness rests on tests.** A missed escape route gives wrong answers silently, not a crash. Plan step 5 was to
   run a stale-reference detector over the suite. As far as the record shows, that was never done for fix 2. Of the
   four bugs found since fix 2 was committed, Logtalk found two (`mcp_server` and `term_io`) and the suite one (putting
   shared terms straight into copies). A probe written for step 7 found the fourth: step 7's first version lost list
   elements, which nothing in the suite would have noticed. Each came from a rule the engine keeps without saying so.
3. **Attributes switch the benefit off for the rest of a query.** One `dif/2`, `freeze/2` or clpz call sets
   `attrs_used` until the query ends, turning off escapes, dropped frames and step 7. The accumulator loop in the
   second probe goes from 7 frames to 100,015 after a single `dif/2`. `library(json)` and `library(abnf)` call `dif/2`
   internally, so a program that parses JSON loses it too. `residue_used` does the same. This also means two memory
   models, pinning and copying, both have to stay correct, and the pinning path now runs less often, so it is tested
   less.
   *Narrowed on 2026-12-02:* only an attributed variable stays put, pinning its own frame (see the design's "What
   stays pinned"); the probe's loop runs in 8 frames after a `dif/2`, `freeze/2` or clpz constraint. `residue_used`
   still switches it off during `call_residue_vars/2`. The JSON parser gains nothing, being held by its own
   choicepoints rather than by attributes.
4. **It moves the leak rather than removing it.** Copies are freed only by backtracking. A long deterministic run that
   keeps escaping terms still grows without bound; it grows more slowly than keeping frames did. Fixing that properly
   needs a garbage collector for the global heap. That's more feasible now the global heap is separate, but it's a
   large job.
5. **It adds a lot of machinery.** About 700 lines in the engine's core. Six new mechanisms: global slots in frames 1 to
   20, the `KEPT_CTX` marker on copies, the global heap, the escape memo, dropped frames, and the tail-veto counter.
   Two fallbacks give up the benefit quietly without being wrong: `drop_frames()` needs its slots contiguous on the
   current page, and step 7 waits for four vetoed tail calls in a row. A choicepoint grows from 192 to 208 bytes; a
   frame stays at 72.
6. **Output changes.** A variable that moved prints as `_G<n>`, which users can see.
7. **It hasn't run on the other platforms.** The branch has never been pushed, so CI has never built it for WASM,
   Windows or a 32-bit target. `var_key()` has a 32-bit path nothing has run.
8. **Step 7 is the weakest part.** It helps only loops that pass an accumulator or difference list at least five deep,
   in code with no attributes; chess and `giso` gain nothing from it. It is cheap, and correct as far as the tests
   show, but optional.

## Other options

- **Stop at fix 1** (`store-pins`). Low risk, little gain: `giso`'s parse goes from 588 MB to 530 MB.
- **A garbage collector, or copying terms everywhere as the WAM does.** The complete answer, and many times the work.
- **Fix 2 as built.** The largest gain for the code involved, and a step towards the WAM model rather than away from it.

## Before merging

1. Make `escape_cells()` walk terms with an explicit stack instead of recursing. Required.
2. Build the stale-reference detector as a debug-only switch: at every recovery, drop and reuse, scan the global store,
   the global heap, older frames and attribute lists for references into the frames being freed. Run the suite, a
   full Logtalk run and Eyelet under it.
3. Push the branch so CI builds it on every platform.
4. Decide about attribute code: accept the fallback and document it, or plan how copies can work while attribute hooks
   are running.

Step 7 can go in with fix 2 or stay out; it doesn't change the decision. A garbage collector for the global heap is the
long-term follow-up.

## Probes

**A deep term escaping in one go.** `tpl deep.pl -g 't4(100000),halt'` exits 139 on `global-vars`; main prints
`copied(1000000)` for `t4(1000000)`.

```prolog
nest(0, T, T) :- !.
nest(N, A, T) :- N1 is N-1, nest(N1, f(A), T).
cp(N, C) :- nest(N, a, T), copy_term(T, C).
t4(N) :- cp(N, C), C = f(_), write(copied(N)), nl.
```

**One `dif/2` turns the machinery off.** On `global-vars`, `t0` prints `100000-7` and `t1` prints `100000-100015`.

```prolog
:- use_module(library(dif)).
acc(0, A, A) :- !.
acc(N, A, R) :- N1 is N-1, acc(N1, [N|A], R).
t0 :- acc(100000, [], R), length(R, L), statistics(max_frames, F), write(L-F), nl.
t1 :- dif(X, a), X = b, acc(100000, [], R), length(R, L), statistics(max_frames, F), write(L-F), nl.
```
