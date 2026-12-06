# Linear-time operator parsing in analyze(): a plan

**Status:** designed on 2026-12-06 and recorded for future action; nothing is
written yet. Reading a term takes time quadratic in the number of operators
it contains. It was deferred on 2026-10-19 because the operator parser is
pinned by the conformity tests and a rewrite risked them. The design below is
shaped by that risk: the old code stays, as both the fallback and the
reference.

## The problem

CPU time for `read/1` of one term, release build on this Mac, measured
2026-12-06 (v4.0.9):

| shape | 5k ops | 10k | 20k | 40k | SWI 40k | Scryer 40k |
|---|---|---|---|---|---|---|
| `a+a+…` (yfx) | 0.030 | 0.111 | 0.445 | 1.766 | 0.004 | 0.008 |
| `a^a^…` (xfy) | 0.035 | 0.134 | 0.521 | 2.043 | – | 0.008 |
| `p :- a, a, …` | 0.034 | 0.130 | 0.515 | 2.040 | 0.004 | 0.010 |
| mixed `+`/`*` | 0.047 | 0.184 | 0.703 | 2.734 | – | 0.008 |
| `- - … a` (prefix) | 0.020 | 0.083 | 0.322 | 1.294 | 0.002 | 0.009 |
| list of `a+a` | 0.001 | 0.003 | 0.005 | 0.011 | – | 0.015 |

Each doubling costs about 4x. 160k operators of `a+a+…` take 29 s.
Consulting one clause with a 40k-goal body takes 2.05 s. Lists are linear,
since each element is reduced at its comma (2026-11-24). SWI and Scryer are
linear on every shape. Below about 5k operators in one term the cost is
under 0.05 s, so ordinary programs don't notice; generated code (long
conjunctions, big arithmetic expressions, data written as operator chains)
does.

## Where the time goes

The tokenizer lays a term's top-level items out as cells in
`p->cl->cells[start_idx..cidx)`. An operator not yet reduced is a single
interned cell with a nonzero `priority`. A finished operand, which may be a
bracketed or already-reduced subterm, is a block of `num_cells` cells.
`analyze()` (`src/parser.c`) calls `reduce()` until it finds nothing to do,
and each `reduce()` reduces exactly one operator. There are two costs, each
O(n) per reduction:

1. **The search.** The first loop scans every top-level item in the region
   to find the operator to reduce, with no early exit. The second loop
   walks from `start_idx` again to reach it. In `a^a^…` the chosen operator
   is the rightmost, so both loops cover the whole region. The prefix chain
   moves no cells at all and still costs 1.3 s at 40k, so the search alone
   is most of the time.
2. **The shuffle.** The cells end up in prefix order in place. Reducing an
   infix (or postfix) operator copies its left operand one cell to the
   right, so the operator cell can sit in front of it. In a left-associative
   chain that operand grows by two cells at each step, so `a+a+…` moves
   about n² cells in total.

A faster search alone would leave cost 2, so the plan replaces both.

## How reduce() chooses

The rule to reproduce, read from the code:

- Scanning left to right, the operator with the lowest `priority` wins.
  Among equal priorities the earlier one wins, unless the operator scanned
  just before it was xfy or fy, in which case the later one wins (`bind_le`).
  That "just before" is the previous operator cell of any priority, not the
  previous winner.
- `||` beats everything, and the leftmost `||` wins (issue #1161).
- A region that is a single operator cell gets its priority zeroed and
  becomes an atom.

Define, for two operators `t` left of `o` with one operand between them,
"`t` binds first" as `t.pri < o.pri`, or `t.pri == o.pri` with `t` not xfy or
fy. The operator `w` that `reduce()` picks then has, from the rule above,
these properties: its left neighbour `l` does not bind before it (`l.pri >
w.pri`, or equal with `l` xfy/fy), and it binds before its right neighbour.
That makes `w` a handle in operator-precedence terms. For input that parses,
reducing handles in any order gives the same tree, so a single
left-to-right pass with a stack that uses the same relation builds the same
tree as global lowest-first. Error inputs are another matter (below).

## Design

All of it stays inside `analyze()`, and the callers do not change. The
callers are the clause end, each argument, each list element and each
closing bracket.

### Step 0: `||` first

`replace_double_bar()` changes the number of cells and can allocate. Since
`||` always reduces first, run the old `reduce()` while the region still has a
top-level `||`, then continue. That is one O(n) scan per `||`, which is rare
(double-quoted lists only).

### Step 1: prescan

One pass over the region records each top-level item: its index and size,
and for an operator its priority and type (prefix, infix, postfix; xfx,
xfy, yfx and so on). The array lives in the parser struct and is reused, as
`analyze()` runs for every argument. If the region has fewer than a small
threshold of operators (say 16), run the old loop and stop. Normal clauses
then pay only the prescan.

### Step 2: one pass with an operator stack

Walk the items left to right with an operand stack and an operator stack of
indices into the item array. Tree nodes go into an index array, never C
recursion, so a 40k-deep right chain can't overflow the C stack (the parser
has been non-recursive since v3.13.14).

- An operand is pushed.
- A prefix operator is pushed.
- An infix or postfix operator `o` first reduces the stacked operator `t`
  while `t` binds first (the relation above), then is pushed (infix) or
  applied to the top operand (postfix).
- At the end, everything left on the stack is reduced.

**Bail-out.** Steps 1 and 2 only read the cells. The moment the pass meets
anything that isn't a clean chain, it gives up and the old loop runs on the
untouched region. That gives exactly the same result or error, with the same
`error_desc`. The cases that give up:

- Two operands with no operator between them.
- An operator where an operand is due, or a missing operand at either end.
- Any condition one of `reduce()`'s clash checks raises on. For example: a
  prefix operator followed by an unreduced infix or prefix of higher priority, `fx`
  before `fx` of equal priority, xfx followed by xfx of equal priority, or
  postfix before `xf` of equal priority.

The fast path is then only ever right or silent. Error inputs keep their
current behaviour without having to be re-derived.

### Step 3: write once

Walk the tree iteratively in prefix order into a scratch buffer:

- Copy each operand block as it stands.
- Give each operator cell arity 1 or 2 and `num_cells = 1 + its children`.
- Set `FLAG_VAR_GLOBAL` on the variables of the right side of `Var = …`, as
  `reduce()` does.

Then copy the buffer back over `[start_idx, cidx)`. The total cell count does
not change, so `cidx` stays put.

## What must come out identical

For every cell in the region: `tag`, `val_off` (or the value), arity,
`num_cells`, `flags`, `priority` and the op specifier bits. Also the region
length, and `p->error` / `p->error_desc` on failure. Reduced operator cells
keep their `priority`, which later scans skip because `num_cells > 1`.

## Testing

- **Checking build.** A compile-time switch, with the threshold forced to 0,
  runs the new path to its scratch buffer, then the old loop in place, and
  compares the two field by field. On a mismatch it prints the source line
  and aborts. Run make test, make misc, the conformity files
  (`tests/sundry/conformity_*.pl`), and Logtalk's syntax, `op_3` and
  `read_term_3` suites against it.
- **Fuzzer.** A Prolog driver generates random token sequences: atoms,
  numbers, variables, brackets and operators, including user-defined
  operators that share a priority but differ in type. It feeds them to
  `read_term_from_atom/3` under the checking build. This exercises mixed
  associativity at equal priority, which the suites barely touch.
- **Speed.** Re-run the table above. Compare instructions retired (not wall
  clock) on consulting the libraries and a Logtalk load, to show the prescan
  and threshold cost nothing measurable on ordinary code.

## Alternative considered

A table sorted or bucketed by priority, with a sweep per priority level,
also reproduces the rule. It costs O(n × distinct priorities), still needs
step 3, and has to carry the `bind_le` order within each run of equal
priorities. The stack pass does the same in one pass with one comparison.

## Size and risk

About 300 lines in `src/parser.c`, plus the checking switch and the fuzz
driver. The risk sits in step 2 accepting something the old code rejects,
or building a different tree for a mixed-associativity chain. The bail-out
rules and the checking build cover both. A 40k-operator term should go from
about 2 s to milliseconds.
