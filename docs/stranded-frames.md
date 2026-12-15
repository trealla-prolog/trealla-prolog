# Frames stranded by a choice that a cut removes

Written 2026-12-15 from to-do item 52 ("a condition's leftover choice strands a frame"), measured on `68415b56`
(v4.1.14). Nothing here is fixed yet. The short version:

- When a call returns and leaves a choicepoint, its frame cannot be freed. A cut that later removes the choice
  (`!`, the cut that `->` and `once/1` make, `ignore/1`) drops only the choice, not the frame. If the clause then
  calls something that loops without returning, the dead frame stays under the loop for good: 2 to 4 frames an
  iteration.
- **Both paths leak equally**: the compiled clause body (`src/compile.c`) and the run-time builders that `call/1`,
  `once/1` and a variable goal go through (`bif_iso_if_then_2()`, `bif_iso_once_1()` and friends in
  `src/bif_control.c`).
- The engine already frees such a frame early in one case, a call written directly before `!`. That shortcut is a
  flag stored on the goal cell, and the flag goes wherever the goal goes. **A goal taken out of a clause with
  `clause/2` or `retract/1`, where it was followed by `!`, loses all but its first solution when called.** That is
  a correctness bug, separate from the leak. The flag came in with `a52df7ab` (first released in v3.1.9); how far
  back the symptom goes hasn't been checked.

## How the frame gets stranded

`resume_frame()` (`src/query.c`) frees a returning callee's frame only when no choicepoint was made inside the call
(`resume_any_choices()`). `append(_, [x|_], [a,x,b,x])` returns with a choice, so its frame stays. The cut that
follows removes the choice, but cuts never touch frames, so the frame stays above the clause's own frame. The next
call then can't reuse a frame, because `commit_frame()` only considers tail-call reuse when
`q->st.fp == q->st.cur_ctx + 1`, which the dead frame breaks. So the call gets a new frame on top. Frames are
freed only when something returns (`resume_frame()`, `drop_frames()`), and a loop that never returns never gets
there.

The shortcut for `Goal, !`: `mark_next_cut()` (`src/parser.c`) sets `FLAG_INTERNED_NEXT_CUT` on a goal whose
successor in a conjunction is `!`. When that goal returns, `resume_frame()` drops the callee's choices at once
(stopping at barriers and at the clause's own alternatives), so the frame is freed as if the call had been
deterministic. The same flag lets `commit_frame()` treat a fact as the last match (no choice pushed for later
clauses). Nothing marks the last goal of an if-then condition or of `once/1`, so they don't get the shortcut.

## Measurements

`statistics(max_frames, F)` after a loop of N iterations, each case in its own process. `ch` is
`append(_, [x|_], [a,x,b,x])` in a wrapper predicate (it leaves a choice), `dt` is `memberchk(x, [a,x,b,x])`
(deterministic), and `h(N)` is `N1 is N-1, loop(N1)`. Flat means the count doesn't depend on N.

Compiled clause bodies (consulted clauses; small predicates without an index all go through `compile_clause()`):

| Clause body | N=1000 | N=100000 |
|---|---|---|
| `ch, !, h(N)` | 5 | 5 |
| `( dt -> h(N) ; true )` | 4 | 4 |
| `( ch -> h(N) ; true )` | 4,003 | 400,003 |
| `( append(...) -> h(N) )` | 3,003 | 300,003 |
| `( ch -> true ; true ), h(N)` | 4,003 | 400,003 |
| `( ch -> N1 is N-1, loop(N1) ; true )` | 4,003 | 400,003 |
| `once(ch), h(N)` | 4,003 | 400,003 |
| `( f(a) -> h(N) ; true )`, with `f(a). f(a).` | 2,003 | 200,003 |
| `ch, dt, !, h(N)` | 3,005 | 300,005 |
| `( ch, dt -> h(N) ; true )` | 3,005 | 300,011 |
| `ignore(ch), h(N)` | 4,003 | 400,003 |
| `\+ \+ ch, h(N)` | 6 | 6 |

Run-time (the construct built in a variable and run by `call/1` or `once/1`):

| Clause body | N=1000 | N=100000 |
|---|---|---|
| `G = (dt -> true ; true), call(G), h(N)` | 4 | 4 |
| `G = (ch -> true ; true), call(G), h(N)` | 4,003 | 400,003 |
| `G = dt, once(G), h(N)` | 4 | 4 |
| `G = ch, once(G), h(N)` | 4,003 | 400,003 |
| `G = (dt, !), call(G), h(N)` | 4 | 4 |
| `G = (ch, !), call(G), h(N)` | 4,003 | 400,003 |

What the tables add to the to-do note:

- The to-do note said looping straight from the then-branch stays flat. It doesn't: in
  `( ch -> N1 is N-1, loop(N1) ; true )` the recursive call still lands above the dead frame. Finishing the
  construct before the loop doesn't help either.
- The shortcut covers only the goal right before the `!`. In `ch, dt, !` the frame of `ch` is stranded, in a
  plain conjunction as much as in a condition.
- `Goal, !` inside a goal run by `call/1` leaks, while the same text in a clause body doesn't: `mark_next_cut()`
  runs only when a clause is added (`check_first_cut()`), never on `call/1`'s copy.
- `\+` is fine because it undoes its goal by failing, and failure takes the frames back.
- Not shown: `G = (C -> h(N) ; true), call(G)` grows whatever C is, because the loop then runs inside `call/1`
  and nests its barrier choice each time. That's how `call/1` works, not this bug.

## The `clause/2` bug

`clause/2` doesn't copy a stored body: the caller's variable shares the clause's cells, flag included, and
`findall/3`, `call/1` and `assertz/1` all copy the flag along with the cell. Called later, the goal behaves as if
a cut followed it:

```prolog
:- dynamic(p/0).
q(1). q(2). q(3).
p :- q(_), !, true.

?- clause(p, (G, _)), findall(G, G, L).
% Trealla: L = [q(1)]      SWI: L = [q(1),q(2),q(3)]
```

The same happens with `G *-> true ; true` instead of `G`, after `copy_term/2`, after `retract((p :- G, _))`, after
asserting G into a new clause, and with rule callees (`r(1) :- true. ...`) as well as facts. For facts the
alternatives are lost at the head match (`commit_frame()`'s `is_fact` rule), for rules on return (`resume_frame()`).
Without the `!` in `p`, all three solutions come back. Meta-interpreters and anything else that calls goals out of
stored clauses can be hit by this.

So marking more goals the same way (the to-do note's plan) would spread this bug to conditions: today
`clause(w, (C -> _ ; _)), findall(C, C, L)` gets all solutions, and with a marked condition it wouldn't.

## Fix options

**A. Mark more goals with the flag** (the to-do note's plan): mark the last goal of an `->` condition (not `*->`
or `if/3`, which don't end in `!`) and `once/1`'s goal, in `mark_next_cut()`. Small, but it spreads the
`clause/2` bug, misses the run-time builders and any goal before the last, and needs the determinism checks of the
clause-selection work because of the `is_fact` rule. Not recommended as is.

**B. Test the instruction stream instead of a stored flag.** Every path ends a goal that is followed by a hard cut
with a `!` cell (`g_cut_s`, `bif_iso_cut_0`) right after it: compiled `->` and `once/1` (`compile_goal()`,
`compile_term()`), the run-time builders (`bif_iso_once_1()`, `bif_iso_if_then_2()` and the if-then-else
builders), and `Goal, !` in a clause body (with `,` cells between in the uncompiled form). `*->` and `if/3` end
their condition with `$cut` (a different atom) or no cut at all, so they stay out. So `resume_frame()` and `commit_frame()` could ask whether the cell
after `f->instr` (or `q->st.instr`), skipping conjunction cells, is `!`, instead of reading a flag. That:

- fixes the `clause/2` bug, as the goal's successor is wherever it is now, not where the goal was stored;
- covers conditions, `once/1` and `call/1`'s `Goal, !` on both paths, with no marking pass;
- drops `mark_next_cut()`.

The premise to check first, everywhere a goal can run: the next cell is the goal's real continuation. That holds in
compiled bodies (conjunctions are flattened, branches end in `$jump`), in run-time builders, and in an uncompiled
body's top conjunction chain. Interpreted `;` copies each branch with `prepare_call()`, so a branch never runs
straight into the next branch's cells, but every producer of a call instruction needs the same check before
relying on it. The cost is a few cell reads per return in place of one flag test; in `commit_frame()`, test
`cl->is_fact` first so only facts pay it. Like A, it only reaches the last goal before the cut.

**C. Free the frames at the cut.** After a cut has dropped its choices, if frames remain above the current one
(`q->st.fp > q->st.cur_ctx + 1`) and the newest remaining choicepoint was made below them, every one of those
frames has returned and nothing can resume into them. Free them the way `drop_frames()` already does on return:
refuse if any has `no_recov` set (`pin_frame()` sets it when something older refers into its slots), require their
slots to lie together on top, unshare the slots, drop their trail entries, wind the heap back. This covers every
goal before the cut (`ch, dt, !`), `ignore/1`, conditions and `once/1` on both paths, with no flag at all. It costs
one comparison per cut in the usual case where nothing is above. The open question is whether `drop_frames()`'s
safety rules carry over unchanged to a frame that hasn't returned yet (the current one stays; only those above go).
This is not item 51: there the stranded frame is below the current one, and frames below can't go without
renumbering what refers into them by index.

B and C combine: B for the `is_fact` speed rule and the `clause/2` fix, C for the frames. C alone would also allow
removing the flag, but then `commit_frame()` would push a choice for each fact matched before a cut, which needs
measuring (giso, the chess benchmark).

Whatever lands: the determinism checks in the clause-selection notes (Logtalk grammars, probe retries), the
TCO/trail probes (`max_trails`, freeze/dif tail calls), `make test` and `make misc`, the tables above as a test
with N large enough to show growth, and the `clause/2` example as a regression test.

## Probe

```prolog
ch :- append(_, [x|_], [a,x,b,x]).
dt :- memberchk(x, [a,x,b,x]).

ca(0) :- !.
ca(N) :- ( ch -> cah(N) ; true ).
cah(N) :- N1 is N-1, ca(N1).

ra(0) :- !.
ra(N) :- G = ( ch -> true ; true ), call(G), rah(N).
rah(N) :- N1 is N-1, ra(N1).

run(P, N) :-
	G =.. [P, N], G,
	statistics(max_frames, F), statistics(max_choices, C),
	format("~w ~w: max_frames ~w max_choices ~w~n", [P, N, F, C]).
```

`tpl -q probe.pl -g 'run(ca,100000),halt'`, one case per process (`max_frames` is a high-water mark for the whole
query). Swap `ch` for `dt` for the flat control.
