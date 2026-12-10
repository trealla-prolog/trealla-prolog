% string_concat/3 with the third argument bound gives every split on backtracking, strips a known prefix or suffix,
% and compares, as SWI does. Pieces are always strings (s/1), [] the empty one; numbers count as their text. Constraints
% on either piece hold on every split.

:- use_module(library(freeze)).
:- use_module(library(dif)).
:- initialization(main).

show(X, s('')) :- X == [], !.
show(X, a(X)) :- atom(X), !.
show(X, X) :- number(X), !.
show(X, s(A)) :- format(atom(A), "~s", [X]).

t(Label, Out, Goal) :-
	findall(Shown, (catch(Goal, E, (print_message(error, E), fail)), maplist(show, Out, Shown)), L),
	write(Label), write(': '), writeq(L), nl.

e(Label, Goal) :-
	catch((Goal, R = succeeded ; R = failed), error(E, _), R = E),
	write(Label), write(': '), writeq(R), nl.

det(Label, Goal) :-
	call_cleanup(Goal, Det = true),
	(Det == true -> R = det ; R = nondet), !,
	write(Label), write(': '), writeq(R), nl.

main :-
	t(splits, [X, Y], string_concat(X, Y, "abc")),
	t(splits_atom, [X, Y], string_concat(X, Y, abc)),
	t(splits_empty, [X, Y], string_concat(X, Y, "")),
	t(splits_empty_atom, [X, Y], string_concat(X, Y, '')),
	t(splits_utf8, [X, Y], string_concat(X, Y, "héé")),
	t(splits_nul, [X, Y], string_concat(X, Y, "a\x0\b")),
	t(splits_number, [X, Y], string_concat(X, Y, 12)),
	t(splits_negative, [X, Y], string_concat(X, Y, -3)),
	t(same_var, [X], string_concat(X, X, "abab")),
	t(same_var_odd, [X], string_concat(X, X, "aba")),
	t(same_var_empty, [X], string_concat(X, X, "")),
	t(same_var_utf8, [X], string_concat(X, X, "éé")),
	t(same_var_differ, [X], string_concat(X, X, "abba")),
	t(aliased, [X, Y, Z], (X = Y, string_concat(X, Z, "ab"))),
	t(bound_after, [X, Y], (string_concat(X, Y, "abc"), X == "ab")),
	t(freeze_first, [X, Y], (freeze(X, X \== []), string_concat(X, Y, "ab"))),
	t(freeze_first_fails, [X], (freeze(X, fail), string_concat(X, _, "ab"))),
	t(dif_first, [X], (dif(X, "a"), string_concat(X, _, "ab"))),
	t(dif_second, [Y], (dif(Y, "b"), string_concat(_, Y, "ab"))),
	t(freeze_both, [X, Y], (freeze(X, X \== []), freeze(Y, Y \== []), string_concat(X, Y, "abc"))),
	t(once, [X, Y], once(string_concat(X, Y, "abc"))),
	t(suffix, [X], string_concat(X, "c", "abc")),
	t(suffix_atom, [X], string_concat(X, bc, "abc")),
	t(suffix_whole, [X], string_concat(X, "abc", "abc")),
	t(suffix_empty, [X], string_concat(X, "", "abc")),
	t(suffix_absent, [X], string_concat(X, "x", "abc")),
	t(suffix_longer, [X], string_concat(X, "abcd", "abc")),
	t(suffix_utf8, [X], string_concat(X, "é", "hé")),
	t(prefix, [Y], string_concat("a", Y, "abc")),
	t(prefix_atom_text, [Y], string_concat(ab, Y, abc)),
	t(prefix_number, [Y], string_concat(1, Y, 12)),
	t(prefix_absent, [Y], string_concat("b", Y, "abc")),
	t(prefix_whole, [Y], string_concat("abc", Y, "abc")),
	t(check, [], string_concat("a", "bc", abc)),
	t(check_wrong, [], string_concat("a", "b", "abc")),
	t(check_numbers, [], string_concat(1, 2, 12)),
	t(build, [S], string_concat("ab", "c", S)),
	t(build_numbers, [S], string_concat(abc, 1, S)),
	t(build_float, [S], string_concat(1.5, x, S)),
	t(build_empty, [S], string_concat("", "", S)),
	t(build_nul, [S], string_concat("a\x0\", "b", S)),
	e(inst_all, string_concat(_, _, _)),
	e(inst_first, string_concat(_, "b", _)),
	e(inst_second, string_concat("a", _, _)),
	e(type_first, string_concat(f(x), "b", _)),
	e(type_second, string_concat(_, f(y), "abc")),
	e(type_third, string_concat(_, _, f(x))),
	det(det_suffix, string_concat(_, "c", "abc")),
	det(det_prefix, string_concat("a", _, "abc")),
	det(det_last_split, (string_concat(_, Y1, "ab"), Y1 == [])),
	det(nondet_first_split, string_concat(_, _, "ab")),
	det(det_empty_split, string_concat(_, _, "")),
	det(det_same_var, string_concat(Z1, Z1, "abab")),
	length(Cs, 1000), maplist(=(a), Cs), format(atom(Long), "~s", [Cs]),
	findall(L1, (string_concat(P, _, Long), string_length(P, L1)), Ls), length(Ls, N), last(Ls, Last),
	write(long_splits), write(': '), writeq(N-Last), nl.
