% thread_local/1 with an arity past max_procedure_arity raised resource_error(memory), as the key couldn't hold it;
% dynamic/1 says representation_error(max_procedure_arity), and now so does thread_local/1.

:- initialization(main).

t(G) :- catch((G -> R = ok ; R = failed), error(E, _), R = E), writeq(R), nl.

main :-
	current_prolog_flag(max_procedure_arity, Max), Over is Max + 1,
	t(thread_local(foo/Over)),
	t(dynamic(foo/Over)),
	t(thread_local(foo/1000000)),
	t(thread_local(bar/Max)),
	t(thread_local(baz/1)).
