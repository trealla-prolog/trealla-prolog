% library(clpfd) is clpz under SWI's name, for programs written for SWI: SWI prints the same for this file.

:- initialization(main).
:- use_module(library(clpfd)).

t(add, X, 3 #= X+2).
t(dom, D, (X in 1..10, X #> 3, X #\= 7, fd_dom(X, D))).
t(bounds, I-U-N, (X in 0..5\/8..9, X #> 1, fd_inf(X, I), fd_sup(X, U), fd_size(X, N))).
t(fd_var, x, (X in 0..1, fd_var(X), \+ fd_var(_))).
t(xor, X, X #= 5 xor 3).
t(reify, B-C, (X in 5..9, B #<==> (X #> 3), #\ C #<==> (X #> 3))).
t(connect, X, (X in 0..5, (X #< 2) #\/ (X #> 4), X #\= 5, (X #>= 1) #/\ (X #=< 9))).
t(implies, Y-Z, (X #= 1 #==> Y #= 2, Z #= 3 #<== X #= 1, X = 1)).
t(exclusive, B, B #<==> ((1 #= 1) #\ (2 #= 2))).
t(money, Vs, (Vs = [S,E,N,D,M,O,R,Y], Vs ins 0..9, all_different(Vs),
	S*1000+E*100+N*10+D + M*1000+O*100+R*10+E #= M*10000+O*1000+N*100+E*10+Y, M #\= 0, S #\= 0, label(Vs))).
t(distinct, Z, (X in 1..2, Y in 1..2, Z in 1..3, all_distinct([X,Y,Z]))).
t(sum, L, (length(L, 3), L ins 0..2, sum(L, #=, 5), label(L))).
t(scalar, X-Y, (X in 0..9, Y in 0..9, scalar_product([2,3], [X,Y], #=, 13), indomain(X), indomain(Y))).
t(max, X-Y, (X in 1..9, Y in 1..9, X+Y #= 10, labeling([max(X*Y)], [X,Y]))).
t(tuples, L, (tuples_in([[X,Y]], [[1,2],[2,3],[3,4]]), X #> 1, findall(X-Y, label([X,Y]), L))).
t(element, X, (element(I, [10,20,30], X), I #= 2)).
t(gcc, L, (L = [_,_,_], global_cardinality(L, [1-2,2-1]), label(L))).
t(gcc3, L, (L = [_,_], global_cardinality(L, [1-_,2-_], [cost(C, [[1,5],[5,1]])]), C #= 2, label(L))).
t(circuit, N, (length(L, 4), circuit(L), findall(L, label(L), Ls), length(Ls, N))).
t(cumulative, A-B, (A in 0..3, B in 0..3, cumulative([task(A,2,_,1,_),task(B,2,_,1,_)]), label([A,B]))).
t(cumulative2, A-B, (A in 0..3, B in 0..3, cumulative([task(A,2,_,1,_),task(B,2,_,1,_)], [limit(2)]), label([A,B]))).
t(automaton, N, (length(L, 4), automaton(L, [source(a),sink(b)], [arc(a,0,a),arc(a,1,b),arc(b,0,b)]), findall(L, label(L), Ls), length(Ls, N))).
t(lex_chain, N, (Vs = [A,B,C,D], Vs ins 0..1, lex_chain([[A,B],[C,D]]), findall(Vs, label(Vs), Ls), length(Ls, N))).
t(serialized, N, (A in 0..4, B in 0..4, serialized([A,B], [3,2]), findall(x, label([A,B]), Ls), length(Ls, N))).
t(disjoint2, Xs, (X in 0..3, disjoint2([r(0,2,0,1),r(X,2,0,1)]), findall(X, label([X]), Xs))).
t(zcompare, O, (X in 1..3, Y in 5..7, zcompare(O, X, Y))).
t(transpose, T, transpose([[1,2],[3,4]], T)).

% The list comes first, where clpz has it second.

t(chain, L, (length(L, 3), L ins 1..3, chain(L, #<))).
t(chain_down, x, chain([3,2,2], #>=)).
t(chain_not, x, chain([1,3,2], #<)).
t(chain_relation, x, chain([_,_], foo)).
t(chain_unbound, x, chain(_, #<)).
t(chain_type, x, chain([a], #<)).

% Called other ways: a goal expanded or not, qualified, or with arguments still to come.

t(meta, X-Y, (maplist(#=(3), [X,Y]), maplist(#<, [1,2], [3,4]))).
t(qualified, X, clpfd:(X #= 1+1)).
t(compiled, N, (len([a,b,c], N), length(L, 2), len(L, 2))).

len([], 0).
len([_|T], N) :- N #> 0, N #= N0+1, len(T, N0).

main :-
	(	t(Name, X, G),
		catch((once(G) -> R = yes(X) ; R = no), error(E, _), R = E),
		writeq(Name), write(': '), writeq(R), nl,
		fail
	;	true
	).
