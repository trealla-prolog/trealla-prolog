:- module(freeze, [freeze/2, frozen/2]).

/** Provides the constraint `freeze/2`.
*/

:- use_module(library(atts)).
:- use_module(library(dcgs)).

:- meta_predicate(freeze(-, 0)).

:- attribute(frozen/1).

verify_attributes(Var, Other, Goals) :-
        get_atts(Var, frozen(Fa)), !,       % are we involved?
        (   var(Other) ->                   % must be attributed then
            (   get_atts(Other,  frozen(Fb)) % has a pending goal?
            ->  put_atts(Other,  frozen((call(Fb),call(Fa)))) % rescue conjunction
            ;   put_atts(Other,  frozen(Fa)) % rescue the pending goal
            ),
            Goals = []
        ;   Goals = [Fa]
        ).
verify_attributes(_, _, []).

%% freeze(Var, Goal)
%
%  Schedules Goal to be executed when Var is instantiated. This can
%  be useful to observe the exact moment a variable becomes bound to a
%  more concrete term, for example when creating animations of search
%  processes. Higher-level constructs such as `phrase_from_file/2` can
%  also be implemented with `freeze/2`, by scheduling a goal that
%  reads additional data from a file as soon as it is needed.

% The attribute goes on X itself: binding X to a fresh attributed
% variable left the toplevel answering T = _A, freeze:freeze(_B,G).
freeze(X, Goal) :-
    (   var(X) ->
        (   get_atts(X, frozen(G0)) ->
            put_atts(X, frozen((call(G0),call(Goal))))
        ;   put_atts(X, frozen(Goal))
        )
    ;   call(Goal)
    ).

attribute_goals(Var) -->
    { get_atts(Var, frozen(Goals)),
      put_atts(Var, -frozen(_)) },
    frozen_goals(Goals, Var).

% One freeze/2 goal per frozen goal, as SWI writes them: running them again rebuilds the same call/1 conjunction.
frozen_goals(Goals, Var) -->
    (   { nonvar(Goals), Goals = (call(G1),call(G2)) } ->
        frozen_goals(G1, Var),
        frozen_goals(G2, Var)
    ;   [freeze:freeze(Var, Goals)]
    ).

%% frozen(Var, Goal)

:- use_module(library(lists)).

:- help(freeze(-var,+goal), [iso(false)]).
:- help(frozen(@term,-goal), [iso(false)]).

% Taking a variable's goals takes its attributes, and changes those of others its goals share, so it is undone, in
% findall/3. What that gives is a copy: All gives its variables back.

frozen(Term, Goal) :-
	term_variables(Term, Vs),
	reached_vars_(Vs, Vs, All),
	findall(All-Gs0, once(( term_attributed_variables_(Term, AVs), collect_goals_(AVs, [], Gs0) )), [All1-Gs]),
	same_vars_(All, All1),
	( Gs = [] ->
		Goal = true
	;
		flatten(Gs, Gs2),
		list_to_conjunction(Gs2, Fresh),
		Fresh = Goal
	).

% All0 and the variables met by way of the attributes of those of Vs

reached_vars_([], All, All).
reached_vars_([V|Vs], All0, All) :-
	attributes_of_([V|Vs], Atts),
	term_variables(All0-Atts, All1),
	append(All0, New, All1),
	reached_vars_(New, All1, All).

attributes_of_([], []).
attributes_of_([V|Vs], [Atts|AttsList]) :-
	( get_atts(V, Atts) -> true ; Atts = [] ),
	attributes_of_(Vs, AttsList).

% But one that was bound on the way, as those library(clpz) marks a propagator with, is not

same_vars_([], []).
same_vars_([V|Vs], [V1|Vs1]) :-
	( var(V1) -> V = V1 ; true ),
	same_vars_(Vs, Vs1).

list_to_conjunction(List0, T) :-
	reverse(List0, List),
	toconjunction_(List, true, T).

toconjunction_([], In, In).
toconjunction_([H|T], true, Out) :- !,
	Out2 = H,
	toconjunction_(T, Out2, Out).
toconjunction_([H|T], In, Out) :-
	Out2 = (H, In),
	toconjunction_(T, Out2, Out).

conjunction_to_list(T, List) :-
	tolist_(T, List).

tolist_((T1,T2), [T1|Rest]) :- !,
	tolist_(T2, Rest).
tolist_(T, [T|[]]).

:- help(list_to_conjunction(?list,?list), [iso(false), desc('Does as it says.')]).
