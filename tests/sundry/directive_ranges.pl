% A directive's arity or priority that can't be one is refused: a module exporting foo/300 crashed, foo/4294967298 was
% foo/2, op/3 took any priority, and import lists cut an arity too.

:- initialization(main).

:- op(1300, xfx, ===>).
:- op(-1, xfx, ===>).
:- op(4294967996, xfx, ===>).
:- op(1180591620717411303429, xfx, ===>).
:- op(700, xfx, <===).

load(Text, Check) :-
	open('directive_ranges.tmp.pl', write, S), write(S, Text), nl(S), close(S),
	catch(ignore(consult('directive_ranges.tmp.pl')), _, true),
	delete_file('directive_ranges.tmp.pl'),
	(catch(Check, _, fail) -> writeln(yes) ; writeln(no)).

main :-
	(current_op(P, _, ===>) -> writeln(P) ; writeln(none)),
	(current_op(Q, _, <===) -> writeln(Q) ; writeln(none)),
	forall(member(D, [dynamic, discontiguous, multifile]),
		forall(member(A, ['300', '-1', '4294967298', '1180591620717411303429']), (
			atomic_list_concat([':- ', D, '(p_', D, '/(', A, ')).'], T1),
			atomic_list_concat(['p_', D], N),
			load(T1, current_predicate(N/_)),
			atomic_list_concat([':- ', D, '([p_', D, '/(', A, ')]).'], T2),
			load(T2, (functor(H, N, 2), predicate_property(H, D)))))),
	load(':- dynamic(dr_ok/2). :- dynamic([dr_ok/3]). :- dynamic(dr_ok//2).',
		(\+ dr_ok(_, _), \+ dr_ok(_, _, _), \+ dr_ok(_, _, _, _))),
	forall(member(A, ['300', '-1', '4294967298', '1180591620717411303429']), (
		atomic_list_concat([':- module(dr_m, [foo/(', A, ')]). foo(1,2).'], T3),
		load(T3, dr_m:foo(_, _)))),
	load(':- module(dr_n, [foo/2, op(1300, xfx, ====>)]). foo(1,2).', dr_n:foo(_, _)),
	(current_op(R, _, ====>) -> writeln(R) ; writeln(none)).
