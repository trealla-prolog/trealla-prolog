:- initialization(main).
:- use_module(library(lists)).
:- use_module(library(freeze)).

% A cyclic term thrown came back with each cycle cut at '...', so it neither was nor unified with what was thrown. The
% ball keeps its cycles now, as in SWI and Scryer, its shared parts shared, and thrown again and again it doesn't grow.
% tests/slow/ball_fuzz.pl throws random ones, and tests/misc/thread_ball.pl has those a thread ends with.

t(N, G) :- write(N), write(': '), ( catch(G, E, (write(ball(E)), nl, fail)) -> write(ok) ; write(wrong) ), nl.

ends(0, T, T) :- !.
ends(N, T0, T) :- catch(throw(T0), T1, true), N1 is N-1, ends(N1, T1, T).

deep(0, T) :- !, throw(T).
deep(N, T) :- N1 is N-1, catch(deep(N1, T), B, throw(B)).

% Each level refers twice to the next, and the last to the first: as a tree it has 2^N of them

twice(0, X, X) :- !.
twice(N, X, f(Y,Y)) :- N1 is N-1, twice(N1, X, Y).

% The cells of one clause in calls still running, told apart by their frames alone

live(0, T) :- catch(throw(T), Y, true), Y = g(3,A,g(2,B,g(1,C,D))), D == [D|x], A \== B, B \== C, A \== C, var(C).
live(N, T) :- N > 0, N1 is N-1, M is 4-N, live(N1, g(M,_,T)), N > 0.

shared :- twice(60, X, X), ends(100, X, Y), Y = f(A, B), nonvar(A), nonvar(B).

main :-
	X = f(X), L = [a,b|L],
	t(whole, (catch(throw(X), Y1, true), Y1 == X, X = Y1, \+ acyclic_term(Y1))),
	t(bound, catch(throw(X), X, true)),
	t(list, (catch(throw(L), Y2, true), Y2 == L)),
	t(inside, (catch(throw(g(X,1,L)), g(Y3,1,Y4), true), Y3 == X, Y4 == L)),
	t(vars, (catch(throw(g(L,Z,Z,_)), g(Y5,A5,B5,C5), true), Y5 == L, A5 == B5, A5 \== Z, C5 \== A5)),
	V6 = p(V6,W6,W6,_), t(cyclic_vars, (catch(throw(V6), p(A6,B6,C6,D6), true), B6 == C6, B6 \== W6, D6 \== B6, B6 = 1, D6 = 2, A6 = p(_,1,1,2), A6 == p(A6,1,1,2))),
	A7 = f(B7), B7 = g(A7,C7), C7 = h(B7,A7), t(several, (catch(throw(k(C7,A7)), k(D7,E7), true), D7 == C7, E7 == A7)),
	t(numbers_and_text, (N8 = n(N8, 123456789012345678901234567890, 2.5, "text", 'an atom'), catch(throw(N8), Y8, true), Y8 == N8)),
	t(rethrown, (catch(catch(catch(throw(X), Y9, throw(Y9)), nomatch, true), Z9, true), Z9 == X)),
	t(cleanup, (catch(setup_call_cleanup(true, throw(X), true), Y10, true), Y10 == X)),
	t(cleanup_throws, (catch(call_cleanup(true, throw(L)), Y11, true), Y11 == L)),
	t(findall, (catch(findall(x, throw(L), _), Y12, true), Y12 == L)),
	t(error, (catch(atom_length(X, _), error(type_error(_, Y13), _), true), Y13 == X)),
	t(error_list, (catch(msort(L, _), error(type_error(list, Y14), _), true), Y14 == L)),
	t(engine, (engine_create(x, (E15 = f(E15), throw(E15)), E), catch(engine_next(E, _), Y15, true), Y15 == X, engine_destroy(E))),
	t(attributed, (freeze(V16, true), T16 = f(T16, V16), catch(throw(T16), f(Y16, W16), true), Y16 = f(_, W17), W17 == W16, var(W16), frozen(W16, true))),
	t(undone, (( catch(throw(X), Y17, true), Y17 == X, fail ; true ), var(Y17))),
	t(answers, (findall(Y18, (member(M18, [X,L]), catch(throw(M18), Y18, true)), [Y19,Y20]), Y19 == X, Y20 == L)),
	t(many, (ends(20000, h(L, X), Y21), Y21 == h(L, X))),
	t(nested, (catch(deep(300, h(L, X)), Y22, true), Y22 == h(L, X))),
	t(shared, shared),
	L26 = [L26|x], t(live, live(3, L26)),
	numlist(1, 20000, N24), append(N24, T24, T24), t(long, (catch(throw(T24), Y24, true), Y24 == T24)),
	t(acyclic, (catch(throw(g(X25, h(X25), [1,2|_])), g(A25, h(B25), [1,2|C25]), true), A25 == B25, var(C25), C25 \== A25)),
	halt.
