:- module(actors, [
	actor_spawn/2,
	actor_spawn/3,
	actor_self/1,
	actor_send/2,
	actor_recv/1,
	actor_recv/2,
	actor_link/1,
	actor_unlink/1,
	actor_monitor/2,
	actor_demonitor/1,
	actor_demonitor/2,
	actor_flag/2,
	actor_exit/2,
	actor_call/3,
	actor_call/4,
	actor_reply/2,
	actor_register/2,
	actor_unregister/1,
	actor_whereis/2,
	actor_alive/1,
	actor_property/2,
	actor_send_after/4,
	actor_cancel_timer/1,
	supervisor_start/2,
	supervisor_start/3,
	supervisor_stop/1,
	supervisor/2,
	supervisor_start_child/3,
	supervisor_terminate_child/2,
	supervisor_children/2
	]).

% Actors with one kind of Pid, a task id, whether the actor is a task (the
% default) or has a thread of its own (thread(true)), so one supervisor can
% watch both. Erlang's rules: links are two-way and a monitor one-way, and
% an actor that does not trap exits dies when a linked one dies abnormally,
% with the same reason. Only a goal that succeeded is a normal end. A query
% this library did not spawn, such as a directive or a thread's own goal,
% cannot be made to die, so it always hears of a linked death as a message.
%
% Once library(actors/webnodes) has given the process a node name, every Pid
% handed out is Id@Node, and an integer is still taken. Facts keep task ids.

:- use_module(library(lists)).

:- op(200, xfx, @).

:- dynamic('$actor_thread'/2).		% Pid is a thread actor, of thread T
:- dynamic('$actor_trap'/1).		% Pid traps exits
:- dynamic('$actor_link'/2).		% when A dies, tell B
:- dynamic('$actor_monitor'/3).	% Target, Ref, Watcher
:- dynamic('$actor_watch'/3).		% Watcher, Target, Ref: the monitors a watcher holds
:- dynamic('$actor_exit_reason'/2).	% why an actor dies once an exit signal has reached it, first one wins
:- dynamic('$actor_reason'/2).		% how a thread actor's goal ended
:- dynamic('$actor_name'/2).		% Name, Pid
:- dynamic('$actor_named'/2).		% Pid, Name: the name a Pid holds, for its death to drop
:- dynamic('$node_owed'/3).		% Pid, Tag, From: a spawn from another node's From, its reply not yet sent

% Each fact naming a Pid goes in after '$task_actor_facts'(Pid) marks it, so
% a task actor that none names, as most are, dies without the database. Its
% kind is kept on its query by '$task_create_actor'/3, so it needs no fact.

% Held while a link is added, so actors of two threads linking each other
% at once make one link. Actors of one thread need only sig_atomic/1.

:- initialization(catch(mutex_create(_, [alias('$actor_links')]), _, true)).

actor_self(Pid) :- task_self(Id), '$actor_pid'(Id, Pid).

% As in Erlang, a send to an actor that has ended succeeds and is dropped,
% but one to a name nobody holds is an error. One to another node goes to
% '$actor_remote'/1, which drops it if the node can't be reached.

actor_send(P, Msg) :-
	(	integer(P) -> catch(task_send(P, Msg), error(existence_error(task, _), _), true)
	;	'$actor_send'(P, Msg)
	).

'$actor_send'(P, Msg) :-
	'$actor_may'(send, P, actor_send/2),
	'$actor_may_ask'(P, Msg, actor_send/2),
	(	nonvar(P), P = X@Node
	->	'$actor_node'(Node, Where, actor_send/2),
		(	Where == self
		->	'$actor_resolve_here'(X, P, Pid, actor_send/2),
			'$actor_send_id'(Pid, Msg)
		;	'$actor_remote_target'(X, P, actor_send/2),
			'$actor_remote'(send(P, Msg), Node, actor_send/2)
		)
	;	'$actor_resolve'(P, Pid, actor_send/2),
		'$actor_send_id'(Pid, Msg)
	).

% A send '$actor_may'/3 has let through: one by name may reach an actor of no sandbox from one in a sandbox.

'$actor_send_id'(Pid, Msg) :-
	catch('$task_send_named'(Pid, Msg), error(existence_error(task, _), _), true).

% A sandboxed actor may act only on what its sandbox may reach, as library(actors/webnodes) says through
% '$actor_remote'/1: by Pid, its own sandbox's actors; by name, the names on its list, to send, call or monitor; on
% another node, a connected peer of its own sandbox. Else permission_error(access, actor, P). One in no sandbox, or on
% its death path, isn't checked. By Pid, a send is checked in C too.

'$actor_may'(Op, P, Ctx) :-
	(	'$task_sandboxed'(Tag)
	->	'$actor_target_kind'(P, K, Ctx),
		(	'$actor_sandbox_may'(K, Tag, Op) -> true
		;	throw(error(permission_error(access, actor, P), Ctx))
		)
	;	true
	).

% A supervisor's request from an actor of a sandbox, which reaches no supervisor by Pid but its sandbox's: one by name
% is the node's, which would start any goal as the node's own code, or stop its children. Nor, by name, a message the
% holder would take for the library's own ('$actor_msg_kind'/2), as a reply to a call it waits on.

'$actor_may_ask'(P, Msg, Ctx) :-
	(	'$task_sandboxed'(_)
	->	(	'$sup_request'(Msg) -> throw(error(permission_error(send, supervisor_request, Msg), Ctx))
		;	'$actor_target_kind'(P, name(_), Ctx), \+ '$actor_own_msg'(Msg) -> throw(error(permission_error(send, message, Msg), Ctx))
		;	true
		)
	;	true
	).

'$actor_own_msg'(Msg) :-
	'$actor_msg_kind'(Msg, K),
	(	K == plain -> true
	;	K = call(P), actor_self(Me), task_self(Id), (P == Me ; P == Id)
	).

% What a message from a sender not trusted would pass for (library(actors/webnodes) asks for a peer's): plain; a call,
% call(P), whose reply goes to P; an answer to a call or a monitor under Ref, answer(Ref), which only the callee's side
% may give; or refused: a supervisor's request, a call with no From to reply to, which would end the server that
% answers it, an exit signal as a trapping actor takes it, or another '$' term of the library's, as a node request's
% answer or a server's stop.

'$actor_msg_kind'(Msg, K) :-
	(	var(Msg) -> K = plain
	;	'$sup_request'(Msg) -> K = refused
	;	Msg = '$call'(F, _) -> ( nonvar(F), F = '$from'(P, _) -> K = call(P) ; K = refused )
	;	Msg = '$reply'(Ref, _) -> K = answer(Ref)
	;	Msg = down(Ref, _, _), ( var(Ref) ; Ref = '$ref'(_, _) ) -> K = answer(Ref)
	;	Msg = exit(P, _), ( var(P) ; integer(P) ; P = _@_ ) -> K = refused
	;	Msg = '$gen_cast'(_) -> K = plain
	;	functor(Msg, N, _), atom(N), sub_atom(N, 0, 1, _, '$') -> K = refused
	;	K = plain
	).

'$sup_request'(Msg) :-
	nonvar(Msg),
	(	Msg == '$sup_stop' -> true
	;	Msg = '$call'(_, R), nonvar(R), ( R = '$sup_start_child'(_) ; R = '$sup_terminate_child'(_) ) -> true
	).

'$actor_target_kind'(P, K, Ctx) :-
	(	integer(P) -> K = pid(P)
	;	var(P) -> throw(error(instantiation_error, Ctx))
	;	atom(P) -> K = name(P)
	;	P = X@Node
	->	'$actor_node'(Node, Where, Ctx),
		(	Where == other -> K = node(Node)
		;	integer(X) -> K = pid(X)
		;	atom(X) -> K = name(X)
		;	var(X) -> throw(error(instantiation_error, Ctx))
		;	throw(error(type_error(integer, P), Ctx))
		)
	;	throw(error(type_error(integer, P), Ctx))
	).

'$actor_sandbox_may'(pid(Id), _, _) :- catch('$task_may_reach'(Id), error(_, _), fail).
'$actor_sandbox_may'(name(N), Tag, Op) :- memberchk(Op, [send, call, monitor]), '$actor_sandbox'(name(Tag, N)).
'$actor_sandbox_may'(node(Node), Tag, _) :- '$actor_sandbox'(peer(Tag, Node)).

'$actor_sandbox'(Q) :- catch('$actor_remote'(sandbox(Q)), error(_, _), fail).

% What library(actors/webnodes) does for a Pid on another node: send(Pid, Msg).
% With no clause for it, no other node can be reached.

:- multifile('$actor_remote'/1).

'$actor_remote'(Op, Node, Ctx) :-
	'$actor_remote_ok'(Node, Ctx),
	(	'$actor_remote'(Op) -> true
	;	throw(error(existence_error(node, Node), Ctx))
	).

'$actor_remote_ok'(Node, Ctx) :-
	(	predicate_property('$actor_remote'(_), number_of_clauses(N)), N > 0 -> true
	;	throw(error(existence_error(node, Node), Ctx))
	).

'$actor_remote_target'(X, P, Ctx) :-
	(	integer(X) -> true
	;	atom(X) -> true
	;	var(X) -> throw(error(instantiation_error, Ctx))
	;	throw(error(type_error(integer, P), Ctx))
	).

actor_recv(Msg) :- task_recv(Msg, []).

% As task_recv/2, but from(Pid) takes and gives Pids as users see them.

actor_recv(Msg, Opts) :- '$actor_recv'(Msg, Opts).

actor_spawn(Goal, Pid) :- actor_spawn(Goal, Pid, []).

actor_spawn(Goal, Pid, Opts) :-
	must_be(list, Opts),
	'$actor_spawn_route'(Opts, Route),
	'$actor_spawn_by'(Route, Goal, Pid, Opts).

% How actor_spawn/3 makes the actor, by '$actor_spawn_route'/2: a task actor; one of a sandbox's; or as node(N) or
% thread(true) asks, else a task actor.

'$actor_spawn_by'(task, Goal, Pid, Opts) :-
	'$actor_spawn_task'(Goal, Pid, Opts).
'$actor_spawn_by'(sandboxed, Goal, Pid, Opts) :-
	'$task_sandboxed'(Tag),
	'$actor_spawn_sandboxed'(Tag, Goal, Pid, Opts).
'$actor_spawn_by'(options, Goal, Pid, Opts) :-
	(	memberchk(node(N), Opts), '$actor_node'(N, other, actor_spawn/3)
	->	'$actor_spawn_node'(Goal, Pid, Opts, N)
	;	memberchk(thread(true), Opts)
	->	'$actor_spawn_thread'(Goal, Pid, Opts)
	;	'$actor_spawn_task'(Goal, Pid, Opts)
	).

% A sandboxed actor's spawn: a task actor here, in its sandbox, with no options but link(true), monitor(Ref) and
% trap_exit(true), counted under its peer's max_spawns, else resource_error(max_spawns). library(actors/webnodes)
% holds a place for it under Key, and records the new actor before it can run, or gives the place back. With no node
% there is no peer to count it. Signals and limits wait till all is done, so none can leave a place held or the new
% actor unrecorded. Pid and a monitor's Ref are bound after that: bound inside, a variable whose constraint refused
% the binding, as dif/2's may, would leave the actor made but held for ever, and its place taken.

'$actor_spawn_sandboxed'(Tag, Goal, Pid, Opts) :-
	( var(Pid) -> true ; throw(error(type_error(var, Pid), actor_spawn/3)) ),
	'$actor_sandbox_opts'(Opts, Opts1),
	(	\+ '$node_name'(_)
	->	'$actor_spawn_task'(Goal, Pid1, Opts1)
	;	task_self(Me),
		'$actor_ref'(Key),
		sig_atomic('$actor_spawn_counted'(Tag, Me, Key, Goal, Pid1, Opts1))
	),
	Pid = Pid1,
	Opts = Opts1.

'$actor_spawn_counted'(Tag, Me, Key, Goal, Pid, Opts) :-
	(	'$actor_sandbox'(room(Tag, Me, Key)) -> true
	;	throw(error(resource_error(max_spawns), actor_spawn/3))
	),
	catch('$task_create_actor'('$actor_task_body'(Goal), Id, Pid), E, ('$actor_sandbox'(release(Key, Me)), throw(E))),
	'$actor_held'(Id, ('$actor_sandbox'(made(Key, Me, Id)), '$actor_spawn_opts'(Id, Opts))).

% A sandboxed spawn's options as the spawn takes them: as given, but a monitor's Ref a new variable.

'$actor_sandbox_opts'([], []).
'$actor_sandbox_opts'([O|Os], [O1|Os1]) :-
	(	nonvar(O), O = monitor(_) -> O1 = monitor(_)
	;	( O == link(true) ; O == trap_exit(true) ) -> O1 = O
	;	throw(error(permission_error(spawn, option, O), actor_spawn/3))
	),
	'$actor_sandbox_opts'(Os, Os1).

:- meta_predicate(actor_spawn(0,-)).
:- meta_predicate(actor_spawn(0,-,+)).

% A task actor starts with signals held, so even a cancel before its first
% goal waits until it is inside its catcher, and on no queue until
% '$task_release', so it can't run, let alone die, before its name, link or
% monitor is in, even while the spawner waits for '$actor_links'.

'$actor_spawn_task'(Goal, Pid, Opts) :-
	sig_atomic((
		'$task_create_actor'('$actor_task_body'(Goal), Id, Pid),
		'$actor_held'(Id, '$actor_spawn_opts'(Id, Opts))
	)).

% G for the actor Id, made held, which then may run whatever G does: one cancelled by G runs into its death path.

'$actor_held'(Id, G) :-
	(	catch(G, E, ('$task_release'(Id), throw(E)))
	->	'$task_release'(Id)
	;	'$task_release'(Id),
		fail
	).

% A thread actor sends its id and waits for '$actor_go', so the same holds.

'$actor_spawn_thread'(Goal, Pid, Opts) :-
	( var(Pid) -> true ; throw(error(uninstantiation_error(Pid), actor_spawn/3)) ),
	'$actor_thread_made'(Goal, Id),
	'$actor_spawn_opts'(Id, Opts),
	task_send(Id, '$actor_go'),
	'$actor_pid'(Id, Pid).

'$actor_thread_made'(Goal, Id) :-
	task_self(Me),
	'$actor_ref'(Ref),
	'$set_actors_spawned',
	thread_create('$actor_thread_body'(Goal, Me, Ref), T, [detached(true), at_exit('$actor_thread_died')]),
	task_recv('$actor_tid'(Ref, Id), []),
	'$task_actor_facts'(Id),
	assertz('$actor_thread'(Id, T)).

% A spawn on another node goes to '$actor_remote'/1, which raises if it can't be made there.

'$actor_spawn_node'(Goal, Pid, Opts, N) :-
	( var(Pid) -> true ; throw(error(uninstantiation_error(Pid), actor_spawn/3)) ),
	task_self(Me),
	( nonvar(Goal), Goal = user:G -> true ; G = Goal ),	% the other node's user, or its sandbox for us
	'$actor_remote'(spawn(Me, G, Opts, N, Pid), N, actor_spawn/3).

% For library(actors/webnodes): Goal spawned for From, an actor on another node, as actor_spawn/3 spawns it with Opts,
% but linked to From by link(true) and monitored by it with monitor(Ref). Tag, the hook's own, is owed to From till
% the actor's first act or its death path hands it back, whichever comes first. Check is called once the facts are in
% and before the actor runs; if it fails they are taken back, the actor is cancelled, and this fails. The name goes in
% last, so nothing can reach a thread actor by it before its facts are; a name already held takes them back too, and
% raises. A thread actor killed by its name before '$actor_go' has had its death path, which sent the reply.

'$actor_spawn_for'(Goal, Opts, From, Tag, Check, Id) :-
	G = '$actor_spawned'(Tag, From, Goal),
	(	memberchk(thread(true), Opts)
	->	'$actor_thread_made'(G, Id),
		'$actor_for_opts'(Id, Opts, From, Tag, Check),
		catch(task_send(Id, '$actor_go'), error(existence_error(_, _), _), true)
	;	sig_atomic((
			'$task_create_actor'('$actor_task_body'(G), Id, _),
			'$actor_held'(Id, '$actor_for_opts'(Id, Opts, From, Tag, Check))
		))
	).

'$actor_for_opts'(Id, Opts, From, Tag, Check) :-
	'$task_actor_facts'(Id),
	( memberchk(trap_exit(true), Opts) -> assertz('$actor_trap'(Id)) ; true ),
	assertz('$node_owed'(Id, Tag, From)),
	( memberchk(link(true), Opts) -> assertz('$actor_link'(Id, From)) ; true ),
	( memberchk(monitor(MRef), Opts) -> assertz('$actor_monitor'(Id, MRef, From)) ; true ),
	( call(Check) -> true ; '$actor_for_undo'(Id, From), fail ),
	(	memberchk(name(N), Opts)
	->	catch(actor_register(N, Id), E, ('$actor_for_undo'(Id, From), throw(E)))
	;	true
	).

'$actor_for_undo'(Id, From) :-
	retractall('$node_owed'(Id, _, _)),
	retractall('$actor_link'(Id, From)),
	retractall('$actor_monitor'(Id, _, From)),
	'$actor_kind'(Id, K),
	'$actor_cancel'(K, Id).

% The first act of an actor spawned for another node: the reply, unless its death path has sent it. Signals are held
% from taking the reply to sending it, so a cancel can't come between and lose it.

'$actor_spawned'(Tag, From, Goal) :-
	task_self(Me),
	sig_atomic(( retract('$node_owed'(Me, Tag, From)) -> '$actor_remote_owed'(spawned(Tag, From, Me, now)) ; true )),
	call(Goal).

'$actor_spawn_opts'(Pid, Opts) :-
	(	memberchk(name(N), Opts)
	->	catch(actor_register(N, Pid), E, ('$actor_kind'(Pid, K), '$actor_cancel'(K, Pid), throw(E)))
	;	true
	),
	( memberchk(trap_exit(true), Opts) -> '$task_actor_facts'(Pid), assertz('$actor_trap'(Pid)) ; true ),
	( memberchk(link(true), Opts) -> actor_link(Pid) ; true ),
	( memberchk(monitor(Ref), Opts) -> actor_monitor(Pid, Ref) ; true ).

% Signals stay held, as the task started, everywhere but the actor's own
% goal. '$call_cleanup'/3 is the catcher rather than catch/3 because it
% also sees a cancel that a catch/3 in the goal already recovered from.

'$actor_task_body'(Goal) :-
	task_self(Me),
	'$call_cleanup'('$actor_run'(Goal, R), E, ('$task_death_path', '$actor_caught'(Me, E, R))),
	( R = exception(_) -> true ; '$actor_died'(Me, R) ).

'$actor_run'(Goal, R) :-
	'$sig_unblock'(0),
	( Goal -> '$sig_unblock'(1), R = true ; '$sig_unblock'(1), R = false ).

% A cancel is rethrown, as catch/3 would, so the task still ends, and so is the abort that ends a sandbox's actor past
% its budget or memory, with the limit as its reason.

'$actor_caught'(Me, E, R) :-
	'$sig_unblock'(1),
	(	'$task_limit_out'(Why)
	->	'$actor_died'(Me, Why),
		throw(E)
	;	'$actor_cancel_ball'(E)
	->	'$actor_died'(Me, cancelled),
		throw(E)
	;	R = exception(E),
		'$actor_died'(Me, R)
	).

% The cancel's own ball, or the '$abort' one it becomes once a catch/3 in
% the goal has recovered from it. Compared, not unified, so a ball of the
% goal's own with variables in it is not taken for one.

'$actor_cancel_ball'(E) :- E == error(unwind(abort), task_cancel/1), !.
'$actor_cancel_ball'(error(A, _)) :- nonvar(A), functor(A, '$abort', _).

'$actor_thread_body'(Goal, Spawner, Ref) :-
	task_self(Me),
	task_send(Spawner, '$actor_tid'(Ref, Me)),
	(	'$actor_await_go'(Spawner)
	->	(	catch(Goal, E, true)
		->	( var(E) -> R = true ; R = exception(E) )
		;	R = false
		),
		'$cut_cycles'(R, R1),
		assertz('$actor_reason'(Me, R1))
	;	true
	).

% The spawner's go-ahead, or failure if it died before sending it, killed mid-spawn, so its goal never runs.

'$actor_await_go'(Spawner) :-
	(	task_recv('$actor_go', [timeout(1)]) -> true
	;	'$task_alive'(Spawner) -> '$actor_await_go'(Spawner)
	;	task_recv('$actor_go', [timeout(0)])
	).

% Runs on the thread's own query, the registered one, however the thread
% ended. With no reason recorded its goal was cut short by thread_cancel/1
% or thread_exit/1.

'$actor_thread_died' :-
	task_self(Me),
	(	retract('$actor_reason'(Me, R)) -> true
	;	thread_self(T), thread_property(T, status(S)) -> '$actor_status_reason'(S, R)
	;	R = true
	),
	'$actor_died'(Me, R).

'$actor_status_reason'(exited(cancelled), cancelled) :- '$thread_cancelled', !.
'$actor_status_reason'(S, S).

% The one death path. An exit signal that kills carries its reason in a
% fact, which is taken however the actor ended, so none is left behind, and
% is why it died even if its goal ended first, as an actor that exits itself
% has not waited since and so has not yet been cancelled. Links
% come in pairs, so with no Me-Other fact there is nothing to do, and a link
% or monitor made from now on finds Me down and answers noproc itself. With
% no mark, no fact names Me. The reason may become a linked actor's fact, or
% go to another node, so a cyclic ball is cut at its cycles.

'$actor_died'(Me, R0) :-
	'$task_actor_down'(Noted),
	( Noted == true -> '$cut_cycles'(R0, R), '$actor_died_facts'(Me, R) ; true ).

'$actor_died_facts'(Me, R0) :-
	(	'$node_name'(_), retract('$node_owed'(Me, Tag, From))		% before any link_exit or down from Me
	->	'$actor_remote_owed'(spawned(Tag, From, Me, owed))
	;	true
	),
	(	retract('$actor_exit_reason'(Me, Why))
	->	retractall('$actor_exit_reason'(Me, _)),
		R = Why
	;	R = R0
	),
	retractall('$actor_thread'(Me, _)),
	retractall('$actor_trap'(Me)),
	( retract('$actor_named'(Me, Name)) -> retractall('$actor_name'(Name, Me)) ; true ),
	(	'$actor_link'(Me, _)
	->	sig_atomic((
			findall(Other, retract('$actor_link'(Me, Other)), Others),
			retractall('$actor_link'(_, Me))
		)),
		forall(member(Other, Others), '$actor_link_died'(Other, Me, R))
	;	true
	),
	(	'$actor_watch'(Me, _, _)
	->	forall(retract('$actor_watch'(Me, T, Ref)), '$actor_unwatched'(T, Ref, Me))
	;	true
	),
	(	'$actor_monitor'(Me, _, _)
	->	'$actor_pid'(Me, P),
		forall(retract('$actor_monitor'(Me, Ref, W)), '$actor_tell_down'(W, Ref, Me, P, R))
	;	true
	).

% A linked actor on another node, a watch of one there and a watcher there each get a control term, which a death
% path's '$actor_remote_owed'/1 hands to the connection's writer: it neither raises, fails nor waits, as forall/2
% would stop at a failure. Each is one goal for forall/2, as a conjunction there is compiled at each call.

'$actor_link_died'(Other, Me, R) :-
	(	integer(Other) -> '$actor_signal'(Other, Me, R)
	;	'$actor_remote_owed'(link_exit(Me, Other, R))
	).

'$actor_unwatched'(T, Ref, Me) :-
	retractall('$actor_monitor'(T, Ref, Me)),
	( integer(T) -> true ; '$actor_remote_owed'(demonitor(Ref, T)) ).

'$actor_tell_down'(W, Ref, Me, P, R) :-
	(	integer(W) -> retractall('$actor_watch'(W, Me, Ref)), actor_send(W, down(Ref, P, R))
	;	'$actor_remote_owed'(down(Ref, Me, W, R))
	).

'$actor_remote_owed'(Op) :-
	( catch('$actor_remote'(Op), error(_, _), true) -> true ; true ).

% An exit signal: a message to a trapping actor, or to a query that is not
% one of ours; nothing for a normal end; otherwise the actor dies with it.
% To is a task id and From may be one; the message names From as users see it.

'$actor_signal'(To, From, R) :-
	(	integer(To)
	->	(	'$actor_traps'(To) -> '$actor_pid'(From, F), actor_send(To, exit(F, R))
		;	R == true -> true
		;	'$actor_kill'(To, From, R)
		)
	;	To = _@Node,
		'$actor_remote'(exit(From, To, R), Node, actor_exit/2)
	).

'$actor_traps'(Pid) :- '$actor_trap'(Pid), !.
'$actor_traps'(Pid) :- \+ '$actor_kind'(Pid, _).

% Pid is ours and alive: task, or thread(T).

'$actor_kind'(Pid, task) :- '$task_actor'(Pid), !.
'$actor_kind'(Pid, thread(T)) :- '$actor_thread'(Pid, T).

% The reason goes in before the cancel, for the victim's death path to take.
% If the victim has gone meanwhile nothing will, so it is taken back.

'$actor_kill'(To, From, R) :-
	(	\+ integer(To)
	->	To = _@Node,
		'$actor_remote'(kill(From, To, R), Node, actor_exit/2)
	;	'$actor_kind'(To, Kind)
	->	( '$actor_exit_reason'(To, _) -> true ; '$task_actor_facts'(To), assertz('$actor_exit_reason'(To, R)) ),
		(	'$task_alive'(To)
		->	'$actor_cancel'(Kind, To)
		;	retractall('$actor_exit_reason'(To, _))
		)
	;	'$actor_pid'(From, F),
		actor_send(To, exit(F, R))
	).

'$actor_cancel'(task, Pid) :- catch(task_cancel(Pid), _, true).
'$actor_cancel'(thread(T), _) :- catch(thread_cancel(T), _, true).

% Links are bidirectional: either death notifies the other. A Pid already
% down is noticed by whichever side retracts the link first, so once: as
% exit(Pid, noproc) for a caller that traps, and as an existence error for
% one that does not, as Erlang's link/1 does. As in Erlang, links are a set.
% A link to another node's actor goes to '$actor_remote'/1, and one already
% down there answers noproc as an exit signal, as Erlang's does.

actor_link(P) :-
	'$actor_may'(link, P, actor_link/1),
	'$actor_target'(P, Pid, actor_link/1),
	task_self(Me),
	(	integer(Pid) -> '$actor_link_here'(Me, Pid)
	;	Pid = _@Node, '$actor_remote'(link(Me, Pid), Node, actor_link/1)
	).

'$actor_link_here'(Me, Pid) :-
	(	sig_atomic('$actor_link_new'(Me, Pid))
	->	(	'$task_alive'(Pid)
		->	true
		;	retract('$actor_link'(Pid, Me))
		->	retractall('$actor_link'(Me, Pid)),
			'$actor_pid'(Pid, P1),
			(	'$actor_traps'(Me)
			->	actor_send(Me, exit(P1, noproc))
			;	throw(error(existence_error(actor, P1), actor_link/1))
			)
		;	retractall('$actor_link'(Me, Pid))
		)
	;	true
	).

'$actor_link_new'(Me, Pid) :-
	(	current_prolog_flag(threads, true)
	->	with_mutex('$actor_links', '$actor_link_add'(Me, Pid))
	;	'$actor_link_add'(Me, Pid)
	).

'$actor_link_add'(Me, Pid) :-
	\+ '$actor_link'(Me, Pid),
	'$task_actor_facts'(Me),
	'$task_actor_facts'(Pid),
	assertz('$actor_link'(Me, Pid)),
	assertz('$actor_link'(Pid, Me)).

% A link between local Me and T on another node is held on each node by its own actor's fact alone. True if the link
% is new.

'$actor_link_to'(Me, T) :-
	sig_atomic((
		current_prolog_flag(threads, true)
	->	with_mutex('$actor_links', '$actor_link_one'(Me, T))
	;	'$actor_link_one'(Me, T)
	)).

'$actor_link_one'(Me, T) :-
	\+ '$actor_link'(Me, T),
	'$task_actor_facts'(Me),
	assertz('$actor_link'(Me, T)).

actor_unlink(P) :-
	'$actor_target'(P, Pid, actor_unlink/1),
	task_self(Me),
	(	integer(Pid) -> sig_atomic((retractall('$actor_link'(Me, Pid)), retractall('$actor_link'(Pid, Me))))
	;	Pid = _@Node, '$actor_remote'(unlink(Me, Pid), Node, actor_unlink/1)
	).

% One-way, and each call makes a new one. A monitor of an actor that is
% already down answers down(Ref, Pid, noproc) at once. The watch goes in
% before the monitor, so a target dying on another thread between the two,
% which takes both, cannot leave the watch behind.

actor_monitor(P, Ref) :-
	'$actor_may'(monitor, P, actor_monitor/2),
	'$actor_monitor_of'(P, Ref).

'$actor_monitor_of'(P, Ref) :-
	'$actor_target'(P, Pid, actor_monitor/2),
	task_self(Me),
	(	integer(Pid)
	->	'$actor_pid'(Me, MeP),
		'$actor_monitor_id'(Pid, Me, MeP, Ref)
	;	Pid = _@Node,
		'$actor_ref'(Ref),
		'$task_actor_facts'(Me),
		'$actor_remote'(monitor(Me, Pid, Ref), Node, actor_monitor/2)
	).

% A monitor of a local actor by its task id, for Me, whose Pid is MeP.

'$actor_monitor_id'(Pid, Me, MeP, Ref) :-
	'$actor_ref'(MeP, Ref),
	'$task_actor_facts'(Me),
	'$task_actor_facts'(Pid),
	sig_atomic((assertz('$actor_watch'(Me, Pid, Ref)), assertz('$actor_monitor'(Pid, Ref, Me)))),
	(	'$task_alive'(Pid)
	->	true
	;	retract('$actor_monitor'(Pid, Ref, Me))
	->	retractall('$actor_watch'(Me, Pid, Ref)),
		'$actor_pid'(Pid, P1),
		actor_send(Me, down(Ref, P1, noproc))
	;	retractall('$actor_watch'(Me, Pid, Ref))
	).

actor_demonitor(Ref) :- actor_demonitor(Ref, []).

actor_demonitor(Ref, Opts) :-
	must_be(list, Opts),
	task_self(Me),
	(	'$node_name'(_)		% else no watch is remote
	->	sig_atomic(forall(retract('$actor_watch'(Me, T, Ref)), '$actor_unwatched'(T, Ref, Me)))
	;	sig_atomic(forall(retract('$actor_watch'(Me, T, Ref)), retractall('$actor_monitor'(T, Ref, Me))))
	),
	( memberchk(flush, Opts) -> ignore(task_recv(down(Ref, _, _), [timeout(0)])) ; true ).

% For library(actors/webnodes): a watch of T on another node; and the facts kept for the reader of a connection,
% which acts for From, an actor on the other node. A link or monitor is recorded before Pid is checked, as
% actor_link/1 and actor_monitor/2 do, and each fails, with nothing left recorded, if Pid has gone.

'$actor_watch_add'(Me, T, Ref) :-
	sig_atomic((assertz('$actor_watch'(Me, T, Ref)), assertz('$actor_monitor'(T, Ref, Me)))).

'$actor_link_from'(Pid, From) :-
	(	'$actor_link_to'(Pid, From)
	->	(	'$task_alive'(Pid) -> true
		;	retract('$actor_link'(Pid, From)) -> fail
		;	true
		)
	;	true
	).

'$actor_monitor_from'(Pid, Ref, From) :-
	'$task_actor_facts'(Pid),
	assertz('$actor_monitor'(Pid, Ref, From)),
	(	'$task_alive'(Pid) -> true
	;	retract('$actor_monitor'(Pid, Ref, From)) -> fail
	;	true
	).

% A link_exit from T on another node, applied only if the link is still there, so actor_unlink/1 takes effect at once.

'$actor_link_exit'(Pid, T, R) :-
	( retract('$actor_link'(Pid, T)) -> '$actor_signal'(Pid, T, R) ; true ).

% A down for a watch of T on another node, sent only if the watch is still there. The watcher is told the target as
% it was watched, as Erlang names a monitor's {Name, Node}.

'$actor_down'(Ref, T, R) :-
	(	retract('$actor_watch'(W, T, Ref))
	->	retractall('$actor_monitor'(T, Ref, W)),
		catch(task_send(W, down(Ref, T, R)), error(_, _), true)
	;	true
	).

% Node down: the links and watches of local actors on actors of Node, as L-Pid and W-Ref-Pid, and the monitors of
% Node's actors on local ones, taken in one step with the connection. A watch's monitor fact goes in one sweep with the
% rest of Node's, as one retractall/1 a watch cost 14 us each, holding the lock 0.6 s for 40,000.

'$actor_node_facts'(Node, Links, Downs) :-
	findall(L-(X@Node), retract('$actor_link'(L, X@Node)), Links),
	findall(W-Ref-(X@Node), retract('$actor_watch'(W, X@Node, Ref)), Downs),
	retractall('$actor_monitor'(_@Node, _, _)),
	retractall('$actor_monitor'(_, _, _@Node)).

% Refs are '$ref'(Me, N) with N counted in Me's own global variables, which
% are per task and per thread, so a fresh one needs no lock. Me is the Pid
% as users see it, so a ref is unique across nodes.

'$actor_ref'(Ref) :- actor_self(Me), '$actor_ref'(Me, Ref).

'$actor_ref'(Me, '$ref'(Me, N)) :-
	( nb_current('$actor_ref_seq', N0) -> true ; N0 = 0 ),
	N is N0 + 1,
	nb_setval('$actor_ref_seq', N).

% Any Pid a user may give to the task id kept internally: an integer, a
% name, or either at this node; existence_error(node, Node) for another.

'$actor_resolve'(P, Pid, Ctx) :-
	(	integer(P) -> Pid = P
	;	var(P) -> throw(error(instantiation_error, Ctx))
	;	atom(P) -> '$actor_lookup'(P, P, Pid, Ctx)
	;	P = X@Node
	->	(	'$actor_node'(Node, self, Ctx) -> '$actor_resolve_here'(X, P, Pid, Ctx)
		;	throw(error(existence_error(node, Node), Ctx))
		)
	;	throw(error(type_error(integer, P), Ctx))
	).

% As '$actor_resolve'/3, but an actor on another node is X@Node as given, X a task id or a name.

'$actor_target'(P, Pid, Ctx) :-
	(	integer(P) -> Pid = P
	;	var(P) -> throw(error(instantiation_error, Ctx))
	;	atom(P) -> '$actor_lookup'(P, P, Pid, Ctx)
	;	P = X@Node
	->	'$actor_node'(Node, Where, Ctx),
		(	Where == self -> '$actor_resolve_here'(X, P, Pid, Ctx)
		;	'$actor_remote_target'(X, P, Ctx), Pid = P
		)
	;	throw(error(type_error(integer, P), Ctx))
	).

% As '$actor_resolve'/3, for what only a local actor has.

'$actor_resolve_local'(P, Pid, Ctx) :-
	(	nonvar(P), P = _@Node, '$actor_node'(Node, other, Ctx)
	->	throw(error(domain_error(local_actor, P), Ctx))
	;	'$actor_resolve'(P, Pid, Ctx)
	).

'$actor_resolve_here'(X, P, Pid, Ctx) :-
	(	integer(X) -> Pid = X
	;	var(X) -> throw(error(instantiation_error, Ctx))
	;	atom(X) -> '$actor_lookup'(X, P, Pid, Ctx)
	;	throw(error(type_error(integer, P), Ctx))
	).

'$actor_lookup'(Name, P, Pid, Ctx) :-
	( '$actor_name'(Name, Pid) -> true ; throw(error(existence_error(actor, P), Ctx)) ).

% Whether Node is this node (self) or another (other); an error if none has started.

'$actor_node'(Node, Where, Ctx) :-
	(	var(Node) -> throw(error(instantiation_error, Ctx))
	;	'$node_name'(Self) -> ( Node == Self -> Where = self ; '$actor_own_url'(Node) -> Where = self ; Where = other )
	;	throw(error(existence_error(node, Node), Ctx))
	).

% Another of this node's URLs, such as an alias, localhost or its name not normalised, as library(actors/webnodes)
% knows them.

'$actor_own_url'(Node) :-
	predicate_property('$actor_remote'(_), number_of_clauses(N)),
	N > 0,
	'$actor_remote'(own(Node)).

% Only an actor this library spawned can stop trapping: anything else
% cannot be made to die, so it traps whatever it asks for.

actor_flag(F, B) :-
	(	F == trap_exit -> true
	;	var(F) -> throw(error(instantiation_error, actor_flag/2))
	;	throw(error(domain_error(actor_flag, F), actor_flag/2))
	),
	task_self(Me),
	(	var(B)
	->	( '$actor_traps'(Me) -> B = true ; B = false )
	;	B == true
	->	( '$actor_trap'(Me) -> true ; '$actor_kind'(Me, _) -> '$task_actor_facts'(Me), assertz('$actor_trap'(Me)) ; true )
	;	B == false
	->	retractall('$actor_trap'(Me))
	;	throw(error(type_error(boolean, B), actor_flag/2))
	).

% kill gets through a trap and ends the actor as killed; anything else is
% an exit signal as from a linked death. A sandboxed actor may exit only
% its own sandbox's actors, a thread actor's kill included, and its peer's.

actor_exit(P, Reason) :-
	'$actor_may'(exit, P, actor_exit/2),
	'$actor_target'(P, Pid, actor_exit/2),
	( var(Reason) -> throw(error(instantiation_error, actor_exit/2)) ; true ),
	task_self(Me),
	(	Reason == kill
	->	'$actor_kill'(Pid, Me, killed)
	;	'$actor_signal'(Pid, Me, Reason)
	).

% A synchronous call, as Erlang's gen_server:call/3: the callee gets
% '$call'(From, Request) and answers with actor_reply(From, Reply). The
% reply is matched by its ref and unified after, so one that does not unify
% with Reply fails the call rather than being waited out. Timeout is in
% seconds, or infinite. The ref is open only while the call waits, as an
% Erlang alias is: a reply that comes after, such as one past the timeout,
% is dropped on sending. A send that raises leaves no monitor or open ref.
% Another node is dialled first, within the timeout, if not connected.

actor_call(Pid, Request, Reply) :- actor_call(Pid, Request, Reply, 5).

actor_call(P, Request, Reply, Timeout) :-
	(	'$task_sandboxed'(_)
	->	'$actor_may'(call, P, actor_call/4),
		task_self(Asker),
		'$actor_may_ask'(P, '$call'('$from'(Asker, _), Request), actor_call/4)
	;	true
	),
	'$actor_target'(P, Id, actor_call/4),
	(	Timeout == infinite -> Opts0 = []
	;	number(Timeout) -> Opts0 = [timeout(Timeout)]
	;	var(Timeout) -> throw(error(instantiation_error, actor_call/4))
	;	throw(error(type_error(number, Timeout), actor_call/4))
	),
	task_self(Self),
	'$actor_pid'(Self, Me),
	'$actor_call_open'(Id, Self, Me, Timeout, Opts0, Opts, Ref),
	'$task_call_ref'(Ref, true),
	catch('$actor_call_send'(Id, '$call'('$from'(Me, Ref), Request)), E0,
		('$task_call_ref'(Ref, false), '$actor_call_close'(Id, Self, Ref), throw(E0))),
	(	catch(task_recv(M, [any(['$reply'(Ref, _), down(Ref, _, _)])|Opts]), E,
			('$task_call_ref'(Ref, false), throw(E)))
	->	'$task_call_ref'(Ref, false),
		'$actor_call_close'(Id, Self, Ref),
		(	M = '$reply'(_, R)
		->	Reply = R
		;	'$actor_pid'(Id, Pid),
			(	M = down(_, _, noproc)
			->	throw(error(existence_error(actor, Pid), actor_call/4))
			;	M = down(_, _, Why),
				throw(error(actor_error(Pid, Why), actor_call/4))
			)
		)
	;	'$task_call_ref'(Ref, false),
		'$actor_call_close'(Id, Self, Ref),
		ignore(task_recv('$reply'(Ref, _), [timeout(0)])),
		'$actor_pid'(Id, Pid),
		throw(error(timeout_error(actor_call, Pid), actor_call/4))
	).

% A dial that outlasts the timeout raises timeout_error, one refused noconnection; its time comes off the timeout.
% A negative timeout is none, as task_recv/2 takes it.

'$actor_reach'(Id, Node, Timeout, Left) :-
	( number(Timeout), Timeout >= 0 -> Within = Timeout ; Within = infinite ),
	'$monotonic_time'(T0),
	'$actor_remote'(reach(Id, Within, R), Node, actor_call/4),
	(	R == ok
	->	(	Within == infinite -> Left = Timeout
		;	'$monotonic_time'(T1), Left is max(0, Timeout - (T1 - T0))
		)
	;	R == timeout -> throw(error(timeout_error(actor_call, Id), actor_call/4))
	;	throw(error(actor_error(Id, noconnection), actor_call/4))
	).

% The monitor a call waits under, for Self, whose Pid is Me. One on another node comes after the reach, and it and the
% send use the reach's connection: one gone since gives noconnection, with no dial.

'$actor_call_open'(Id, Self, Me, Timeout, Opts0, Opts, Ref) :-
	(	integer(Id)
	->	Opts = Opts0,
		'$actor_monitor_id'(Id, Self, Me, Ref)
	;	Id = _@Node,
		'$actor_reach'(Id, Node, Timeout, Left),
		( Left == infinite -> Opts = [] ; Opts = [timeout(Left)] ),
		'$actor_ref'(Me, Ref),
		'$task_actor_facts'(Self),
		'$actor_remote'(monitor(Self, Id, Ref, none), Node, actor_monitor/2)
	).

% As actor_demonitor(Ref, [flush]), knowing the monitor's target.

'$actor_call_close'(Id, Self, Ref) :-
	(	integer(Id)
	->	sig_atomic(( retract('$actor_watch'(Self, Id, Ref)) -> retractall('$actor_monitor'(Id, Ref, Self)) ; true ))
	;	sig_atomic(forall(retract('$actor_watch'(Self, T, Ref)), '$actor_unwatched'(T, Ref, Self)))
	),
	ignore(task_recv(down(Ref, _, _), [timeout(0)])).

'$actor_call_send'(Id, Msg) :-
	(	integer(Id) -> catch('$task_send_named'(Id, Msg), error(existence_error(task, _), _), true)
	;	Id = _@Node, '$actor_remote'(send(Id, Msg, none), Node, actor_send/2)
	).

actor_reply('$from'(Pid, Ref), Reply) :- actor_send(Pid, '$reply'(Ref, Reply)).

% Names, as Erlang's register/2. One per name and one per Pid; a name held
% by a Pid that is no longer alive may be taken over, which covers a restart
% overtaking the old actor's death path. Threads, queues and mutexes share
% one alias namespace, so a name that is one of those is refused too: a
% thread actor's name is not its thread's alias, or the two would reach
% different mailboxes.

actor_register(Name, P) :-
	'$actor_name_arg'(Name, actor_register/2),
	'$actor_resolve_local'(P, Pid, actor_register/2),
	( '$task_alive'(Pid) -> true ; throw(error(existence_error(actor, P), actor_register/2)) ),
	(	\+ '$actor_alias'(Name),
		'$actor_locked'('$actor_name_add'(Name, Pid))
	->	true
	;	throw(error(permission_error(create, actor_name, Name), actor_register/2))
	).

'$actor_name_add'(Name, Pid) :-
	\+ '$actor_named'(Pid, _),
	(	'$actor_name'(Name, Old)
	->	\+ '$task_alive'(Old),
		retractall('$actor_name'(Name, Old)),
		retractall('$actor_named'(Old, Name))
	;	true
	),
	'$task_actor_facts'(Pid),
	assertz('$actor_name'(Name, Pid)),
	assertz('$actor_named'(Pid, Name)).

'$actor_alias'(Name) :- catch(message_queue_property(Name, size(_)), _, fail), !.	% a thread or a queue
'$actor_alias'(Name) :- catch(mutex_property(Name, _), _, fail), !.

actor_unregister(Name) :-
	'$actor_name_arg'(Name, actor_unregister/1),
	(	'$actor_locked'((retract('$actor_name'(Name, Pid)), retractall('$actor_named'(Pid, Name))))
	->	true
	;	throw(error(existence_error(actor, Name), actor_unregister/1))
	).

% Name@Node asks Node, which may be this one; another node that can't be
% reached, or goes down before it answers, raises existence_error(node, Node).

actor_whereis(Name, Pid) :-
	(	nonvar(Name), Name = X@Node
	->	'$actor_node'(Node, Where, actor_whereis/2),
		'$actor_name_arg'(X, actor_whereis/2),
		(	Where == self
		->	'$actor_whereis'(X, Pid)
		;	'$actor_remote'(whereis(X@Node, R), Node, actor_whereis/2),
			R = ok(Pid)
		)
	;	'$actor_name_arg'(Name, actor_whereis/2),
		'$actor_whereis'(Name, Pid)
	).

'$actor_whereis'(Name, Pid) :-
	'$actor_name'(Name, P),
	'$task_alive'(P),
	'$actor_pid'(P, Pid).

'$actor_name_arg'(Name, Ctx) :-
	(	atom(Name) -> true
	;	var(Name) -> throw(error(instantiation_error, Ctx))
	;	throw(error(type_error(atom, Name), Ctx))
	).

'$actor_locked'(G) :-
	sig_atomic((
		current_prolog_flag(threads, true)
	->	with_mutex('$actor_links', G)
	;	G
	)).

% Whether an actor, or any query with an id, has not ended; a name nobody
% holds is not alive.

actor_alive(P) :-
	(	nonvar(P), P = X@Node
	->	(	'$actor_node'(Node, self, actor_alive/1) -> '$actor_alive'(X, P)
		;	throw(error(domain_error(local_actor, P), actor_alive/1))
		)
	;	'$actor_alive'(P, P)
	).

'$actor_alive'(X, P) :-
	(	integer(X) -> '$task_alive'(X)
	;	var(X) -> throw(error(instantiation_error, actor_alive/1))
	;	atom(X) -> '$actor_name'(X, Pid), '$task_alive'(Pid)
	;	throw(error(type_error(integer, P), actor_alive/1))
	).

% What a live actor holds, on backtracking with Prop unbound: mailbox_size(N),
% links(L), monitors(L) of the actors it watches, monitored_by(L), name(N),
% trap_exit(B) and backend(task|thread). One that has ended has none.

actor_property(P, Prop) :-
	'$actor_resolve_local'(P, Pid, actor_property/2),
	(	var(Prop) -> true
	;	functor(Prop, F, 1), memberchk(F, [mailbox_size, links, monitors, monitored_by, name, trap_exit, backend]) -> true
	;	throw(error(domain_error(actor_property, Prop), actor_property/2))
	),
	'$task_alive'(Pid),
	'$actor_prop'(Prop, Pid).

'$actor_prop'(mailbox_size(N), Pid) :- '$task_mailbox_size'(Pid, N).
'$actor_prop'(links(L), Pid) :- findall(O, ('$actor_link'(Pid, O0), '$actor_pid'(O0, O)), L).
'$actor_prop'(monitors(L), Pid) :- findall(T, ('$actor_watch'(Pid, T0, _), '$actor_pid'(T0, T)), L).
'$actor_prop'(monitored_by(L), Pid) :- findall(W, ('$actor_monitor'(Pid, _, W0), '$actor_pid'(W0, W)), L).
'$actor_prop'(name(N), Pid) :- '$actor_named'(Pid, N).
'$actor_prop'(trap_exit(B), Pid) :- ( '$actor_traps'(Pid) -> B = true ; B = false ).
'$actor_prop'(backend(B), Pid) :- '$actor_kind'(Pid, K), ( K = thread(_) -> B = thread ; B = task ).

% A timer to a Pid is its due time and a copy of the message, kept by the
% thread that set it and sent when that thread runs its tasks once it is
% due, those due by then in the order of their due times and then of being
% set. So it costs what its message does, and outlives an actor that set it
% and ends, as Erlang's do, though not that thread. One to a name, or to
% another node, is a task that sleeps and then sends, as the name is looked
% up when it fires; its message must be acyclic to go to another node. A ref
% is never reused, so a stale one cannot cancel another timer. Deadlines,
% here and in a supervisor's restart period, are taken at the call on the
% monotonic clock, so a change of the wall clock moves none.

actor_send_after(Secs, P, Msg, TRef) :-
	(	number(Secs) -> true
	;	var(Secs) -> throw(error(instantiation_error, actor_send_after/4))
	;	throw(error(type_error(number, Secs), actor_send_after/4))
	),
	( Secs < 0 -> throw(error(domain_error(not_less_than_zero, Secs), actor_send_after/4)) ; true ),
	( var(Msg) -> throw(error(instantiation_error, actor_send_after/4)) ; true ),
	( var(TRef) -> true ; throw(error(uninstantiation_error(TRef), actor_send_after/4)) ),
	'$actor_may'(send, P, actor_send_after/4),
	'$actor_may_ask'(P, Msg, actor_send_after/4),
	'$actor_timer_to'(P, To),
	(	To == remote, \+ acyclic_term(Msg)
	->	throw(error(type_error(acyclic_term, Msg), actor_send_after/4))
	;	(To == name ; To == remote)
	->	'$monotonic_time'(Now),
		At is Now + Secs,
		'$task_create_timer'('$actor_timer'(At, P, Msg), TRef)
	;	(	Secs >= 4611686018427 -> Us is 1 << 62		% past any deadline
		;	integer(Secs) -> Us is Secs * 1000000
		;	Us is ceiling(Secs * 1000000)
		),
		'$task_send_after'(Us, To, Msg, TRef)
	).

% A timer's target: a task id, name for a name, which is looked up when it fires, or remote for another node's Pid,
% whose send goes when it fires.

'$actor_timer_to'(P, To) :-
	(	atom(P) -> To = name
	;	nonvar(P), P = X@Node
	->	'$actor_node'(Node, Where, actor_send_after/4),
		(	Where == other -> '$actor_remote_target'(X, P, actor_send_after/4), '$actor_remote_ok'(Node, actor_send_after/4), To = remote
		;	atom(X) -> To = name
		;	'$actor_resolve_here'(X, P, To, actor_send_after/4)
		)
	;	'$actor_resolve'(P, To, actor_send_after/4)
	).

'$actor_timer'(At, P, Msg) :-
	'$monotonic_time'(Now),
	Secs is max(0, At - Now),
	sleep(Secs),
	'$task_actor_down',		% from here a cancel fails
	catch(actor_send(P, Msg), error(E, C), ( '$actor_timer_drop'(E) -> true ; throw(error(E, C)) )).

% What a timer's send may meet and drops: a name nobody holds, or a message too big for another node.

'$actor_timer_drop'(existence_error(actor, _)).
'$actor_timer_drop'(resource_error(max_message_size)).

% Fails if the timer has already fired, or ended by an earlier cancel. A
% cancel that succeeds stops the message, except that one of a timer to a
% name, from another thread, can cross one already being sent.

actor_cancel_timer(TRef) :-
	(	integer(TRef) -> true
	;	var(TRef) -> throw(error(instantiation_error, actor_cancel_timer/1))
	;	throw(error(type_error(integer, TRef), actor_cancel_timer/1))
	),
	(	'$task_cancel_timer'(TRef) -> true
	;	'$task_alive'(TRef),
		catch(task_cancel(TRef), _, fail)
	).

% A supervisor, with a restart budget of max_restarts(N) within
% period(Seconds), default 5 in 5, and strategy(S) for which children a
% death restarts: one_for_one, the default, only the one that died;
% one_for_all, all of them; rest_for_one, it and those started after it.
% It traps exits and links to each child, so a child of either kind that
% dies is restarted as its restart type says, and the children die with it
% if it dies. A child is a goal, or child(Goal, Opts) with actor_spawn/3
% options such as thread(true) or name(N), restart(Type) and shutdown(T).
% permanent, the default, is restarted however it ended, transient only if
% it ended abnormally (not true, shutdown or shutdown(_)), and temporary
% never; a death that is not restarted touches no other child. A named
% child's restart takes the name again, which its death has already
% dropped. Running out of budget ends the supervisor as
% exception(max_restarts), supervisor_stop/1 as true, and an abnormal exit
% from a linked actor that is not its child, such as a supervisor above it
% stopping it, with that exit's reason; each stops its children first.
% supervisor_start/2,3 returns once the children have started, a nested
% supervisor's or a server's own start included, as Erlang's start_link
% does. A child that cannot start stops those before it and is raised there.

supervisor_start(Children, Sup) :- supervisor_start(Children, Sup, []).

supervisor_start(Children, Sup, Opts) :-
	'$sup_conf'(Children, Opts, Conf, supervisor_start/3),
	exclude('$sup_own_opt', Opts, SOpts),		% not findall/3, which would copy a monitor(Ref)'s Ref
	actor_spawn('$sup_init'(Children, Conf), Sup, [trap_exit(true)|SOpts]),
	'$actor_started'(Sup).

% Waits for an actor that answers '$started' once ready, a supervisor or a
% library(gen_server) server, raising what one that ended first threw. The
% call tells the actor its parent.

'$actor_started'(Pid) :- '$actor_started'(Pid, infinite).

'$actor_started'(Pid, Timeout) :-
	catch(actor_call(Pid, '$started', _, Timeout), error(actor_error(_, exception(E)), _), throw(E)).

% The goals of such actors, for a supervisor to wait on as children.

:- multifile('$sync_start'/1).

'$sync_start'(supervisor(_, _)).

% The supervisor as a goal, for a supervisor's child: a nested supervisor,
% which wants shutdown(infinite) to stop its own children in turn.

supervisor(Children, Opts) :-
	'$sup_conf'(Children, Opts, Conf, supervisor/2),
	actor_flag(trap_exit, true),
	'$sup_init'(Children, Conf).

'$sup_conf'(Children, Opts, sup(S, M, P), Ctx) :-
	must_be(list, Children),
	maplist('$sup_check'(Ctx), Children),
	must_be(list, Opts),
	( memberchk(max_restarts(M), Opts) -> true ; M = 5 ),
	( memberchk(period(P), Opts) -> true ; P = 5 ),
	(	memberchk(strategy(S), Opts)
	->	(	var(S) -> throw(error(instantiation_error, Ctx))
		;	memberchk(S, [one_for_one, one_for_all, rest_for_one]) -> true
		;	throw(error(domain_error(strategy, S), Ctx))
		)
	;	S = one_for_one
	).

'$sup_own_opt'(max_restarts(_)).
'$sup_own_opt'(period(_)).
'$sup_own_opt'(strategy(_)).

supervisor_stop(Sup) :- actor_send(Sup, '$sup_stop').

% Calls to the supervisor, so they take their turn with its restarts. A
% child started is the last, and one terminated is not restarted.
% supervisor_children/2 gives Pid-Spec pairs, in the order started.

supervisor_start_child(Sup, Spec, Pid) :-
	'$sup_check'(supervisor_start_child/3, Spec),
	actor_call(Sup, '$sup_start_child'(Spec), R, infinite),
	( R = ok(Pid0) -> Pid = Pid0 ; R = error(E), throw(E) ).

supervisor_terminate_child(Sup, Child) :-
	'$actor_target'(Child, Id, supervisor_terminate_child/2),
	'$actor_pid'(Id, Pid),		% as the children list holds them
	actor_call(Sup, '$sup_terminate_child'(Pid), R, infinite),
	( R == ok -> true ; throw(error(existence_error(supervisor_child, Child), supervisor_terminate_child/2)) ).

supervisor_children(Sup, Children) :- actor_call(Sup, '$sup_children', Children, infinite).

'$sup_init'(Children, Conf) :-
	'$sup_start_all'(Children, [], Running),
	'$sup_loop'(Running, Conf, []).

'$sup_start_all'([], Started, Running) :- reverse(Started, Running).
'$sup_start_all'([Spec|Specs], Started, Running) :-
	catch('$sup_spawn'(Spec, Pid), E, '$sup_start_failed'(E, Started)),
	'$sup_start_all'(Specs, [Pid-Spec|Started], Running).

% A child that cannot start stops those started before it, last first as
% Started is; a cancel of the supervisor leaves them to their links.

'$sup_start_failed'(E, Started) :-
	( '$actor_cancel_ball'(E) -> true ; maplist('$sup_stop_child', Started) ),
	throw(E).

'$sup_check'(Ctx, child(_, O)) :-
	!,
	must_be(list, O),
	(	memberchk(restart(T), O)
	->	(	var(T) -> throw(error(instantiation_error, Ctx))
		;	memberchk(T, [permanent, transient, temporary]) -> true
		;	throw(error(domain_error(restart_type, T), Ctx))
		)
	;	true
	),
	(	memberchk(shutdown(G), O)
	->	(	var(G) -> throw(error(instantiation_error, Ctx))
		;	G == infinite -> true
		;	number(G), G >= 0 -> true
		;	throw(error(domain_error(shutdown, G), Ctx))
		)
	;	true
	).
'$sup_check'(_, _).

'$sup_spawn'(child(G, O), Pid) :- !, exclude('$sup_child_opt', O, SO), actor_spawn(G, Pid, [link(true)|SO]), '$sup_nested'(G, Pid).
'$sup_spawn'(G, Pid) :- actor_spawn(G, Pid, [link(true)]), '$sup_nested'(G, Pid).

% A child that is a supervisor or a server has started once it is ready.
% One that could not is unlinked and its exit taken back, as it never
% started, but a cancel of the supervisor itself keeps the link, so the
% child ends with it.

'$sup_nested'(G, Pid) :-
	strip_module(G, _, G1),
	(	'$sync_start'(G1)
	->	catch('$actor_started'(Pid), E, '$sup_not_started'(E, Pid))
	;	true
	).

'$sup_not_started'(E, Pid) :-
	(	'$actor_cancel_ball'(E)
	->	true
	;	actor_unlink(Pid),
		ignore(actor_recv(exit(Pid, _), [timeout(0)]))
	),
	throw(E).

'$sup_child_opt'(restart(_)).
'$sup_child_opt'(shutdown(_)).

'$sup_restarts'(child(_, O), Why) :-
	!,
	( memberchk(restart(T), O) -> true ; T = permanent ),
	(	T == permanent -> true
	;	T == transient -> \+ '$sup_normal_end'(Why)
	).
'$sup_restarts'(_, _).

'$sup_normal_end'(true).
'$sup_normal_end'(shutdown).
'$sup_normal_end'(shutdown(_)).

'$sup_temporary'(child(_, O)) :- memberchk(restart(temporary), O).

% Running is Pid-Spec pairs in the order started. A clause that loops cuts first, or each message keeps a frame.

'$sup_loop'(Running, Conf, Hist) :-
	actor_recv(Msg),
	'$sup_msg'(Msg, Running, Conf, Hist).

'$sup_msg'('$sup_stop', Running, _, _) :-
	!,
	'$sup_stop_all'(Running).

'$sup_msg'('$call'(From, Req), Running, Conf, Hist) :-
	!,
	(	'$sup_req'(Req, Running, Running1, Reply)
	->	actor_reply(From, Reply),
		'$sup_loop'(Running1, Conf, Hist)
	;	'$sup_loop'(Running, Conf, Hist)
	).

'$sup_msg'(exit(Pid, Why), Running, Conf, Hist) :-
	!,
	(	'$sup_find'(Running, Pid, Before, Spec, After)
	->	'$sup_died'(Before, Pid-Spec, After, Why, Conf, Hist)
	;	Why \== true
	->	'$sup_stop_all'(Running),
		'$sup_end'(Why)
	;	'$sup_loop'(Running, Conf, Hist)
	).

'$sup_msg'(_, Running, Conf, Hist) :-
	'$sup_loop'(Running, Conf, Hist).

'$sup_req'('$sup_start_child'(Spec), Running, Running1, Reply) :-
	catch(('$sup_spawn'(Spec, Pid), Reply = ok(Pid)), E, ( '$actor_cancel_ball'(E) -> throw(E) ; Reply = error(E) )),
	( Reply = ok(_) -> append(Running, [Pid-Spec], Running1) ; Running1 = Running ).
'$sup_req'('$sup_terminate_child'(Pid), Running, Running1, Reply) :-
	(	selectchk(Pid-Spec, Running, Running1)
	->	'$sup_stop_child'(Pid-Spec),
		Reply = ok
	;	Running1 = Running,
		Reply = not_found
	).
'$sup_req'('$sup_children', Running, Running, Running).
'$sup_req'('$started', Running, Running, ok).

% Pid's child is Spec, between Before and After. append/3 would leave a choice, and its frame under the loop.

'$sup_find'([P-S|Rest], Pid, Before, Spec, After) :-
	(	P = Pid
	->	Before = [],
		Spec = S,
		After = Rest
	;	Before = [P-S|Before1],
		'$sup_find'(Rest, Pid, Before1, Spec, After)
	).

'$sup_died'(Before, Dead, After, Why, Conf, Hist) :-
	Dead = _-Spec,
	(	'$sup_restarts'(Spec, Why)
	->	'$sup_restart_dead'(Before, Dead, After, Conf, Hist)
	;	append(Before, After, Running),
		'$sup_loop'(Running, Conf, Hist)
	).

'$sup_restart_dead'(Before, Dead, After, Conf, Hist) :-
	Conf = sup(S, M, P),
	'$monotonic_time'(Now),
	Cutoff is Now - P,
	include('$sup_recent'(Cutoff), Hist, Recent),
	length(Recent, N),
	(	N >= M
	->	append(Before, After, Rest),
		'$sup_stop_all'(Rest),
		throw(max_restarts)
	;	'$sup_restart'(S, Before, Dead, After, Running, F),
		(	F = failed(Pid, Why)
		->	'$sup_find'(Running, Pid, Before1, Spec, After1),
			'$sup_died'(Before1, Pid-Spec, After1, Why, Conf, [Now|Recent])
		;	'$sup_loop'(Running, Conf, [Now|Recent])
		)
	).

'$sup_recent'(Cutoff, T) :- T >= Cutoff.

% The dead child starts again in its place. rest_for_one first stops those
% started after it, and one_for_all every other child, and starts them
% again with it, in their order, but temporary ones. A child that cannot
% start again keeps its old Pid, which has ended, and F is failed(Pid, Why)
% for it, as a death of its own against the budget, as Erlang's retry is;
% those after it stay stopped until then. Otherwise F is ok.

'$sup_restart'(one_for_one, Before, Dead, After, Running, F) :-
	'$sup_respawn'(Dead, New, F),
	append(Before, [New|After], Running).
'$sup_restart'(rest_for_one, Before, Dead, After, Running, F) :-
	'$sup_stop_all'(After),
	'$sup_respawn'(Dead, New, F0),
	'$sup_then'(F0, After, Again, F),
	append(Before, [New|Again], Running).
'$sup_restart'(one_for_all, Before, Dead, After, Running, F) :-
	'$sup_stop_all'(After),
	'$sup_stop_all'(Before),
	'$sup_again'(Before, Again1, F1),
	(	F1 == ok
	->	'$sup_respawn'(Dead, New, F2),
		'$sup_then'(F2, After, Again2, F)
	;	New = Dead, Again2 = After, F = F1
	),
	append(Again1, [New|Again2], Running).

'$sup_then'(ok, Cs, Again, F) :- !, '$sup_again'(Cs, Again, F).
'$sup_then'(F, Cs, Cs, F).

'$sup_again'([], [], ok).
'$sup_again'([C|Cs], Again, F) :-
	C = _-Spec,
	(	'$sup_temporary'(Spec)
	->	'$sup_again'(Cs, Again, F)
	;	'$sup_respawn'(C, New, F0),
		Again = [New|Again1],
		'$sup_then'(F0, Cs, Again1, F)
	).

'$sup_respawn'(Old-Spec, New, F) :-
	catch(('$sup_spawn'(Spec, Pid), New = Pid-Spec, F = ok), E, '$sup_respawn_failed'(E, Old-Spec, New, F)).

'$sup_respawn_failed'(E, Old-Spec, Old-Spec, failed(Old, exception(E))) :- \+ '$actor_cancel_ball'(E), !.
'$sup_respawn_failed'(E, _, _, _) :- throw(E).

% Children stop the last started first, each gone before the next. Without
% shutdown(T) a child ends at once as shutdown, whether it traps or not;
% with it, it gets an exit signal shutdown, so one that traps has T
% seconds, or as long as it takes for infinite, to end before it is
% killed. The link goes first, so its death is no exit to act on, and an
% exit it had already sent is taken back once its down says it has gone.

'$sup_stop_all'(Running) :-
	reverse(Running, Last),
	maplist('$sup_stop_child', Last).

'$sup_stop_child'(Pid-Spec) :-
	actor_monitor(Pid, Ref),
	actor_unlink(Pid),
	(	Spec = child(_, O), memberchk(shutdown(T), O)
	->	actor_exit(Pid, shutdown),
		(	T == infinite -> actor_recv(down(Ref, Pid, _))
		;	actor_recv(down(Ref, Pid, _), [timeout(T)]) -> true
		;	actor_exit(Pid, kill),
			actor_recv(down(Ref, Pid, _))
		)
	;	'$actor_target'(Pid, To, supervisor/2),
		task_self(Me),
		'$actor_kill'(To, Me, shutdown),
		actor_recv(down(Ref, Pid, _))
	),
	ignore(actor_recv(exit(Pid, _), [timeout(0)])).

% Ends the supervisor with Why, as an exit signal ends an actor that does
% not trap.

'$sup_end'(Why) :-
	task_self(Me),
	'$actor_kill'(Me, Me, Why),
	actor_recv('$sup_never').

:- help(actor_spawn(+callable,-integer), [iso(false)]).
:- help(actor_spawn(+callable,-integer,+list), [iso(false)]).
:- help(actor_self(-integer), [iso(false)]).
:- help(actor_send(+integer,+term), [iso(false)]).
:- help(actor_recv(?term), [iso(false)]).
:- help(actor_recv(?term,+list), [iso(false)]).
:- help(actor_link(+integer), [iso(false)]).
:- help(actor_unlink(+integer), [iso(false)]).
:- help(actor_monitor(+integer,-term), [iso(false)]).
:- help(actor_demonitor(+term), [iso(false)]).
:- help(actor_demonitor(+term,+list), [iso(false)]).
:- help(actor_flag(+atom,?boolean), [iso(false)]).
:- help(actor_exit(+integer,+term), [iso(false)]).
:- help(actor_call(+integer,+term,?term), [iso(false)]).
:- help(actor_call(+integer,+term,?term,+number), [iso(false)]).
:- help(actor_reply(+term,+term), [iso(false)]).
:- help(actor_register(+atom,+integer), [iso(false)]).
:- help(actor_unregister(+atom), [iso(false)]).
:- help(actor_whereis(+atom,-integer), [iso(false)]).
:- help(actor_alive(+integer), [iso(false)]).
:- help(actor_property(+integer,?term), [iso(false)]).
:- help(actor_send_after(+number,+integer,+term,-integer), [iso(false)]).
:- help(actor_cancel_timer(+integer), [iso(false)]).
:- help(supervisor_start(+list,-integer), [iso(false)]).
:- help(supervisor_start(+list,-integer,+list), [iso(false)]).
:- help(supervisor_stop(+integer), [iso(false)]).
:- help(supervisor(+list,+list), [iso(false)]).
:- help(supervisor_start_child(+integer,+callable,-integer), [iso(false)]).
:- help(supervisor_terminate_child(+integer,+integer), [iso(false)]).
:- help(supervisor_children(+integer,-list), [iso(false)]).
