% A clause M:Head goes in the module M names. For an attribute's name that is the module that declared it, and a clause
% that replaces the ones of M's file goes in M too, not in the module it is loaded into.

:- initialization(main).
:- attribute(tmp_mark/1).

tmp_mark:in_file(1).
tmp_mark:rule(X) :- X = 1.

make(File, Text) :- open(File, write, S), write(S, Text), close(S).

main :-
	assertz(tmp_mark:asserted(2)), asserta(tmp_mark:asserted(1)), assertz((tmp_mark:asserted(X) :- X = 3)),
	findall(X, tmp_mark:in_file(X), L1), findall(X, tmp_mark:rule(X), L2), findall(X, tmp_mark:asserted(X), L3),
	write([L1,L2,L3]), nl,
	F1 = 'tmp_into_module_1.pl', F2 = 'tmp_into_module_2.pl',
	make(F1, ':- module(tmp_into, []).\nfoo(1).\nfoo(2).\n'),
	make(F2, 'tmp_into:foo(3).\ntmp_into:foo(4).\ntmp_into:bar(5).\n'),
	use_module(F1), consult(F2), delete_file(F1), delete_file(F2),
	findall(X, tmp_into:foo(X), L4), findall(X, tmp_into:bar(X), L5),
	findall(X, catch(user:foo(X), _, fail), L6), write([L4,L5,L6]), nl.
