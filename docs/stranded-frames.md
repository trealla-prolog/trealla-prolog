# Frames stranded by a choice that a cut removes

Written 2026-12-15 from to-do 52 ("a condition's leftover choice strands a frame") and revised the same day after
two reviews. Measured on `68415b56` (v4.1.15); the three correctness bugs are fixed since, asserted clauses get the
marks consulted ones do, and the cut frees the stranded frames (option C, as built below). The short version:

- When a call returns and leaves a choicepoint, its frame cannot be freed. A cut that later removes the choice (`!`,
  the cut that `->`, `once/1` and `ignore/1` make) drops the choice but never the frame. On the way forward the
  frame goes only when the clause that made the call, or a later call in it to a user predicate, returns without
  leaving a choice. If nothing like that runs between the cut and a call that loops without returning, the dead
  frames stay under the loop for good: every frame the call held, 2 to 4 an iteration in the shapes measured here,
  more for a deeper callee. Since, the cut frees them.
- Compiled clause bodies (`src/compile.c`), the run-time builders that a goal held in a variable goes through
  (`bif_iso_if_then_2()`, `bif_iso_once_1()` and friends in `src/bif_control.c`) and clauses added with `assertz/1`
  all leak the same way.
- The engine already frees such a frame early in one case, a call written directly before `!`, but the case is
  narrower than it looks: consulted clauses only (asserted ones too, since), a goal written in place (not through
  `call/N`, `catch/3`, `M:G` or a variable), and only choices made after the innermost call of the callee's chain of
  last calls began.
- Three correctness bugs turned up alongside, unrelated to memory. **A goal taken out of a consulted clause with
  `clause/2`, where it was followed by `!`, lost alternatives when called. A `call/N` term taken from the end of a
  clause, a fact or a term read from text, then asserted, made the new clause return early, skipping the goals after
  it. And `freeze(X, X == b), f(X), !` with `f(a). f(b).` failed, because the engine committed to `f(a)` before the
  `freeze/2` goal had run. All three are now fixed.** The first two came from flags stored on clause cells, the
  third from the head-match rule that the shortcut feeds.

## How the frame gets stranded

`resume_frame()` (`src/query.c`) frees a returning frame only when the newest choicepoint is older than that frame
(`resume_any_choices()`) and the frame isn't marked `no_recov`. It then frees it, with any frames above it or called
past it, through `drop_frames()`, or through `trim_frame()` when it alone is on top. `append(_, [x|_], [a,x,b,x])`
returns with a choice, so its frame stays. The cut that follows removes the choice, but cuts never touched frames
(until C was built), so the frame stays above the clause's own frame. The next call then can't reuse a frame,
because `commit_frame()` only considers tail-call reuse when `q->st.fp == q->st.cur_ctx + 1`, which the dead frame
breaks. So the call gets a new frame on top.

On the way forward, frames are freed only when something returns (backtracking discards them too, as
`retry_choice()` restores `fp`). `drop_frames()` runs only from `resume_frame()`, when the returning frame left no
newer choice, and it frees every frame above the one being returned to, but none below the newest choicepoint's
saved `fp`; stranded frames below the returning one are included. So once the cut has removed the choice, the strand
goes when a later call in the same clause to a user predicate returns without leaving a choice, or when the clause
itself does: `( ch -> true ; true ), dt, h(N)` stays flat. A call that returns into some other frame doesn't help:
`( ch -> true ; true ), wd(N)` with `wd(N) :- dt, h(N).` leaks, as `dt` returns into `wd`'s frame. Neither does a
deterministic call before the cut (`ch, dt, !`), because the choice is still there when it returns, nor a C builtin
such as `is/2`, which takes no frame. What leaks is a strand followed, up to the call that loops, by nothing that
returns into the stranding clause without leaving a choice.

## The `Goal, !` shortcut, and how narrow it is

The flag this section describes is gone (see Combining, under Fix options); the section stays as the record of what
it did.

`mark_next_cut()` (`src/parser.c`) sets `FLAG_INTERNED_NEXT_CUT` on a goal whose successor in a conjunction is `!`,
looking into the arms of `;`, `->`, `*->` and `if/3` but not into `call/1` or `once/1`. It ran only from
`check_first_cut()`, which only `process_term()` called: consulted files, `load_text/2`, includes, so `assertz/1`
and `asserta/1` never marked. It runs now from `assert_begin()`, as `mark_clause_cuts()`, for every clause entering
the database. Nothing marks the copy that `call/1` makes of a goal held in a variable.

When a marked goal returns, `resume_frame()` drops the choices made since the returning frame was pushed, stopping
at a barrier or at the first older choice, and `drop_frames()` can then free the frame as if the call had been
deterministic. The returning frame is the innermost frame of the callee's chain of last calls, though:
`push_frame()` lets a last call return straight to the caller, and gives the inner frame a fresh `chgen`. So a
choice made before that innermost call began survives until the real `!`, and frames with it:

- a choice left by an earlier goal of a callee whose body ends in a call to a user predicate
  (`ch2 :- p2(_), q2(_).`). A trailing `true` doesn't change that, as `skip_landings()` passes it. A body that ends
  in any other builtin returns the callee's own frame, and the choices its earlier goals left are dropped
  (`ch2b :- p2(_), q2(_), X = 1, X == 1.` is flat);
- a clause alternative of a predicate further down the chain (`cd :- dd.` with `dd :- ee.` and `dd :- true.`):
  `drop_frames()` frees down to it, but the frames below it stay. A clause alternative of the callee itself is
  harmless;
- a choice held under a barrier the callee made itself (`call/N`, `catch/3`, `*->`, `setup_call_cleanup/3`). The
  drop has to stop at every barrier, as only `cut()` runs a cleanup (a `$register_cleanup` choice sits under
  `setup_call_cleanup/3`'s barrier).

Neither path keeps the goal right before the `!` when it is `call/1`, `call/N`, `catch/3` or `M:G`. Compiled,
`compile_goal()` inlines those: the marked outer cell is consumed, and the inner goal is followed by
`$drop_barrier`, `$block_catcher` or `$module`, not `!`. Uncompiled, the marked cell is the builtin's own, which
takes no frame, and the goal it runs is an unmarked copy.

The flag has a second reader: `commit_frame()` treats a fact matched by a marked goal as the last match, and drops
the choice for later clauses at the match. The same test covers `is_first_cut`, a clause whose body starts with `!`.
`is_fact` is set only by the parser too, so the rule covers consulted facts only. It committed before an attribute
hook woken by the head unification had run: the third bug below, now fixed.

The flag and both readers came in with `82ffb2cd`, `dcd677da` and `68bf4822` (first released in v3.1.8); `a52df7ab`
(v3.1.9) extended the marking into the arms of `;`, `->`, `*->` and `if/3`.

## Measurements

`statistics(max_frames, F)` after a loop of N iterations, one process per case. Each row is the body of the second
clause of `loop(0) :- !. loop(N) :- Body.`, with `h(N) :- N1 is N-1, loop(N1).`, run by the harness in the Probe
section. `ch` is `append(_, [x|_], [a,x,b,x])` in a wrapper predicate (it leaves a choice), `dt` is
`memberchk(x, [a,x,b,x])` in one (deterministic). The helper predicates are listed under the Probe. Constants shift
by one or two with the harness; only growth with N matters.

Conditions, `once/1` and `ignore/1` in a compiled body:

| Clause body | N=1000 | N=100000 |
|---|---|---|
| `( dt -> h(N) ; true )` | 4 | 4 |
| `( ch -> h(N) ; true )` | 4,003 | 400,003 |
| `( append(_, [x\|_], [a,x,b,x]) -> h(N) )` | 3,003 | 300,003 |
| `( ch -> true ; true ), h(N)` | 4,003 | 400,003 |
| `( ch -> N1 is N-1, loop(N1) ; true )` | 4,003 | 400,003 |
| `( ch -> true ; true ), dt, h(N)` | 7 | 7 |
| `( ch -> true ; true ), wd(N)` | 4,004 | 400,004 |
| `( w1 -> h(N) ; true )` (a chain of three callees around `ch`) | 7,003 | 700,003 |
| `( f(a) -> h(N) ; true )`, with `f(a). f(a).` | 2,003 | 200,003 |
| `once(ch), h(N)` | 4,003 | 400,003 |
| `ignore(ch), h(N)` | 4,003 | 400,003 |
| `\+ \+ ch, h(N)` | 6 | 6 |

`Goal, !` in a compiled body, where the shortcut applies and where it doesn't:

| Clause body | N=1000 | N=100000 |
|---|---|---|
| `ch, !, h(N)` | 6 | 6 |
| `ch, dt, !, h(N)` | 3,005 | 300,005 |
| `ch, dt, !, dt, h(N)` | 7 | 7 |
| `( ch, dt -> h(N) ; true )` | 3,006 | 300,012 |
| `ch2, !, h(N)` | 2,004 | 200,004 |
| `ch2b, !, h(N)` | 6 | 6 |
| `cd, !, h(N)` | 2,004 | 200,004 |
| `dd, !, h(N)` | 5 | 5 |
| `chc, !, h(N)` | 4,003 | 400,003 |
| `call(ch), !, h(N)` | 4,003 | 400,003 |
| `catch(ch, _, true), !, h(N)` | 4,003 | 400,003 |
| `user:ch, !, h(N)` | 4,003 | 400,003 |

A goal held in a variable, in a compiled body. Every row runs its variable goal through `bif_call_0()`, `call(G)`
included, since compiled `call/1` inlines its argument. In the `call(G)` rows G holds the `->`, `once/1` or `, !`,
which the run-time builders then run; `once(G)` and a bare `G` are compiled around a G holding just `ch` or `dt`.

| Clause body | N=1000 | N=100000 |
|---|---|---|
| `G = (dt -> true ; true), call(G), h(N)` | 4 | 4 |
| `G = (ch -> true ; true), call(G), h(N)` | 4,003 | 400,003 |
| `G = once(dt), call(G), h(N)` | 4 | 4 |
| `G = once(ch), call(G), h(N)` | 4,003 | 400,003 |
| `G = dt, once(G), h(N)` | 4 | 4 |
| `G = ch, once(G), h(N)` | 4,003 | 400,003 |
| `G = (dt, !), call(G), h(N)` | 4 | 4 |
| `G = (ch, !), call(G), h(N)` | 4,003 | 400,003 |
| `G = ch, G, !, h(N)` | 4,003 | 400,003 |
| `G = (dt -> h(N) ; true), call(G)` | 1,003 | 100,003 |
| `G = (ch -> h(N) ; true), call(G)` | 4,003 | 400,003 |

The last two rows grow whatever the condition is, because the loop runs inside `call/1`: a variable goal under
`call/1` costs 1 frame and 2 choices an iteration (2,004 / 200,004 choices in both rows). With `ch`, three of the
four frames an iteration are this bug, and a fix should bring that row down to the `dt` figure.

Clauses added at run time by `assertz((loop(N) :- Body))`, as the asserting clause's last goal:

| Clause body | N=1000 | N=100000 |
|---|---|---|
| `dt, !, h(N)` | 4 | 4 |
| `ch, !, h(N)` | 4,004 | 400,004 |
| `ch, !, h(N)`, the body taken by `clause/2` from a consulted dynamic clause | 6 | 6 |
| `ch, dt, !, h(N)` | 3,005 | 300,005 |
| `( ch -> h(N) ; true )` | 4,004 | 400,004 |
| `( dt -> h(N) ; true )` | 1,004 | 100,004 |

The third row is flat because the copied body still carries the consult-time flag (see the first bug below). The
last row is a separate gap, not this bug: an uncompiled body doesn't tail-call from a then-branch, so a then-branch
loop costs a frame an iteration even with a deterministic condition. A consulted predicate too big to compile (600
clauses, over the 500-clause index threshold for predicates with rules) grows the same way, 1,003 / 100,003, while
`dt, h(N)` asserted the same way is flat. With a goal after the `assertz/1`, the asserted clause loses its tail
calls altogether, and `dt, !, h(N)` gives 1,004 / 100,004 (see the tail-call flag below).

Since, asserted clauses get both marks as they enter the database. At N=100000, `ch, !, h(N)` takes 6, as compiled,
and `dt, !, h(N)` 4 with a goal after the `assertz/1`; the other rows are as above within a frame, as the shortcut
doesn't reach them. The then-branch gap is closed too: `is_last_call()` follows the return cells that end an
interpreted branch, and takes the call as last when they lead to the clause end, so `( dt -> h(N) ; true )` takes 4
asserted and in the 600-clause predicate.

What the tables show:

- The to-do note said looping straight from the then-branch stays flat, as the next return sweeps the dead frame.
  The sweep is real, but in `( ch -> N1 is N-1, loop(N1) ; true )` only `is/2` comes between the cut and the loop,
  so nothing returns to sweep. With a deterministic user-predicate call in between it is flat:
  `( ch -> true ; true ), dt, h(N)` and `ch, dt, !, dt, h(N)` stay at 7. The call has to return into the stranding
  clause: in `wd(N)` it returns into `wd`'s frame, and the strand stays.
- `\+` is fine because it undoes its goal by failing, and failure takes the frames back.
- The shortcut misses a goal before the last (`ch, dt, !`), a callee with a choice from an earlier goal (`ch2`), a
  clause alternative further down the chain (`cd`) or a choice under its own barrier (`chc`), and `call/N`,
  `catch/3` or `M:G` before the `!`. It also misses every goal held in a variable, and missed every asserted clause
  until those were marked too.

## Three correctness bugs found alongside

### The next-cut flag in copied goals

```prolog
:- dynamic(p/0).
q(1). q(2). q(3).
p :- q(_), !, true.

?- clause(p, (G, _)), findall(G, G, L).
% Trealla: L = [q(1)]      SWI, Scryer, GNU: L = [q(1),q(2),q(3)]
```

`clause/2` copies the clause to the heap (`import_term_to_heap()` in `match_clause()`, `src/query.c`), as do
`retract((H :- B))` (`match_rule()`) and `clause/3` by reference (`bif_clause_3()`, `src/bif_database.c`). The copy
is cell for cell (`dup_cells_by_ref()`), so the flag comes with it, and nothing ever clears
`FLAG_INTERNED_NEXT_CUT`. Once out, the flag survives every later copy and store: `findall/3`, `copy_term/2`,
`assertz/1`, global variables, records, `bb_put/2`, thread messages, exception terms. Only a round trip through text
drops it. `clause/2`, `clause/3`, `'$clause'/2` and `retract/1` all hand it out.

Called later, the goal loses the alternatives the early drop described above reaches: a consulted fact's later
clauses at the match, and on return the choices made since the innermost frame of its chain of last calls was
pushed. Choices made before it stay. For `q/1` or `member/2` that is `once/1`; with `rr(X) :- q(X). rr(4).` a
flagged `rr(_)` gives `rr(1)` and `rr(4)` where SWI gives all four. Only goals that run clauses are affected (user
predicates, and library predicates written in Prolog); C builtins such as `between/3`, and control constructs, keep
all their solutions. The stored clause has to be consulted (or loaded with `load_text/2`): one added by `assertz/1`
is never marked, so goals taken out of it keep all their solutions. How far back the symptom goes hasn't been
checked.

Clearing the flag over the body in those three copies (`match_clause()`, `match_rule()`, `bif_clause_3()`) fixes
this symptom by itself, whatever is done about the frames. Marking more goals the same way (option A below) without
that would spread the bug to conditions: today `clause(w, (C -> _ ; _)), findall(C, C, L)` gets all solutions.

Fixed: those three copies clear both flags over the body (`unmark_body()`, `src/heap.c`), and a clause entering the
database has them cleared (`reset_clause_marks()`, `src/compile.c`), so a flagged goal asserted elsewhere drops it.
`tests/sundry/clause_goal_marks.pl` covers this bug and the next.

### The tail-call flag in asserted terms

```prolog
:- dynamic(t2/1).
r(1).
goal(call(r(_))).

?- goal(G), assertz((t2(X) :- G, X = after)), t2(Y).
% Trealla: Y unbound      SWI, Scryer, GNU: Y = after
```

`process_cell()` (`src/module.c`) sets `FLAG_INTERNED_TAIL_CALL` on every cell that isn't a builtin (`call/N`
excepted) and reaches the clause end, so the last argument of a fact carries it as well as a last goal.
`process_clause()` also runs on every term `read_term/2` returns (`do_read_term()`, `src/bif_streams.c`), so a term
read from text carries it too: `term_to_atom(G, 'call(r(_))')` followed by the same `assertz/1` leaves Y unbound. A
text round trip drops the next-cut flag but not this one.

`call/1` and `call/N` copy their own cell's flag onto the goal they build (`src/bif_control.c`), and
`is_last_call()` takes a goal followed by `$drop_barrier` as a last call. An asserted clause keeps the marks of the
term it copies: `assertz_to_db()` runs `process_clause()` again only for text goals. So in the new clause
`call(r(_))` is taken as a tail call and returns past `X = after`. A `call(r(_))` taken by `clause/2` or `retract/1`
from the end of `p :- true, call(r(_)).` does the same. Calling such a goal through `call/1`, `once/1`, `catch/3`,
`findall/3` or as a bare variable goal is fine: `call/N`, `call/1`, `once/1` and `ignore/1` clear the flag on their
top copy, and `findall/3` and `bif_call_0()` keep it but push a barrier in the same frame, which
`commit_any_choices()` won't let a frame reuse pass. Only asserting the goal (`assertz/1`, `asserta/1`) shows the
bug.

The same rule decides whether an asserted clause gets tail calls at all. `lp(N) :- N > 0, N1 is N-1, lp(N1)`
asserted by an `assertz/1` that ends its clause runs `lp(100000)` in 4 frames; with `, true` after the `assertz/1`
it takes 100,003, as the term no longer reaches the asserting clause's end. Asserted from text, it gets 4.

Clearing the flag in the `clause/2` copies is not enough here, since the flagged cell can be plain data, as in
`goal/1`, or a term just read. The fix has to stop marking data, read terms included, or clear the marks on assert
and compute them for the new clause, which `assertz/1` doesn't do today. None of the frame options below touches
this flag.

Fixed: a clause entering the database has its marks cleared and its tail calls marked afresh by `process_cell()`'s
rule (`mark_tail_cells()`, `src/module.c`), so the marks an asserted term brings no longer count, and an asserted
clause gets tail calls wherever the `assertz/1` sits: the `lp/1` loop above runs in a few frames either way. Data
still carries the mark (a fact's last argument, a term read), but it is read only from clause bodies and from the
goal `call/N` builds, which sets its own.

### The head-match commit and attribute hooks

```prolog
f(a). f(b).
p(a) :- !.
p(b).
t1(X) :- freeze(X, X == b), f(X), !.
t2(X) :- dif(X, a), f(X), !.
t3(X) :- freeze(X, X == b), p(X).

?- t1(X).    % Trealla was false   SWI, Scryer: X = b
?- t2(X).    % Trealla was false   SWI, Scryer: X = b
?- t3(X).    % Trealla was false   SWI, Scryer: X = b
```

Binding an attributed variable during head unification sets `q->run_hook`, and the hook goal runs after the match.
`commit_frame()` runs straight after head unification, and its `last_match` test (`is_first_cut`, or a marked goal
matching a consulted fact) drops the predicate's other clauses there, before the hook. When the hook then fails,
nothing is left to try. The tail-call test in the same function already checked `!q->run_hook`; `last_match` didn't.
`t4(X) :- freeze(X, X == b), once(f(X)).` gave `X = b`, as nothing marks `once/1`'s goal, so options A and B, which
feed this rule from more places, would have broken it too. The other `last_match` terms (a clause known unique, no
later clause with a matching key) are safe, as no other clause could match anyway.

Fixed: `last_match` now takes the `is_first_cut` and next-cut terms only while no hook is pending, so `t1` to `t4`
give `X = b`. `tests/sundry/attr_hook_clause_commit.pl` covers them, with `when/2`, `dif/2` and `findall/3` forms.

## Fix options for the frames

**A. Mark more goals with the flag** (the plan in the to-do note): mark the last goal of an `->` condition (not
`*->` or `if/3`, which don't end in `!`) and `once/1`'s goal, in `mark_next_cut()`. In consulted clauses the flag
would ride into the run-time builders' copies too, as `prepare_call()` keeps flags. But it spreads the next-cut bug
unless the `clause/2` copies are fixed first, and the hook bug unless `last_match` is guarded. It misses every goal
that never passes the marking a clause gets as it enters the database: goals built as data. It keeps the early
drop's limits, and covers only the last goal before the cut. Not recommended as is.

**B. Test the instruction stream instead of a stored flag.** A hard cut after a goal is a `!` cell (`g_cut_s`,
`bif_iso_cut_0`), and compiled `->`, `once/1`, `ignore/1` (and `\+` and `forall/2`'s action, which gain nothing) put
one right after their goal, as do the run-time builders and `Goal, !` written in a clause body. `*->` and `if/3` end
their condition with `$cut` or with no cut, so they stay out. So `resume_frame()` and `commit_frame()` could ask
whether the cell after `f->instr` (or `q->st.instr`) is `!`, skipping `,` cells, instead of reading a flag. That
would have fixed the next-cut bug, and reaches `call/1`'s copy of `Goal, !` with no marking pass.

The premise: wherever a goal runs, the cell after it is its real continuation. It holds in compiled bodies, where
conjunctions are flattened and every branch but the last ends in a `$jump` to the `true` landing that
`close_branch()` puts after the last branch. It holds in the run-time builders and in uncompiled bodies: interpreted
`;` copies its left branch with `prepare_call()` and ends the copy with `true` and a return cell, and on retry runs
the right branch in place (`bif_iso_disjunction_2()`; `if/3`'s else likewise), where what follows is the
disjunction's own continuation.

As stated, though, B reaches only a goal written in place right before the `!`. It misses:

- a goal held in a variable (`G, !`, `once(G)`, `( G -> ... )`): `bif_call_0()` puts `$drop_barrier` and a return
  cell between it and the cut;
- `call/1`, `call/N`, `catch/3` or `M:G` before a `!`, or inside `once/1` or a condition. Compiled, the goal is
  followed by `$drop_barrier`, `$module` or `$block_catcher`. Run by the builders (as in asserted clauses), it is
  followed by `$drop_barrier` and a return cell, and for `catch/3` then `$block_catcher`;
- a compiled branch before a `!`: a left or then branch (`( ch ; a ), !`) reaches it through a `$jump` and a
  landing, the last branch (`( a ; ch ), !`) through the landing alone; and an interpreted left or then branch,
  which ends in `true` and a return cell.

Widening the test fixes most of these: skip `$drop_barrier` and `$module` cells and the landings and forward jumps
that `skip_landings()` already skips, and follow a return cell to its `ret_instr`. None of those cells fails or
pushes a barrier. `$drop_barrier` and a return cell put the frame's `chgen` back to its value before the call's
barrier, and `$drop_barrier` also drops that barrier when it is the newest choice. So they only widen the following
cut: the bound the early drop reads at return is never older than the one the cut then uses. What widening leaves is
`catch/3` before a `!`, whose goal is followed by `$block_catcher`, which the list can't skip because it can push a
choice.

The early drop's bound needs changing too. Bounded by the scope the cut will use, stopping at a barrier or at
`ch->gen <= GET_FRAME(f->prev)->chgen` in place of `ch->gen < f->chgen`, it reaches choices left by the callee's
earlier goals (`ch2`) and clause alternatives further down the chain (`cd`): `f->prev` is the frame the `!` runs in
even when returns were elided, and every choice dropped is one the `!` removes. The same bound drops choices left by
the calling clause's earlier goals, so `ch, dt, !` with `dt` a user predicate would be reached as well; that is
reasoning, not measured. A builtin last goal (`ch, atom(a), !`) never reaches `resume_frame()`, and callee barriers
(`chc`) still stop the drop, so those stay with C.

The gate has to use the new bound as well. Today's (`ch->gen >= f->chgen` for the newest choice) fails whenever the
newest choice is older than the returning frame, which is exactly the case the new bound is for (`ch, dt, !`, or a
`ch2` whose last goal is deterministic). So read the stream only when the newest choice is a non-barrier newer than
`GET_FRAME(f->prev)->chgen`: a return that leaves no choice newer than the caller's scope pays only that test. In
`commit_frame()`, test `cl->is_fact` first, so only facts pay. The whole `is_fact` and `is_first_cut` part of
`last_match` is already guarded with `!q->run_hook`, so feeding it from more places keeps hooks safe. `is_fact` is
still set only at consult. B feeds `commit_frame()`'s `is_fact` rule from more call sites than today, so the
determinism checks below apply to it as much as to A.

**C. Free the frames at the cut.** After a cut has dropped its choices, if frames remain above the current one and
the newest remaining choicepoint was made below them, every one of those frames has returned. Free them with the
rules `drop_frames()` uses on return, adjusted for a clause that carries on:

- refuse while an attribute hook or a residue scan is open (`q->hook_tp`, `q->residue_depth`, `q->residue_sticky`):
  those hold trail positions that dropping entries would move, and cuts do run there (`'$post_unify_hook'` runs `->`
  conditions and user `verify_attributes/3` between `'$undo_trail'` and `'$redo_trail'`);
- refuse if any of them is marked `no_recov` (`pin_frame()` marks one that something older refers into);
- start at `MAX(q->st.cur_ctx + 1, FIRST_STACK_FRAME)`, and test `q->st.fp` against the same bound: in the query's
  own frame 0 the global store (frames 1-20) lies between it and the stack. Copied unchanged, the slot check can
  pass in a variable-free `-g` query (unused frames' slots point at the page start) and set fp to 1;
- require their slots to lie together on top. At a cut this refuses, quietly, when the clause has created variables
  since the stranding call: `functor/3`, `copy_term/2` of a term with variables, and `=../2` or `call/1` of a
  variable goal with a compound argument of 16 cells or more (`length/2` doesn't, as it makes its variables in its
  own frame). `create_vars()` then can't grow the frame in place and opens an overflow run above the dead slots, and
  such a loop still leaks. At return this never matters, as the current frame goes too;
- unshare their slots and drop their trail entries;
- leave the heap alone. `drop_frames()` winds to the returning frame's own mark, which is safe because everything
  that clause built dies with it. At a cut the clause carries on and may hold heap terms built after the stranding
  call returned (`msort/2`, `functor/3` and `=../2` results bound to its own variables aren't copied out), and the
  cleanup goal stream `cut()` builds also sits above every mark. The next tail call's `reuse_frame()`, guarded by
  `refs_trimmed_heap()`, or the clause's own return winds it back safely.

Run the sweep only when `cut()` ends without starting a cleanup. When it drops a `$register_cleanup` choice it
builds the cleanup goal at that choice's frame, `setup_call_cleanup/3`'s, which is one of those above, and breaks
out; the `!` that `do_cleanup()` appends comes back into `cut()` once the cleanup is done, and the sweep runs then.

`drop_frames()` and its rules come from `docs/DESIGN-global-vars.md` (As built). Its slot argument carries over: a
term the dead calls bound to an older variable, the current frame's included, was copied out, and a variable bound
to one of theirs pinned their frame, which C refuses. Its heap argument ("frames wind the main heap back freely")
does not.

C covers every goal before the cut that takes a frame, callee barriers, `ignore/1`, conditions, `once/1`, variable
goals and asserted clauses, on both paths. It does not cover cases where the overflow rule refuses, where a frame is
pinned, or where an attribute hook or residue scan is open. It costs one comparison per cut in the usual case, where
nothing is above. It isn't to-do 51, a test before the cut that costs a frame a call: there the stranded frame is
the caller's, below the current one, and frames are freed only from the top. Freeing it means copying out what the
current frame still refers to in it (head unification leaves such references, as `globalize_tail_call()` copies them
for a vetoed tail call), then moving the current frame down over it, as `reuse_frame()` does at call time, and
renumbering everything that names the current frame's index. `docs/gc-feasibility.md` describes the same frames,
"stranded below a live frame". That is now built, as below.

**C as built** (`drop_cut_frames()`, `src/query.c`). `cut()` ends with it unless it started a cleanup, and it frees
through `free_frames_from()`, the part of `drop_frames()` that unshares the slots and drops the trail entries. A cut
inside the cleanup can't sweep the frames the cleanup still reads: `setup_call_cleanup/3` registers `ignore(C)`,
whose barrier was pushed with them counted. At N=100000 every row of the tables above that grew is flat, compiled
and asserted (9 frames at most), but one: `( ch, functor(T, f, 2) -> h(N) ; true )`, where the overflow rule
refuses. Two stayed at the `dt` figure until their own gaps were closed: the asserted rows that loop from a
then-branch, the gap noted under the asserted table, and `G = (ch -> h(N) ; true), call(G)` (100,029), as the loop
ran inside `call/1`. For that one, `is_last_call()` walks the whole continuation, passing `$drop_barrier` cells
whose barriers lie just under the callee's clause choice, and the goals `call/1`, `call/N`, `M:G` or a variable run
get the tail marks; it now takes 6. Where the stranded call escaped a variable to the global store while its choice
stood, the binding's trail entry and the global slot stay, one of each an iteration where there were 4 frames and 4
trail entries: backtracking takes the store back without releasing what it held, so dropping the entry would leak a
counted value. A scan for references into the freed frames after every sweep, over `make test`, found only contexts
of ground terms, which are never read (`drop_frames()` leaves the same). Chess runs 0.15% more instructions, with
cycles and memory unchanged; giso_07 is unchanged, and a cut with nothing above costs nothing measurable. The test
is `tests/sundry/cut_stranded_frames.pl`.

**To-do 51 as built** (`collapse_cut_frame()`, `src/query.c`). `cut()` ends with it, after `drop_cut_frames()`. When
nothing is above the current frame, the frames between it and the one it returns to are its caller's, which its call
ended (`push_frame()` set it to return past them), and no choicepoint left can resume them, the cut moves the
current frame down over them. `globalize_collapse()` first copies out what its slots refer to in those frames, or on
the heap since the lowest of them began; the slots then move down as `reuse_frame()` moves them, a reference naming
the current frame now names the lowest, the trail entries naming any of them go as `free_frames_from()` drops them,
and the heap the current frame built winds back, as its return would wind it (a frame below, resumed since the
lowest began, may have built on the heap in between: a fact that returned with a choice, then its caller's `=../2`).
It refuses under an open hook or residue scan, past a pinned frame or one holding an attributed variable (below), with
slots not together on top (once a slot page), and while the clause runs off the heap: a cut in a then-branch of an
uncompiled clause, whose run-time body names the frame by index (`dup_cells_by_ref()`) and would be wound back. That
one is put off, not dropped: `proceed()` tries again as calls return, until the move is made or no frame lies under
the current one, so an asserted `( N > 0 -> ! ; fail ), N1 is N-1, l(N1)` keeps 4 frames, not one a turn. A loop
called from inside such a branch kept a frame a turn, no call returning between the cut and the next one, until
asserted rules were compiled as they enter the database, and the rules of an indexed predicate as any others: such
loops now keep 3 or 4 frames (`tests/sundry/asserted_compiled_bodies.pl`). Asserting a rule costs 14-18% more
instructions and keeps a compiled copy, as a consulted rule does; one with an if-then-else runs 9% fewer. The
to-do 51 loops at N=100000 went from a frame an iteration to 3, consulted, asserted and in a 600-clause predicate;
an accumulator copies one list cell an iteration, as a vetoed tail call does. Chess runs 0.1% more instructions,
memory unchanged; giso_07 is unchanged. The test is `tests/sundry/cut_collapse_frames.pl`. Found on the way, and
left: stranded frames whose slots run past a slot page aren't freed when the loop returns either, as
`free_frames_from()` takes only slots on the current page, so 1,000 of them stay until the query ends.

**Attributed variables in the collapse** (to-do 52). An attribute names variables by frame and slot, and a value from
`get_atts/2` points into it, so a frame holding an attributed variable neither moves nor is moved over. A
`freeze/2`, `dif/2` or `when/2` loop with its variable unbound at the cut therefore keeps a frame a turn till it
returns. Each cut used to walk down over all of them before refusing, though, so such a loop took quadratic time: 4.6 s
at 80,000 turns. Now a cut gives up at once when its own frame holds one, and its walk stops above the first frame that
does (`frame_attributed()`): 0.06 s for `freeze/2`, 0.17 s for `dif/2`, 0.34 s for `when/2`. A loop past one such frame
is also flat now, its cuts moving their frames down to that one. The tests are
`tests/sundry/attvar_collapse_frames.pl`, `tests/sundry/attr_refs_after_moves.pl` and the seeded fuzzer
`tests/misc/collapse_attr_fuzz.pl`, which runs each loop against its variant with a goal after every call, where nothing
collapses.

Two designs that kept such loops flat were dropped. Moving the attributed variables with the frame, or to the global
store, left attributes and `get_atts/2`'s values naming dead slots: `dif/2` broken after an `X = Y` before the cut,
frozen goals waking with unbound variables, and slower loops without attributes. And copying a value to the heap in
`get_atts/2` made a lookup in a store kept in an attribute cost its size.

**Combining.** The three bugs are fixed, and C and to-do 51 are built. With both, the next-cut flag went, so B,
which would have widened it, is moot. It went at the two costs foreseen: a consulted fact matched before a cut keeps
its clause choice until the cut instead of dropping it at the match, and under an open attribute hook, where C
refuses, `Goal, !` loses the trim of its top frame that the early drop gave. Measured, neither shows: chess and
giso_07 run the same instructions to within 0.2%, memory unchanged, and a `fct(_), !` loop over a three-fact
predicate keeps the same frames and choices in the same time, as do the probe's 38 rows and loops whose goal before
the cut binds a variable under `freeze/2`, `dif/2` or `when/2`. With the flag went `mark_next_cut()`, the early drop
in `resume_frame()`, the `is_fact` term of `commit_frame()`'s `last_match` and the flag's clearing where copies
leave the database.

## Tests

Whatever lands:

- the determinism checks used for clause selection (the Logtalk grammars suite, retries of clause-selection probes),
  as `commit_frame()`'s `is_fact` rule decides when a clause choice goes;
- the TCO and trail probes (`statistics(max_trails, _)`, freeze/dif tail calls);
- `make test` and `make misc`, also under ASan;
- the tables above as a test, with N large enough to show growth, flat controls included
  (`( ch -> true ; true ), dt, h(N)`);
- the bug examples: the `clause/2` one from a consulted (or `load_text/2`) clause, the `goal(call(r(_)))` one and
  its `term_to_atom/2` form, and `t1` to `t4` (now in `tests/sundry/attr_hook_clause_commit.pl`).

For C, cases a wrong sweep would break, which no table row exercises:

- `once((ch, msort([c,b,a], S))), S = [a|_]` in a loop, under ASan (a heap term built after the stranding call);
- a looping condition whose callee runs `setup_call_cleanup/3` around a goal that leaves a choice, with a cleanup
  that checks a local (`Y == local`);
- a condition leaving a choice inside `verify_attributes/3` and under `call_residue_vars/2`;
- a variable-free `-g 'once(ch), ...'` query (frame 0);
- `( ch, functor(T, f, 2) -> h(N) ; true )`, to show where C gives up;
- a stale-reference scan at every sweep in a scratch build, as `docs/DESIGN-global-vars.md` (Risks) asks of recovery
  and reuse;
- giso and the chess benchmark for C's own cost per cut and the frame counts.

## Probe

```prolog
ch :- append(_, [x|_], [a,x,b,x]).
dt :- memberchk(x, [a,x,b,x]).

loop(0) :- !.
loop(N) :- ( ch -> h(N) ; true ).
h(N) :- N1 is N-1, loop(N1).

run(N) :-
	G =.. [loop, N], G,
	statistics(max_frames, F), statistics(max_choices, C),
	format("~w ~w~n", [F, C]).
```

`tpl -q probe.pl -g 'run(100000),halt'` prints `400003 4`; with `dt` in place of `ch` in loop/1's second clause it
prints `4 4`. Every table row is a different second clause for loop/1, one case per process (`max_frames` is a
high-water mark for the whole query). The rows also use these helpers:

```prolog
f(a). f(a).
p2(1). p2(2).
q2(1). q2(2).
ch2 :- p2(_), q2(_).
ch2b :- p2(_), q2(_), X = 1, X == 1.
cd :- dd.
dd :- ee.
dd :- true.
ee :- X = 1, X == 1.
chc :- call(append(_, [x|_], [a,x,b,x])).
wd(N) :- dt, h(N).
w1 :- w2, true.
w2 :- w3, true.
w3 :- ch, true.
```

The asserted rows declare loop/1 dynamic and assert both clauses from a clause whose last goal is the second
`assertz/1`.
