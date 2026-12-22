% In a list a quoted bar is an atom or a functor, '|'(2), and only a bare | starts the tail: [1+'|'(2),3] was a syntax
% error, and [-'|'(2)] read as [-|2]. As an infix operator it needs brackets there, its priority being over 999.

:- initialization(main).

t(A) :-
	(	catch(read_term_from_atom(A, T, []), error(E, _), (format("~w  ~w~n", [A, E]), fail)) ->
		format("~w  ~k~n", [A, T])
	;	true
	).

main :-
	t('[1+\'|\'(2),3]'), t('[1+\'|\'(2,3),3]'), t('[1+\'|\',3]'), t('[a,1+\'|\'(2)]'), t('[a|1+\'|\'(2)]'),
	t('[1+\'|\'(2)|x]'), t('[-\'|\'(2)]'), t('[- \'|\']'), t('[1=\'|\'|\'|\']'), t('[1=\'|\'(1)|\'|\'(2)]'),
	t('[\'|\']'), t('[a,\'|\'(1),b]'), t('[a|\'|\'(1,2)]'), t('[(1 \'|\' 2)]'), t('[1|2]'), t('["a"|b]'), t('[- | 1]'),
	t('[1 \'|\' 2]'), t('[a \'|\'(1)]'), t('[1+ |2]'), t('[1|2|3]').
