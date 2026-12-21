% write_term/2's max_depth(D) and the answer_write_options flag's took D's low 32 bits, and a bigint's pointer:
% 2^32+2 limited to depth 2 and -(2^70) passed. A depth past unsigned can't be reached, so it is no limit.

:- initialization(main).

w(D) :- catch((write_term(f(g(h(i))), [max_depth(D)]), nl), error(E, _), (writeq(E), nl)).

main :-
	D1 is 2^32 + 2, w(D1),
	D2 is 2^70, w(D2),
	D3 is -(2^70), w(D3),
	w(2),
	set_prolog_flag(answer_write_options, [max_depth(D1)]),
	current_prolog_flag(answer_write_options, L1), memberchk(max_depth(M1), L1), writeq(M1), nl,
	catch(set_prolog_flag(answer_write_options, [max_depth(D3)]), error(E, _), (E = domain_error(F, _) -> writeq(F) ; writeq(E))), nl,
	set_prolog_flag(answer_write_options, [max_depth(7)]),
	current_prolog_flag(answer_write_options, L2), memberchk(max_depth(M2), L2), writeq(M2), nl.
