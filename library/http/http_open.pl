:- module(http_open, [http_open/3]).

/** HTTP client, after SWI-Prolog's library(http/http_open).

http_open(+URL, -Stream, +Options) opens Stream on the body of the reply.
URL is text (atom or string) or a list of parts: protocol(http|https),
host(H), port(P), path(P) and search(Name=Value list).

Options are those of SWI-Prolog, less proxies and keep-alive:

  * method(+M): get (default), post, put, patch, delete, head or options.
  * post(+Data): send Data, making the method post unless one is given.
    Data is text (sent as text/plain), atom(A), string(S), codes(Cs),
    chars(Cs) - each optionally with a leading content type, as in
    string(Type, S) - or form(Name=Value list), sent urlencoded.
  * request_header(Name=Value), user_agent(Agent),
    authorization(basic(User, Password)): extra request headers.
  * connection(+Value): the Connection header, close by default.
  * status_code(-Code): also stops a reply that is not 2xx being an error.
  * headers(-Fields): the reply's header fields as Name(Value), Name the
    lower-case field name with '-' as '_', Value a string, except that
    content_length is an integer, or as header(Name, Value) if no atom has
    that name yet, so a server can't add to the atom table. status_code(Code)
    comes first.
  * header(+Name, -Value): one reply field, "" if there was none.
  * final_url(-URL): as a string, after any redirects.
  * size(-Size): the content length, when the reply gives one.
  * version(-Major-Minor): of the reply.
  * redirect(+Bool), max_redirect(+Max): redirects are followed, ten at
    most, unless redirect(false). A redirect to another scheme, host or
    port drops authorization/1 and the Authorization, Proxy-Authorization
    and Cookie request headers.
  * timeout(+Seconds): on the connection's reads, and on connecting,
    the TLS handshake included, which raises socket_error(etimedout, Addr)
    if it takes longer.
  * address_filter(:Filter): connect only to an address IP for which
    call(Filter, Host, IP) succeeds, as tcp_connect/3 does, at every hop of
    a redirect; ip_class/2 in library(socket) tells which are public, as in
    address_filter(public) with public(_, IP) :- ip_class(IP, global).
    Filter is called in user unless qualified.
  * cacert_file(+File): trust the CAs in File for https instead of the
    system store. cert_verify_hook(cert_accept_any) skips verifying the
    server's certificate and name, which is otherwise always done.

A reply that is not 2xx throws existence_error(url, URL), or
permission_error(url, URL) for 401, 403, 405 and 407, with context
status(Code, Reason), unless status_code/1 is given.

The stream is the connection itself, so the body can be read as it
arrives, as Server-Sent Events are; a chunked body is decoded as it is
read, and framing that isn't chunked makes each read from there raise
io_error(read, Stream). After a 101 Switching Protocols it is the
connection, for the protocol switched to. Close it when done.
*/

:- use_module(library(lists)).
:- use_module(library(sockets)).
:- use_module(library(socket), []).

http_open(URL, Stream, Options0) :-
	must_be_list(Options0),
	url_parts(URL, Parts),
	(	\+ memberchk(authorization(_), Options0),
		\+ (is_list(URL), URL = [P|_], compound(P)),
		url_userinfo(URL, User, Password) ->
		Options = [authorization(basic(User, Password))|Options0]
	;	Options = Options0
	),
	http_open_(Parts, Stream, Options, []).

% The socket is setup_call_cleanup/3's Setup, which holds a time limit run out in the connect or a TLS handshake until
% the cleanup can close it. The cleanup alone closes it, unless it's the body stream: a slot closed twice may be another's.

http_open_(Parts, Stream, Options, Visited) :-
	request_method(Options, Method),
	setup_call_cleanup(
		connect(Parts, S, Options),
		once(reply(S, Method, Parts, Stream, Options, Visited, Next)),
		(Next == kept -> true ; close(S))
	),
	(Next = redirect(Parts2, Options2, Visited2) -> http_open_(Parts2, Stream, Options2, Visited2) ; true).

% reply(+S, +Method, +Parts, -Stream, +Options, +Visited, -Next): Next is kept if Stream is S, done if it's a copy of
% the body, or redirect(Parts2, Options2, Visited2).

reply(S, Method, Parts, Stream, Options, Visited, Next) :-
	send_request(S, Method, Parts, Options),
	read_reply_head(S, Version, Code, Reason, Fields),
	parts_url(Parts, URL),
	(	redirect(Code, Fields, Options, Loc)
	->	resolve_url(Parts, Loc, Parts2),
		parts_url(Parts2, URL2),
		Visited2 = [URL|Visited],
		check_redirect(URL2, Visited2, Options),
		redirect_options(Code, Options, Options1),
		cross_origin_options(Parts, Parts2, Options1, Options2),
		Next = redirect(Parts2, Options2, Visited2)
	;	(memberchk(status_code(_), Options) ; between(200, 299, Code))
	->	return_options(Options, URL, Version, Code, Fields),
		body_stream(S, Method, Code, Fields, Stream, Next)
	;	(map_error_code(Code, Error) -> true ; Error = existence_error),
		Formal =.. [Error, url, URL],
		throw(error(Formal, context(http_open/3, status(Code, Reason))))
	).

must_be_list(L) :-
	(	var(L) -> throw(error(instantiation_error, http_open/3))
	;	is_list(L) -> true
	;	throw(error(type_error(list, L), http_open/3))
	).

request_method(Options, Method) :-
	(	memberchk(method(Method0), Options) ->
		(	var(Method0) -> throw(error(instantiation_error, http_open/3))
		;	memberchk(Method0, [get,post,put,patch,delete,head,options]) -> Method = Method0
		;	throw(error(domain_error(method, Method0), http_open/3))
		)
	;	memberchk(post(_), Options) -> Method = post
	;	Method = get
	).

% A URL is parsed into url(Scheme, Host, Port, PathQuery), text as strings...

url_parts(URL, _) :-
	var(URL),
	!,
	throw(error(instantiation_error, http_open/3)).
url_parts(URL, url(Scheme, Host, Port, Path)) :-
	is_list(URL), URL = [P|_], compound(P),
	!,
	(memberchk(protocol(Scheme), URL) -> true ; Scheme = http),
	memberchk(host(Host0), URL),
	text_chars(Host0, Host),
	(memberchk(port(Port), URL) -> true ; default_port(Scheme, Port)),
	(memberchk(path(Path0), URL) -> text_chars(Path0, Path1) ; Path1 = "/"),
	(Path1 = ['/'|_] -> Path2 = Path1 ; Path2 = ['/'|Path1]),
	(	memberchk(search(Search), URL) ->
		form_encode(Search, Query),
		append([Path2, "?", Query], Path)
	;	Path = Path2
	).
url_parts(URL, url(Scheme, Host, Port, Path)) :-
	text_chars(URL, Cs),
	(	append(SchemeCs, [':','/','/'|Rest], Cs) ->
		lower_chars(SchemeCs, LowerCs),
		(	LowerCs == "https" -> Scheme = https
		;	LowerCs == "http" -> Scheme = http
		;	throw(error(domain_error(url, URL), http_open/3))
		)
	;	Scheme = http, Rest = Cs
	),
	split_authority(Rest, Auth, Path0),
	(append(Path1, ['#'|_], Path0) -> true ; Path1 = Path0),
	(	Path1 = [] -> Path = "/"
	;	Path1 = ['?'|_] -> Path = ['/'|Path1]
	;	Path = Path1
	),
	(append(_, ['@'|HostPort], Auth) -> true ; HostPort = Auth),
	% An IPv6 host is bracketed, its colons not the port's: [::1]:8080. Kept without the brackets.
	(	HostPort = ['['|V6] ->
		(append(Host, [']'|After], V6) -> true ; throw(error(domain_error(url, URL), http_open/3)))
	;	append(Host, [':'|PortCs], HostPort) -> After = [':'|PortCs]
	;	Host = HostPort, After = []
	),
	(	After = [':'|PortCs], PortCs \== [] ->
		catch(number_chars(Port, PortCs), _, throw(error(domain_error(url, URL), http_open/3)))
	;	memberchk(After, [[], [':']]) ->
		default_port(Scheme, Port)
	;	throw(error(domain_error(url, URL), http_open/3))
	),
	(Host == [] -> throw(error(domain_error(url, URL), http_open/3)) ; true).

host_chars(Host, Cs) :-
	(memberchk(':', Host) -> append(["[", Host, "]"], Cs) ; Cs = Host).

split_authority([], [], []).
split_authority([C|Cs], [], [C|Cs]) :-
	memberchk(C, ['/','?','#']),
	!.
split_authority([C|Cs], [C|Auth], Path) :-
	split_authority(Cs, Auth, Path).

default_port(http, 80).
default_port(https, 443).

text_chars(T, Cs) :-
	(	atom(T) -> atom_chars(T, Cs)
	;	'$string'(T) -> Cs = T
	;	is_list(T) -> Cs = T
	;	number(T) -> number_chars(T, Cs)
	;	throw(error(type_error(text, T), http_open/3))
	).

parts_url(url(Scheme, Host, Port, Path), URL) :-
	(default_port(Scheme, Port) -> PortCs = [] ; number_chars(Port, Ns), PortCs = [':'|Ns]),
	atom_chars(Scheme, SchemeCs),
	host_chars(Host, HostCs),
	append([SchemeCs, "://", HostCs, PortCs, Path], URL).

% Userinfo is only ever sent as Basic authorization...

url_userinfo(URL, User, Password) :-
	text_chars(URL, Cs),
	(append(_, [':','/','/'|Rest], Cs) -> true ; Rest = Cs),
	split_authority(Rest, Auth, _),
	append(UserInfo, ['@'|_], Auth),
	!,
	(append(User, [':'|Password], UserInfo) -> true ; User = UserInfo, Password = []).

% A Location is resolved against the URL it came from...

resolve_url(Base, Loc, Parts) :-
	(	append(_, [':','/','/'|_], Loc) -> url_parts(Loc, Parts)
	;	Loc = ['/','/'|_] ->
		Base = url(Scheme, _, _, _),
		atom_chars(Scheme, SchemeCs),
		append(SchemeCs, [':'|Loc], URL),
		url_parts(URL, Parts)
	;	Base = url(Scheme, Host, Port, Path0),
		(	Loc = ['/'|_] -> Path = Loc
		;	(append(P0, ['?'|_], Path0) -> true ; P0 = Path0),
			(append(Dir, ['/'|File], P0), \+ memberchk('/', File) -> true ; Dir = []),
			append(Dir, ['/'|Loc], Path)
		),
		Parts = url(Scheme, Host, Port, Path)
	).

redirect(Code, Fields, Options, Loc) :-
	memberchk(Code, [301,302,303,307,308]),
	\+ memberchk(redirect(false), Options),
	memberchk(location(Loc), Fields),
	Loc \== [].

check_redirect(URL, Visited, Options) :-
	(memberchk(max_redirect(Max), Options) -> true ; Max = 10),
	length(Visited, N),
	(	Max \== infinite, N > Max ->
		format(string(Comment), "max_redirect (~w) limit exceeded", [Max]),
		throw(error(permission_error(redirect, http, URL), context(http_open/3, Comment)))
	;	include(==(URL), Visited, Same), length(Same, Count), Count > 2 ->
		throw(error(permission_error(redirect, http, URL), context(http_open/3, "Redirection loop")))
	;	true
	).

% 307 and 308 repeat the request as it was, anything else becomes a GET
% unless it was a GET, HEAD or DELETE already...

redirect_options(Code, Options, Options) :-
	memberchk(Code, [307,308]),
	!.
redirect_options(_, Options0, Options) :-
	exclude(post_option, Options0, Options1),
	(	memberchk(method(M), Options1), \+ memberchk(M, [get,head,delete]) ->
		exclude(method_option, Options1, Options)
	;	Options = Options1
	).

post_option(post(_)).
method_option(method(_)).

% Credentials go only to the origin they were given for, as in Fetch...

cross_origin_options(url(Scheme, Host, Port, _), url(Scheme, Host2, Port, _), Options, Options) :-
	lower_chars(Host, H), lower_chars(Host2, H),
	!.
cross_origin_options(_, _, Options0, Options) :-
	exclude(credential_option, Options0, Options).

credential_option(authorization(_)).
credential_option(request_header(Name=_)) :-
	text_chars(Name, Cs),
	lower_chars(Cs, Ls),
	memberchk(Ls, ["authorization", "proxy-authorization", "cookie"]).

connect(url(Scheme, Host, Port, _), S, Options) :-
	atom_chars(HostA, Host),
	(memberchk(timeout(T), Options), T \== infinite -> SockOpts = [timeout(T)|SockOpts0] ; SockOpts = SockOpts0),
	(Scheme == https -> tls_options(Options, TLSOpts), SockOpts0 = [ssl(true)|TLSOpts] ; SockOpts0 = []),
	(	memberchk(address_filter(Filter), Options) ->
		socket:'$address_pairs'(HostA, Pairs),
		(Scheme == https -> AtOpts = [server_name(HostA)|SockOpts] ; AtOpts = SockOpts),
		socket:'$connect_allowed'(Pairs, HostA, Filter, http_open:connect_at(Port, AtOpts),
			error(socket_error(enoent, HostA:Port), http_open/3), http_open/3, none, S)
	;	socket_client_open(HostA:Port, S, SockOpts)
	).

% An address vetted, connected to by its number, TLS taking the name from the URL.

connect_at(Port, Opts, Atom, S) :-
	socket_client_open(inet(Atom, Port), S, Opts).

tls_options(Options, TLSOpts) :-
	(memberchk(cert_verify_hook(cert_accept_any), Options) -> TLSOpts = [verify(false)|T] ; TLSOpts = T),
	(memberchk(cacert_file(F), Options) -> T = [cacert(F)] ; T = []).

send_request(S, Method, Parts, Options) :-
	Parts = url(Scheme, Host, Port, Path),
	method_name(Method, UMethod),
	host_chars(Host, HostCs),
	(default_port(Scheme, Port) -> HostHdr = HostCs ; format(string(HostHdr), "~s:~d", [HostCs, Port])),
	(memberchk(user_agent(UA0), Options) -> text_chars(UA0, UA) ; UA = "Trealla Prolog"),
	(memberchk(connection(Conn0), Options) -> text_chars(Conn0, Conn) ; Conn = "close"),
	format(S, "~s ~s HTTP/1.1\r\nHost: ~s\r\nUser-Agent: ~s\r\nConnection: ~s\r\n", [UMethod, Path, HostHdr, UA, Conn]),
	(	memberchk(authorization(basic(User, Password)), Options) ->
		send_basic_auth(S, User, Password)
	;	true
	),
	forall(member(request_header(Name=Value), Options),
		(text_chars(Name, N), text_chars(Value, V), format(S, "~s: ~s\r\n", [N, V]))),
	(	memberchk(post(Data), Options) ->
		post_data(Data, Type, Body),
		utf8_length(Body, Len),
		text_chars(Type, TypeCs),
		format(S, "Content-Type: ~s\r\nContent-Length: ~d\r\n\r\n~s", [TypeCs, Len, Body])
	;	format(S, "\r\n", [])
	),
	flush_output(S).

send_basic_auth(S, User, Password) :-
	text_chars(User, U), text_chars(Password, P),
	format(string(Creds), "~s:~s", [U, P]),
	base64(Creds, Enc, []),
	format(S, "Authorization: Basic ~s\r\n", [Enc]).

post_data(Data, _, _) :-
	var(Data),
	!,
	throw(error(instantiation_error, http_open/3)).
post_data(form(Pairs), "application/x-www-form-urlencoded", Body) :- !,
	form_encode(Pairs, Body).
post_data(atom(A), "text/plain; charset=UTF-8", Body) :- !, text_chars(A, Body).
post_data(string(S), "text/plain; charset=UTF-8", Body) :- !, text_chars(S, Body).
post_data(chars(Cs), "text/plain; charset=UTF-8", Cs) :- !.
post_data(codes(Cs), "text/plain; charset=UTF-8", Body) :- !, atom_codes(A, Cs), atom_chars(A, Body).
post_data(atom(Type, A), Type, Body) :- !, text_chars(A, Body).
post_data(string(Type, S), Type, Body) :- !, text_chars(S, Body).
post_data(chars(Type, Cs), Type, Cs) :- !.
post_data(codes(Type, Cs), Type, Body) :- !, atom_codes(A, Cs), atom_chars(A, Body).
post_data(Data, "text/plain; charset=UTF-8", Body) :-
	catch(text_chars(Data, Body), _, throw(error(domain_error(post_data, Data), http_open/3))).

form_encode(Pairs, Body) :-
	must_be_list(Pairs),
	maplist(form_pair, Pairs, Encs),
	join(Encs, '&', Body).

form_pair(Pair, Enc) :-
	(	Pair = (Name=Value) -> true
	;	Pair =.. [Name, Value] -> true
	;	throw(error(domain_error(form_field, Pair), http_open/3))
	),
	text_chars(Name, NCs), text_chars(Value, VCs),
	(NCs == [] -> N = [] ; to_string(NCs, NS), urlenc(NS, N, [])),
	(VCs == [] -> V = [] ; to_string(VCs, VS), urlenc(VS, V, [])),
	append([N, "=", V], Enc).

join([], _, []).
join([X], _, X) :- !.
join([X|Xs], Sep, Out) :-
	join(Xs, Sep, Rest),
	append(X, [Sep|Rest], Out).

utf8_length(Cs, Len) :-
	foldl(utf8_length_, Cs, 0, Len).

utf8_length_(C, N0, N) :-
	char_code(C, X),
	(X < 0x80 -> B = 1 ; X < 0x800 -> B = 2 ; X < 0x10000 -> B = 3 ; B = 4),
	N is N0 + B.

% The reply...

read_reply_head(S, Major-Minor, Code, Reason, Fields) :-
	read_line(S, Line),
	(	Line \== end_of_file,
		append("HTTP/", Rest, Line),
		append(VerCs, [' '|Rest2], Rest),
		append(MajorCs, ['.'|MinorCs], VerCs),
		number_chars(Major, MajorCs),
		number_chars(Minor, MinorCs),
		(append(CodeCs, [' '|Reason], Rest2) -> true ; CodeCs = Rest2, Reason = []),
		number_chars(Code, CodeCs) ->
		true
	;	throw(error(syntax_error(http_status_line), http_open/3))
	),
	read_fields(S, Fields).

% getline/2 drops the line end, and gives an empty line as ''...

read_line(S, Line) :-
	(	getline(S, Line0) ->
		(	Line0 == '' -> Line = []
		;	append(Line, ['\r'], Line0) -> true
		;	Line = Line0
		)
	;	Line = end_of_file
	).

read_fields(S, Fields) :-
	read_line(S, Line),
	(	(Line == end_of_file ; Line == []) ->
		Fields = []
	;	header_field(Line, Field) ->
		Fields = [Field|Fields1],
		read_fields(S, Fields1)
	;	read_fields(S, Fields)
	).

header_field(Line, Field) :-
	append(NameCs, [':'|ValueCs], Line),
	NameCs \== [],
	!,
	field_name(NameCs, Name),
	trim(ValueCs, Value0),
	(	Name == content_length ->
		catch(number_chars(Value, Value0), _, fail)
	;	Value = Value0
	),
	('$interned_atom'(Name) -> Field =.. [Name, Value] ; Field = header(Name, Value)).

field_name(Cs, Name) :-
	lower_chars(Cs, Lower),
	maplist(dash_underscore, Lower, Cs2),
	atom_chars(Name, Cs2).

dash_underscore(C0, C) :- (C0 == (-) -> C = '_' ; C = C0).

trim(Cs0, Cs) :-
	drop_ws(Cs0, Cs1),
	reverse(Cs1, R1),
	drop_ws(R1, R2),
	reverse(R2, Cs).

drop_ws([C|Cs], Out) :- memberchk(C, [' ','\t','\r']), !, drop_ws(Cs, Out).
drop_ws(Cs, Cs).

% The body is read from the connection as it arrives, a chunked one decoded
% as it is read. A build whose sockets can't do that decodes it into memory.

body_stream(S, Method, Code, Fields, Stream, Next) :-
	(	Code == 101 ->
		Stream = S, Next = kept
	;	(Method == head ; Code < 200 ; Code == 204 ; Code == 304) ->
		open_string("", Stream), Next = done
	;	memberchk(transfer_encoding(TE), Fields),
		lower_chars(TE, "chunked") ->
		(	catch('$http_chunked'(S), error(existence_error(procedure, _), _), fail) ->
			Stream = S, Next = kept
		;	read_chunks(S, Chunks),
			(Chunks = [C0|Cs] -> concat_chunks(Cs, C0, Body) ; Body = ""),
			open_string(Body, Stream), Next = done
		)
	;	Stream = S, Next = kept
	).

read_chunks(S, Chunks) :-
	read_line(S, Line),
	(	Line == end_of_file -> Chunks = []
	;	(append(HexCs, [';'|_], Line) -> true ; HexCs = Line),
		trim(HexCs, Hex),
		format(string(HexS), "~s", [Hex]),
		hex_chars(Len, HexS),
		(	Len =:= 0 ->
			read_fields(S, _),
			Chunks = []
		;	'$bread'(S, Len, Chunk),
			read_line(S, _),
			Chunks = [Chunk|Chunks1],
			read_chunks(S, Chunks1)
		)
	).

% Chunks are joined as bytes, since one can end part way through a
% character...

concat_chunks([], Body, Body).
concat_chunks([C|Cs], Acc0, Body) :-
	string_concat(Acc0, C, Acc),
	concat_chunks(Cs, Acc, Body).

return_options(Options, URL, Version, Code, Fields) :-
	ignore(memberchk(status_code(Code), Options)),
	ignore(memberchk(final_url(URL), Options)),
	ignore(memberchk(version(Version), Options)),
	ignore(memberchk(headers([status_code(Code)|Fields]), Options)),
	(	memberchk(size(Size), Options), memberchk(content_length(Len), Fields) ->
		Size = Len
	;	true
	),
	return_header_options(Options, Fields).

return_header_options([], _).
return_header_options([O|Os], Fields) :-
	(	O = header(Name, Value) ->
		((F =.. [Name, V], memberchk(F, Fields) ; memberchk(header(Name, V), Fields)) -> Value = V ; Value = "")
	;	true
	),
	return_header_options(Os, Fields).

method_name(get, "GET").
method_name(post, "POST").
method_name(put, "PUT").
method_name(patch, "PATCH").
method_name(delete, "DELETE").
method_name(head, "HEAD").
method_name(options, "OPTIONS").

lower_chars(Cs, Ls) :- maplist(lower_char, Cs, Ls).

lower_char(C, L) :-
	char_code(C, X),
	(X >= 0'A, X =< 0'Z -> Y is X + 32, char_code(L, Y) ; L = C).

map_error_code(401, permission_error).
map_error_code(403, permission_error).
map_error_code(404, existence_error).
map_error_code(405, permission_error).
map_error_code(407, permission_error).
map_error_code(410, existence_error).

% Builtins such as urlenc/3 want a packed string, not a list of chars...

to_string(Cs, S) :- format(string(S), "~s", [Cs]).
