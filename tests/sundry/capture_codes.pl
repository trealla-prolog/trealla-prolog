:- initialization(main).

% with_output_to/2 captures to codes(Cs) as in SWI-Prolog; it used to
% have no clause for it and failed.

?- with_output_to(codes(Cs), (writeq(ok), nl)).
   Cs = [111,107,10].

?- with_output_to(codes(Cs), true).
   Cs = [].

?- with_output_to(codes(Cs), put_char('é')).
   Cs = [233].

?- with_output_to(codes([0'o,0'k]), write(ok)).
   true.

% a capture that doesn't match fails, as in SWI, and leaves output as it was

mismatch ?- with_output_to(codes([x]), write(ok)).
   outputs(""), false.

?- with_output_to(codes(_), fail).
   false.

?- catch(with_output_to(codes(_), (write(a), throw(x))), x, true).
   true.

?- with_output_to(codes(A), (write(x), with_output_to(codes(B), write(y)), write(z))).
   A = [120,122], B = [121].

main :- use_module(library(quads)), run_quads.
