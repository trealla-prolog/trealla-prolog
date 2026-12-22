% Random cyclic terms by each way a term is copied or leaves its query. The copy must equal the term once their variables
% are paired, and copied over and over it mustn't grow. A failure prints its seed, way and term.

:- initialization(main).
:- use_module(library(atts)).
:- attribute held/1.

rnd(N, X) :- b_getval(seed, S0), S is (S0*1103515245 + 12345) mod 2147483648, b_setval(seed, S), X is (S >> 8) mod N.

graph(X) :-
	rnd(6, N0), N is N0 + 1, length(Ns, N), Vs = [_,_],
	nodes(Ns, Ns, Vs), rnd(4, R),
	( R =:= 0 -> Ns = [A|_], last_(Ns, B), Vs = [V|_], X = t(A, V, B, "text") ; Ns = [X|_] ).

last_([X], X) :- !.
last_([_|T], X) :- last_(T, X).

nodes([], _, _).
nodes([X|Xs], Ns, Vs) :- node(X, Ns, Vs), nodes(Xs, Ns, Vs).

node(X, Ns, Vs) :-
	arg_(Ns, Vs, A), arg_(Ns, Vs, B), arg_(Ns, Vs, C), rnd(7, K),
	(	K =:= 0 -> X = f(A)
	;	K =:= 1 -> X = g(A, B)
	;	K =:= 2 -> X = [A|B]
	;	K =:= 3 -> X = [a,A|B]
	;	K =:= 4 -> X = h(i(A, j), [B,C])
	;	K =:= 5 -> X = [[A],b|C]
	;	X = k(A, l(A, B), C, 12345678901234567890123)
	).

arg_(Ns, Vs, A) :-
	rnd(10, K),
	(	K < 6 -> length(Ns, L), rnd(L, I), nth0_(I, Ns, A)
	;	K < 8 -> rnd(2, I), nth0_(I, Vs, A)
	;	K =:= 8 -> A = "a string too long to be held in its cell"
	;	A = atom
	).

nth0_(0, [X|_], X) :- !.
nth0_(I, [_|T], X) :- I1 is I-1, nth0_(I1, T, X).

way(copy, X, Y) :- copy_term(X, Y).
way(copy_arg, X, Y) :- copy_term(a-X, _-Y).
way(copy_nat, X, Y) :- copy_term_nat(X, Y).
way(duplicate, X, Y) :- duplicate_term(X, Y).
way(findall, X, Y) :- findall(X, true, [Y]).
way(findall_two, X, Y) :- findall(I-X, member(I, [1,2]), [1-Y0,2-Y]), same(X, Y0).
way(findnsols, X, Y) :- findnsols(1, X, true, [Y]).
way(bagof, X, Y) :- T = X, bagof(T, true, [Y]).
way(attribute, X, Y) :- put_atts(V, held(X)), duplicate_term(V, W), get_atts(W, held(Y)).
way(attribute_in, X, Y) :- put_atts(V, held(X-V)), duplicate_term(g(V), g(W)), later(W, Y).
way(attribute_goals, X, Y) :- put_atts(V, held(X)), copy_term(V, _, Gs), ( Gs = [_:put_atts(_, +held(Y))|_] -> true ; Gs = [put_atts(_, +held(Y))|_] ).
way(attribute_loop, X, Y) :- put_atts(V, held(Z)), Z = z(Z, V, X), copy_term_nat(a, _), duplicate_term(Z, z(_, W, _)), later(W, z(_, _, Y)).
way(throw, X, Y) :- catch(throw(X), Y, true).
way(engine, X, Y) :- engine_create(X, true, E), engine_next(E, Y), engine_destroy(E).
way(engine_goal, X, Y) :- engine_create(Z, (true, Z = X), E), engine_next(E, Y), engine_destroy(E).
way(engine_yield, X, Y) :- engine_create(_, engine_yield(X), E), engine_next(E, Y), engine_destroy(E).
way(engine_post, X, Y) :- engine_create(Z, engine_fetch(Z), E), engine_post(E, X), engine_next(E, Y), engine_destroy(E).
way(task_send, X, Y) :- task_self(M), task_send(M, X), task_recv(Y).
way(task_goal, X, Y) :- task_self(M), task_call(sender, M, X), task_wait, task_recv(Y).
way(message, X, Y) :- threads, thread_self(M), thread_send_message(M, X), thread_get_message(Y).
way(signal, X, Y) :- threads, thread_self(M), thread_signal(M, sender(M, X)), true, task_recv_(Y).

later(W, Y) :- get_atts(W, held(Y0)), ( Y0 = Y-W1, W1 == W -> true ; Y = Y0 ).

threads :- current_prolog_flag(threads, true).
sender(M, X) :- task_send(M, X).

% A variant: they unify, with no variable of either bound or made another's. Pairing their term_variables/2 won't do, as
% the order those come in depends on how a cyclic term is shared.

same(X, Y) :-
	( cyclic_term(X) -> cyclic_term(Y) ; acyclic_term(Y) ),
	term_variables(X, Vs), term_variables(Y, Ws),
	\+ (member(V, Vs), member(W, Ws), V == W),
	\+ \+ ( X = Y, X == Y, distinct(Vs), distinct(Ws) ).

distinct([]).
distinct([V|Vs]) :- var(V), \+ (member(W, Vs), W == V), distinct(Vs).

ways([copy,copy_arg,copy_nat,duplicate,findall,findall_two,findnsols,bagof,attribute,attribute_in,attribute_goals,attribute_loop,throw,engine,engine_goal,engine_yield,engine_post,task_send,task_goal,message]).

repeat_(0, _, Y, Y) :- !.
repeat_(N, W, X, Y) :- way(W, X, Z), N1 is N-1, repeat_(N1, W, Z, Y).

try(S, Seed) :-
	b_setval(seed, Seed), graph(X), ways(Ws), member(W, Ws), ( W == message -> threads ; true ),
	( member(N, [1,3]), \+ ( repeat_(N, W, X, Y), same(X, Y) ) -> write(differs(S, W, N)), write(' '), print(X), nl ; true ),
	fail.
try(_, _).

main :-
	number_from('SEEDS', 1500, N), number_from('FROM', 1, F),
	T is F+N-1, ( between(F, T, S), Seed is S*7919, try(S, Seed), fail ; true ), write(done(N)), nl, halt.

number_from(V, D, N) :- ( getenv(V, A), atom_length(A, L), L > 0 -> ( atom(A) -> atom_number(A, N) ; number_chars(N, A) ) ; N = D ).
