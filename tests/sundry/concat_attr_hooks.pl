% atom_concat/3 splitting an atom, and sub_atom/5 enumerating, bind several variables in one call: a freeze/2, dif/2
% or when/2 goal on any of them must hold for each solution, not only on the last variable bound.

:- use_module(library(freeze)).
:- use_module(library(dif)).
:- use_module(library(when)).
:- initialization(main).

t(Label, Template, Goal) :-
	findall(Template, Goal, L),
	write(Label), write(': '), writeq(L), nl.

main :-
	t(atom_concat_plain, X-Y, atom_concat(X, Y, abc)),
	t(atom_concat_freeze_first, X-Y, (freeze(X, X \== ''), atom_concat(X, Y, abc))),
	t(atom_concat_freeze_fails, X, (freeze(X, fail), atom_concat(X, _, ab))),
	t(atom_concat_dif_first, X, (dif(X, a), atom_concat(X, _, ab))),
	t(atom_concat_dif_second, Y, (dif(Y, b), atom_concat(_, Y, ab))),
	t(atom_concat_when, Y, (when(nonvar(Y), Y \== b), atom_concat(_, Y, ab))),
	t(atom_concat_both, X-Y, (freeze(X, X \== ''), freeze(Y, Y \== ''), atom_concat(X, Y, abc))),
	t(atom_concat_same_var, X, atom_concat(X, X, abab)),
	t(atom_concat_same_var_freeze, X, (freeze(X, X \== ab), atom_concat(X, X, abab))),
	t(atom_concat_utf8, X, atom_concat(X, _, 'hé')),
	t(atom_concat_once, X-Y, once(atom_concat(X, Y, abc))),
	t(atom_concat_cut, Y, (atom_concat(X, Y, abc), X == a, !)),
	t(sub_atom_freeze_before, B, (freeze(B, fail), sub_atom(abc, B, _, _, b))),
	t(sub_atom_freeze_before_gt, B-A, (freeze(B, B > 0), sub_atom(abcb, B, _, A, b))),
	t(sub_atom_freeze_after, B-A, (freeze(A, A > 0), sub_atom(abcb, B, _, A, b))),
	t(sub_atom_enum_freeze, B-S, (freeze(B, B > 1), sub_atom(abc, B, 1, _, S))),
	t(sub_atom_enum_length, L, (freeze(L, L > 1), sub_atom(abc, 0, L, _, _))),
	t(sub_atom_enum_dif, B-L, (dif(B, 0), sub_atom(ab, B, L, 0, _))),
	t(sub_string_freeze, B-S, (freeze(B, B =:= 1), sub_string("abc", B, 1, _, S))),
	(	catch(atom_concat(_, _, _), error(E, _), true) -> write(atom_concat_inst), write(': '), writeq(E), nl ; true ),
	call_cleanup(atom_concat(_, Y1, ab), Det = true), Y1 == '', !,
	write(atom_concat_last_det), write(': '), writeq(Det), nl.
