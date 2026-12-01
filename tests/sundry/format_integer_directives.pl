% format/2's integer directives at -2^63, which a C negation overflows, with fewer digits than ~Nd's
% decimals, and with a negative value's sign next to a group separator; outputs match SWI.

:- initialization(main).

t(Fmt, Args) :- format(atom(A), Fmt, Args), format("~s ~q~n", [Fmt, A]).

main :-
	Min is -(2^63), Max is 2^63-1,
	t("~d", [Min]), t("~D", [Min]), t("~2d", [Min]), t("~I", [Min]),
	t("~16r", [Min]), t("~16R", [Min]), t("~8r", [Min]), t("~2r", [Min]),
	t("~d", [Max]), t("~16r", [Max]),
	t("~D", [-123456]), t("~D", [-1234567]), t("~D", [-12]), t("~I", [-1234]),
	t("~2d", [5]), t("~2d", [-5]), t("~3d", [12]), t("~3d", [-12]), t("~1d", [-3]),
	t("~2D", [5]), t("~2D", [-1234567]), t("~0d", [42]),
	Big is 2^70-1, NegBig is -Big,
	t("~16r", [Big]), t("~16R", [Big]), t("~36r", [Big]), t("~16r", [NegBig]),
	t("~3d", [NegBig]), t("~D", [NegBig]),
	t("~2r", [0]), t("~16r", [-255]), t("~16R", [-255]),
	halt.
