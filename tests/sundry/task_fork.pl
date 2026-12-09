% task_fork/0 runs the rest of the clause as a task, with copies of the values its variables have at the fork.
% It used to run only the next goal, and lost the bindings made before it.

:- initialization(main).
:- dynamic(p/1).
:- dynamic(d/1).

report(Name, Got, Expect) :-
	(	Got == Expect
	->	format("~w: ok~n", [Name])
	;	format("~w: FAILED got ~q wanted ~q~n", [Name,Got,Expect])
	).

got(L) :- task_wait, findall(X, p(X), L0), msort(L0, L), retractall(p(_)).

:- ( task_fork, assertz(d(1)), assertz(d(2)), fail ; true ), task_wait.

directive :- findall(X, d(X), L), report(directive, L, [1,2]).

plain_ :- task_fork, assertz(p(1)), assertz(p(2)), assertz(p(3)).
plain :- ( plain_ ; true ), got(L), report(plain, L, [1,2,3]).

bindings_ :- X = 7, task_fork, assertz(p(X)), Y is X + 1, assertz(p(Y)).
bindings :- ( bindings_ ; true ), got(L), report(bindings, L, [7,8]).

shared_ :- X = f(Y), Z = Y, task_fork, Y = 1, assertz(p(X-Z)).
shared :- ( shared_ ; true ), got(L), report(shared, L, [f(1)-1]).

loop :- ( between(1, 5, I), task_fork, assertz(p(I)), fail ; true ), got(L), report(loop, L, [1,2,3,4,5]).

yields_ :- ( task_fork, task_yield, assertz(p(1)), task_yield, assertz(p(2)) ; true ).
from_task :- task_call(yields_), got(L), report(from_task, L, [1,2]).

condition_ :- ( task_fork, assertz(p(c)) -> assertz(p(t)) ; assertz(p(e)) ), true.
condition :- ( condition_ ; true ), got(L), report(condition, L, [c,e,t]).

soft_ :- ( task_fork, member(X, [1,2]), assertz(p(c(X))) *-> assertz(p(t)) ; assertz(p(e)) ), fail.
soft :- ( soft_ ; true ), got(L), report(soft, L, [e,t,t,c(1),c(2)]).

catch_goal_ :- catch(( task_fork, assertz(p(g)) ), _, true), assertz(p(after)).
catch_goal :- ( catch_goal_ ; true ), got(L), report(catch_goal, L, [after,g]).

recovery_ :- catch(throw(y), y, ( task_fork, assertz(p(r)) )), assertz(p(after)).
recovery :- ( recovery_ ; true ), got(L), report(recovery, L, [after,r]).

later_ :- task_fork, ( p(none) -> assertz(p(a)) ; assertz(p(b)) ), member(M, [x,y]), assertz(p(M)), fail.
later :- ( later_ ; true ), got(L), report(later, L, [b,x,y]).

again_ :- ( member(Y, [1,2]), ( task_fork ; true ), member(X, [a,b]), assertz(p(Y-X)), fail ; true ).
again :- again_, got(L), report(again, L, [1-a,1-a,1-b,1-b,2-a,2-a,2-b,2-b]).

runtime_call_ :- G = (task_fork, assertz(p(1)), assertz(p(2))), ( call(G) ; true ), assertz(p(after)).
runtime_call :- runtime_call_, got(L), report(runtime_call, L, [1,2,after]).

runtime_findall_ :- G = (task_fork, assertz(p(f))), findall(x, G, L), assertz(p(L)).
runtime_findall :- runtime_findall_, got(L), report(runtime_findall, L, [[],f]).

runtime_once_ :- G = (task_fork, member(X, [a,b]), assertz(p(X))), ( once(G) ; true ).
runtime_once :- runtime_once_, got(L), report(runtime_once, L, [a]).

empty_ :- task_fork.
empty :- ( empty_ ; true ), catch(got(L), E, L = E), report(empty, L, []).

main :-
	directive, plain, bindings, shared, loop, from_task, condition, soft, catch_goal, recovery,
	later, again, runtime_call, runtime_findall, runtime_once, empty.
