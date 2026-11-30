% A tiny GPT on lists of floats: forward pass, backward pass and Adam.
%
% Model: gpt(Wte, Wpe, Blocks, LnG, LnB, Wh, Bh)
% Block: block(G1, B1, Wq, Bq, Wk, Bk, Wv, Bv, Wo, Bo, G2, B2, W1, C1, W2, C2)
% A matrix is a list of rows; a weight matrix has one row per output.
% A sequence of T vectors is a T-row matrix. config(heads, N) gives the head count.

:- use_module(library(lists)).
:- use_module(library(pairs)).
:- use_module(library(random)).
:- use_module(library(yall)).

% Matrix products: mm(TA, TB, A, B, C) is C = A·B with each side transposed when its flag is t.
% Each is one cblas_dgemm call through the FFI if libgslcblas loads, else Prolog;
% setting GPT_NO_BLAS in the environment keeps them in Prolog.

:- if((\+ getenv('GPT_NO_BLAS', _), catch(use_foreign_module('libgslcblas.so', [
	cblas_dgemm([sint,sint,sint,sint,sint,sint,double,ptr,sint,ptr,sint,double,ptr,sint], void)
]), _, fail))).

matrix_products(blas).

% Row-major (101); 111 leaves a side as it is, 112 transposes it.
mm(TA, TB, A, B, C) :-
	shape(TA, A, M, K, LdA, TransA),
	shape(TB, B, K, N, LdB, TransB),
	MN is M*N,
	append(A, FA),
	append(B, FB),
	zeros(MN, FC0),
	'$array_to_pointer'(double, FA, PA),
	'$array_to_pointer'(double, FB, PB),
	'$array_to_pointer'(double, FC0, PC),
	cblas_dgemm(101, TransA, TransB, M, N, K, 1.0, PA, LdA, PB, LdB, 0.0, PC, N),
	'$pointer_to_array'(double, PC, MN, FC),
	'$free_struct_pointer'(PA),
	'$free_struct_pointer'(PB),
	'$free_struct_pointer'(PC),
	chunks(N, FC, C).

% Rows and columns of a side as it enters the product; the stored width is its leading dimension.
shape(n, [R|Rs], Rows, Cols, Cols, 111) :- length([R|Rs], Rows), length(R, Cols).
shape(t, [R|Rs], Cols, Rows, Cols, 112) :- length([R|Rs], Rows), length(R, Cols).

:- else.

matrix_products(prolog).

mm(n, t, A, B, C) :- mmt(A, B, C).
mm(n, n, A, B, C) :- transpose(B, BT), mmt(A, BT, C).
mm(t, n, A, B, C) :- transpose(A, AT), transpose(B, BT), mmt(AT, BT, C).

% C = A·Bᵀ: every row of A dotted with every row of B.
mmt([], _, []).
mmt([A|As], Bs, [C|Cs]) :- rowdots(Bs, A, C), mmt(As, Bs, Cs).

rowdots([], _, []).
rowdots([B|Bs], A, [C|Cs]) :- dot(A, B, 0.0, C), rowdots(Bs, A, Cs).

:- endif.

dot([], [], S, S).
dot([X|Xs], [Y|Ys], S0, S) :- S1 is S0+X*Y, dot(Xs, Ys, S1, S).

vadd([], [], []).
vadd([X|Xs], [Y|Ys], [Z|Zs]) :- Z is X+Y, vadd(Xs, Ys, Zs).

vmul([], [], []).
vmul([X|Xs], [Y|Ys], [Z|Zs]) :- Z is X*Y, vmul(Xs, Ys, Zs).

madd(A, B, C) :- maplist(vadd, A, B, C).

col_sums([R|Rs], S) :- foldl(vadd, Rs, R, S).

zeros(N, Zs) :- length(Zs, N), maplist(=(0.0), Zs).

chunks(_, [], []) :- !.
chunks(N, L, [C|Cs]) :- length(C, N), append(C, R, L), chunks(N, R, Cs).

softmax(Xs, Ps) :-
	max_list(Xs, M),
	maplist(exp_shift(M), Xs, Es),
	sum_list(Es, Z),
	maplist(divide(Z), Es, Ps).

exp_shift(M, X, E) :- E is exp(X-M).
divide(Z, E, P) :- P is E/Z.

% Layers

linear(X, W, B, Y) :- mm(n, t, X, W, Y0), maplist(vadd(B), Y0, Y).

linear_back(X, W, DY, DX, DW, DB) :-
	mm(n, n, DY, W, DX),
	mm(t, n, DY, X, DW),
	col_sums(DY, DB).

layer_norm(X, G, B, Y, Xh-R) :- maplist(ln_row(G, B), X, Y, Xh, R).

ln_row(G, B, X, Y, Xh, R) :-
	length(X, N),
	sum_list(X, S),
	M is S/N,
	maplist(minus(M), X, C),
	dot(C, C, 0.0, Q),
	R is 1/sqrt(Q/N + 1.0e-5),
	maplist(times(R), C, Xh),
	vmul(Xh, G, Y0),
	vadd(Y0, B, Y).

minus(M, X, Y) :- Y is X-M.
times(K, X, Y) :- Y is K*X.

layer_norm_back(G, Xh-R, DY, DX, DG, DB) :-
	maplist(ln_row_back(G), Xh, R, DY, DX),
	maplist(vmul, DY, Xh, DYXh),
	col_sums(DYXh, DG),
	col_sums(DY, DB).

ln_row_back(G, Xh, R, DY, DX) :-
	vmul(DY, G, D),
	length(D, N),
	sum_list(D, S1),
	M1 is S1/N,
	dot(D, Xh, 0.0, S2),
	M2 is S2/N,
	maplist(ln_dx(R, M1, M2), D, Xh, DX).

ln_dx(R, M1, M2, D, H, X) :- X is R*(D - M1 - H*M2).

gelu(X, Y) :- Y is 0.5*X*(1+tanh(0.7978845608028654*(X+0.044715*X*X*X))).

gelu_back(X, DY, DX) :-
	T is tanh(0.7978845608028654*(X+0.044715*X*X*X)),
	DX is DY*(0.5*(1+T) + 0.5*X*(1-T*T)*0.7978845608028654*(1+0.134145*X*X)).

% Attention: each head sees its slice of the vector; row T may only look at rows 0..T.

heads(M, Hs) :-
	config(heads, NH),
	M = [R|_],
	length(R, D),
	DH is D // NH,
	maplist(chunks(DH), M, Rows),
	transpose(Rows, Hs).

unheads(Hs, M) :- transpose(Hs, Rows), maplist(append, Rows, M).

attend(Scale, Q, K, V, O, h(Q, K, V, P)) :-
	mm(n, t, Q, K, S),
	causal_softmax(S, Scale, 1, P),
	mm(n, n, P, V, O).

causal_softmax([], _, _, []).
causal_softmax([S|Ss], Scale, N, [P|Ps]) :-
	length(Seen, N),
	append(Seen, Future, S),
	maplist(times(Scale), Seen, Scaled),
	softmax(Scaled, P0),
	same_length(Future, Zs),
	maplist(=(0.0), Zs),
	append(P0, Zs, P),
	N1 is N+1,
	causal_softmax(Ss, Scale, N1, Ps).

attend_back(Scale, h(Q, K, V, P), DO, DQ, DK, DV) :-
	mm(n, t, DO, V, DP),
	mm(t, n, P, DO, DV),
	maplist(softmax_back(Scale), P, DP, DS),
	mm(n, n, DS, K, DQ),
	mm(t, n, DS, Q, DK).

softmax_back(Scale, P, DP, DS) :-
	dot(P, DP, 0.0, A),
	maplist(softmax_ds(Scale, A), P, DP, DS).

softmax_ds(Scale, A, P, D, S) :- S is Scale*P*(D-A).

% A block: attention then a two-layer MLP, each on a layer-normed copy added back to X.

block(block(G1,B1,Wq,Bq,Wk,Bk,Wv,Bv,Wo,Bo,G2,B2,W1,C1,W2,C2), X0, X,
		c(H, L1, Hs, O, H2, L2, U, Gu, Scale)) :-
	layer_norm(X0, G1, B1, H, L1),
	linear(H, Wq, Bq, Q),
	linear(H, Wk, Bk, K),
	linear(H, Wv, Bv, V),
	heads(Q, Qs),
	heads(K, Ks),
	heads(V, Vs),
	Qs = [[Q0|_]|_],
	length(Q0, DH),
	Scale is 1/sqrt(DH),
	maplist(attend(Scale), Qs, Ks, Vs, Os, Hs),
	unheads(Os, O),
	linear(O, Wo, Bo, A),
	madd(X0, A, X1),
	layer_norm(X1, G2, B2, H2, L2),
	linear(H2, W1, C1, U),
	maplist(maplist(gelu), U, Gu),
	linear(Gu, W2, C2, F),
	madd(X1, F, X).

block_back(block(G1,_,Wq,_,Wk,_,Wv,_,Wo,_,G2,_,W1,_,W2,_),
		c(H, L1, Hs, O, H2, L2, U, Gu, Scale), DX, DX0,
		block(DG1,DB1,DWq,DBq,DWk,DBk,DWv,DBv,DWo,DBo,DG2,DB2,DW1,DC1,DW2,DC2)) :-
	linear_back(Gu, W2, DX, DGu, DW2, DC2),
	maplist(maplist(gelu_back), U, DGu, DU),
	linear_back(H2, W1, DU, DH2, DW1, DC1),
	layer_norm_back(G2, L2, DH2, DXm, DG2, DB2),
	madd(DX, DXm, DX1),
	linear_back(O, Wo, DX1, DO, DWo, DBo),
	heads(DO, DOs),
	maplist(attend_back(Scale), Hs, DOs, DQs, DKs, DVs),
	unheads(DQs, DQ),
	unheads(DKs, DK),
	unheads(DVs, DV),
	linear_back(H, Wq, DQ, DHq, DWq, DBq),
	linear_back(H, Wk, DK, DHk, DWk, DBk),
	linear_back(H, Wv, DV, DHv, DWv, DBv),
	madd(DHq, DHk, DHqk),
	madd(DHqk, DHv, DH),
	layer_norm_back(G1, L1, DH, DXa, DG1, DB1),
	madd(DX1, DXa, DX0).

% The whole model: token plus position embeddings, the blocks, a final norm, then logits.

forward(gpt(Wte, Wpe, Bs, G, B, Wh, Bh), Ids, Logits, f(Ids, Cs, HF, LF)) :-
	maplist(row_of(Wte), Ids, Es),
	same_length(Ids, Ps),
	append(Ps, _, Wpe),
	madd(Es, Ps, X0),
	blocks(Bs, X0, X, Cs),
	layer_norm(X, G, B, HF, LF),
	linear(HF, Wh, Bh, Logits).

row_of(M, I, R) :- nth0(I, M, R).

blocks([], X, X, []).
blocks([B|Bs], X0, X, [C|Cs]) :- block(B, X0, X1, C), blocks(Bs, X1, X, Cs).

backward(gpt(Wte, Wpe, Bs, G, _, Wh, _), f(Ids, Cs, HF, LF), DLogits,
		gpt(DWte, DWpe, DBs, DG, DB, DWh, DBh)) :-
	linear_back(HF, Wh, DLogits, DHF, DWh, DBh),
	layer_norm_back(G, LF, DHF, DX, DG, DB),
	blocks_back(Bs, Cs, DX, DX0, DBs),
	length(Wte, V),
	DX0 = [R|_],
	length(R, D),
	zeros(D, Z),
	pairs_keys_values(IdRows, Ids, DX0),
	keysort(IdRows, Sorted),
	group_pairs_by_key(Sorted, Groups),
	maplist([I-Rs, I-S]>>col_sums(Rs, S), Groups, Sums),
	V1 is V-1,
	numlist(0, V1, AllIds),
	scatter(AllIds, Sums, Z, DWte),
	length(Wpe, NP),
	length(DX0, T),
	Rest is NP-T,
	length(Zs, Rest),
	maplist(=(Z), Zs),
	append(DX0, Zs, DWpe).

blocks_back([], [], DX, DX, []).
blocks_back([B|Bs], [C|Cs], DX, DX0, [DB|DBs]) :-
	blocks_back(Bs, Cs, DX, DX1, DBs),
	block_back(B, C, DX1, DX0, DB).

scatter([], _, _, []).
scatter([I|Is], [I-R|Ss], Z, [R|Rs]) :- !, scatter(Is, Ss, Z, Rs).
scatter([_|Is], Ss, Z, [Z|Rs]) :- scatter(Is, Ss, Z, Rs).

% Cross-entropy of each next token, and its gradient divided by N.
loss(Logits, Targets, N, Loss, DLogits) :-
	maplist(xent(N), Logits, Targets, Ls, DLogits),
	sum_list(Ls, Loss).

xent(N, Z, T, L, D) :-
	softmax(Z, P),
	nth0(T, P, PT, Rest),
	L is -log(PT)/N,
	PT1 is PT-1,
	nth0(T, P1, PT1, Rest),
	K is 1/N,
	maplist(times(K), P1, D).

% Element-wise over one, two or three whole models, for summing gradients and Adam.
zip(G, A, B) :-
	(	number(A) -> call(G, A, B)
	;	A = [_|_] -> maplist(zip(G), A, B)
	;	A == [] -> B = []
	;	A =.. [F|As], maplist(zip(G), As, Bs), B =.. [F|Bs]
	).

zip(G, A, B, C) :-
	(	number(A) -> call(G, A, B, C)
	;	A = [_|_] -> maplist(zip(G), A, B, C)
	;	A == [] -> C = []
	;	A =.. [F|As], B =.. [F|Bs], maplist(zip(G), As, Bs, Cs), C =.. [F|Cs]
	).

zip(G, A, B, C, D) :-
	(	number(A) -> call(G, A, B, C, D)
	;	A = [_|_] -> maplist(zip(G), A, B, C, D)
	;	A == [] -> D = []
	;	A =.. [F|As], B =.. [F|Bs], C =.. [F|Cs], maplist(zip(G), As, Bs, Cs, Ds), D =.. [F|Ds]
	).

add(X, Y, Z) :- Z is X+Y.

adam(Step, LR, P0, G, M0, V0, P, M, V) :-
	zip(moment(0.9), M0, G, M),
	zip(moment2(0.999), V0, G, V),
	C1 is 1-0.9**Step,
	C2 is 1-0.999**Step,
	zip(adam_step(LR, C1, C2), P0, M, V, P).

moment(B, M0, G, M) :- M is B*M0 + (1-B)*G.
moment2(B, V0, G, V) :- V is B*V0 + (1-B)*G*G.
adam_step(LR, C1, C2, P0, M, V, P) :- P is P0 - LR*(M/C1)/(sqrt(V/C2) + 1.0e-8).

% Random start: uniform weights scaled by fan-in and fan-out, unit gains, zero biases.

init(Vocab, Dim, Layers, Hidden, Context, gpt(Wte, Wpe, Bs, G, B, Wh, Bh)) :-
	uniform(Vocab, Dim, 0.1, Wte),
	uniform(Context, Dim, 0.1, Wpe),
	length(Bs, Layers),
	maplist(init_block(Dim, Hidden), Bs),
	ones(Dim, G),
	zeros(Dim, B),
	xavier(Dim, Vocab, Wh),
	zeros(Vocab, Bh).

init_block(D, F, block(G1,B1,Wq,Bq,Wk,Bk,Wv,Bv,Wo,Bo,G2,B2,W1,C1,W2,C2)) :-
	ones(D, G1), zeros(D, B1),
	xavier(D, D, Wq), zeros(D, Bq),
	xavier(D, D, Wk), zeros(D, Bk),
	xavier(D, D, Wv), zeros(D, Bv),
	xavier(D, D, Wo), zeros(D, Bo),
	ones(D, G2), zeros(D, B2),
	xavier(D, F, W1), zeros(F, C1),
	xavier(F, D, W2), zeros(D, C2).

xavier(In, Out, W) :- A is sqrt(6/(In+Out)), uniform(Out, In, A, W).

uniform(Rows, Cols, A, M) :-
	length(M, Rows),
	maplist([R]>>(length(R, Cols), maplist([X]>>(random(U), X is (2*U-1)*A), R)), M).

ones(N, Os) :- length(Os, N), maplist(=(1.0), Os).

% Tensor names in block order, as weights.pl stores them.
block_names([ln1_g, ln1_b, wq, bq, wk, bk, wv, bv, wo, bo, ln2_g, ln2_b, w1, b1, w2, b2]).
