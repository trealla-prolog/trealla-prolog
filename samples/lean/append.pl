% Laws about append/3, including associativity

list([]).
list([_|T]) :- list(T).

append([], L, L).
append([H|T], L, [H|R]) :- append(T, L, R).

:- law(append_nil, all([L], (list(L) => append(L, [], L))), [
	"intro L h",
	"induction h with",
	"| c1 => exact .c1",
	"| c2 _ ih => exact .c2 ih"]).

:- law(append_functional, (append(X, Y, Z1), append(X, Y, Z2) => Z1 = Z2), [
	"intro X Y Z1 Z2 ⟨h1, h2⟩",
	"induction h1 generalizing Z2 with",
	"| c1 => cases h2; rfl",
	"| c2 _ ih => cases h2 with",
	"  | c2 h => rw [ih _ h]"]).

:- law(append_assoc, (append(A, B, AB), append(AB, C, ABC) => ex([BC], (append(B, C, BC), append(A, BC, ABC)))), [
	"intro A B AB C ABC ⟨h1, h2⟩",
	"induction h1 generalizing ABC with",
	"| c1 => exact ⟨_, h2, .c1⟩",
	"| c2 _ ih => cases h2 with",
	"  | c2 h => obtain ⟨BC, hb, ht⟩ := ih _ h; exact ⟨BC, hb, .c2 ht⟩"]).
