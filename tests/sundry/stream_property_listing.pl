% stream_property/2 with a variable stream or property kept its answers in '$stream_property' facts all callers shared,
% rebuilt at each call. It lists them for the call alone now, and listing every stream doesn't read ahead on any: that
% moved the position, and could wait for input.

:- initialization(main).

det(G) :- (call_cleanup(G, D = yes) -> (D == yes -> R = det ; R = choices) ; R = fails), writeq(R), nl.

main :-
	File = 'tests/sundry/stream_property_listing.pl',
	open(File, read, S, [alias(spl)]),
	get_char(S, _),
	findall(x, stream_property(_, _), _),
	stream_property(S, position(P)), writeq(position(P)), nl,
	findall(E, (stream_property(S1, end_of_stream(E)), S1 == S), Es), writeq(Es), nl,
	read_all(S),
	findall(E, (stream_property(S1, end_of_stream(E)), S1 == S), Fs), writeq(Fs), nl,

	% One answer leaves no choice, nor does the last
	det(stream_property(_, alias(spl))),
	det(stream_property(spl, alias(_))),
	det(stream_property(_, alias(nosuch))),
	det((stream_property(S, Q), Q = newline(_))),
	det(stream_property(S, _)),

	% A listing inside another, which cleared the outer one's facts
	findall(A-B, (stream_property(X, alias(A)), member(A, [user_input, user_output]), stream_property(Y, alias(B)), X \== Y, B \== user_error), ABs),
	writeq(ABs), nl,

	% The streams listed may be closed as they come
	open(File, read, _, []),
	forall((stream_property(Z, file_name(File)), stream_property(Z, mode(read))), close(Z)),
	findall(Z, stream_property(Z, file_name(File)), Zs), writeq(Zs), nl,

	% One variable for both, and properties that can't match
	det(stream_property(T, T)),
	det(stream_property(_, alias(f(_)))),
	det(stream_property(_, alias("user_input"))),
	det(stream_property(_, timeout(1))),
	(catch(user:'$stream_property'(_, _), error(Err, _), (writeq(Err), nl)) -> true ; writeq(no), nl).

read_all(S) :- get_char(S, C), peek_char(S, D), (D == end_of_file -> true ; C == end_of_file -> true ; read_all(S)).
