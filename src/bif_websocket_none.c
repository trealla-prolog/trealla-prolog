#include "prolog.h"
#include "query.h"

// Without networking there are no WebSockets: no predicates, and nothing to detach on close.

builtins g_websocket_bifs[] =
{
	{0}
};

void ws_detach(prolog *pl, stream *str)
{
}

void ws_query_end(query *q)
{
}
