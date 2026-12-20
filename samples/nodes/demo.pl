% The whole demo from one command, on one machine: tpl -q demo.pl
%
% It runs the planner here, starts the checker's node and a writer's node as processes of their own, kills the
% writer's node once three notices are in, and stops the others at the end. The nodes listen on 3060 to 3062, or on
% the port given and the next two: tpl -q demo.pl -- 4060.

:- use_module(library(actors)).
:- use_module(library(actors/webnodes)).
:- use_module(library(lists)).
:- use_module(planner).
:- initialization((demo, halt)).

:- prolog_load_context(directory, D), assertz(here(D)).

% The other nodes start first, so neither inherits this node's listening socket, and the cleanup stops them however
% the run ends.

demo :-
	(	current_prolog_flag(argv, [Cs|_]), number_chars(Port, Cs) -> true
	;	Port = 3060
	),
	url(Port, Planner),
	Port1 is Port + 1, url(Port1, Checker),
	Port2 is Port + 2, url(Port2, Writer),
	random_between(0, 1000000000000, R),
	format(atom(Cookie), "shed-~d", [R]),
	setup_call_cleanup(
		(	start_node(checker, Checker, Cookie, C),
			start_node(writer, Writer, Cookie, W)
		),
		once((	node_start([name(Planner), cookie(Cookie)]),
			up(Checker), up(Writer),
			run(Checker, kill_after(3, W))
		)),
		forall(member(Pid, [C, W]), (process_kill(Pid), process_wait(Pid, _)))).


url(Port, URL) :- format(atom(URL), "ws://127.0.0.1:~d/node", [Port]).

% A node as a process of its own: tpl, as this one was started, running Module:start(URL, Cookie) from its file.

start_node(Module, URL, Cookie, Pid) :-
	current_prolog_flag(raw_argv, [Tpl0|_]),
	atom_chars(Tpl, Tpl0),
	( ( sub_atom(Tpl, _, _, _, '/') ; sub_atom(Tpl, _, _, _, '\\') ) -> Exe = Tpl ; Exe = path(Tpl) ),
	here(Dir),
	format(atom(File), "~w/~w.pl", [Dir, Module]),
	format(atom(Goal), "~q:start(~q, ~q)", [Module, URL, Cookie]),
	process_create(Exe, ['-q', File, '-g', Goal], [stdin(null), process(Pid)]).

up(URL) :- up(URL, 100).

up(URL, N) :-
	(	catch(node_connect(URL), _, fail) -> true
	;	N > 0 -> sleep(0.1), N1 is N - 1, up(URL, N1)
	;	throw(error(existence_error(node, URL), demo/0))
	).

kill_after(K, Pid, N) :-
	(	N == K
	->	format("  -- the writer's node, process ~d, is killed as the next notice is drafted --~n", [Pid]),
		thread_create((sleep(0.1), process_kill(Pid, 9)), _, [detached(true)])
	;	true
	).
