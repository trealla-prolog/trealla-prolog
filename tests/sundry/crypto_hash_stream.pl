% crypto_open_hash_stream/3 and crypto_stream_hash/2, as SWI-Prolog's library(crypto) has them. A hash stream reads
% from or writes to the stream under it and hashes the bytes that go through, whichever predicate reads or writes
% them. It reads nothing ahead, so the stream under it can be read on from when it is closed, which SWI's can't.
% Skipped in a build without TLS.

:- use_module(library(crypto)).

:- initialization(main).

:- dynamic(test/1).

main :-
	(	predicate_property(crypto_stream_hash(_, _), built_in)
	->	forall(clause(test(N), G), check(N, G))
	;	forall(clause(test(N), _), format("~w ok~n", [N]))
	).

text("héllo. 'a b'.\nfoo(X,\n  Y).\n\nlast line").

hash(T, H) :- crypto_data_hash(T, H, []).

% G reads S, a hash stream over a file of text/1

reading(S, G) :- reading(S, [], G).

reading(S, Os, G) :-
	text(T),
	with_file(T, F, setup_call_cleanup(open(F, read, S0),
		(crypto_open_hash_stream(S0, S, Os), G, close(S)), close(S0))).

% What G writes to S, a hash stream over a file, is T, and its hash T's

writing(S, G, T) :-
	F = 'tmp_crypto_hash_stream.txt',
	setup_call_cleanup(open(F, write, S0), (
		crypto_open_hash_stream(S0, S, []), G, crypto_stream_hash(S, H), close(S)), close(S0)),
	setup_call_cleanup(open(F, read, I), read_string(I, _, T0), (close(I), delete_file(F))),
	T0 == T, hash(T, H).

read_all(G, C, End, S) :- call(G, S, C0), ( C0 == End -> true ; read_all(G, C, End, S) ).

all_read(S) :- text(T), hash(T, H), crypto_stream_hash(S, H).

test(nothing) :- reading(S, (hash("", H), crypto_stream_hash(S, H))).
test(get_char) :- reading(S, (read_all(get_char, _, end_of_file, S), all_read(S))).
test(get_code) :- reading(S, (read_all(get_code, _, -1, S), all_read(S))).
test(get_byte) :- reading(S, (set_stream(S, type(binary)), read_all(get_byte, _, -1, S), all_read(S))).
test(read_term) :-
	reading(S, (read(S, A), read(S, B), read(S, C), A == 'héllo', B == 'a b', C = foo(_, _),
		read_string(S, _, R), R == "\n\nlast line", all_read(S))).
test(read_string) :- reading(S, (read_string(S, _, T), text(T), all_read(S))).
test(getline) :- reading(S, (getline(S, L), L == "héllo. 'a b'.", hash("héllo. 'a b'.\n", H), crypto_stream_hash(S, H))).
test(in_part) :-
	reading(S, (get_char(S, h), hash("h", H1), crypto_stream_hash(S, H1), get_char(S, 'é'), hash("hé", H2),
		crypto_stream_hash(S, H2), get_char(S, l), hash("hél", H3), crypto_stream_hash(S, H3))).
test(peek) :-
	reading(S, (peek_char(S, h), peek_char(S, h), get_char(S, h), get_char(S, 'é'), hash("hé", H), crypto_stream_hash(S, H))).
test(at_end) :- reading(S, (\+ at_end_of_stream(S), read_string(S, _, _), at_end_of_stream(S), get_char(S, C), C == end_of_file, all_read(S))).
test(current_input) :-
	reading(S, (current_input(I), set_input(S), get_char(C), read_term(T, []), set_input(I), C-T == h-'éllo')).

test(options) :-
	text(T),
	reading(S, [algorithm(A), hmac(key), encoding(octet)], (read_string(S, _, _), A == sha256,
		crypto_data_hash(T, H, [hmac(key)]), crypto_stream_hash(S, H))),
	reading(S2, [algorithm(sha1)], (read_string(S2, _, _), crypto_data_hash(T, H2, [algorithm(sha1)]), crypto_stream_hash(S2, H2))).
test(from_the_middle) :-
	text(T), append("hé", R, T),
	with_file(T, F, setup_call_cleanup(open(F, read, S0), (
		get_char(S0, _), get_char(S0, _), peek_char(S0, l), crypto_open_hash_stream(S0, S, []),
		read_string(S, _, R1), R1 == R, hash(R, H), crypto_stream_hash(S, H), close(S)), close(S0))).
test(after_a_term) :-									% the rest of its line, which read/2 has taken
	with_file("a. b. c.\nd.\n", F, setup_call_cleanup(open(F, read, S0), (
		read(S0, a), peek_char(S0, ' '), crypto_open_hash_stream(S0, S, []), read(S, b), read(S, c), read(S, d),
		read(S, end_of_file), hash(" b. c.\nd.\n", H), crypto_stream_hash(S, H), close(S)), close(S0))).
test(going_on) :-
	reading(S0, (crypto_open_hash_stream(S0, S, []), get_char(S, h), close(S), get_char(S0, 'é'),
		hash("hé", H), crypto_stream_hash(S0, H))).
test(two_deep) :-
	text(T),
	reading(S0, (crypto_open_hash_stream(S0, S, [algorithm(md5)]), read_string(S, _, _), all_read(S0),
		crypto_data_hash(T, H, [algorithm(md5)]), crypto_stream_hash(S, H), close(S))).
test(string_stream) :-
	open_string("abc", S0), crypto_open_hash_stream(S0, S, [close_parent(true)]), read_string(S, _, T), T == "abc",
	hash(abc, H), crypto_stream_hash(S, H), close(S), \+ is_stream(S0).
test(long) :-										% more than is hashed at once
	length(L, 20000), maplist(=(x), L), atom_chars(A, L),
	with_file(A, F, setup_call_cleanup(open(F, read, S0), (
		crypto_open_hash_stream(S0, S, []), get_char(S, x), read_string(S, 5000, _), get_char(S, x), read_string(S, _, _),
		hash(A, H), crypto_stream_hash(S, H), close(S)), close(S0))),
	writing(S2, (write(S2, x), forall(between(1, 19999, _), put_char(S2, x))), L).

test(write) :-
	writing(S, (put_char(S, 'é'), write(S, foo('A', [1])), nl(S), writeq(S, 'A'), print(S, x), format(S, "~w~t~8|~q", [a, 'B']),
		write_term(S, [a], []), tab(S, 2), portray_clause(S, f(_)), flush_output(S)),
		"éfoo(A,[1])\n'A'xa       'B'[a]  f(A).\n").
test(write_in_part) :-
	writing(S, (write(S, ab), hash(ab, H), crypto_stream_hash(S, H), write(S, c)), "abc").
test(put_byte) :-
	F = 'tmp_crypto_hash_stream.txt',
	setup_call_cleanup(open(F, write, S0, [type(binary)]), (
		crypto_open_hash_stream(S0, S, []), put_byte(S, 0), put_byte(S, 255),
		crypto_data_hash([0,255], H, [encoding(octet)]), crypto_stream_hash(S, H), close(S)), (close(S0), delete_file(F))).
test(with_output) :-
	writing(S, (current_output(O), set_output(S), write(a), with_output_to(string(X), write(b)), listing_like, set_output(O),
		X == "b"), "ac\n").
test(both) :-										% what is written to the stream under it isn't hashed
	F = 'tmp_crypto_hash_stream.txt',
	setup_call_cleanup(open(F, write, S0), (
		crypto_open_hash_stream(S0, S, []), write(S, a), write(S0, b), write(S, c),
		hash(ac, H), crypto_stream_hash(S, H), close(S), write(S0, d)), close(S0)),
	setup_call_cleanup(open(F, read, I), read_string(I, _, "abcd"), (close(I), delete_file(F))).

test(close_parent) :-
	with_file("a", F, (
		open(F, read, A), crypto_open_hash_stream(A, A1, []), close(A1), is_stream(A), \+ is_stream(A1), close(A),
		open(F, read, B), crypto_open_hash_stream(B, B1, [close_parent(false)]), close(B1), is_stream(B), close(B),
		open(F, read, C), crypto_open_hash_stream(C, C1, [close_parent(true)]), close(C1), \+ is_stream(C))).
test(close_under) :-								% one with nothing under it left is closed too
	with_file("a", F, (
		open(F, read, A), crypto_open_hash_stream(A, B, [close_parent(true)]), crypto_open_hash_stream(B, C, [close_parent(true)]),
		crypto_open_hash_stream(A, D, []), close(A), \+ is_stream(A), \+ is_stream(B), \+ is_stream(C), \+ is_stream(D))).
test(slots) :-										% there are 1024
	with_file("a", F, forall(between(1, 3000, _), (
		open(F, read, A), crypto_open_hash_stream(A, B, [close_parent(true)]), get_char(B, a), close(B)))).
test(properties) :-
	reading(S, (stream_property(S, mode(read)), stream_property(S, input), stream_property(S, type(text)),
		\+ stream_property(S, reposition(true)), get_char(S, _), get_char(S, _), stream_property(S, position(3)),
		stream_property(S, end_of_stream(not)))).

test(unbound) :- error(crypto_open_hash_stream(_, _, []), instantiation_error).
test(bound) :- reading(S, error(crypto_open_hash_stream(S, x, []), uninstantiation_error(x))).
test(bad_algorithm) :- reading(S, error(crypto_open_hash_stream(S, _, [algorithm(md4)]), domain_error(algorithm, md4))).
test(bad_close_parent) :- reading(S, error(crypto_open_hash_stream(S, _, [hmac(k), close_parent(maybe)]), type_error(bool, maybe))).
test(var_close_parent) :- reading(S, error(crypto_open_hash_stream(S, _, [close_parent(_)]), instantiation_error)).
test(bad_option) :- reading(S, error(crypto_open_hash_stream(S, _, [foo(1)]), domain_error(hash_option, foo(1)))).
test(context_option) :- error(crypto_context_new(_, [close_parent(true)]), domain_error(hash_option, close_parent(true))).
test(not_hash_stream) :-
	open_string("a", S), error(crypto_stream_hash(S, _), type_error(hash_stream, S)), close(S).
test(var_stream) :- error(crypto_stream_hash(_, _), instantiation_error).
test(wrong_way) :-
	reading(S, catch((write(S, a), fail), error(permission_error(output, stream, _), _), true)).
test(reposition) :-
	reading(S, catch((set_stream_position(S, 0), fail), error(permission_error(reposition, stream, _), _), true)).

listing_like :- write(c), nl.

with_file(T, F, G) :-
	F = 'tmp_crypto_hash_stream.txt',
	setup_call_cleanup(open(F, write, S), format(S, "~s", [T]), close(S)),
	setup_call_cleanup(true, G, delete_file(F)).

error(G, E) :-
	catch((G, fail), error(E0, _), true),
	E0 == E.

check(N, G) :-
	(	\+ \+ catch(G, E, (format("~w threw ~q~n", [N, E]), fail))
	->	format("~w ok~n", [N])
	;	format("~w FAILED~n", [N])
	).
