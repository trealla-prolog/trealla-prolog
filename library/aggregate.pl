:- module(aggregate, [
	aggregate_all/3,
	aggregate_all/4,
	aggregate/3,
	aggregate/4,
	foldall/4,
	foreach/2
	]).

:- use_module(library(lists)).

:- meta_predicate
	aggregate_all(?, 0, -),
	aggregate_all(?, ?, 0, -),
	aggregate(?, ^, -),
	aggregate(?, ?, ^, -),
	foldall(2, 0, +, -),
	foreach(0, 0).

% A template is count, sum(Expr), max(Expr), min(Expr), max(Expr, Witness), min(Expr, Witness), bag(X), set(X), or
% mul(Expr), the product, or a compound whose arguments are all of those, as r(count, sum(X)). As in SWI-Prolog, a
% template with a min or max fails when the goal has no solutions, and the others give 0, 1 or [] then.

% aggregate_all(+Template, :Goal, -Result): Template over every solution of Goal, as findall/3 collects them.

aggregate_all(Template, _, _) :-
	var(Template),
	!,
	throw(error(instantiation_error, aggregate_all/3)).
aggregate_all(count, Goal, Count) :-
	!,
	findall(x, Goal, Xs),
	length(Xs, Count).
aggregate_all(sum(X), Goal, Sum) :-
	!,
	findall(X, Goal, Xs),
	sum_(Xs, 0, Sum).
aggregate_all(max(X), Goal, Max) :-
	!,
	findall(X, Goal, [X0|Xs]),
	M0 is X0,
	max_(Xs, M0, Max).
aggregate_all(min(X), Goal, Min) :-
	!,
	findall(X, Goal, [X0|Xs]),
	M0 is X0,
	min_(Xs, M0, Min).
aggregate_all(max(X, W), Goal, Result) :-
	!,
	findall(X-W, Goal, [X0-W0|Pairs]),
	must_be_number_(X0, aggregate_all/3),
	max_pair_(Pairs, X0, W0, Max, Witness),
	Result = max(Max, Witness).
aggregate_all(min(X, W), Goal, Result) :-
	!,
	findall(X-W, Goal, [X0-W0|Pairs]),
	must_be_number_(X0, aggregate_all/3),
	min_pair_(Pairs, X0, W0, Min, Witness),
	Result = min(Min, Witness).
aggregate_all(Template, Goal0, Result) :-
	template_(Template, aggregate_all/3, Pattern, Post, _, Op),
	existential_(Goal0, Goal1, _),
	findall(Pattern, (Goal1, Post), Rows),
	aggregate_rows_(Op, Rows, Result).

% aggregate_all(+Template, +Discriminator, :Goal, -Result): as aggregate_all/3 over the solutions of Goal with
% distinct Discriminator and Template values.

aggregate_all(Template, _, _, _) :-
	var(Template),
	!,
	throw(error(instantiation_error, aggregate_all/4)).
aggregate_all(Template, Discriminator, Goal0, Result) :-
	template_(Template, aggregate_all/4, Pattern, Post, _, Op),
	existential_(Goal0, Goal1, _),
	findall(Discriminator-Pattern, (Goal1, Post), Pairs0),
	sort(Pairs0, Pairs),
	pairs_values_(Pairs, Rows),
	aggregate_rows_(Op, Rows, Result).

% aggregate(+Template, :Goal, -Result): Template over the solutions of Goal as bagof/3 groups them by its free
% variables, V^Goal hiding V; so it fails when Goal has no solutions.

aggregate(Template, _, _) :-
	var(Template),
	!,
	throw(error(instantiation_error, aggregate/3)).
aggregate(Template, Goal0, Result) :-
	template_(Template, aggregate/3, Pattern, Post, Hidden, Op),
	bag_goal_(Goal0, Post, Hidden, Goal),
	bagof(Pattern, Goal, Rows),
	aggregate_rows_(Op, Rows, Result).

% aggregate(+Template, +Discriminator, :Goal, -Result): as aggregate/3 over the distinct Discriminator and Template
% values, as setof/3 collects them.

aggregate(Template, _, _, _) :-
	var(Template),
	!,
	throw(error(instantiation_error, aggregate/4)).
aggregate(Template, Discriminator, Goal0, Result) :-
	template_(Template, aggregate/4, Pattern, Post, Hidden, Op),
	bag_goal_(Goal0, Post, Hidden, Goal),
	setof(Discriminator-Pattern, Goal, Pairs),
	pairs_values_(Pairs, Rows),
	aggregate_rows_(Op, Rows, Result).

% foldall(:Folder, :Goal, +V0, -V): calls Folder with V0 and a new value for each solution of Goal in turn; a Folder
% that fails leaves the value as it was, and one with several solutions keeps the last, as in SWI-Prolog.

foldall(Folder, Goal, V0, V) :-
	findall(Folder, Goal, Folders),
	foldall_(Folders, V0, V).

foldall_([], V, V).
foldall_([F|Fs], V0, V) :-
	findall(V1, call(F, V0, V1), V1s),
	(	last(V1s, V2) -> true
	;	V2 = V0
	),
	foldall_(Fs, V2, V).

% foreach(:Generator, :Goal): the conjunction of Goal's instances, one for each solution of Generator. Only the
% variables Goal shares with Generator are instantiated afresh; the others keep what each instance binds them to.

foreach(Generator, Goal) :-
	term_variables(Generator, GenVars),
	term_variables(Goal, GoalVars),
	split_vars_(GoalVars, GenVars, Shared, Others),
	Templ =.. [v|Shared],
	findall(Templ, Generator, Instances),
	foreach_(Instances, Others, Templ, Goal).

foreach_([], _, _, _).
foreach_([Instance|Instances], Others, Templ, Goal) :-
	copy_term_nat(k(Others, Templ, Goal), k(Others1, Templ1, Goal1)),
	Others1 = Others,
	Templ1 = Instance,
	call(Goal1),
	foreach_(Instances, Others, Templ, Goal).

split_vars_([], _, [], []).
split_vars_([V|Vs], GenVars, Shared, Others) :-
	(	var_memberchk_(V, GenVars) -> Shared = [V|Shared1], Others = Others1
	;	Shared = Shared1, Others = [V|Others1]
	),
	split_vars_(Vs, GenVars, Shared1, Others1).

var_memberchk_(V, [W|Ws]) :-
	(	V == W -> true
	;	var_memberchk_(V, Ws)
	).

% template_(+Template, +PI, -Pattern, -Post, -Hidden, -Op): what to collect for each solution, the goal that evaluates
% it, the terms whose variables are hidden from bagof/3, and how to aggregate the rows.

template_(Template, _, Pattern, Post, Hidden, Op) :-
	spec_(Template, Pattern, Post, Hidden, Op),
	!.
template_(Template, PI, Pattern, Post, Hidden, terms(F, Ops)) :-
	compound(Template),
	!,
	Template =.. [F|Specs],
	specs_(Specs, PI, Patterns, Post, Hidden, Ops),
	Pattern =.. [F|Patterns].
template_(Template, PI, _, _, _, _) :-
	invalid_template_(Template, PI).

specs_([], _, [], true, [], []).
specs_([Spec|Specs], PI, [Pattern|Patterns], Post, Hidden, [Op|Ops]) :-
	(	spec_(Spec, Pattern, Post0, Hidden0, Op) -> true
	;	invalid_template_(Spec, PI)
	),
	specs_(Specs, PI, Patterns, Post1, Hidden1, Ops),
	conj_(Post0, Post1, Post),
	append(Hidden0, Hidden1, Hidden).

spec_(Spec, _, _, _, _) :-
	var(Spec),
	!,
	fail.
spec_(count, 1, true, [], count).
spec_(sum(X), V, V is X, [X], sum).
spec_(mul(X), V, V is X, [X], mul).
spec_(max(X), V, V is X, [X], max).
spec_(min(X), V, V is X, [X], min).
spec_(max(X, W), V-W, V is X, [X], max_witness).
spec_(min(X, W), V-W, V is X, [X], min_witness).
spec_(bag(X), X, true, [], bag).
spec_(set(X), X, true, [], set).

invalid_template_(Template, PI) :-
	(	callable(Template) -> throw(error(domain_error(aggregate_template, Template), PI))
	;	throw(error(type_error(aggregate_template, Template), PI))
	).

conj_(true, G, G) :- !.
conj_(G, true, G) :- !.
conj_(G1, G2, (G1, G2)).

% existential_(+Goal0, -Goal, -Vars): Goal0 without its V^ prefixes, inside a module qualifier too, and the Vs.

existential_(Goal, Goal, []) :-
	var(Goal),
	!.
existential_(V^Goal0, Goal, [V|Vs]) :-
	!,
	existential_(Goal0, Goal, Vs).
existential_(M:Goal0, M:Goal, Vs) :-
	!,
	existential_(Goal0, Goal, Vs).
existential_(Goal, Goal, []).

% The goal for bagof/3 and setof/3: the template's expressions are hidden, as the goal's own V^ variables are.

bag_goal_(Goal0, Post, Hidden, Goal) :-
	existential_(Goal0, Goal1, Vs),
	conj_(Goal1, Post, Goal2),
	append(Vs, Hidden, All),
	hide_(All, Goal2, Goal).

hide_([], Goal, Goal).
hide_([V|Vs], Goal0, V^Goal) :-
	hide_(Vs, Goal0, Goal).

% aggregate_rows_(+Op, +Rows, -Result): a compound template's columns are aggregated one by one.

aggregate_rows_(terms(F, Ops), Rows, Result) :-
	!,
	columns_(Ops, 1, Rows, Results),
	Result =.. [F|Results].
aggregate_rows_(Op, Rows, Result) :-
	aggregate_list_(Op, Rows, Result).

columns_([], _, _, []).
columns_([Op|Ops], I, Rows, [Result|Results]) :-
	column_(Rows, I, Column),
	aggregate_list_(Op, Column, Result),
	I1 is I + 1,
	columns_(Ops, I1, Rows, Results).

column_([], _, []).
column_([Row|Rows], I, [X|Xs]) :-
	arg(I, Row, X),
	column_(Rows, I, Xs).

aggregate_list_(count, Xs, Count) :-
	length(Xs, Count).
aggregate_list_(sum, Xs, Sum) :-
	sum_(Xs, 0, Sum).
aggregate_list_(mul, Xs, Product) :-
	mul_(Xs, 1, Product).
aggregate_list_(max, [X|Xs], Max) :-
	M0 is X,
	max_(Xs, M0, Max).
aggregate_list_(min, [X|Xs], Min) :-
	M0 is X,
	min_(Xs, M0, Min).
aggregate_list_(max_witness, [X-W|Pairs], max(Max, Witness)) :-
	max_pair_(Pairs, X, W, Max, Witness).
aggregate_list_(min_witness, [X-W|Pairs], min(Min, Witness)) :-
	min_pair_(Pairs, X, W, Min, Witness).
aggregate_list_(bag, Xs, Xs).
aggregate_list_(set, Xs, Set) :-
	sort(Xs, Set).

sum_([], S, S).
sum_([X|Xs], S0, S) :-
	S1 is S0 + X,
	sum_(Xs, S1, S).

mul_([], P, P).
mul_([X|Xs], P0, P) :-
	P1 is P0 * X,
	mul_(Xs, P1, P).

max_([], M, M).
max_([X|Xs], M0, M) :-
	M1 is max(M0, X),
	max_(Xs, M1, M).

min_([], M, M).
min_([X|Xs], M0, M) :-
	M1 is min(M0, X),
	min_(Xs, M1, M).

% The first of equal keys keeps its witness.

max_pair_([], M, W, M, W).
max_pair_([X-W|Pairs], M0, W0, M, W1) :-
	(	X > M0 -> max_pair_(Pairs, X, W, M, W1)
	;	max_pair_(Pairs, M0, W0, M, W1)
	).

min_pair_([], M, W, M, W).
min_pair_([X-W|Pairs], M0, W0, M, W1) :-
	(	X < M0 -> min_pair_(Pairs, X, W, M, W1)
	;	min_pair_(Pairs, M0, W0, M, W1)
	).

pairs_values_([], []).
pairs_values_([_-V|Pairs], [V|Vs]) :-
	pairs_values_(Pairs, Vs).

must_be_number_(X, PI) :-
	(	number(X) -> true
	;	throw(error(type_error(number, X), PI))
	).
