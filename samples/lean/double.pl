% Laws about double/2: two proved, double_same wrong on purpose and double_nat only claimed with sorry, so Lean refuses both

nat(0).
nat(s(X)) :- nat(X).

double(0, 0).
double(s(X), s(s(Y))) :- double(X, Y).

:- law(double_total, all([X], (nat(X) => ex([Y], double(X, Y)))), [
	"intro X h",
	"induction h with",
	"| c1 => exact ⟨_, .c1⟩",
	"| c2 _ ih => obtain ⟨Y, hy⟩ := ih; exact ⟨_, .c2 hy⟩"]).

:- law(double_functional, (double(X, Y), double(X, Z) => Y = Z), [
	"intro X Y Z ⟨h1, h2⟩",
	"induction h1 generalizing Z with",
	"| c1 => cases h2; rfl",
	"| c2 _ ih => cases h2 with",
	"  | c2 h => rw [ih _ h]"]).

:- law(double_same, (double(X, Y) => X = Y), [
	"intro X Y h",
	"cases h <;> rfl"]).

:- law(double_nat, (double(X, Y) => nat(Y)), [
	"sorry"]).
