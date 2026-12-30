:- module(atts, [
		op(1199, fx, attribute),
		get_attr/3,
		put_attr/3,
		del_attr/2
	]).

% Compatability. The attribute Module/1 is the caller's, if it declares one.

:- meta_predicate(get_attr(?, :, ?)).
:- meta_predicate(put_attr(?, :, ?)).
:- meta_predicate(del_attr(?, :)).

get_attr(Var, M:Module, Value) :-
	var(Var),
	Access =.. [Module, Value],
	M:get_atts(Var, Access).

put_attr(Var, M:Module, Value) :-
	Access =.. [Module, Value],
	M:put_atts(Var, Access).

del_attr(Var, M:Module) :-
	Access =.. [Module, _],
	(	var(Var) -> M:put_atts(Var, -Access) ; true ).

user:goal_expansion(get_atts(V, M, A), M:get_atts(V, A)).
user:goal_expansion(put_atts(V, M, A), M:put_atts(V, A)).
