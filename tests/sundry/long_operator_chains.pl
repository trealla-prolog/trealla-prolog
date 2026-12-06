% Operators are reduced in one pass with an operator stack; the old loop rescanned the term per operator and
% was quadratic. Chains of 20 ending in each operator clash, whose trees came from the old loop, and long ones,
% which must not recurse. Two are Trealla's own: Scryer, GNU and SWI read b ^ c qc as ^(b,qc(c)) and refuse
% pa b qa at the end.

:- initialization(main).

:- op(500, xf, qa).
:- op(500, yf, qb).
:- op(200, xf, qc).
:- op(500, fx, pa).
:- op(500, fy, pb).
:- op(700, xfy, xr).
:- op(500, xfx, xa).

% N copies of Sep-separated Item, as text

chain(N, Item, Sep, A) :-
	length(L, N),
	maplist(=(Item), L),
	atomic_list_concat(L, Sep, A).

% Some 20-operator prefix, then the case's own text

t(A) :- chain(20, a, ' + ', A).
t(A) :- chain(20, a, ' ^ ', A).
t(A) :- chain(20, a, ' - ', A0), atom_concat(A0, ' * b / c ** d ^ e mod f', A).
t(A) :- chain(20, '-', ' ', A0), atom_concat(A0, ' a', A).
t(A) :- chain(20, '\\+', ' ', A0), atom_concat(A0, ' a = b , c ; d -> e', A).
t(A) :- chain(20, qb, ' ', A0), atom_concat('a ', A0, A).
t(A) :- chain(20, x, ' xr ', A0), atom_concat(A0, ' + a qb qb', A).
t(A) :- chain(20, a, ' + ', A0), atom_concat(A0, ' qa qa', A).
t(A) :- chain(20, a, ' + ', A0), atom_concat(A0, ' qa , b', A).
t(A) :- chain(20, a, ' , ', A0), atom_concat('pa pa ', A0, A).
t(A) :- chain(20, a, ' , ', A0), atom_concat('pb pa ', A0, A).
t(A) :- chain(20, a, ' , ', A0), atom_concat('pa pb ', A0, A).
t(A) :- chain(20, a, ' , ', A0), atom_concat(A0, ' , pa b qa', A).
t(A) :- chain(20, a, ' , ', A0), atom_concat(A0, ' , pa b qa , c', A).
t(A) :- chain(20, a, ' , ', A0), atom_concat(A0, ' , b ^ c qc', A).
t(A) :- chain(20, a, ' , ', A0), atom_concat(A0, ' , a = b = c', A).
t(A) :- chain(20, a, ' , ', A0), atom_concat(A0, ' , a xa b xa c', A).
t(A) :- chain(20, a, ' + ', A0), atom_concat(A0, ' + \\+ b', A).
t(A) :- chain(20, a, ' + ', A0), atom_concat(A0, ' qa ^ b', A).
t(A) :- chain(20, a, ' + ', A0), atom_concat(A0, ' qa xr b', A).
t(A) :- chain(20, 'X', ' + ', A0), atom_concat('Y = ', A0, A).
t(A) :- chain(20, a, ' , ', A0), atomic_list_concat(['f(', A0, ', [', A0, '], {', A0, '}, (', A0, '))'], A).
t(A) :- chain(20, a, ' , ', A0), atomic_list_concat(['p :- ', A0, ' , b xa'], A).
t(A) :- chain(20, a, ' + ', A0), atomic_list_concat([A0, ' + "ab" || "cd"'], A).

case(A) :-
	catch((read_term_from_atom(A, T, []), numbervars(T, 0, _), write_canonical(T)), error(E, _), print(E)),
	nl.

% A long chain of each shape, checked by walking its spine, not printed

spine(T, F, N) :- spine_(T, F, 0, N).
spine_(T, F, N0, N) :- ( compound(T), functor(T, F, _) -> arg(1, T, A), functor(T, _, Ar), ( Ar =:= 2 -> arg(2, T, B), ( compound(A), functor(A, F, _) -> X = A ; X = B ) ; X = A ), N1 is N0+1, spine_(X, F, N1, N) ; N = N0 ).

big(Item, Sep, F) :-
	chain(50000, Item, Sep, A),
	read_term_from_atom(A, T, []),
	spine(T, F, N),
	write(F-N), nl.

main :-
	forall(t(A), case(A)),
	big(a, ' + ', +),
	big(a, ' ^ ', ^),
	big(a, ' , ', ','),
	chain(50000, '-', ' ', P), atom_concat(P, ' a', P1), read_term_from_atom(P1, T, []), spine(T, -, N), write((-)-N), nl.
