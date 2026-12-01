% urlenc/3 decodes %00 to a NUL that stays in the text, and leaves a % without two hex digits after it as it is,
% as SWI's uri_encoded/3 does, where it read past the end of "a%". Results print as codes so the NUL shows.

:- initialization(main).

dec(Url) :- urlenc(Plain, Url, []), atom_codes(Plain, Cs), writeq(Url-Cs), nl.

main :-
	dec('a%00b'), dec('a%zzb'), dec('a%'), dec('a%4'), dec('%'), dec('a+b'), dec('a%2Bb'),
	dec('caf%C3%A9'), dec('%41%62'),
	atom_codes(Nul, [97,0,98]), urlenc(Nul, Enc, []), writeq(encoded-Enc), nl,
	urlenc(Back, Enc, []), ( Back == Nul -> writeln(round_trip) ; writeln(round_trip_failed) ),
	halt.
