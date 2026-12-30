% Modules that declared the same attribute shared it: one overwrote the other's value, and only the first one's hook ran.
% Each attribute was also made a module of its own name, so that a real module of that name couldn't be used: with
% library(clpz) loaded, one called queue or value. Now an attribute is its module's own, as in Scryer.

:- initialization(main).
:- use_module(library(atts)).
:- use_module(library(clpz)).

text(M, ":- use_module(library(atts)).~n:- attribute tint/1, pair/2.~nput(X, V) :- put_atts(X, tint(V)).~nget(X, V) :- ( get_atts(X, tint(V0)) -> V = V0 ; V = none ).~ndel(X) :- put_atts(X, -tint(_)).~nall(X, L) :- ( get_atts(X, L0) -> L = L0 ; L = none ).~npair(X) :- put_atts(X, pair(X, ~w)).~nset(X, V) :- put_attr(X, tint, V).~nhas(X, V) :- get_attr(X, tint, V).~nunset(X) :- del_attr(X, tint).~nverify_attributes(X, Y, []) :- get(X, V), print(hook(~w, V, Y)), nl.~n", [M,M]).

declare(M, Extra) :-
	text(M, F, As), format(atom(T), F, As), atom_concat(T, Extra, T2),
	load_text(T2, [module(M)]).

names(X) :- copy_term(X, X, Gs), print(Gs), nl.
both(X) :- one:get(X, A), two:get(X, B), print(A/B), nl.
try(G) :- ( catch(G, error(E, _), (print(E), nl)) -> true ; write(no), nl ).
ask(G) :- ( G -> write(yes) ; write(no) ), nl.

main :-
	declare(one, ''),
	declare(two, 'attribute_goals(X) --> { get(X, V) }, [two(V)].\n'),
	one:put(X, 1), both(X), two:put(X, 2), both(X), names(X),
	one:all(X, L1), two:pair(X), two:all(X, L2), print(L1/L2), nl,
	\+ \+ ( one:del(X), both(X), two:all(X, L3), print(L3), nl ),
	\+ \+ ( two:del(X), both(X), names(X) ),
	\+ \+ ( X = 5 ),
	\+ \+ ( two:put(Y, 3), X = Y, both(Y) ),
	bb_put(key, X), bb_get(key, Z), both(Z),
	copy_term_with_attributes(X, W), both(W),
	findall(M, member(M, [one,two,three]), Ms), forall(( member(M, Ms), attribute(M, tint, 1) ), ( print(M), nl )),
	% from a module that declares none, one with its value there is found, or the first declared
	get_atts(X, L4), print(L4), nl,
	two:put(V, 4), get_atts(V, tint(T)), print(T), nl, put_atts(V, tint(5)), both(V),
	% a module named as an attribute is
	try(queue:p(_)),
	forall(member(M, [queue,value,tint]), ( load_text("p(1).\n", [module(M)]), findall(M-N, M:p(N), Ps), print(Ps), nl )),
	Q #> 3, Q #< 5, print(Q), nl,
	destroy_module(one), try(one:p(_)), two:get(X, K), print(K), nl, names(X), \+ \+ X = 6,
	two:del(X), try(get_atts(X, tint(_))), put_atts(X, tint(8)), two:get(X, K2), print(K2), nl,
	declare(one, ''), \+ \+ ( both(X), X = 7 ),
	% library(atts) goes by the module that calls it
	two:set(S, 1), two:has(S, S1), one:get(S, S2), two:get(S, S3), print([S1,S2,S3]), nl, two:unset(S), both(S),
	% what a file declares goes with it
	file(":- module(three, []).\n:- use_module(library(atts)).\n:- attribute shade/1, tone/1.\n"), ask(attribute(three, shade, 1)),
	file(":- module(three, []).\n:- use_module(library(atts)).\n:- attribute tone/1.\n"), ask(attribute(three, shade, 1)), ask(attribute(_, tone, 1)),
	unload_files(three_file), ask(attribute(_, tone, 1)).

file(T) :- open_string(T, S), load_files(three_file, [stream(S)]).
