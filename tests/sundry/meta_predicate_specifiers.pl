% meta_predicate/1 took any argument specifier, so meta_predicate(foo(x)) was declared, and a conjunction at run
% time declared (',')/2. As in SWI, a specifier is 0..9, :, ^, //, +, -, ? or *.

:- initialization(main).

t(G) :- catch((G -> R = ok ; R = failed), error(E, _), R = E), writeq(R), nl.

main :-
	t(meta_predicate(mp1(0, 9, :, ^, //, +, -, ?, *))),
	t(meta_predicate(mp2(x))),
	t(meta_predicate(mp3(10))),
	t(meta_predicate(mp4(1.5))),
	t(meta_predicate(mp5(f(x)))),
	t(meta_predicate(mp6(_))),
	t(meta_predicate((mp7(0), mp8(?, 1)))),
	t(predicate_property(mp8(_, _), meta_predicate(P8))), writeq(P8), nl,
	t(predicate_property((_, _), meta_predicate(PC))), writeq(PC), nl,
	t(meta_predicate((mp9(0), mp10(bad)))),
	consult('meta_predicate_specifiers/mpd_ok'),
	t(predicate_property(mpd_ok(_, _, _), meta_predicate(PD))), writeq(PD), nl,
	consult('meta_predicate_specifiers/mpd_bad'),
	t(predicate_property(mpd_bad(_), meta_predicate(PB))), writeq(PB), nl.
