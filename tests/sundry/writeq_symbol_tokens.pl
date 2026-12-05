% writeq/1 wrote a symbol-char atom or functor straight after a symbolic operator when it began a nested
% operator term, a:-+++,b for (a:- +++ , b), which reads back as the one token :-+++. Each term here is
% written and read back.

:- initialization(main).

t(T) :-
	writeq(T), write('  '),
	with_output_to(string(S), writeq(T)), atom_string(A, S),
	catch((term_to_atom(Y, A), (Y =@= T -> write(ok) ; write(differs))), _, write(syntax_error)), nl.

main :-
	t((a:- +++ , b)),
	t((a:- +++ ; b)),
	t((a:- +++ -> b)),
	t((a:- +++ = b , c)),
	t((a --> +++ , b)),
	t(f((a:- +++ , b))),
	t((a:- $ , b)),
	t((a:- +(1,2,3) , b)),
	t((a:- +++)),
	t((a:- b , +++)),
	t((+++ :- +++ , +++)),
	t((a , +++ , b)),
	t((a:- 'x+' , b)),
	t((a:- -1 , b)).
