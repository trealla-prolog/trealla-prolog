% A pattern with more symbols than re_compile() holds was cut short and matched on the ones that fit; it's refused.

:- initialization(main).

t(Label, Got, Expected) :-
	(	Got == Expected -> write(ok) ; write(got(Got)) ),
	write(' '), write(Label), nl.

as(N, S) :- length(Cs, N), maplist(=(a), Cs), atom_chars(S, Cs).

main :-
	as(29, A29), atom_concat(A29, b, A29b), atom_concat(A29, a, A30),
	( sre_compile(A29, _) -> C1 = compiled ; C1 = rejected ), t(at_limit_compiles, C1, compiled),
	sre_match(A29, A29, M1, R1), t(at_limit_matches, M1-R1, A29-[]),
	( sre_compile(A29b, _) -> C2 = compiled ; C2 = rejected ), t(past_limit_compile, C2, rejected),
	sre_match(A29b, A29, M2, R2), t(past_limit_no_short_match, M2-R2, []-[]),
	sre_match(A30, A30, M3, R3), t(past_limit_no_match, M3-R3, []-[]).
