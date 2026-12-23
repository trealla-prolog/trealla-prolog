:- initialization(main).
:- use_module(library(freeze)).

same(f(Y), f(Y)).
swap(f(X, Y), f(Y, X)).
share(f(X), g(X), X).
twice(f(X, X)).
deep([K-V|T], K, V, T).
cyc(f(Y), g(Y), Y).

main :-
	same(A, A), A = f(B), ( var(B) -> writeln(ok1) ; writeln(bad1) ), B = 1, writeln(A),
	swap(C, C), C = f(D, E), ( D == E -> writeln(ok2) ; writeln(bad2) ), D = 2, writeln(C),
	share(F, G, H), H = 3, writeln(F/G),
	twice(f(I, J)), ( I == J -> writeln(ok3) ; writeln(bad3) ), J = 4, writeln(I),
	( twice(f(1, 2)) -> writeln(bad4) ; writeln(ok4) ),
	deep([k-W|T], K, V, T2), W = v, T = [t], writeln([K, V, T2]),
	freeze(Z, (write(woke(Z)), nl)), twice(f(Z, Q)), Q = 5, writeln(Z),
	freeze(Z2, Z2 > 1), ( twice(f(Z2, 0)) -> writeln(bad5) ; writeln(ok5) ),
	cyc(M, N, O), O = 6, writeln(M/N).
