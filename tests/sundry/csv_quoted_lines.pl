% A quoted CSV field that went on to the next line lost the line break, a quote that ended a line ended the field
% there, and a file ending inside quotes dropped the row. The line breaks are now part of the field, as in SWI, and
% an unterminated field is what there was.

:- initialization(main).

rows(Text, Fn) :-
	F = 'tmp_csv_quoted_lines.csv',
	open(F, write, W), write(W, Text), close(W),
	parse_csv_file(F, [functor(Fn)]),
	delete_file(F),
	findall(T, (between(0, 4, N), functor(T, Fn, N), catch(call(T), _, fail)), L),
	writeq(L), nl.

main :-
	rows('a,"b\nc",d\ne,f,g\n', r1),
	rows('a,"\nb",c\n', r2),
	rows('x,y\na,"b\nc\n', r3),
	rows('a,"b\r\nc",d\r\n', r4),
	rows('a,"b,""c""\n\nd",e\n', r5),
	rows('a,b\n"c",d\n', r6).
