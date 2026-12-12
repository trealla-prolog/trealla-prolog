% WebSocket framing (RFC 6455) over a file: the 5.7 examples byte for byte, lengths that need 16 and 64 bits, masks,
% fragments, and each protocol error library(http/websocket) refuses.

:- use_module(library(http/websocket)).
:- use_module(library(lists)).
:- initialization(main).

% Always opened in binary: Windows' text mode turns a masked 0x0A into CR LF and ends a read at 0x1A.

file('websocket_frames.tmp').

put_file(Bytes) :-
	file(F),
	setup_call_cleanup(open(F, write, S, [type(binary)]), maplist(put_byte(S), Bytes), close(S)).

get_file(Bytes) :-
	file(F),
	setup_call_cleanup(open(F, read, S, [type(binary)]), get_all(S, Bytes), close(S)).

get_all(S, Bytes) :-
	get_byte(S, B),
	(B == -1 -> Bytes = [] ; Bytes = [B|Bs], get_all(S, Bs)).

% Messages Mode sends, as the bytes they make...

sent(Mode, Msgs, Bytes) :-
	file(F),
	setup_call_cleanup(open(F, write, S, [type(binary)]), (ws_open(S, WS, [mode(Mode)]), maplist(ws_send(WS), Msgs)), close(S)),
	get_file(Bytes).

% The messages Mode receives from Bytes, up to end of file or an error...

received(Mode, Bytes, Msgs) :-
	received(Mode, Bytes, [], Msgs).

received(Mode, Bytes, Options, Msgs) :-
	put_file(Bytes),
	file(F),
	setup_call_cleanup(open(F, read, S, [type(binary)]), (ws_open(S, WS, [mode(Mode)|Options]), receive_all(WS, Msgs)), close(S)).

receive_all(WS, Msgs) :-
	catch(ws_receive(WS, M), error(E, _), M = error(E)),
	(	(M = error(_) ; memberchk(opcode(close), M)) -> Msgs = [M]
	;	Msgs = [M|Ms], receive_all(WS, Ms)
	).

name_var(Name=Name).

text_frame(Text, [0x81, N|Cs]) :-
	atom_codes(Text, Cs),
	length(Cs, N).

hex(Bytes) :-
	forall(member(B, Bytes), format(" ~|~`0t~16r~2+", [B])),
	nl.

test(Name, Goal) :-
	format("~w:", [Name]),
	(	\+ \+ catch(Goal, E, (format(" threw ~q~n", [E]), fail)) -> true
	;	format(" failed~n")
	).

show(Msgs) :-
	forall(member(M, Msgs), (write(' '), writeq(M))),
	nl.

error_row(Name, Mode, Bytes) :-
	test(Name, (received(Mode, Bytes, Msgs), show(Msgs))).

main :-
	test(unmasked_hello, (sent(server, [text("Hello")], B), hex(B))),
	test(read_unmasked, (received(client, [0x81,0x05,0x48,0x65,0x6c,0x6c,0x6f], M), show(M))),
	test(read_masked, (received(server, [0x81,0x85,0x37,0xfa,0x21,0x3d,0x7f,0x9f,0x4d,0x51,0x58], M), show(M))),
	test(fragments, (received(client, [0x01,0x03,0x48,0x65,0x6c,0x80,0x02,0x6c,0x6f], M), show(M))),
	test(ping_between_fragments, (received(client, [0x01,0x03,0x48,0x65,0x6c,0x89,0x02,0x6f,0x6b,0x80,0x02,0x6c,0x6f], M), show(M))),
	test(pong, (received(client, [0x8a,0x05,0x48,0x65,0x6c,0x6c,0x6f], M), show(M))),
	test(ping_sent, (sent(server, [ping("Hello"), pong, close(1000, "bye")], B), hex(B))),
	test(masked_sent, (sent(client, [text("Hello")], B), B = [B0, B1|Rest], length(Rest, N), format(" ~16r ~16r ~d~n", [B0, B1, N]))),
	test(masked_round_trip, (sent(client, [text("Hello"), binary([a,'\xff\'])], B), received(server, B, M), show(M))),
	test(len_16, (length(L, 256), maplist(=(x), L), sent(server, [binary(L)], B), B = [B0,B1,B2,B3|_], hex([B0,B1,B2,B3]),
		received(client, B, [M|_]), memberchk(data(D), M), length(D, N), format(" ~d~n", [N]))),
	test(len_64, (length(L, 65536), maplist(=(y), L), sent(server, [binary(L)], B), length(H, 10), append(H, _, B), hex(H),
		received(client, B, [M|_]), memberchk(data(D), M), length(D, N), format(" ~d~n", [N]))),
	test(empty_text, (received(client, [0x81,0x00], M), show(M))),
	test(nul_in_text, (received(client, [0x81,0x03,0x61,0x00,0x62], [M|_]), memberchk(data(D), M), atom_chars(A, D), atom_codes(A, Cs), format(" ~w~n", [Cs]))),
	test(utf8_across_fragments, (received(client, [0x01,0x01,0xc3,0x80,0x01,0xa9], M), show(M))),
	test(close_no_payload, (received(client, [0x88,0x00], M), show(M))),
	test(close_reason, (received(client, [0x88,0x05,0x03,0xe8,0x62,0x79,0x65], M), show(M))),
	test(close_code_registered, (received(client, [0x88,0x02,0x03,0xf4], M), show(M))),
	test(end_of_file, (received(client, [0x81,0x01,0x61], M), show(M))),
	test(json_format, (text_frame('{"n": [1]}', B), put_file(B), file(F), open(F, read, S, [type(binary)]), ws_open(S, WS, []),
		ws_receive(WS, M, [format(json)]), close(S), show([M]))),
	test(prolog_format, (text_frame('f(X, \'a b\').', B), put_file(B), file(F), open(F, read, S, [type(binary)]), ws_open(S, WS, []),
		ws_receive(WS, M, [format(prolog), variable_names(Vs)]), close(S), maplist(name_var, Vs), show([M]))),
	error_row(mask_server, server, [0x81,0x01,0x61]),
	error_row(mask_client, client, [0x81,0x81,0,0,0,0,0x61]),
	error_row(reserved_bits, client, [0xc1,0x00]),
	error_row(opcode, client, [0x83,0x00]),
	error_row(fragmented_control, client, [0x09,0x00]),
	length(Long, 126), maplist(=(0x61), Long),
	error_row(control_too_long, client, [0x89,0x7e,0x00,0x7e|Long]),
	error_row(continuation, client, [0x80,0x00]),
	error_row(unfinished_message, client, [0x01,0x01,0x61,0x81,0x01,0x62]),
	error_row(length, client, [0x82,0x7f,0x80,0,0,0,0,0,0,0]),
	error_row(close_payload, client, [0x88,0x01,0x03]),
	error_row(close_code_1005, client, [0x88,0x02,0x03,0xed]),
	error_row(close_code_999, client, [0x88,0x02,0x03,0xe7]),
	error_row(invalid_utf8, client, [0x81,0x02,0xc3,0x28]),
	error_row(overlong, client, [0x81,0x02,0xc0,0x80]),
	error_row(surrogate, client, [0x81,0x03,0xed,0xa0,0x80]),
	error_row(past_10ffff, client, [0x81,0x04,0xf4,0x90,0x80,0x80]),
	error_row(close_reason_utf8, client, [0x88,0x03,0x03,0xe8,0xff]),
	error_row(unexpected_eof, client, [0x81,0x05,0x48]),
	error_row(after_error, client, [0xc1,0x00,0x81,0x01,0x61]),
	test(max_message_size, (received(client, [0x01,0x03,0x61,0x62,0x63,0x80,0x02,0x64,0x65], [max_message_size(4)], M), show(M))),
	test(send_errors, (file(F), open(F, write, S, [type(binary)]), ws_open(S, WS, [mode(server)]),
		length(L125, 125), maplist(=(a), L125), length(L123, 123), maplist(=(a), L123),
		forall(member(Msg, [foo(1), binary("☕"), ping([b|L125]), close(1000, [b|L123]), close(999, ""), _]),
			(catch(ws_send(WS, Msg), error(E, _), true), (E =.. [F1, A1|_], atomic(A1) -> format(" ~q(~q)", [F1, A1]) ; functor(E, F1, _), format(" ~q", [F1])))),
		ws_send(WS, ping(L125)), ws_send(WS, close(1000, L123)), close(S), get_file(B), length(B, N), format(" ~d~n", [N]))),
	test(close_codes_sent, (file(F), open(F, write, S, [type(binary)]), ws_open(S, WS, [mode(server)]),
		forall(member(C, [0, 999, 1000, 1003, 1004, 1005, 1006, 1007, 1014, 1015, 2999, 3000, 4999, 5000]),
			(catch((ws_send(WS, close(C, "")), R = sent), error(E, _), (E = domain_error(websocket_close_code, _) -> R = refused ; R = E)),
			format(" ~w ~w", [C, R]))),
		ws_send(WS, [opcode(close), data("")]), catch(ws_send(WS, [opcode(close), code(0), data("x")]), error(E0, _), true),
		close(S), get_file(B), length(B, N), format(" ~q ~d~n", [E0, N]))),
	test(property, (file(F), open(F, write, S, [type(binary)]), ws_open(S, WS, [mode(server), subprotocol(chat)]),
		findall(P, ws_property(WS, P), Ps), close(S), show([Ps]))),
	test(not_websocket, (file(F), open(F, write, S, [type(binary)]), catch(ws_send(S, text(a)), error(E, _), true), close(S), show([E]))),
	test(wrong_direction, (put_file([]), file(F), open(F, read, S, [type(binary)]), ws_open(S, WS, []), catch(ws_send(WS, text(a)), error(E1, _), true), close(S),
		open(F, write, S2, [type(binary)]), ws_open(S2, WS2, []), catch(ws_receive(WS2, _), error(E2, _), true), close(S2), show([E1, E2]))),
	test(close_twice, (file(F), open(F, write, S, [type(binary)]), ws_open(S, WS, [mode(server)]), ws_close(WS, 1000, ""), ws_close(WS, 1000, ""),
		get_file(B), hex(B))),
	file(F),
	delete_file(F).
