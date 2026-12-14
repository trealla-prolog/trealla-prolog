% call(M:G, A...) in a clause body with G unbound when the clause was compiled took the extra arguments onto G's
% cell and lost them, so G ran with none: existence_error(procedure, w/0). M1:M2:G lost them the same way, compiled
% or not.

:- initialization(main).

w(A, ok(A)).

p1(M, G) :- call(M:G, a, R), write(p1(R)), nl.
p2(G) :- call(user:G, a, R), write(p2(R)), nl.
p3(M) :- call(M:w, a, R), write(p3(R)), nl.
p4(M, G) :- call(M:G, a, R), write(p4(R)), nl, fail.
p4(_, _) :- write(p4_retried), nl.
p5(G) :- catch(call(user:G, a), error(E, _), (write(p5(E)), nl)).

main :-
	p1(user, w),
	p1(lists, append([x])),
	p2(w),
	p3(user),
	p4(user, w),
	p5(1),
	p5(_).

% Nested qualification names the innermost module, compiled or not

p6(G) :- call(lists:G, [y], b, R), write(p6(R)), nl.
p7 :- call(user:(lists:append), [z], c, R), write(p7(R)), nl.
p8 :- call(user:(user:(lists:append)), [z], c, R), write(p8(R)), nl.
p9(G) :- call(user:(lists:G), [z], c, R), write(p9(R)), nl.

:- initialization((p6(user:append), p6(lists:(user:append)), p7, p8, p9(append))).
