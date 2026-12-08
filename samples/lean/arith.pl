% is/2 and integer comparisons become Lean Int equations and inequalities; even/odd are mutually recursive

len([], 0).
len([_|T], N) :- len(T, M), N is M + 1.

max_of(X, Y, X) :- X >= Y.
max_of(X, Y, Y) :- X < Y.

nat(0).
nat(s(X)) :- nat(X).

even(0).
even(s(X)) :- odd(X).
odd(s(X)) :- even(X).

:- law(len_nonneg, (len(L, N) => lean("∃ n : Int, N = Term.int n ∧ 0 ≤ n")), [
	"intro L N h",
	"induction h with",
	"| c1 => exact ⟨0, rfl, by omega⟩",
	"| c2 _ hm hn ih =>",
	"  obtain ⟨n, hMn, hle⟩ := ih",
	"  rw [hm] at hMn",
	"  injection hMn with h",
	"  exact ⟨_, hn, by omega⟩"]).

:- law(max_ge, (max_of(X, Y, Z) => lean("∃ x y z : Int, X = Term.int x ∧ Y = Term.int y ∧ Z = Term.int z ∧ z ≥ x ∧ z ≥ y")), [
	"intro X Y Z h",
	"cases h with",
	"| c1 hx hy hge => exact ⟨_, _, _, hx, hy, hx, by omega, by omega⟩",
	"| c2 hx hy hlt => exact ⟨_, _, _, hx, hy, hy, by omega, by omega⟩"]).

:- law(even_or_odd, (nat(X) => (even(X) ; odd(X))), [
	"intro X h",
	"induction h with",
	"| c1 => exact Or.inl .c1",
	"| c2 _ ih =>",
	"  rcases ih with h | h",
	"  · exact Or.inr (.c1 h)",
	"  · exact Or.inl (.c2 h)"]).
