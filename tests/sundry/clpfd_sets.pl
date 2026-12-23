% library(clpfd)'s fd_degree/2, in_set/2 and FD sets, which call predicates clpz doesn't export: SWI prints the same.

:- initialization(main).
:- use_module(library(clpfd)).

% Sets by name, the same set twice over in s and s2, whose terms differ.

s(e, S) :- empty_fdset(S).
s(one, S) :- fdset_singleton(S, 4).
s(s, S) :- range_to_fdset(1..3 \/ 5 \/ 8..9, S).
s(s2, split(4, from_to(n(1),n(3)), split(7, split(6, from_to(n(5),n(5)), empty), from_to(n(8),n(9))))).
s(low, S) :- range_to_fdset(inf..2, S).
s(high, S) :- range_to_fdset(5..sup, S).
s(all, S) :- fdset_interval(S, inf, sup).
s(neg, S) :- list_to_fdset([3,-2,-3,3,0], S).

r(S, R) :- fdset_to_range(S, R).

one(is_fdset, S, x, is_fdset(S)).
one(range, S, R, fdset_to_range(S, R)).
one(min, S, M, fdset_min(S, M)).
one(max, S, M, fdset_max(S, M)).
one(size, S, N, fdset_size(S, N)).
one(singleton, S, E, fdset_singleton(S, E)).
one(interval, S, A-B, fdset_interval(S, A, B)).
one(parts, S, A-B-R, (fdset_parts(S, A, B, T), r(T, R))).
one(add, S, R, (fdset_add_element(S, 4, T), r(T, R))).
one(del, S, R, (fdset_del_element(S, 2, T), r(T, R))).
one(complement, S, R, (fdset_complement(S, T), r(T, R))).
one(has_5, S, x, fdset_member(5, S)).
one(in_set, S, D, (X in_set S, fd_dom(X, D))).

two(disjoint, S, T, x, fdset_disjoint(S, T)).
two(intersect, S, T, x, fdset_intersect(S, T)).
two(eq, S, T, x, fdset_eq(S, T)).
two(subset, S, T, x, fdset_subset(S, T)).
two(intersection, S, T, R, (fdset_intersection(S, T, U), r(U, R))).
two(subtract, S, T, R, (fdset_subtract(S, T, U), r(U, R))).
two(union, S, T, R, (fdset_union(S, T, U), r(U, R))).

t(degree, D, (X #> Y, Y #> 0, X #\= 7, fd_degree(X, D))).
t(degree_free, D, (X in 1..3, fd_degree(X, D))).
t(degree_integer, D, fd_degree(3, D)).
t(degree_atom, D, fd_degree(a, D)).
t(fd_set, S, (X in 1..3 \/ 5, fd_set(X, S))).
t(fd_set_integer, S, fd_set(3, S)).
t(fd_set_atom, S, fd_set(a, S)).
t(in_set_prunes, X-Y, (X in 0..9, Y #= X+1, list_to_fdset([2,4,20], S), X in_set S, X #> 2)).
t(in_set_integer, x, (list_to_fdset([2,4], S), 4 in_set S)).
t(in_set_not, x, (list_to_fdset([2,4], S), 3 in_set S)).
t(is_not, x, is_fdset(foo)).
t(is_unbound, x, is_fdset(_)).
t(to_list, L, (s(neg, S), fdset_to_list(S, L))).
t(to_list_empty, L, (s(e, S), fdset_to_list(S, L))).
t(from_nothing, S, list_to_fdset([], S)).
t(members, L, (s(s, S), findall(E, fdset_member(E, S), L))).
t(build, R, (s(high, H), fdset_parts(S, 1, 3, H), r(S, R))).
t(build_last, R, (s(e, E), fdset_parts(S, 1, sup, E), r(S, R))).
t(build_touching, x, (s(high, H), fdset_parts(_, 1, 4, H))).
t(build_overlapping, x, (s(high, H), fdset_parts(_, 1, 6, H))).
t(interval_empty, x, fdset_interval(_, 3, 2)).
t(empty_intervals, L, findall(A-B, (member(A-B, [inf-inf,sup-inf,sup-sup,3-2,2-3,2-2,inf-2,2-sup,inf-sup]), empty_interval(A, B)), L)).
t(unions, R, (s(s, S), s(one, O), s(neg, N), fdset_union([S,O,N], T), r(T, R))).
t(unions_none, S, fdset_union([], S)).

answer(X, G) :-
	catch((once(G) -> R = yes(X) ; R = no), error(E, _), R = E),
	write(' '), writeq(R).

main :-
	(	t(Name, X, G), write(Name), write(':'), answer(X, G), nl, fail
	;	one(Name, _, _, _), write(Name), write(':'),
		( s(_, S), one(Name, S, X, G), answer(X, G), fail ; nl ), fail
	;	two(Name, _, _, _, _), s(A, S), write(Name), write(' '), write(A), write(':'),
		( s(_, T), two(Name, S, T, X, G), answer(X, G), fail ; nl ), fail
	;	true
	).
