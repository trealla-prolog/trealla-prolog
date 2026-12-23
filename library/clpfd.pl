% SWI-Prolog's library(clpfd) by way of library(clpz), its successor, so that programs written for it load unchanged.
%
% Everything here is clpz's own, but for chain/2, which takes its arguments the other way round. So residual goals and
% errors speak of clpz: clpz:(X in 1..3), domain_error(clpz_expression, _). SWI's fd_degree/2, in_set/2, fd_set/2 and
% the fdset predicates, which clpz hasn't got, aren't here, and automaton/8 raises an instantiation error, as clpz's does.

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
		fd_var/1, fd_inf/2, fd_sup/2, fd_size/2, fd_dom/2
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
