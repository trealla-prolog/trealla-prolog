% Each byte of a file mapped as binary is a character, but what read text took them as UTF-8: ~s printed é for its two
% bytes, and what follows gave other answers than for an equal list.

:- initialization(main).

:- use_module(library(tabling)).

:- table len/2.
len(S, N) :- string_length(S, N).

% Each has a file of its own, as writing one again can change what is mapped from it

mapped(N, Bs, T) :-
	atom_concat('tmp.byte_strings_', N, F),
	open(F, write, S, [type(binary)]), forall(member(B, Bs), put_byte(S, B)), close(S),
	open(F, read, S2, [type(binary), mmap(T)]), close(S2), delete_file(F).

% What it is made of, as codes

codes([], []) :- !.
codes([X|Xs], [Y|Ys]) :- !, codes(X, Y), codes(Xs, Ys).
codes(X, Y) :- atom(X), atom_length(X, 1), !, char_code(X, Y).
codes(X, Ys) :- atom(X), !, atom_codes(X, Ys).
codes(X, X).

t(N, G, X) :- ( catch(G, error(E, _), true) -> ( nonvar(E) -> R = E ; codes(X, R) ) ; R = no ), print(N-R), nl.

main :-
	mapped(text, [0'a, 0xC3, 0xA9, 0xFF, 0'b], T),
	mapped(e, [0xC3, 0xA9], E),
	mapped(format, [0'~, 0's, 0xC3, 0xA9, 0'|], Fmt),
	char_code(A, 0xC3), char_code(C, 0xA9),
	t(s, format(atom(X1), "~s", [T]), X1),
	t(s3, format(atom(X2), "~3s", [T]), X2),
	t(w, format(atom(X3), "~w", [T]), X3),
	t(fmt, format(atom(X4), Fmt, [E]), X4),
	t(length, string_length(T, X5), X5),
	t(upper, string_upper(E, X6), X6),
	t(codes, string_codes(T, X7), X7),
	t(concat, string_concat(T, E, X8), X8),
	t(join, atomic_list_concat([T, E], '-', X9), X9),
	t(split, split_string(T, [C], "", [X10, Y10]), [X10, Y10]),
	t(split, split_string("aÃ©b", E, "", [X11, Y11, Z11]), [X11, Y11, Z11]),
	t(sub, sub_string(T, 1, 2, _, X12), X12),
	t(find, sub_string(T, X14, 2, _, E), X14),
	t(replace, replace(T, E, "-", X15), X15),
	t(url, urlenc(E, X16, []), X16),
	t(dot, sre_match(".", E, X17, Y17), [X17, Y17]),
	t(star, sre_match("a.*[^ÿ]", T, X18, Y18), [X18, Y18]),
	t(bytes, sre_match(E, T, X19, Y19), [X19, Y19]),
	t(none, sre_subst("x", T, X20, _), X20),
	t(term, ( read_term_from_atom(E, X21, []), true ), X21),
	t(all, findall(X22-Y22, sub_string(T, X22, _, Y22, "Ã"), L22), L22),
	t(all, findall(X23-Y23, sub_string("aÃ©Ã", X23, _, Y23, E), L23), L23),
	t(over, sub_string(T, X24, _, _, "Ā"), X24),
	t(split4, split(T, C, X25, Y25), [X25, Y25]),
	t(open_string, ( open_string(E, S), get_char(S, X26), get_char(S, Y26), close(S) ), [X26, Y26]),
	t(table, ( len("é", X27), len(E, Y27) ), [X27, Y27]).

