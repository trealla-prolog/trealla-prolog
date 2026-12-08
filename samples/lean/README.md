# Proving laws about Prolog predicates with Lean

You write a predicate's laws next to its clauses, with a Lean proof for each.
`lean.pl` turns the predicates into Lean definitions, runs Lean, and reports
which laws are proved. It follows José Valim's
[Lynx](https://dashbit.co/blog/formally-verifying-erlang-elixir-programs-with-lean),
which does the same for Erlang and Elixir.

*Claude (Anthropic's Claude Opus 5.5, working in Claude Code) wrote this
sample. The maintainer asked whether Lean could be used with Prolog, and said
yes to a prototype.*

| File | What it does |
|---|---|
| `lean.pl` | Translates the predicates the laws need, writes a `.lean` file next to the law file, runs `lean` on it with `process_create/3`, and reports each law. |
| `double.pl` | `nat/1` and `double/2`. Two laws are proved; `double_same` is wrong and `double_nat` only claims its proof with `sorry`, so both are refused. |
| `append.pl` | `list/1` and `append/3`: `[]` is a right identity, the result is unique, and append is associative. |
| `arith.pl` | `is/2` and integer comparisons (`len/2`, `max_of/3`), and mutually recursive `even/1` and `odd/1`. |

It needs Lean 4 on the `PATH`. It was tried with Lean 4.36.0, installed with
`brew install elan-init` and `elan toolchain install stable`. No Mathlib is
needed. Run it from this directory:

	tpl lean.pl -g "lean_laws('double.pl'),halt"
	tpl lean.pl -g "lean_laws('append.pl'),halt"
	tpl lean.pl -g "lean_laws('arith.pl'),halt"

## Laws

A law file is ordinary Prolog plus directives:

```prolog
append([], L, L).
append([H|T], L, [H|R]) :- append(T, L, R).

:- law(append_assoc,
	(append(A, B, AB), append(AB, C, ABC) => ex([BC], (append(B, C, BC), append(A, BC, ABC)))), [
	"intro A B AB C ABC ⟨h1, h2⟩",
	"induction h1 generalizing ABC with",
	"| c1 => exact ⟨_, h2, .c1⟩",
	"| c2 _ ih => cases h2 with",
	"  | c2 h => obtain ⟨BC, hb, ht⟩ := ih _ h; exact ⟨BC, hb, .c2 ht⟩"]).
```

A formula is built from:
- `all(Vars, F)` and `ex(Vars, F)`;
- `F => G`, `F <=> G`, `(F, G)`, `(F ; G)` and `\+ F`;
- `X = Y`, `X \= Y`, `true` and `false`;
- calls of the file's own predicates;
- `lean(Text)`, which is copied into the Lean statement as it is.

Free variables are universally quantified. `=>` binds less tightly than an
argument, so it needs parentheses inside `all/2` and `ex/2`. The proof is a list
of Lean tactic lines.

## What Lean sees

Each predicate becomes an inductive proposition over Prolog terms, with one
constructor per clause, named `c1`, `c2` and so on:

```lean
inductive Term where
  | atom : String → Term
  | int : Int → Term
  | app : String → List Term → Term

inductive append : Term → Term → Term → Prop
  | c1 {L : Term} : (append (Term.atom "[]") L L)
  | c2 {H T L R : Term} : (append T L R) → (append (Term.app "." [H, T]) L (Term.app "." [H, R]))
```

In clause bodies:
- `=/2` is solved during translation, with the occurs check;
- a disjunction gives one constructor per branch;
- `is/2` and the integer comparisons become equations and inequalities over
  Lean's `Int`. Each variable used in arithmetic gets an `Int`: `nX` for `X`,
  with the hypothesis `X = Term.int nX`.

Cut, `\+`, if-then-else, type tests, side effects, DCG rules and floats are
refused, with a message saying what was refused and where.

A law counts as proved only when Lean reports no error in it and
`#print axioms` shows nothing beyond `propext`, `Classical.choice` and
`Quot.sound`. So a proof by `sorry` is refused, as in Lynx.

```
double.pl: 2 predicate(s) [nat/1,double/2], 4 law(s), Lean took 0.50 s (double.lean)
  double_total: o.k.
  double_functional: o.k.
  double_same: FAILED, uses axioms [sorryAx]
      double.lean:35:14: error: Tactic `rfl` failed: The left-hand side
        Term.app "s" [X✝]
      is not definitionally equal to the right-hand side
        Term.app "s" [Term.app "s" [Y✝]]
      ...
  double_nat: FAILED, uses axioms [sorryAx]
      double.lean:38:8: warning: declaration uses `sorry`
double.pl: 2 of 4 law(s) proved (lean exit(1))
```

## What a proved law means

Each definition is the predicate's least Herbrand model: the facts its clauses
can derive. So:
- A law about every answer holds for every answer Prolog can give. This assumes
  the occurs check, which Trealla doesn't do by default, so cyclic answers are
  outside the model.
- `ex(...)` means a derivation exists. It doesn't mean Prolog's depth-first
  search finds it: the goal could loop first, or raise an instantiation error
  in `is/2`.
- Nothing is said about termination.

The translator is trusted, as Lynx's is. Its output is in the `.lean` file to
read.

[LPTP](https://github.com/FredMesnard/lptp), which also runs on Trealla, does
reason about termination and finite failure, and handles negation. Its proofs
are longer: its associativity of append takes about 30 lines against 5 here.
Lean has the tactics (`omega`, `simp`, `cases`) and the libraries, and coding
agents write Lean proofs well, which is what Lynx relies on.
