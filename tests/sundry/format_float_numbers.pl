% ~f ~e ~g refused every integer, as type_error(evaluable, 3/0), since 270abdb4 undid #100; SWI and Scryer take
% any number. ~f prints an integer exactly, a bigint included. A rational in ~d gave type_error(evaluable, 1r3/0).
% A rational in ~Nf, ~e or ~g, and an integer past 2^53 in the last two, went through a double, so the digits were wrong
% after the 16th and big ones overflowed; they are exact now, a half rounded away from zero, as in SWI.
% ~4096f of 1.0e300 printed 302 bytes past what it wrote into a 4096-byte buffer.

:- initialization(main).

t(F, A) :- catch((format(atom(O), F, A), writeq(O)), error(E, _), writeq(E)), nl.

main :-
	t("~2f", [3]), t("~2f", [1+2]), t("~3f|~0f|~f", [-7, 2^70+1, 0]), t("~2f", [2^70]), t("~4f", [1 rdiv 3]),
	t("~e|~2E|~g|~G", [3, 2^70, 1 rdiv 3, -5]), t("~2e", [-(2^70)]),
	t("~2f", [2^2000 rdiv 3]), t("~e", [2^2000]), t("~2f", [abc]), t("~2f", [_]),
	t("~d", [1 rdiv 3]), t("~D", [1 rdiv 3]), t("~*c", [1 rdiv 2, 0'x]),
	format(atom(A), "~4096f", [1.0e300]), atom_length(A, Len), sub_atom(A, _, 5, 0, End), writeq(Len-End), nl,
	t("~30f|~40f", [1 rdiv 3, -2 rdiv 7]), t("~0f|~5f", [10^30 rdiv 7, 2^100 rdiv 3]), t("~2f", [2^300 rdiv 3]),
	t("~0f ~0f ~0f ~0f", [1 rdiv 2, 5 rdiv 2, -5 rdiv 2, 7 rdiv 3]), t("~1f ~1f ~1f", [1 rdiv 4, 3 rdiv 4, -1 rdiv 4]),
	t("~2f ~2f ~2f", [999 rdiv 1000, -1999 rdiv 200, -1 rdiv 1000]), t("~0f ~18f", [1999 rdiv 2, 10^18-1 rdiv 2*10^18]),
	t("~18f|~19f|~36f", [1 rdiv 3*10^17, 1 rdiv 10^19, 1-(1 rdiv 10^36)]), t("~17f|~35f", [1-(1 rdiv 10^18), 1-(1 rdiv 10^36)]),
	t("~t~4f~12||", [1 rdiv 3]), t("~3f", [1 rdiv 2^2000]),
	format(atom(B), "~50000f", [1 rdiv 7]), atom_length(B, BL), sub_atom(B, _, 6, 0, BE), writeq(BL-BE), nl,
	t("~25e|~25E|~25g|~25G", [1 rdiv 3, 1 rdiv 30000, -1 rdiv 3, 1 rdiv 300000]),
	t("~e|~3E|~g|~3G", [2^2000, 2^2000 rdiv 3, -(2^2000), 1 rdiv 2^2000]),
	t("~24e|~25g|~24g", [2^80+1, 2^80+1, 2^80+1]), t("~18e|~19g|~g", [2^62+1, 2^62+1, -(2^63)]),
	t("~15e|~16g", [2^53+1, 2^53+1]), t("~0e|~0e|~0e|~1e", [5 rdiv 2, 25*10^20, 25*10^20-1, 1 rdiv 8]),
	t("~0e|~3e|~0g|~3g|~30g", [10^30-1, 10^30-1, 10^30-1, 10^30-1, 10^30-1]),
	t("~e|~g|~20g|~40g", [10^30, 10^30, 10^30, 10^30]), t("~2e|~2g", [9999 rdiv 1000, 9999 rdiv 1000]),
	t("~g|~g|~g|~g", [1 rdiv 10^4, 1 rdiv 10^5, 99999999 rdiv 10^12, 123456789012 rdiv 10^6]),
	t("~g|~4g|~20g|~0g", [25 rdiv 2, 30001 rdiv 1000, 1000001 rdiv 2, 2 rdiv 3]),
	t("~e|~g|~e|~g", [0, 0, 2^53, 7]), t("~t~3e~14||~4g~t~10+|", [1 rdiv 3, 2^100]),
	format(atom(C), "~50000e", [2^100 rdiv 7]), atom_length(C, CL), sub_atom(C, _, 10, 0, CE), writeq(CL-CE), nl.
