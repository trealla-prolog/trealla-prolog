% Text predicates took a string and refused the list append/3 makes, though the two are equal: string_upper/2 and many
% others raised a type_error. Each goal is run with both, and the answer printed once if they agree.

:- use_module(library(lists)).
:- use_module(library(format)).

:- initialization(main).

cells(S, L) :- append(S, [], L).			% a list cell for each character

g(S, V, string_upper(S, V)).
g(S, V, string_lower(S, V)).
g(S, V, string_concat(S, x, V)).
g(S, V, string_concat(x, S, V)).
g(S, V-W, (string_concat(V, W, S), V \== [])).
g(S, V, sub_string(S, 1, 2, _, V)).
g(S, B, sub_string("x12 aby", B, _, _, S)).
g(S, V, urlenc(S, V, [])).
g(S, V, urlenc(V, S, [])).
g(S, V, atomic_concat(S, x, V)).
g(S, V, atomic_list_concat([x,S,y], V)).
g(S, V, atomic_list_concat([x,y], S, V)).
g(S, V-W, atomic_list_concat([V,W], ' ', S)).
g(S, V, replace(S, "a", "bc", V)).
g(S, V, replace("x12 aby", S, "-", V)).
g(S, V, replace("xay", "a", S, V)).
g(S, V-W, split(S, " ", V, W)).
g(S, V-W, split(S, "z", V, W)).
g(S, V, split_string(S, " ", "", V)).
g(S, V-W, sre_match("[a-z]", S, V, W)).
g(S, V-W, sre_match(S, "x12 aby", V, W)).
g(S, V, sre_subst_all("[0-9]", S, "-", V)).
g(S, V, name(S, V)).
g(S, V, upcase_atom(S, V)).
g(S, V, atom_to_term(S, V, _)).
g(S, V, (nb_setval(S, 1), nb_getval("12 ab", V))).
g(S, V, (bb_put(S, 1), bb_get("12 ab", V))).
g(S, yes, \+ is_absolute_file_name(S)).

% ISO's take neither

g(S, V, atom_length(S, V)).
g(S, V, atom_concat(S, x, V)).

run(S, R) :-
	g(S, V, G),
	functor(G, N, A),
	catch((G -> R = N/A-V ; R = N/A-failed), error(E, _), R = N/A-E).

both(S) :-
	cells(S, L),
	( S == L -> true ; write(not_equal), nl ),
	findall(R, run(S, R), Rs),
	findall(R, run(L, R), Ls),
	maplist(show, Rs, Ls).

show(R1, R2) :-
	(	R1 == R2 -> writeq(R1)
	;	write('DIFFERS: '), writeq(R1), write(' and '), writeq(R2)
	),
	nl.

e(G) :- ( catch(G, error(E, _), (writeq(E), nl, fail)) -> write(yes) ; write(no) ), nl.

main :-
	both("12 ab"),
	both("é41"),
	e(string_upper([a|_], _)),
	e(string_upper([a,bc], _)),
	e(string_upper([a,0'b], _)),
	e(atom_to_term([a,1], _, _)),
	e(format("~a", [[a,b]])),					% as SWI and GNU Prolog do
	cells("a\0\bc", L), e((split_string(L, "b", "", V), V == ["a\0\", "c"])),
	e((string_concat(L, L, W), string_length(W, 8))),
	atom_codes(ab, Cs0), cells(Cs0, Cs), e((split(Cs, "x", Cs1, _), Cs1 == [0'a,0'b])).
