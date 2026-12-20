% An error a '$' helper raises names the library predicate it was called from, while its clause is still running.

t(N, G) :- write(N), write(': '), catch((G -> write(true) ; write(false)), error(E, C), writeq(E-C)), nl.

own_length :- length(_, -1).
own_helper(X) :- atom_length(X, _), '$skip_max_list'(_, a, [], _).

% Retracted facts are purged mid-query, and the last clause entered then points at freed memory (an ASan run caught it).

:- dynamic(fact/1).
retract_step(I) :- once(retract(fact(I))), catch('$skip_max_list'(_, a, [], _), error(_, C), true), C == '$skip_max_list'/4.
after_purge :- forall(between(1, 3000, I), assertz(fact(I))), forall(between(1, 3000, I), retract_step(I)).

:- initialization((
	t(length_domain, length(_, -1)),
	t(length_type, length(_, a)),
	t(nth0, nth0(a, [x], _)),
	t(nb_getval, nb_getval(error_context_helpers_nokey, _)),
	t(b_getval, b_getval(error_context_helpers_nokey, _)),
	t(nb_setval, nb_setval(_, 1)),
	t(b_setval, b_setval(f(x), 1)),
	t(current_prolog_flag, current_prolog_flag(1, _)),
	t(halt, halt(a)),
	t(through_user, own_length),
	t(user_calls_helper, own_helper(abc)),
	t(direct, '$skip_max_list'(_, a, [], _)),
	t(after_purge, after_purge)
)).
