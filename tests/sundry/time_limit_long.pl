% '$alarm' kept a time limit's milliseconds in an int: call_with_time_limit(2200000, G) raised a domain error, as did
% any limit of 1e20 s or a bigint, and 4294967.3 s wrapped round to 4 ms and timed out a goal at once.

:- initialization(main).
:- dynamic(done/1).

try_limit(T, G) :-
	catch((call_with_time_limit(T, G) -> R = ok ; R = failed), E, (E = error(F, _) -> R = F ; R = E)),
	writeq(T-R), nl.

main :-
	try_limit(2200000, true),
	try_limit(4294967.3, sleep(0.05)),
	try_limit(1.0e20, true),
	try_limit(10000000000000000000000, true),
	try_limit(0.05, sleep(5)),
	try_limit(-1, true),
	task_create((call_with_time_limit(2200000, sleep(0.05)), assertz(done(task))), _),
	task_wait,
	(done(task) -> writeln(task_done) ; writeln(task_not_done)).
