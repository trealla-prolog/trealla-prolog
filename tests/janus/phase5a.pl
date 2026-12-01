% Phase 5a acceptance: the compatibility surface.
%
% The six XSB spellings and the two SWI conveniences kept in scope by
% section 2 of docs/janus-design.md. Phase 7 runs suites that call these
% names, so they have to exist and mean the right thing.

:- set_prolog_flag(empty_args, true).
:- use_module(library(janus)).
:- use_module(library(lists)).

chk(Label, Goal, Got, Want) :-
	(   catch(Goal, E, (format("  ~w~t~30| RAISED ~p~n", [Label, E]), fail))
	->  (   Got == Want
	    ->  format("  ~w~t~30| ok~n", [Label])
	    ;   format("  ~w~t~30| GOT ~p WANT ~p~n", [Label, Got, Want])
	    )
	;   format("  ~w~t~30| FAILED~n", [Label])
	).

err(Label, Goal) :-
	(   catch(Goal, error(E, _), (format("  ~w~t~30| ~p~n", [Label, E]), true))
	->  true
	;   format("  ~w~t~30| NO ERROR RAISED~n", [Label])
	).

% Only the class is shown: the message wording changes between Pythons.
err_type(Label, Goal) :-
	catch(( Goal, R = none ), error(python_error(Type, _), _), R = Type),
	(   R == none
	->  format("  ~w~t~30| NO ERROR RAISED~n", [Label])
	;   format("  ~w~t~30| python_error ~w~n", [Label, R])
	).

handle_or_value(H, W) :-
	(   py_is_object(H) -> W = handle, py_free(H) ;   W = H   ).

% A function goes to Python as a handle: the atom int would arrive as the str 'int'.
fn(Name, F) :- py_call(builtins:Name, F).

main :-
	write('py_type'), nl,
	chk('an integer', py_type(42, T1), T1, int),
	chk('a bignum', ( B is 2^70, py_type(B, T2) ), T2, int),
	chk('a float', py_type(1.5, T3), T3, float),
	chk('an atom', py_type(hello, T4), T4, str),
	chk('a list', py_type([1,2], T5), T5, list),
	chk('a tuple', py_type(-(1,2), T6), T6, tuple),
	chk('a dict', py_type({a:1}, T7), T7, dict),
	chk('the empty dict', py_type({}, T8), T8, dict),
	chk('a set', py_type(py_set([1]), T9), T9, set),
	chk('a rational', ( R is 1 rdiv 3, py_type(R, T10) ), T10, 'Fraction'),
	chk('@true', py_type(@true, T11), T11, bool),
	chk('@none', py_type(@none, T12), T12, 'NoneType'),
	chk('a handle',
	    ( py_call(builtins:list([1]), H, [py_object(true)]), py_type(H, T13) ),
	    T13, list),

	nl, write('py_pp'), nl,
	chk('a dict prints as Python',
	    with_output_to(atom(P1), py_pp({a:1, b:2})), P1, '{\'a\': 1, \'b\': 2}\n'),
	chk('a list prints as Python',
	    with_output_to(atom(P2), py_pp([1, hello, 2.5])), P2, '[1, \'hello\', 2.5]\n'),

	nl, write('XSB spellings'), nl,
	chk('add_py_lib_dir',
	    ( add_py_lib_dir('/tmp/janus_xsb'), py_lib_dirs(Ds), last(Ds, L) ),
	    L, '/tmp/janus_xsb'),
	chk('janus_python_version',
	    ( janus_python_version(V), sub_atom(V, 0, 2, _, Pre) ), Pre, '3.'),
	chk('value/3 commits',
	    findall(X, value({a:1, b:2}, K, X), Xs), Xs, [1]),
	chk('values/3 still enumerates',
	    findall(K-X, values({a:1, b:2}, K, X), Ys), Ys, [a-1, b-2]),
	chk('value/3 by key', value({a:1, b:2}, b, V2), V2, 2),

	nl, write('obj_dir and obj_dict'), nl,
	% not a str: with py_object(true) an exact scalar still translates,
	% so builtins:str(hi) comes back as the atom hi and not a handle.
	chk('obj_dir of a list lists methods',
	    ( py_call(builtins:list([1]), S, [py_object(true)]),
	      obj_dir(S, Dir), memberchk(append, Dir) -> D1 = yes ; D1 = no ),
	    D1, yes),
	chk('obj_dict of an instance',
	    ( janus:py_run_('import builtins\nclass _P:\n    def __init__(self): self.x = 7\nbuiltins._p = _P()'),
	      py_call(builtins:'_p', Obj, [py_object(true)]),
	      obj_dict(Obj, Dict) ), Dict, {x:7}),

	nl, write('py_next'), nl,
	chk('steps an iterator',
	    ( py_call(builtins:iter([10,20,30]), It, [py_object(true)]),
	      py_next(It, N1), py_next(It, N2), py_next(It, N3) ),
	    [N1,N2,N3], [10,20,30]),
	chk('fails when exhausted',
	    ( py_call(builtins:iter([1]), It2, [py_object(true)]),
	      py_next(It2, _),
	      ( py_next(It2, _) -> R1 = again ; R1 = exhausted ) ),
	    R1, exhausted),
	err('py_next of a non-object', py_next(hello, _)),
	err('py_next of an unbound var', py_next(_, _)),
	err_type('py_next when it raises',
	    ( fn(int, Int), py_call(builtins:map(Int, ['1', x]), It3, [py_object(true)]),
	      py_next(It3, _), py_next(It3, _) )),

	nl, write('iter(true), as in XSB'), nl,
	chk('a range becomes a list',
	    py_call(builtins:range(1,5), L1, [iter(true)]), L1, [1,2,3,4]),
	chk('without it a range is a handle',
	    ( py_call(builtins:range(1,3), H1), handle_or_value(H1, W1) ), W1, handle),
	chk('iter(false) is the default',
	    ( py_call(builtins:range(1,3), H2, [iter(false)]), handle_or_value(H2, W2) ), W2, handle),
	chk('a map',
	    ( fn(abs, Abs), py_call(builtins:map(Abs, [-1,-2]), L2, [iter(true)]) ), L2, [1,2]),
	chk('a zip, of tuples',
	    py_call(builtins:zip([1,2], [a,b]), L3, [iter(true)]), L3, [1-a, 2-b]),
	chk('an empty range',
	    py_call(builtins:range(0), L4, [iter(true)]), L4, []),
	chk('py_func takes it too',
	    py_func(builtins, range(1,3), L5, [iter(true)]), L5, [1,2]),
	chk('a list stays a list',
	    py_call(builtins:list([1,2]), L6, [iter(true)]), L6, [1,2]),
	chk('a str stays an atom',
	    py_call(builtins:str(abc), L7, [iter(true)]), L7, abc),
	chk('a dict stays a dict',
	    py_call(builtins:dict([a-1]), L8, [iter(true)]), L8, {a:1}),
	chk('with py_object a list stays a handle',
	    ( py_call(builtins:list([1]), H3, [py_object(true), iter(true)]),
	      handle_or_value(H3, W3) ), W3, handle),
	chk('with py_object a range is listed',
	    py_call(builtins:range(1,3), L9, [py_object(true), iter(true)]), L9, [1,2]),
	chk('not iterable stays a handle',
	    ( py_call(builtins:object(), H4, [iter(true)]), handle_or_value(H4, W4) ), W4, handle),
	err_type('raising partway',
	    ( fn(int, Int2), py_call(builtins:map(Int2, ['1', x]), _, [iter(true)]) )),
	chk('the next call is clean', py_call(builtins:abs(-4), A4), A4, 4),

	nl, write('py_iter when it raises'), nl,
	err_type('py_iter raising partway',
	    ( fn(int, Int3), findall(X, py_iter(builtins:map(Int3, ['1', x]), X), _) )),
	chk('the next call is clean', py_call(builtins:abs(-5), A5), A5, 5).
