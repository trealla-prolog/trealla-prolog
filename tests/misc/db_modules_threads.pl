% Threads in different modules changing one predicate. A change took the lock of the module it was made from, not of the
% predicate's own, so two could be made at once: most of 80,000 asserts were lost, and retract/1 went round a
% broken chain for ever. And erase/1 took no lock, so two threads could both erase a clause. assertz/2 used its clause
% after another thread could free it, a file was loaded without the lock, and dynamic/1 made predicates so too.

:- initialization(main).
:- use_module(library(assoc)).
:- use_module(library(sandbox)).

:- dynamic(job/1).
:- dynamic(took/2).
:- dynamic(sum/2).
:- dynamic(ma:here/1).
:- dynamic(mb:here/1).
:- dynamic(b/2).
:- dynamic(t/1).
:- dynamic(rl/1).
:- dynamic(stop/0).
:- dynamic(used/2).

% Modules' own copies of the loops, over user's predicates, so that each runs with its own module.

in_modules(H, B) :- forall(member(M, [ma,mb,mc]), assertz(M:(H :- B))).

:- in_modules(add(_, 0), !).
:- in_modules(add(I, N), (assertz(user:job(I-N)), N1 is N-1, add(I, N1))).
:- in_modules(take(I, N), (retract(user:job(J)), !, assertz(user:took(I, J)), N1 is N+1, take(I, N1))).
:- in_modules(take(_, _), true).
:- in_modules(front(_, 0), !).
:- in_modules(front(I, N), (asserta(user:job(I-N)), retract(user:job(I-N)), N1 is N-1, front(I, N1))).

add(_, 0) :- !.
add(I, N) :- assertz(job(I-N)), N1 is N-1, add(I, N1).
take(I, N) :- retract(job(J)), !, assertz(took(I, J)), N1 is N+1, take(I, N1).
take(_, _).

% Each asserts into the other's module: with a lock taken for both, they could wait for each other for ever.

cross(_, _, 0) :- !.
cross(A, B, N) :- A:assertz(B:here(N)), N1 is N-1, cross(A, B, N1).

% The clauses erased, by every thread at once: only one is told it erased each.

erase_all(I) :-
	forall(clause(b(k(_), N), true, R), ( erase(R) -> assertz(sum(I, N)) ; true )).

% The first clause into a module makes it.

new_modules(I) :- forall(between(1, 400, K), ( atomic_concat(new_, K, M), assertz(M:n(I)) )).

% The clauses a file's predicate has from elsewhere go back after it is loaded again.

kept(N) :-
	File = 'tmp_db_kept.pl', open(File, write, S), write(S, ':- dynamic(k/1).\nk(file).\n'), close(S), consult(File),
	forall(between(1, 1000, I), assertz(k(old(I)))),
	run([forall(between(1, 30000, I), assertz(k(new(I)))), forall(between(1, N, _), consult(File))]),
	delete_file(File).

declare(I) :- forall(between(1, 2000, K), ( atomic_concat(decl_, K, P), dynamic(P/1), H =.. [P,I], assertz(H) )).

with_ref(N) :- forall(between(1, N, I), ( assertz(job(I), R), R \== I )), assertz(stop).
take_all :- repeat, ( stop -> Last = true ; Last = fail ), ( retract(job(_)), fail ; Last ), !.

% Rules, as loading a file goes over those of its module.

rules :- repeat, ( between(1, 20, I), assertz((rl(I) :- I > 0, true)), fail ; retract((rl(_) :- _)), fail ; stop ), !.

load(N) :-
	File = 'tmp_db_modules.pl',
	open(File, write, S), format(S, "loaded(1).~n", []), close(S),
	catch(forall(between(1, N, _), consult(File)), E, ( print(E), nl )),
	delete_file(File), assertz(stop).

into(M, I) :- repeat, ( between(1, 50, K), assertz(M:f(K, I)), fail ; stop ), !.
destroy(M, N) :- forall(between(1, N, _), '$destroy_module'(M)), assertz(stop).

into_declared(M) :- repeat, ( dynamic(M:g/1), dynamic(M:h/2), assertz(M:g(1)), fail ; stop ), !.

% One name for the temporary module of more than one thread: all but one can be told it isn't theirs to make.

temporary(T, N) :-
	forall(between(1, N, I), (
		repeat,
		catch(
			in_temporary_module(tmp_db_module, assertz(mine(I)), ( findall(X, retract(mine(X)), L), L == [I], assertz(user:sum(T, I)) )),
			error(permission_error(create, _, _), _), fail), !
	)).

import(I) :- use_module(library(assoc)), list_to_assoc([a-I], A), get_assoc(a, A, I).

% A thread that looks for a module as another destroys some can miss it, and must look again before making it.

made_meanwhile(M, I) :- forall(between(1, 30, K), assertz(M:f(I, K))).
round(R) :-
	findall(T, ( between(1, 30, I), atomic_concat(R, I, N), atomic_concat(gone_, N, T), '$create_module'(T) ), Ts),
	atomic_concat(kept_, R, M), assertz(M:f(0)),
	run([forall(member(T, Ts), '$destroy_module'(T)), made_meanwhile(M, 1), made_meanwhile(M, 2), made_meanwhile(M, 3)]),
	findall(I-K, M:f(I, K), L), length(L, N),
	( N =:= 90 -> true ; write(lost(R, N)), nl ).

% Many modules imported into one by several threads, with the operators they export.

exporter(I) :-
	atomic_concat(used_, I, M), assertz(used(I, M)),
	format(atom(T), ":- module(~w, [p~w/1, op(700, xfx, ~w)]).~np~w(~w).", [M, I, M, I, I]), load_text(T, []).
use(Into, R) :- forall(( used(I, M), I mod 4 =:= R ), Into:use_module(M)).
use_all(K) :-
	atomic_concat(into_, K, M), assertz(M:own(K)),
	run([use(M, 0), use(M, 1), use(M, 2), use(M, 3)]),
	forall(( used(I, U), atomic_concat(p, I, P), G =.. [P,I] ), (
		( catch(M:G, _, fail) -> true ; write(M-lost(P)), nl ),
		( M:current_op(700, xfx, U) -> true ; write(M-lost_op(U)), nl ) )).

safe(M, I) :- atomic_concat(sb_, I, M0), format(string(T), "f(~w).", [M]), safe_load(M0, string(T), []).

% Two threads that load a module at once each fill one of their own, and a file that isn't there leaves no other's empty.

same_file(File) :- use_module(File).
make_module(File) :-
	open(File, write, S), write(S, ':- module(tmp_same_file, [p1/1,all/1]).\n'),
	forall(between(1, 60, I), format(S, "p~d(~d).~n", [I, I])),
	write(S, 'all(N) :- p1(1), p60(60), N = 60.\n'), close(S).

% A clause of lib's that many threads run at once, for different modules, looks its goal up for each.

:- dynamic(once_run/2).
lib:in(M, G) :- M:(G, true).
shared(N) :- forall(between(1, N, I), assertz((once_run(I, M) :- lib:in(M, own(M))))).
run_shared(M, N) :- forall(between(1, N, K), ( once_run(K, M) -> true ; assertz(sum(M, K)) )).
ma:own(ma).
mb:own(mb).

run(Gs) :-
	(	current_prolog_flag(threads, true) ->
		findall(T, ( member(G, Gs), thread_create(G, T, []) ), Ts),
		forall(member(T, Ts), ( thread_join(T, S), ( S == true -> true ; writeq(S), nl ) ))
	;	forall(member(G, Gs), G)
	).

% Those that wait for the last of them need threads.

threaded(Gs) :- retractall(stop), ( current_prolog_flag(threads, true) -> run(Gs) ; last(Gs, G), G, retractall(job(_)) ).

report(What, L) :-
	length(L, N), sort(L, S), length(S, U),
	format("~w: ~d, ~d of them different~n", [What, N, U]).

t(erase) :-
	forall(between(1, 5000, I), ( K is I mod 7, assertz(b(k(K), I)) )),
	run([erase_all(1), erase_all(2), erase_all(3), erase_all(4)]),
	findall(I, sum(_, I), L), report(erase, L).
t(assert) :-
	run([add(1, 20000), ma:add(2, 20000), mb:add(3, 20000), mc:add(4, 20000)]),
	findall(J, job(J), L), report(assert, L).
t(retract) :-
	run([take(1, 0), ma:take(2, 0), mb:take(3, 0), mc:take(4, 0)]),
	findall(J, took(_, J), L), report(retract, L),
	findall(J, job(J), Left), report(left, Left).
t(front) :-
	run([add(1, 5000), ma:front(2, 5000), mb:front(3, 5000)]),
	findall(J, job(J), L), report(front, L).
t(cross) :-
	run([cross(ma, mb, 10000), cross(mb, ma, 10000)]),
	findall(J, ma:here(J), L1), findall(J, mb:here(J), L2), report(ma, L1), report(mb, L2).
t(kept) :-
	kept(40), findall(I, k(old(I)), L), report(kept, L).
t(new_modules) :-
	run([new_modules(1), new_modules(2), new_modules(3), new_modules(4)]),
	findall(K-I, ( between(1, 400, K), atomic_concat(new_, K, M), M:n(I) ), L), report(new_modules, L).
t(declare) :-
	run([declare(1), declare(2), declare(3), declare(4)]),
	findall(K-I, ( between(1, 2000, K), atomic_concat(decl_, K, P), H =.. [P,I], H ), L), report(declare, L).
t(reference) :-
	retractall(job(_)),
	threaded([take_all, take_all, with_ref(30000)]),
	findall(J, job(J), L), report(reference, L).
t(load) :-
	threaded([rules, rules, load(600)]),
	findall(J, loaded(J), L), report(load, L).
t(destroy) :-
	threaded([into(sh, 1), into(sh, 2), destroy(sh, 2000)]), write('destroy: done'), nl.
t(declare_destroyed) :-
	threaded([into_declared(sh), into_declared(sh), destroy(sh, 1000)]), write('declare_destroyed: done'), nl.
t(temporary) :-
	retractall(sum(_, _)), run([temporary(1, 1000), temporary(2, 1000)]),
	findall(T-I, sum(T, I), L), report(temporary, L).
t(import) :-
	run([import(1), import(2), import(3), import(4)]), write('import: done'), nl.
t(made_meanwhile) :-
	forall(between(1, 400, R), round(R)), write('made_meanwhile: done'), nl.
t(use) :-
	forall(between(1, 40, I), exporter(I)), forall(between(1, 100, K), use_all(K)), write('use: done'), nl.
t(sandbox) :-
	forall(between(1, 100, I), run([safe(1, I), safe(2, I), safe(3, I)])), write('sandbox: done'), nl.
t(same_file) :-
	File = 'tmp_db_same_file.pl', make_module(File),
	run([same_file(File), same_file(File)]), delete_file(File),
	use_module(tmp_same_file), tmp_same_file:all(N), findall(X, tmp_same_file:p1(X), L), write(same_file(N, L)), nl.
t(missing_file) :-
	forall(between(1, 100, K), (
		atomic_concat(missing_, K, M), open('tmp_db_there.pl', write, S), write(S, 'there(1).\n'), close(S),
		run([catch(consult(M:'tmp_db_there.pl'), _, true), catch(consult(M:'tmp_db_none.pl'), _, true)]),
		( catch(M:there(1), _, fail) -> true ; write(M-lost), nl )
	)), delete_file('tmp_db_there.pl'), write('missing_file: done'), nl.
t(shared) :-
	retractall(sum(_, _)), shared(20000),
	run([run_shared(ma, 20000), run_shared(mb, 20000), run_shared(ma, 20000), run_shared(mb, 20000)]),
	findall(K, sum(_, K), L), report(not_shared, L).

main :- forall(clause(t(T), _), t(T)).
