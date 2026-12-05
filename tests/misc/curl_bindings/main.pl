% library(curl): a file:// URL fetched into a file, its easy handle typed, and one cleaned up raising rather than
% reaching freed memory. curl_easy_perform/3 gives the body to a closure as bytes, piece by piece, stops on a
% closure that fails or raises, and leaves curl's own write function after; curlopt/3 numbers as curl.h. Run by
% ../curl_bindings.sh, which skips it where libcurl or the FFI is missing. The files are kept in '.', and no path
% is printed.

:- use_module(library(curl)).
:- use_module(library(yall)).
:- initialization(main).

:- dynamic(piece/1).

keep(Bytes) :- assertz(piece(Bytes)).
pieces(Ps) :- findall(P, retract(piece(P)), Ps).

handle_for(Url, C) :-
	curlopt(xCURLOPT_URL, _, UrlOpt),
	curl_easy_init(C),
	curl_easy_setopt(C, UrlOpt, Url, _).

% The body of Url through a closure: its status, its pieces and all its bytes

body(Url, Res, N, Bytes) :-
	handle_for(Url, C),
	curl_easy_perform(C, keep, Res),
	curl_easy_cleanup(C),
	pieces(Ps), length(Ps, N), append(Ps, Bytes).

% A closure's outcome, the handle cleaned up after

closure_outcome(Url, Closure, Outcome) :-
	handle_for(Url, C),
	(	catch(curl_easy_perform(C, Closure, _), E, true) -> (var(E) -> Outcome = succeeded ; Outcome = E)
	;	Outcome = failed
	),
	curl_easy_cleanup(C).

t(Label, Goal, Show) :-
	(   catch(Goal, E, true)
	->  (var(E) -> format("~w: ~q~n", [Label, Show]) ; format("~w: raised ~q~n", [Label, E]))
	;   format("~w: failed~n", [Label])
	).

% A handle error by its formal, type and context, as its culprit holds an address

handle_error(Goal, Shape) :-
	catch((Goal, Shape = no_error), error(E, Ctx), (E =.. [F, T|_], Shape = error(F, T, Ctx))).

fetch(Url, To, Res) :-
	curlopt(xCURLOPT_WRITEDATA, _, WriteData),
	curlopt(xCURLOPT_URL, _, UrlOpt),
	curl_easy_init(C),
	setup_call_cleanup(open(To, write, S),
		(	stream_property(S, file(F)),
			curl_easy_setopt(C, WriteData, F, _),
			curl_easy_setopt(C, UrlOpt, Url, _),
			curl_easy_perform(C, Res)
		),
		close(S)),
	curl_easy_cleanup(C).

% A file:// URL for a file in '.', with / for Windows' \ and a third / before a drive letter

file_url(File, Url) :-
	working_directory(D0, D0),
	atom_chars(D1, D0),
	atomic_list_concat(Parts, '\\', D1),
	atomic_list_concat(Parts, '/', D),
	(	sub_atom(D, 0, 1, _, '/') -> Scheme = 'file://' ; Scheme = 'file:///' ),
	atomic_list_concat([Scheme, D, File], Url).

main :-
	In = 'curl_bindings_in.tmp', Out = 'curl_bindings_out.tmp',
	setup_call_cleanup(open(In, write, S), write(S, 'hello from curl'), close(S)),
	file_url(In, Url),
	t(fetch, (fetch(Url, Out, Res), read_file_to_string(Out, Got, [])), Res-Got),
	t(handle_type, (curl_easy_init(C1), foreign_handle(C1, T1), curl_easy_cleanup(C1)), T1),
	t(cleaned_up, (curl_easy_init(C2), curl_easy_cleanup(C2), handle_error(curl_easy_perform(C2, _), H1)), H1),
	t(cleanup_twice, (curl_easy_init(C3), curl_easy_cleanup(C3), handle_error(curl_easy_cleanup(C3), H2)), H2),
	t(not_handle, handle_error(curl_easy_perform(foo, _), H3), H3),
	t(closure_body, (body(Url, Res1, _, Bs1), atom_codes(A1, Bs1)), Res1-A1),
	Big = 'curl_bindings_big.tmp',
	setup_call_cleanup(open(Big, write, S2), (forall(between(1, 100000, _), put_char(S2, a)), put_char(S2, '\u00e9')),
		close(S2)),
	file_url(Big, BigUrl),
	t(closure_pieces, (body(BigUrl, Res2, N2, Bs2), length(Bs2, L2), append(_, [X, Y], Bs2), (N2 > 1 -> M = many ; M = one)),
		Res2-M-L2-[X, Y]),
	t(closure_fails, closure_outcome(Url, [_]>>fail, O1), O1),
	t(closure_raises, closure_outcome(Url, [_]>>throw(boom), O2), O2),
	t(closure_unbound, closure_outcome(Url, _, O3), O3),
	t(own_write_after, (handle_for(Url, C4), curl_easy_perform(C4, [_]>>true, _), curlopt(xCURLOPT_WRITEDATA, _, WD),
		setup_call_cleanup(open(Out, write, S4), (stream_property(S4, file(F4)), curl_easy_setopt(C4, WD, F4, _),
			curl_easy_perform(C4, Res4)), close(S4)),
		curl_easy_cleanup(C4), read_file_to_string(Out, Got4, [])), Res4-Got4),
	t(closure_cleaned_up, (curl_easy_init(C5), curl_easy_cleanup(C5), handle_error(curl_easy_perform(C5, keep, _), H5)), H5),
	t(curlopt_numbers, (findall(N, (member(O, [xCURLOPT_WRITEFUNCTION, xCURLOPT_URL, xCURLOPT_PORT,
		xCURLOPT_INFILESIZE_LARGE, xCURLOPT_CAINFO_BLOB]), curlopt(O, _, N)), Ns), curlopt(Name, _, 10002)), Ns-Name),
	delete_file(In), delete_file(Out), delete_file(Big).
