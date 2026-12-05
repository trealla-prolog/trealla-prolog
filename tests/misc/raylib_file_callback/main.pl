% raylib_file_callback/2: text and data loads and saves through closures, raylib's own PNG writer and reader
% going through them, a load or save that fails, an error raised after the call, none, and bad kinds.
% Run by ../raylib_file_callback.sh, which skips it where raylib or the FFI is missing.

:- use_module(library(raylib)).
:- initialization(main).
:- dynamic(file/2).

t(Label, Goal, Show) :-
	(   catch(Goal, E, true)
	->  (var(E) -> format("~w: ~q~n", [Label, Show]) ; format("~w: raised ~q~n", [Label, E]))
	;   format("~w: failed~n", [Label])
	).

load(F, T) :- file(F, T).
save(F, T) :- retractall(file(F, _)), assertz(file(F, T)).
refuse(_, _) :- fail.
boom(_, _) :- throw(boom).

main :-
	raylib_const('LOG_NONE', None),
	'SetTraceLogLevel'(None),
	raylib_file_callback(save_text, save),
	raylib_file_callback(load_text, load),
	t(save_text, ('SaveFileText'("a.txt", "héllo wörld"), file('a.txt', T0)), T0),
	t(load_text, 'LoadFileText'("a.txt", T1), T1),
	t(load_text_missing, \+ 'LoadFileText'("missing.txt", _), null),
	t(load_text_empty, (save('e.txt', ""), 'LoadFileText'("e.txt", T2)), T2),
	raylib_file_callback(save_data, save),
	raylib_file_callback(load_data, load),
	t(save_data, ('$array_to_pointer'(uint8, [0,1,255,10], P), 'SaveFileData'("b.bin", P, 4),
		'$free_struct_pointer'(P), file('b.bin', B)), B),
	t(load_data, ('$array_to_pointer'(sint, [0], SP), 'LoadFileData'("b.bin", SP, D),
		'$pointer_to_array'(sint, SP, 1, [N]), '$pointer_to_array'(uint8, D, N, Bs),
		'UnloadFileData'(D), '$free_struct_pointer'(SP)), N-Bs),
	t(png, (raylib_color('RED', Red), 'GenImageColor'(3, 2, Red, Img), 'ExportImage'(Img, "red.png"),
		'UnloadImage'(Img), 'LoadImage'("red.png", Img2), Img2 = [image, _, W, H|_], 'UnloadImage'(Img2),
		file('red.png', [137,0'P,0'N,0'G|_])), W*H),
	t(load_data_bad, (save('x.bin', notalist), '$array_to_pointer'(sint, [0], SP2),
		call_cleanup('LoadFileData'("x.bin", SP2, _), '$free_struct_pointer'(SP2))), no),
	raylib_file_callback(save_text, refuse),
	t(save_refused, \+ 'SaveFileText'("c.txt", "x"), false),
	raylib_file_callback(load_text, boom),
	t(load_raises, 'LoadFileText'("d.txt", _), no),
	raylib_file_callback(load_text, none),
	t(load_text_none, \+ 'LoadFileText'("no such file.txt", _), raylib),
	t(bad_kind, raylib_file_callback(bogus, load), no),
	t(var_kind, raylib_file_callback(_, load), no),
	t(var_closure, raylib_file_callback(load_text, _), no).
