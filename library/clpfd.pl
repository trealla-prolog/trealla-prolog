% SWI-Prolog's library(clpfd) by way of library(clpz), its successor, so that programs written for it load unchanged.
%
% Everything here is clpz's own, but for chain/2, which takes its arguments the other way round. So residual goals and
% errors speak of clpz: clpz:(X in 1..3), domain_error(clpz_expression, _). fd_degree/2, in_set/2 and the FD set
% predicates, which clpz hasn't got, are SWI's (see ATTRIBUTION) over clpz's own domains, which are the same terms: they
% call predicates clpz doesn't export, so try tests/sundry/clpfd_sets.pl after a change of clpz.pl. in_set/2 can't be
% reified, and automaton/8 raises an instantiation error, as clpz's does.

:- module(clpfd, [
		op(760, yfx, #<==>),
		op(750, xfy, #==>),
		op(750, yfx, #<==),
		op(740, yfx, #\/),
		op(730, yfx, #\),
		op(720, yfx, #/\),
		op(710,  fy, #\),
		op(700, xfx, #>),
		op(700, xfx, #<),
		op(700, xfx, #>=),
		op(700, xfx, #=<),
		op(700, xfx, #=),
		op(700, xfx, #\=),
		op(700, xfx, in),
		op(700, xfx, ins),
		op(700, xfx, in_set),
		op(500, yfx, xor),			% always one in SWI
		op(450, xfx, ..),
		(#>)/2, (#<)/2, (#>=)/2, (#=<)/2, (#=)/2, (#\=)/2,
		(#\)/1, (#<==>)/2, (#==>)/2, (#<==)/2, (#\/)/2, (#\)/2, (#/\)/2,
		(in)/2, (ins)/2,
		all_different/1, all_distinct/1, sum/3, scalar_product/4, tuples_in/2,
		labeling/2, label/1, indomain/1,
		lex_chain/1, serialized/2, global_cardinality/2, global_cardinality/3, circuit/1,
		cumulative/1, cumulative/2, disjoint2/1, element/3, automaton/3, automaton/8,
		transpose/2, zcompare/3, chain/2,
		fd_var/1, fd_inf/2, fd_sup/2, fd_size/2, fd_dom/2, fd_degree/2,
		(in_set)/2, fd_set/2, is_fdset/1, empty_fdset/1, fdset_parts/4, empty_interval/2, fdset_interval/3,
		fdset_singleton/2, fdset_min/2, fdset_max/2, fdset_size/2, list_to_fdset/2, fdset_to_list/2,
		range_to_fdset/2, fdset_to_range/2, fdset_add_element/3, fdset_del_element/3, fdset_disjoint/2,
		fdset_intersect/2, fdset_intersection/3, fdset_member/2, fdset_eq/2, fdset_subset/2, fdset_subtract/3,
		fdset_union/3, fdset_union/2, fdset_complement/2
	]).

% Named one by one, as only what is imported by name or defined here is exported again.

:- use_module(library(clpz), [
		(#>)/2, (#<)/2, (#>=)/2, (#=<)/2, (#=)/2, (#\=)/2,
		(#\)/1, (#<==>)/2, (#==>)/2, (#<==)/2, (#\/)/2, (#\)/2, (#/\)/2,
		(in)/2, (ins)/2,
		all_different/1, all_distinct/1, sum/3, scalar_product/4, tuples_in/2,
		labeling/2, label/1, indomain/1,
		lex_chain/1, serialized/2, global_cardinality/2, global_cardinality/3, circuit/1,
		cumulative/1, cumulative/2, disjoint2/1, element/3, automaton/3, automaton/8,
		zcompare/3,
		fd_var/1, fd_inf/2, fd_sup/2, fd_size/2, fd_dom/2
	]).
:- use_module(library(lists), [transpose/2]).

chain(Zs, Relation) :- clpz:chain(Relation, Zs).

% The number of constraints still on X

fd_degree(X, Degree) :-
	(	clpz:fd_get(X, _, Ps) -> clpz:props_number(Ps, Degree)
	;	clpz:must_be(integer, X), Degree = 0
	).

% FD sets, SICStus's name for clpz's domains: empty, from_to(Min,Max) or split(Hole,Left,Right), bounds inf, sup or n(I)

X in_set Set :- clpz:domain(X, Set).

fd_set(X, Set) :-
	(	clpz:fd_get(X, Set, _) -> true
	;	clpz:must_be(integer, X), Set = from_to(n(X), n(X))
	).

is_fdset(Set) :- nonvar(Set), clpz:is_domain(Set).

empty_fdset(empty).

% Set is Min..Max and then Rest, taken apart or put together

fdset_parts(from_to(CMin, CMax), Min, Max, empty) :-
	!,
	fdset_interval(from_to(CMin, CMax), Min, Max).
fdset_parts(Set, Min, Max, Rest) :-
	var(Set),
	!,
	Set = split(Hole, Left, Rest),
	fdset_interval(Left, Min, Max),
	Max \== sup,							% as Rest isn't empty
	Hole is Max + 1,
	clpz:all_greater_than(Rest, Hole).
fdset_parts(split(_, empty, Right), Min, Max, Rest) :-
	!,
	fdset_parts(Right, Min, Max, Rest).
fdset_parts(split(Hole, Left, Right), Min, Max, Rest) :-
	fdset_parts(Left, Min, Max, LeftRest),
	(	LeftRest == empty -> Rest = Right
	;	Rest = split(Hole, LeftRest, Right)
	).

empty_interval(inf, inf) :- !.
empty_interval(sup, inf) :- !.
empty_interval(sup, sup) :- !.
empty_interval(Min, Max) :- Min \== inf, Max \== sup, Min > Max.

fdset_interval(from_to(inf, sup), inf, sup) :- !.
fdset_interval(from_to(inf, n(Max)), inf, Max) :- !, integer(Max).
fdset_interval(from_to(n(Min), sup), Min, sup) :- !, integer(Min).
fdset_interval(from_to(n(Min), n(Max)), Min, Max) :- integer(Min), integer(Max), Min =< Max.

fdset_singleton(Set, Elt) :- fdset_interval(Set, Elt, Elt).

fdset_min(Set, Min) :- clpz:domain_infimum(Set, B), clpz:bound_portray(B, Min).
fdset_max(Set, Max) :- clpz:domain_supremum(Set, B), clpz:bound_portray(B, Max).
fdset_size(Set, Size) :- clpz:domain_num_elements(Set, B), clpz:bound_portray(B, Size).

list_to_fdset(List, Set) :- clpz:list_to_domain(List, Set).
fdset_to_list(Set, List) :- clpz:domain_to_list(Set, List).

range_to_fdset(Range, Set) :- clpz:drep_to_domain(Range, Set).

fdset_to_range(empty, 1..0) :- !.
fdset_to_range(Set, Range) :- clpz:domain_to_drep(Set, Range).

fdset_add_element(Set0, Elt, Set) :- fdset_singleton(EltSet, Elt), clpz:domains_union(Set0, EltSet, Set).
fdset_del_element(Set0, Elt, Set) :- clpz:domain_remove(Set0, Elt, Set).

fdset_disjoint(Set1, Set2) :- \+ fdset_intersect(Set1, Set2).
fdset_intersect(Set1, Set2) :- clpz:domains_intersection(Set1, Set2, _).
fdset_intersection(Set1, Set2, Set) :- clpz:domains_intersection_(Set1, Set2, Set).

fdset_member(Elt, Set) :-
	(	var(Elt) -> clpz:domain_direction_element(Set, up, Elt)
	;	integer(Elt), clpz:domain_contains(Set, Elt)
	).

% Of the same elements, whatever the terms

fdset_eq(empty, empty) :- !.
fdset_eq(Set1, Set2) :-
	fdset_parts(Set1, Min, Max, Rest1),
	fdset_parts(Set2, Min, Max, Rest2),
	fdset_eq(Rest1, Rest2).

fdset_subset(Set1, Set2) :- clpz:domain_subdomain(Set2, Set1).
fdset_subtract(Set1, Set2, Set) :- clpz:domain_subtract(Set1, Set2, Set).
fdset_union(Set1, Set2, Set) :- clpz:domains_union(Set1, Set2, Set).

fdset_union([], empty).
fdset_union([Set0|Sets], Set) :- fdset_union_(Sets, Set0, Set).

fdset_union_([], Set, Set).
fdset_union_([Set1|Sets], Set0, Set) :- clpz:domains_union(Set0, Set1, Set2), fdset_union_(Sets, Set2, Set).

fdset_complement(Set0, Set) :- clpz:domain_complement(Set0, Set).
