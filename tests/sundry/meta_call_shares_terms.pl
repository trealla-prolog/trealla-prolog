% A control construct reached through a variable may not hide a cut: a body
% built as data still cuts, as Logtalk's phrase/3 relies on. findnsols/4
% renames its goal between chunks, so unbound variables don't leak across.

:- initialization(main).

t_chunks_hide(R) :- T = t(_), findall(S/L, (findnsols(1, Y, (member(Y, [1,2]), arg(1, T, Y)), L), arg(1, T, A), ( var(A) -> S = unbound ; S = A )), R).
% Built by unifying clause heads, as Logtalk compiles a body: data, so its
% (A;B) and (A,B) carry no builtin, and A and B are variables bound later.
comp((A;B), (TA;TB)) :- !, comp(A, TA), comp(B, TB).
comp((A,B), (TA,TB)) :- !, comp(A, TA), comp(B, TB).
comp(G, G).
t_cut_via_var(R) :-
	comp((((!, fail), X = Y) ; (true, X = Y)), T),
	( call(T) -> A = lost ; A = kept ),
	( once(T) -> B = lost ; B = kept ),
	( T -> C = lost ; C = kept ),
	( \+ \+ T -> D = lost ; D = kept ),
	( findall(x, T, [_|_]) -> E = lost ; E = kept ),
	R = [call-A, once-B, var-C, not-D, findall-E].

main :-
	forall(
		member(T, [t_chunks_hide, t_cut_via_var]),
		(	G =.. [T, R],
			(	catch(G, E, R = uncaught(E)) -> true ; R = failed ),
			format("~w: ~q~n", [T, R])
		)
	).
