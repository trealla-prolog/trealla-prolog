% retract/1 erased a clause as soon as its head matched, before the hook that match woke had run, so a hook refusing
% the match backtracked into retract/1 with the clause already gone. retractall/1 aborted on an attributed variable,
% and once it didn't, it removed clauses whose hook refused them. Both now erase only clauses the hooks accept.

:- use_module(library(freeze)).
:- use_module(library(dif)).
:- use_module(library(when)).
:- use_module(library(lists)).
:- initialization(main).

:- dynamic(d/1).
:- dynamic(e/2).
:- dynamic(r/1).
:- thread_local(tl/1).

reset(L) :- retractall(d(_)), forall(member(X, L), assertz(d(X))).
left(L) :- findall(Z, d(Z), L).

t(dif_one, X-L) :- reset([a,b]), dif(X, a), retract(d(X)), left(L).
t(freeze_all, Xs-L) :- reset([a,b,c]), findall(X, (freeze(X, X \== b), retract(d(X))), Xs), left(L).
t(none_pass, R-L) :- reset([a,b]), ( freeze(X, X == z), retract(d(X)) -> R = succ ; R = failed ), left(L).
t(cut_after, L) :-
	retractall(e(_,_)), assertz(e(1,a)), assertz(e(2,b)),
	freeze(X, X == b), retract(e(_, X)), !,
	findall(K-V, e(K,V), L).
t(rule_form, X-L) :-
	retractall(r(_)), assertz(r(a)), assertz(r(b)),
	dif(X, a), retract((r(X) :- true)),
	findall(Z, r(Z), L).
t(when_one, X-L) :- reset([a,b]), when(nonvar(X), X == b), retract(d(X)), left(L).
t(hook_ok, X-L) :- reset([a,b]), freeze(X, true), retract(d(X)), left(L).
t(module_q, X-L) :- reset([a,b]), dif(X, a), retract(user:d(X)), left(L).
t(body_hook, B-L) :-
	retractall(r(_)), assertz((r(1) :- true)), assertz((r(2) :- write(x))),
	freeze(B, B \== true), retract((r(_) :- B)),
	findall(Z, r(Z), L).
t(throw_hook, R-L) :- reset([a,b]), catch((freeze(X, throw(oops)), retract(d(X))), E, R = E), left(L).
t(self_retract, R-L) :- reset([a,b]), ( freeze(X, retract(d(X))), retract(d(X)) -> R = X ; R = failed ), left(L).
t(det_last, D) :-
	reset([a]), call_cleanup((freeze(X, true), retract(d(X))), D = det),
	( var(D) -> D = nondet ; true ).
t(det_first, D) :-
	reset([a,b]), call_cleanup((freeze(X, true), retract(d(X))), D = det),
	( var(D) -> D = nondet ; true ).
t(backtrack_all, Xs-L) :- reset([a,b,c]), findall(X, (freeze(X, true), retract(d(X))), Xs), left(L).
t(tl_retract, X-L) :-
	retractall(tl(_)), assertz(tl(a)), assertz(tl(b)),
	freeze(X, X == b), retract(tl(X)),
	findall(Z, tl(Z), L).
t(ra_true, L) :- reset([a]), freeze(X, true), retractall(d(X)), left(L).
t(ra_refuse, L) :- reset([a,b]), freeze(X, X == b), retractall(d(X)), left(L).
t(ra_dif, L) :- reset([a,b]), dif(X, a), retractall(d(X)), left(L).
t(ra_wake, L) :- reset([a,b]), freeze(X, (write(woke(X)), write(' '))), retractall(d(X)), left(L).
t(ra_var_first, N-L) :-
	retractall(d(_)), assertz(d(_)), assertz(d(a)), assertz(d(b)),
	freeze(X, X == b), retractall(d(X)),
	findall(Z, d(Z), L0), length(L0, N), exclude(var, L0, L).
t(ra_rules, L) :-
	retractall(r(_)), assertz(r(a)), assertz((r(b) :- true)), assertz((r(c) :- fail)),
	dif(X, b), retractall(r(X)),
	findall(Z, clause(r(Z), _), L).
t(ra_module, L) :- reset([a,b]), dif(X, a), retractall(user:d(X)), left(L).
t(ra_unbound, R) :- reset([a,b]), freeze(X, X == b), retractall(d(X)), ( var(X) -> R = unbound ; R = X ).
t(ra_throw, R-L) :- reset([a,b]), catch((freeze(X, throw(oops)), retractall(d(X))), E, R = E), left(L).
t(ra_thread_local, L) :-
	retractall(tl(_)), assertz(tl(a)), assertz(tl(b)),
	freeze(X, X == b), retractall(tl(X)),
	findall(Z, tl(Z), L).

main :-
	forall(
		member(N, [dif_one, freeze_all, none_pass, cut_after, rule_form, when_one, hook_ok, module_q, body_hook,
			throw_hook, self_retract, det_last, det_first, backtrack_all, tl_retract, ra_true, ra_refuse, ra_dif, ra_wake,
			ra_var_first, ra_rules, ra_module, ra_unbound, ra_throw, ra_thread_local]),
		( ( catch(t(N, R), E, R = caught(E)) -> true ; R = false ), write(N: R), nl )).
