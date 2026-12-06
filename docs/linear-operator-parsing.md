# Linear-time operator parsing in analyze()

**Status:** built on 2026-12-07, from the plan written on 2026-12-06.
`reduce()` in `src/parser.c` now reduces a term's operators in one pass with
an operator stack. Before, it reduced one operator per call and
`analyze()` called it until nothing was left, which was quadratic in the
number of operators. The first version kept that loop as a fallback for
anything the stack pass wasn't sure of. Once the stack pass was shown to
cover the loop's results, the loop was removed, so the stack pass is the
only reducer.

## The problem

CPU time for `read/1` of one term, release build on this Mac (v4.0.9):

| shape | 5k ops | 10k | 20k | 40k | 40k now | SWI 40k | Scryer 40k |
|---|---|---|---|---|---|---|---|
| `a+a+…` (yfx) | 0.030 | 0.111 | 0.445 | 1.766 | 0.006 | 0.004 | 0.008 |
| `a^a^…` (xfy) | 0.035 | 0.134 | 0.521 | 2.043 | 0.006 | – | 0.008 |
| `p :- a, a, …` | 0.034 | 0.130 | 0.515 | 2.040 | 0.006 | 0.004 | 0.010 |
| mixed `+`/`*` | 0.047 | 0.184 | 0.703 | 2.734 | 0.007 | – | 0.008 |
| `- - … a` (prefix) | 0.020 | 0.083 | 0.322 | 1.294 | 0.005 | 0.002 | 0.009 |
| list of `a+a` | 0.001 | 0.003 | 0.005 | 0.011 | 0.011 | – | 0.015 |

Each doubling cost about 4x, and 160k operators of `a+a+…` took 29 s; they
now take 0.025 s. Consulting one clause with a 40k-goal body took 2.05 s
and takes 0.009 s.
Lists were already linear, since each element is reduced at its comma
(2026-11-24). SWI and Scryer are linear on every shape.

## Where the time went

The tokenizer lays a term's top-level items out as cells in
`p->cl->cells[start_idx..cidx)`. An operator not yet reduced is a single
interned cell with a nonzero `priority`. A finished operand, which may be a
bracketed or already-reduced subterm, is a block of `num_cells` cells.
Each call of the old `reduce()` reduced exactly one operator, at two costs,
each O(n) per reduction:

1. **The search.** One loop scanned every top-level item in the region to
   find the operator to reduce, with no early exit. A second loop walked
   from `start_idx` again to reach it.
2. **The shuffle.** The cells end up in prefix order in place. Reducing an
   infix (or postfix) operator copied its left operand one cell to the
   right, so the operator cell could sit in front of it. In a
   left-associative chain that operand grows by two cells at each step.

## The rule the old loop followed

- Scanning left to right, the operator with the lowest `priority` won.
  Among equal priorities the earlier one won, unless the operator scanned
  just before it was xfy or fy, in which case the later one won. That "just
  before" was the previous operator cell of any priority, not the previous
  winner.
- `||` beat everything, and the leftmost `||` won (issue #1161).
- A region that is a single operator cell got its priority zeroed and
  became an atom.

Define, for two operators `t` left of `o`, "`t` binds first" as
`t.pri < o.pri`, or `t.pri == o.pri` with `t` not xfy or fy. The operator
the loop picked did not bind after its left neighbour and bound before its
right one, so it was a handle in operator-precedence terms. A single
left-to-right pass with an operator stack that pops by the same relation
builds the same tree wherever every reduction finds complete operands next
to it.

## As built

**`analyze()`** counts the region's unreduced operators. With none it
returns. A region that is a single operator cell becomes an atom. If there
is a `||`, `reduce_double_bars()` joins each one, leftmost first, to the
string before it and the term after it, using `replace_double_bar()`. Then
`reduce()` does the rest.

**One pass.** `reduce()` scans the region once, recording each item (its
index and the cells its subtree takes) and running the stack pass as it
goes:

- An operand is pushed on the operand stack. A prefix operator is pushed on
  the operator stack.
- An infix or postfix operator `o` first reduces the stacked operator `t`
  while `t` binds first. Then an infix one is pushed, and a postfix one is
  applied at once to the top operand.
- At the end, everything left on the stack is reduced.

Tree nodes are item indices with up to two children, never C recursion.

**Adjacent operators.** The old loop took an unreduced operator as an atom
operand when the one beside it reduced first. The stack pass doesn't, and
refuses these cases:

- A prefix operator straight after another operator (infix or prefix) that
  would not reduce first: its priority must be lower, or equal with the one
  before it xfy or fy.
- An infix or postfix operator straight after a postfix one of lower
  priority.

**Clash checks.** The old loop's checks are made on the cells they read
when that operator is reduced. For an operator reduced when `R` arrives, the
cell after its subterm is `R`; at the end there is none.

- fx followed by an unreduced fx of the same priority; any prefix followed
  by an unreduced infix or prefix of higher priority; fx whose operand is
  followed by xf of the same priority, unless that xf is the region's last
  cell.
- xfx followed by xfx of the same priority.
- Infix next to an unreduced infix on either side.
- The old loop ran its postfix checks for infix operators too: the cell
  after a postfix operator, or the first cell of an infix operator's right
  operand, must not be xf of the same priority, whether or not it has been
  reduced (the check ignores arity), nor an unreduced prefix of higher
  priority. For a postfix operator that ends the region this reads the cell
  at `cidx`, past the region; `make_room()` keeps that cell allocated.

**Errors.** `error_desc` is `operator_expected` for two operands in a row or
a prefix operator after an operand, `operand_missing` for an infix or
postfix operator where an operand is due or an operator at the end, and
`operator_clash` for the adjacency and clash checks above.

**Write once.** The tree is written in prefix order into a scratch buffer:
each operand block as it stands, each operator cell with arity 1 or 2 and
`num_cells` of 1 plus its children. Variables on the right of `Var = …` get
`FLAG_VAR_GLOBAL` from a bit on the emit stack. The buffer is copied back
over `[start_idx, cidx)`; the cell count does not change. Regions of up to
33 items and 128 cells use buffers on the C stack, and small blocks are
copied by loops rather than `memcpy()` calls. Bigger regions use buffers in
the parser, freed with it.

## Changes from the old loop

On 100,000 random token sequences (atoms, numbers, variables, strings,
brackets, standard operators and 23 user operators of mixed type at the
same priorities), read with `read_term_from_atom/3` by the old build and
the new one:

- No tree differs, and nothing that raised now reads.
- 29 terms that read now raise. In each the old loop took an operator as an
  atom operand, as in `f(a) xd +` (xfx 200) or `+ qc` (xf 200). Scryer and
  GNU refuse all 29. The common forms that read before, such as `f(a, -)`,
  `[-|T]`, `X = - - a` and `X = mod`, still read.
- About 7,700 errors have a different `error_desc`, mostly
  `operator_expected` now `operator_clash`. The old loop often stopped
  short of a priority clash and left `analyze_one()` to report the items
  left over.

## Testing

- **Against the old loop.** The first version had a checking build that
  ran the stack pass and the old loop on every region with an operator and
  compared the cells byte for byte. Under it: make test, make misc,
  Logtalk's syntax, `op_3`, `read_term_3` and `current_op_3` suites, and
  140,000 fuzzed terms, with no difference wherever the stack pass took the
  region.
- **This version.** make test and make misc, on a release build and an ASan
  build; 10,000 fuzzed terms under ASan; the differential above; the full
  Logtalk suite, giso, retina and eyelet.
- **Regression test.** `tests/sundry/long_operator_chains.pl` reads chains
  of 20 operators ending in each clash and adjacency case, and
  50,000-operator chains of four shapes. It took 11.4 s on the old build
  and takes 0.2 s.
- **Cost on ordinary code.** Instructions retired, against the old build:
  loading 13 libraries is 0.2–0.5% higher. 50,000 clauses of
  `t(X) :- X = a` are 0.8% higher, as a region with two operators pays more
  set-up than the old loop's few rescans. With eight operators a clause is
  1% lower, and with none they are the same.

## Inherited quirks

Two old results that other systems don't share are kept, and the test pins
them. Scryer, GNU and SWI all read `b ^ c qc` (with `op(200, xf, qc)`) as
`^(b,qc(c))`, where Trealla raises an operator clash from the arity-blind
xf check above. All three refuse `pa b qa` (fx 500, xf 500) at the end of a
term, where Trealla reads `qa(pa(b))` because the fx check stops short of
the last cell. Fixing either means changing that check in `reduce_op()` or
`reduce()`.

## Alternative considered

A table sorted or bucketed by priority, with a sweep per priority level,
also reproduces the rule. It costs O(n × distinct priorities), still needs
the write step, and has to carry the equal-priority order within each run.
The stack pass does the same in one pass with one comparison.
