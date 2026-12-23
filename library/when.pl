/**
Provides the predicate `when/2`.
*/

:- module(when, [when/2]).

:- use_module(library(atts)).
:- use_module(library(dcgs)).
:- use_module(library(lists)).
:- use_module(library(lambda)).

:- use_module(library(format)).
:- use_module(library(debug)).

:- attribute when_list/1.

:- meta_predicate(when(+, 0)).

%% when(Condition, Goal).
%
% Executes Goal when Condition becomes true.
% Condition may consist of `ground(T)`, `nonvar(T)`, `C1,C2`, `C1;C2`.
when(Condition, Goal) :-
    (   when_condition(Condition) ->
        pending(Done),
        when_(Condition, Goal, Done)
    ;   throw(error(domain_error(when_condition, Condition),_))
    ).

% Done tells this when/2 from others alike, and its variable is bound once Goal
% is run, as one unification may wake it by several variables. Made by a call of
% its own, that variable is a global one: kept in an attribute, one of when/2's
% would keep its frame.
pending(done(_)).

when_(Condition, Goal, Done) :-
    (   Condition ->
        Done = done(true),
        Goal
    ;   term_variables(Condition, Vars),
        maplist(
            [Goal, Condition, Done]+\Var^(
                get_atts(Var, when_list(Whens0)) ->
                Whens = [when(Condition, Goal, Done) | Whens0],
                put_atts(Var, when_list(Whens))
            ;   put_atts(Var, when_list([when(Condition, Goal, Done)]))
            ),
            Vars
        )
    ).

when_condition(Cond) :-
    % Should this be delayed?
    var(Cond), !, throw(error(instantiation_error,when_condition/1)).
when_condition(ground(_)).
when_condition(nonvar(_)).
when_condition((A, B)) :-
    when_condition(A),
    when_condition(B).
when_condition((A ; B)) :-
    when_condition(A),
    when_condition(B).

remove_goal([], _, []).
remove_goal([G0|G0s], Goal, Goals) :-
    (   G0 == Goal ->
        remove_goal(G0s, Goal, Goals)
    ;   Goals = [G0|Goals1],
        remove_goal(G0s, Goal, Goals1)
    ).

vars_remove_goal(Vars, Goal) :-
    maplist(
        Goal+\Var^(
            get_atts(Var, when_list(Whens0)) ->
            remove_goal(Whens0, Goal, Whens),
            (   Whens = [] ->
                put_atts(Var, -when_list(_))
            ;   put_atts(Var, when_list(Whens))
            )
        ;   true
        ),
        Vars
    ).

reinforce_goal(When, when:wake(When)).

wake(When) :-
    When = when(Condition, Goal, Done),
    (   Done == done(true) ->
        true
    ;   term_variables(Condition, Vars),
        vars_remove_goal(Vars, When),
        when_(Condition, Goal, Done)
    ).

verify_attributes(Var, Value, Goals) :-
    (   get_atts(Var, when_list(Whens)) ->
        (   var(Value) ->
            (   get_atts(Value, when_list(WhensValue)) ->
                append(Whens, WhensValue, WhensNew),
                put_atts(Value, when_list(WhensNew))
            ;   put_atts(Value, when_list(Whens))
            ),
            Goals = []
        ;   maplist(reinforce_goal, Whens, Goals)
        )
    ;   Goals = []
    ).

gather_when_goals([], _) --> [].
gather_when_goals([When|Whens0], Var) -->
    { When = when(Condition, Goal, _) },
    ( { term_variables(Condition, [V0|_]), Var == V0 } ->
        [when:when(Condition, Goal)]
    ;   []
    ),
    % Twice there if two of its variables were made one.
    { remove_goal(Whens0, When, Whens) },
    gather_when_goals(Whens, Var).

attribute_goals(Var) -->
    { get_atts(Var, when_list(Whens)) },
    gather_when_goals(Whens, Var),
    { put_atts(Var, -when_list(_)) }.
