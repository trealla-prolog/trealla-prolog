% load_files(Id, [stream(S)]) took no notice of the stream and looked for a file called Id. As in SWI, the rest of S is
% loaded as the source of that name, a path or not, in place of what was loaded as it before, and S is left open.

:- initialization(main).
:- dynamic(ls_d/1).
:- use_module(library(lists)).

t(G) :- catch(G, E, true) -> ( nonvar(E) -> ( E = error(F, _) -> true ; F = E ), print(F), nl ; true ) ; write(no), nl.
load(Id, Text) :- setup_call_cleanup(open_string(Text, S), load_files(Id, [stream(S)]), close(S)).
all(P) :- G =.. [P, X], t(( findall(X, user:G, L), print(P-L), nl )).

main :-
	open_string("ls_a(1).\nls_a(2).\n:- write(directive), nl.\n:- initialization((write(init), nl)).\n", S),
	t(load_files(ls_one, [if(true), stream(S)])), all(ls_a), t(( peek_char(S, C), print(C), nl )), close(S),
	t(load(ls_one, "ls_a(3).\nls_d(1).\n")), all(ls_a), assertz(ls_d(2)),
	t(load(ls_two, "ls_b(1).\n")), all(ls_a), all(ls_b),
	t(load(ls_one, "ls_a(4).\n")), all(ls_a), all(ls_b), all(ls_d),
	t(unload_files(ls_two)), all(ls_a), all(ls_b),
	open_string("skipped(1). ls_c(1).\nls_c(2).\n", S2), read(S2, T2), print(T2), nl,
	t(load_files(ls_three, [stream(S2)])), close(S2), all(ls_c),
	t(load(ls_mod, ":- module(ls_m, [ls_e/1, op(700, xfx, ===>)]).\nls_e(X) :- f(X).\nf(1).\n")), all(ls_e), t(( X3 = f(_), ls_m:X3, print(X3), nl )),
	t(load(ls_in:ls_id, "ls_g(1).\n")), t(( ls_in:ls_g(X4), print(X4), nl )), all(ls_g),
	t(unload_files(ls_in:ls_id)), t(ls_in:ls_g(_)),
	t(load(ls_ctx, ":- prolog_load_context(source, F), print(F), nl.\n")),
	t(load(ls_bad, "ls_h(1).\nls_h(.\n")), all(ls_h),
	t(load(ls_open, "ls_h(1). /* no end\n")), all(ls_h),
	file.

% As the text of a file, by its path: what consult/1 had loaded goes, and comes back with it

file :-
	open('tmp.load_files_stream.pl', write, S), write(S, 'ls_f(file).\n'), close(S),
	absolute_file_name('tmp.load_files_stream.pl', P),
	t(consult(P)), all(ls_f),
	t(load(P, "ls_f(stream).\n")), all(ls_f),
	t(consult(P)), all(ls_f),
	setup_call_cleanup(open(P, read, S2, [alias(ls_alias)]), load_files(ls_by_alias, [stream(ls_alias)]), close(S2)), all(ls_f),
	open(P, read, S3, [type(binary)]), t(load_files(ls_x, [stream(S3)])), close(S3),
	delete_file(P),
	open('tmp.load_files_stream.pl', write, S4), t(load_files(ls_x, [stream(S4)])), close(S4), delete_file(P),
	t(load_files(ls_x, [stream(ls_nostream)])), t(load_files(ls_x, [stream(_)])), t(load_files(ls_x, [stream(f(x))])),
	t(load(_, "a.")), t(load([a,b], "a.")), t(load(f(x), "a.")), t(load(1, "a.")).
