% A name read or made at run time is text, not interned, and still names what an interned one does: data matched,
% sorted and indexed against consulted atoms, a flag value in its error, a predicate to list, a table to abolish,
% an import's new name, true in a write option, pi as an evaluable and ! in a grammar body. A clause asserted from
% a term read at run time runs its last goal as a tail call, and a general goal_expansion/2 hook expands its goals.

:- initialization(main).
:- use_module(library(tabling)).
:- use_module(library(assoc)).
:- dynamic(edge/2).
:- dynamic(fact/1).
:- dynamic(zz_listed_fact/1).
:- table(reach/2).

edge(a, b).
reach(X, Y) :- edge(X, Y).
fact(foo).
zz_listed_fact(1).

main :-
	data,
	r('f(a_flag_value_never_seen_before)', f(V)),
	check(flag_value_error, catch(set_prolog_flag(double_quotes, V), error(domain_error(flag_value, double_quotes+V1), _), V1 == V)),
	atom_concat(zz_listed, '_fact', L),
	check(listing_name, listing(L)),
	check(listing_indicator, listing(L/1)),
	atom_concat(zz_listed, '_fact_unknown', U),
	check(listing_unknown, \+ listing(U)),
	findall(Y, reach(a, Y), Ys0),
	assertz(edge(a, c)),
	atom_concat(rea, ch, R),
	abolish_table(R/2),
	check(abolish_table, (findall(Y, reach(a, Y), Ys), Ys0 == [b], msort(Ys, [b, c]))),
	atom_concat(an_append, '_renamed_on_import', A),
	use_module(library(lists), [append/3 as A]),
	check(import_as, (G =.. [A, [1], [2], Z], call(G), Z == [1, 2])),
	atom_concat(tr, ue, T),
	check(write_option, (with_output_to(string(S), write_term('A b', [quoted(T)])), S == "'A b'")),
	atom_concat(p, i, P),
	check(evaluable, (X is P, X =:= pi)),
	atom_chars(C, [!]),
	check(dcg_cut, (expand_term((a --> b, C, c), Cl), Cl = (_ :- (_, (Cut, _), _)), Cut == !)),
	check(tail_call, tail_call(a_loop_never_seen)),
	check(tail_call_quoted, tail_call('\'a_quoted_loop\'')),
	check(goal_expansion, goal_expansion_text).

% Read from text, where a name inside a term written as one quoted atom is new to the atom table and so stays text.

r(Text, T) :- term_to_atom(T, Text).

data :-
	check(match_consulted, (r('f(foo)', f(F)), fact(F))),
	check(sort_dedup, (r('[a_long_atom_never_seen, b, a_long_atom_never_seen]', L1), sort(L1, S1), length(S1, 2))),
	check(assert_and_match, (r('f(an_atom_asserted_at_run_time)', f(X)), assertz(fact(X)), atom_concat(an_atom_asserted, '_at_run_time', X1), fact(X1))),
	check(retract, (r('f(an_atom_asserted_at_run_time)', f(X2)), retract(fact(X2)))),
	check(first_arg_index, (forall(between(1, 300, I), (format(atom(K), "f(k~w)", [I]), r(K, f(KA)), assertz(fact(KA)))), fact(k250), \+ fact(k301))),
	check(assoc_key, (r('f(a_key_never_seen)', f(K1)), atom_concat(a_key_never, '_seen', K2), list_to_assoc([K2-v], As), get_assoc(K1, As, V1), V1 == v)),
	check(write_quoted, (r('[\'A new atom\', a_new_plain_atom]', L2), format(atom(W), "~q", [L2]), W == '[\'A new atom\',a_new_plain_atom]')).

% A clause read whole, whose name appears nowhere else and so is text when asserted, ends by failing: the
% recursion keeps frames flat.

tail_call(Name) :-
	format(atom(Text), "(~w :- nb_getval(zz_count, N), N > 0, N1 is N - 1, nb_setval(zz_count, N1), ~w)", [Name, Name]),
	r(Text, Cl),
	format(atom(GText), "f(~w)", [Name]),
	r(GText, f(G)),
	assertz(Cl),
	nb_setval(zz_count, 100000),
	\+ call(G),
	statistics(max_frames, F),
	F < 1000.

% Asserted last, as the hook expands every goal named so from here on; the goal comes back as a long text atom.

goal_expansion_text :-
	assertz((goal_expansion(G, expanded_to(G)) :- atom(G), sub_atom(G, 0, _, _, gx_))),
	r('(h_expanded :- gx_a_goal_read_at_run_time)', Cl),
	assertz(Cl),
	clause(h_expanded, B),
	B = expanded_to(G),
	atom_concat(gx_a_goal, '_read_at_run_time', G1),
	G == G1.

check(Name, Goal) :-
	(   \+ \+ catch(Goal, E, (format("~w threw ~q~n", [Name, E]), fail))
	->  format("~w ok~n", [Name])
	;   format("~w FAILED~n", [Name])
	).
