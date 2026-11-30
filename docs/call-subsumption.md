# Call subsumption for tabling: a plan

**Status:** scoped on 2026-12-01 and parked; nothing is written yet. Trealla has
variant tabling only, and `:- table p/2 as subsumptive` raises
`domain_error(table_option, subsumptive)`. This note records what adding it
would take, so a later start begins from a design rather than from scratch.

It came out of SWI's issue
[SWI-Prolog/swipl-devel#1609](https://github.com/SWI-Prolog/swipl-devel/issues/1609),
where finding a more general table costs time in the number of tables the
predicate has, and its proposed fix
[SWI-Prolog/swipl-devel#1610](https://github.com/SWI-Prolog/swipl-devel/pull/1610).
That issue cannot affect us today, as we have no subsumptive tables.

## What it is

With variant tabling, every call that is not a variant of an earlier one gets
a table of its own. With call subsumption, a call with no table of its own is
answered from a complete table for a more general call: `p(42)` from the
table for `p(_)`, picking out the answers that unify with the call.

This is a different thing from *answer* subsumption, the moded tables
(`:- table path(_,_,min)`) we already have. The existing
`tests/sundry/tabling_subsumption.pl` is about those.

## What it buys

SWI's manual uses this program:

```prolog
:- table p/1.
p(X) :- p(Y), Y < 10000, X is Y+1.
p(1).

go :- statistics(cputime,T0), forall(p(_),true), statistics(cputime,T1),
      forall(between(1, 10000, X), p(X)), statistics(cputime,T2),
      D1 is T1-T0, D2 is T2-T1, format("p(_): ~3f s; 10000 x p(K): ~3f s~n",[D1,D2]).
```

Measured on this Mac on 2026-12-01 (SWI 11.1.0):

| | `p(_)` | 10,000 × `p(K)` |
|---|---|---|
| Trealla, variant | 0.011 s | 7.19 s |
| SWI, variant | 0.002 s | 2.00 s |
| SWI, subsumptive | 0.003 s | 0.004 s |

With variant tabling each `p(K)` makes a table and reads the answers of
`p(_)` until it reaches K−1, so the loop is quadratic. With subsumption each
`p(K)` is one lookup in the answer trie of `p(_)`.

It does not help when the specific call comes before the general one, since
nothing is answered retroactively, nor, in the phase planned here, while the
general table is still being computed.

## Scope

**Phase 1:** answer a call only from a **complete** more general table. When
there is none, or only an incomplete one, the call gets a variant table as it
does today. This is all that is planned.

**Phase 2**, answering from a table still being computed, is described at the
end with the reasons for leaving it out.

## Design

### 1. The declaration

- `table_option(subsumptive, Name, Arity)` in `library/tabling.pl` records
  `'$tbl_subsumptive_spec'(Name, Arity)`, alongside the incremental and
  shared specs.
- `tbl_pred_mode/3` reports `subsumptive`, so
  `predicate_property(_, tabled(subsumptive))` holds as in SWI.
- The wrapper clause made for a subsumptive predicate calls
  `start_subsumptive_tabling/2` instead of `start_tabling/2`, as SWI's
  `'$wrap_tabled'/2` does. `wrappers(Spec as Options)` already records the
  options before building the wrapper, so the spec is there to consult. A
  variant predicate then never reaches the new code and pays nothing, not even
  a bit test.
- `shared` with `subsumptive` is refused at the directive, as `shared` with
  `incremental` is. Published tables live in a separate trie behind a lock
  (`tbl_shared_lookup()`), and searching it is not worth it in a first cut.

### 2. Finding a more general table

A new builtin, `'$tbl_subsumptive_table'(+Wrapper, -Handle, -Status)`, works
like `'$tbl_variant_table'/3` with one step added:

1. Look up the call's variant without creating it (`trie_lookup()`). If it
   exists, go on as the variant path does.
2. Otherwise walk `s->variants` for a complete table general enough to answer
   the call. If one is found, return its handle with status `subsumed`.
3. Otherwise insert the variant and return `fresh`, as today.

The variant trie holds each call flattened in preorder, one key cell per node,
with variables numbered in order of first occurrence (`trie_walk()`). A table
is general enough when some substitution θ of its variables makes it equal to
the call. The walk follows these rules, keeping θ indexed by the table's
variable numbers:

- **Where the call has a constant or functor**, follow the child with an equal
  key (a hash lookup on an indexed node), and also each variable child.
- **Where the call has a variable**, follow only variable children. A constant
  in the table there would make the table more specific than the call.
- **A table variable met for the first time** binds to the whole call
  subterm at that position. The walk then skips that subterm in the call.
- **A table variable met again** must meet a subterm identical (`==`, not
  unifiable) to the one it is bound to. So a table `p(A,A)` is not used for a
  call `p(X,Y)`, while a table `p(A,B)` is used for a call `p(X,X)`, and
  unification filters its answers.

At a node whose path holds k distinct variables, the only variable children
possible are numbers 0 to k: number k for a new variable and the rest for
repeats. So each is one hash lookup, with no scan. Following the equal-key
child before the variable children finds the most specific table first, which
is also the one with fewest answers to read.

At a leaf, the table counts only if it is `TBL_COMPLETE`. An incremental table
goes through `tbl_revalidate()` first. If that drops it back to fresh or
retires it, the walk goes on to the next candidate rather than recomputing it,
and the call falls back to a variant table if nothing else is found. SWI
instead recomputes the general table and tries again; that is an open question
below.

When the subsumed call is made while an SCC is being completed, it records a
table edge to the general table, as the variant path does with
`tbl_scc_add_dep()`. Otherwise an incremental table built on the subsumed call
would miss changes that reach the general table.

**Why the walk avoids SWI's cost.** SWI unifies the call against the variant
trie and checks afterwards that the call's variables stayed distinct, so a call
variable descends into every constant child and each table found there is
rejected. Here a call variable never enters a constant child. PR #1610 gets the
same effect by trying up to 2^k direct lookups for calls with atomic arguments
only. The walk covers compound arguments too and needs no separate record of
the patterns seen.

### 3. Reading the answers

This needs an indexed walk of the general table's answer trie. Without it,
reading every answer of `p(_)` and unifying it with `p(42)` costs as much as
the quadratic loop it replaces, so there would be no gain.

A new nondeterministic builtin, `'$tbl_get_matching'(+Handle, ?Wrapper)`,
walks `t->answers` with the call:

- **Where the call has a bound cell**, follow the child with an equal key, and
  any variable children (answers holding variables, which are rare). An answer
  variable takes the whole call subterm.
- **Where the call has a variable**, follow every child, taking one complete
  answer subterm. The walk counts cells still owed: it starts at 1, and each
  key adds its arity minus 1, until the count is 0.
- **Moded arguments** are skipped, as the answer trie leaves them out
  (`t->agg_mask`, the `skip_mask` of `trie_insert_()`). The call has them
  unbound already; a bound one raises before this point.
- **At a leaf** take `a = leaf->value`. Skip a dead answer. Unify
  `tbl_answer_term(a)` with the wrapper to settle repeated call variables and
  answer variables. A conditional answer makes the reader conditional on
  `(general table, a->aid)`, exactly as `'$tbl_get_answer'` does.

**Readers.** A live enumeration holds pointers into the general table's answers.
`tbl_choice_table()` recognises only `'$tbl_get_answer'` choicepoints today, and
it must recognise the new builtin too. `t->enumerated` must be set and
`tbl_note_reader()` called, or an incremental invalidation could free answers
under a live reader.

**Resuming.** Keep the current leaf in `q->st.v1`. On retry, walk from the root
to that leaf again to rebuild the alignment between call and path, then move on
to the next match: O(depth) per answer, no allocation, and nothing to free on a
cut. That works because a complete table's trie never changes. A simpler first
cut could collect the matches into a list and enumerate it with `member/2`.

**Limits, all shared with SWI.**

- The trie follows argument order, so only the leading bound arguments are
  indexed: `p(_, w)` read from `p(_,_)` scans every first-argument value.
- Answers come in trie order, not the order they were found, so a subsumed
  call can list them in a different order from a variant call.
- Answers holding variables can give the same solution twice. The answers
  `p(X, a)` and `p(b, Y)` both unify with a call `p(b, a)`, whose own variant
  table would have stored `p(b, a)` once. Such answers are rare.

### 4. The driver

```prolog
start_subsumptive_tabling(Wrapper, Worker) :-
	(  current_prolog_flag(tabling, false) ->
	   call(Worker)
	;  '$tbl_subsumptive_table'(Wrapper, T, S),
	   (  S == fresh, '$tbl_has_specs' -> apply_table_specs(Wrapper, T) ; true ),
	   start_tabling_(S, T, Wrapper, Worker)
	).

start_tabling_(subsumed, T, Wrapper, _Worker) :-
	'$tbl_get_matching'(T, Wrapper).
```

### 5. What stays as it is

- `tnot/1` keeps making its own variant table for its goal.
- `current_table/2`, `get_calls/3` and `abolish_table_subgoals/1` see only real
  tables. A subsumed call makes none. SWI behaves the same.
- Residual programs and `call_delays/2` name the general table's variant in
  delay elements read from it.
- Early completion of ground calls is unaffected: a ground subsumed call is one
  exact lookup in the general table's answer trie.
- `max_table_subgoal_size` applies when a variant is inserted. A subsumed call
  inserts nothing.

## Combinations

| with | phase 1 |
|---|---|
| incremental | yes: revalidate the general table, record the table edge |
| moded (`min`, `lattice(PI)`, …) | yes in principle: aggregation is per key and the call cannot bind moded arguments, so the general table restricted to the call holds the same answers the call's own table would; the walk skips moded positions |
| shared | refused at the directive |
| WFS, conditional answers | yes, through delay elements on the general table |
| engines, threads | nothing special: tables are per thread |

## Phase 2, and why not

SWI also answers from an *incomplete* general table: the call waits on it with
a specialised skeleton and filters the answers as they arrive. In Trealla that
would be almost free to write. `'$tbl_wkl_work'/3` already unifies each answer
with the waiting call's wrapper and fails on a mismatch, so
`shift(call_info(Wrapper, GenT))` with the specific wrapper filters on its own.
But:

- Every new answer of the general table is tried against every waiting
  subsumed call, with no index.
- A call that today completes in its own nested SCC would suspend on the outer
  general table, so the SCCs merge into one large one that completes later.
  SWI's manual lists this among subsumption's drawbacks.
- Inside `findall/3` or `with_output_to/2` that suspension raises
  `existence_error(reset, _)`, where the variant call completes in a nested SCC
  today. That is a regression for programs that work now.

XSB's full treatment uses time-stamped answer tries so a waiting subsumed call
fetches only its new matching answers by index. That is far more work than the
rest of this plan put together.

## Testing

- **New tests** in `tests/sundry/tabling_call_subsumption.pl` (the
  `tabling_subsumption` name is taken by answer subsumption). They should
  cover:
  - a call `p(X,X)` answered from a table `p(A,B)`, and a call `p(X,Y)` not
    answered from a table `p(A,A)`;
  - compound arguments: `p(f(a,_))` answered from `p(f(_,_))` and from `p(_)`;
  - answers holding variables;
  - conditional and undefined answers read through a subsumed call;
  - a moded general table;
  - an incremental general table invalidated while a subsumed call still holds
    a choicepoint on it (run under ASan);
  - `predicate_property(_, tabled(subsumptive))`, and `shared` with
    `subsumptive` refused.
- **Differential.** For a pure program, subsumptive and variant tabling must
  give the same answer sets, though perhaps in a different order. Run every
  `tests/sundry/tabling*.pl` program with its tables redeclared subsumptive and
  compare sorted answers.
- **XSB's corpus.** `~/xsb-code/xsbtests/sub_tests` holds about 40
  call-subsumption programs with expected output: left-, right- and
  double-recursive transitive closure (`lrtc*`, `rrtc*`, `drtc*`), `genome*`,
  `decker`, `floratest`. They are XSB dialect and may need adapting.
- **Random programs** under incremental tabling and WFS, checked against the
  variant result after each change to the database. PR #1610 ran 6,000
  win/move games this way.
- `make test`, `make misc`, and both under ASan, as for any change to the
  tabling C code.
- **Timing.** The manual example above and the program from issue #1609,
  before and after. Variant predicates should be unchanged, since they never
  reach the new code.

## Effort

About two days for phase 1:

- roughly 300–400 lines of C in `src/bif_tabling.c` (the two walks and the
  builtins);
- 30–40 lines in `library/tabling.pl`;
- the tests;
- a README paragraph in the tabling section, then `util/gen_reference.py
  --in-place` and a rebuild.

## Open questions

1. Add SWI's `table_subsumptive` flag, which makes every table subsumptive by
   default?
2. Support moded tables with `subsumptive` in the first cut, or refuse the
   combination until it is tested?
3. When the only general table is an invalidated incremental one, fall back to
   a variant table (as planned) or recompute the general one and read from it
   (as SWI does)?
4. Is a different answer order from a variant call acceptable, and so are
   duplicates from answers holding variables? SWI has both.
5. Always use a general table when one is found, as SWI does, even when the
   call's own table might be cheaper to compute than scanning the general one?
