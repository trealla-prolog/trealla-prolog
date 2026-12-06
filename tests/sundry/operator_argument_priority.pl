% An x argument needs a lower priority than its operator, a y argument no higher, including where two
% operators of the same priority meet. Each result is as Scryer and GNU read it.

:- initialization(main).

:- op(500, xf, qa).
:- op(500, yf, qb).
:- op(200, xf, qc).
:- op(500, fx, pa).
:- op(500, fy, pb).
:- op(500, xfx, xa).
:- op(700, xfy, xr).

t('b ^ c qc').
t('b ^ (c qc)').
t('a ^ b qc').
t('b ^ c qc qc').
t('x , pa b qa').
t('pa b qa , x').
t('pa b qa').
t('c xr pa b qa').
t('pa b qa xr c').
t('b + c qa').
t('pa b xa c').
t('a + b xa c').
t('a xa b + c').
t('a qa xa b').
t('a xa b qa').
t('a xa b xa c').
t('(a xa b) xa c').
t('a xa (b xa c)').
t('c ** d ^ e').
t('c ** (d ^ e)').
t('pb b qa').
t('pa b qb').
t('(pa b) qa').
t('pa (b qa)').
t('a qa qb').
t('a qb qa').
t('pa pa b').
t('pb pb b').
t('- a qc').
t('pa a qc').
t('a = b qa').
t('a qa = b').
t('pa a + b').
t('a + pa b').
t('a xr b qa').
t('a = \\+ b').
t('a , \\+ b').

main :-
	forall(t(A), (write(A), write(' => '), catch((read_term_from_atom(A, T, []), write_canonical(T)), error(E, _), print(E)), nl)).
