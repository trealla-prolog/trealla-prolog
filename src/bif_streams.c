#if defined(__sun)
#define __EXTENSIONS__
#endif
#define _XOPEN_SOURCE 700
#include <ctype.h>
#include "tpl_features.h"

#if TPL_FEATURE_FILESYSTEM
#include <dirent.h>
#endif

#include <errno.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include <sys/stat.h>

#ifndef USE_MMAP
#define USE_MMAP 1
#endif

// Windows has no <sys/mman.h>: it gets the shims further down instead.

#if USE_MMAP && !defined(_WIN32)
#include <sys/mman.h>
#endif

#include "history.h"
#include "files.h"
#include "module.h"
#include "network.h"
#include "query.h"

#define PROMPT ""

#ifdef _WIN32
#define mkdir(p1,p2) mkdir(p1)
#endif

#ifdef __wasi__
#include <limits.h>
#include <unistd.h>

/*
	realpath implementation borrowed from musl
	realpath is excluded from WASI because it doesn't have the concept of absolute paths
	(apparently)

	musl as a whole is licensed under the following standard MIT license:

	----------------------------------------------------------------------
	Copyright © 2005-2020 Rich Felker, et al.

	Permission is hereby granted, TPL_free of charge, to any person obtaining
	a copy of this software and associated documentation files (the
	"Software"), to deal in the Software without restriction, including
	without limitation the rights to use, copy, modify, merge, publish,
	distribute, sublicense, and/or sell copies of the Software, and to
	permit persons to whom the Software is furnished to do so, subject to
	the following conditions:

	The above copyright notice and this permission notice shall be
	included in all copies or substantial portions of the Software.

	THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
	EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
	MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
	IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
	CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
	TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
	SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
	----------------------------------------------------------------------
*/

static size_t slash_len(const char *s)
{
	const char *s0 = s;
	while (*s == '/') s++;
	return s-s0;
}



char *realpath(const char *restrict filename, char *restrict resolved)
{
	char stack[PATH_MAX+1];
	char output[PATH_MAX];
	size_t p, q, l, l0, cnt=0, nup=0;
	int check_dir=0;

	if (!filename) {
		errno = EINVAL;
		return 0;
	}
	l = strnlen(filename, sizeof stack);
	if (!l) {
		errno = ENOENT;
		return 0;
	}
	if (l >= PATH_MAX) goto toolong;
	p = sizeof stack - l - 1;
	q = 0;
	memcpy(stack+p, filename, l+1);

	/* Main loop. Each iteration pops the next part from stack of
	 * remaining path components and consumes any slashes that follow.
	 * If not a link, it's moved to output; if a link, contents are
	 * pushed to the stack. */
restart:
	for (; ; p+=slash_len(stack+p)) {
		/* If stack starts with /, the whole component is / or //
		 * and the output state must be reset. */
		if (stack[p] == '/') {
			check_dir=0;
			nup=0;
			q=0;
			output[q++] = '/';
			p++;
			/* Initial // is special. */
			if (stack[p] == '/' && stack[p+1] != '/')
				output[q++] = '/';
			continue;
		}

		char *z = strchrnul(stack+p, '/');
		l0 = l = z-(stack+p);

		if (!l && !check_dir) break;

		/* Skip any . component but preserve check_dir status. */
		if (l==1 && stack[p]=='.') {
			p += l;
			continue;
		}

		/* Copy next component onto output at least temporarily, to
		 * call readlink, but wait to advance output position until
		 * determining it's not a link. */
		if (q && output[q-1] != '/') {
			if (!p) goto toolong;
			stack[--p] = '/';
			l++;
		}
		if (q+l >= PATH_MAX) goto toolong;
		memcpy(output+q, stack+p, l);
		output[q+l] = 0;
		p += l;

		int up = 0;
		if (l0==2 && stack[p-2]=='.' && stack[p-1]=='.') {
			up = 1;
			/* Any non-.. path components we could cancel start
			 * after nup repetitions of the 3-byte string "../";
			 * if there are none, accumulate .. components to
			 * later apply to cwd, if needed. */
			if (q <= 3*nup) {
				nup++;
				q += l;
				continue;
			}
			/* When previous components are already known to be
			 * directories, processing .. can skip readlink. */
			if (!check_dir) goto skip_readlink;
		}
		ssize_t k = readlink(output, stack, p);
		if (k==(ssize_t)p) goto toolong;
		if (!k) {
			errno = ENOENT;
			return 0;
		}
		if (k<0) {
			if (errno != EINVAL) return 0;
skip_readlink:
			check_dir = 0;
			if (up) {
				while(q && output[q-1]!='/') q--;
				if (q>1 && (q>2 || output[0]!='/')) q--;
				continue;
			}
			if (l0) q += l;
			check_dir = stack[p];
			continue;
		}
		if (++cnt == SYMLOOP_MAX) {
			errno = ELOOP;
			return 0;
		}

		/* If link contents end in /, strip any slashes already on
		 * stack to avoid /->// or //->/// or spurious toolong. */
		if (stack[k-1]=='/') while (stack[p]=='/') p++;
		p -= k;
		memmove(stack+p, stack, k);

		/* Skip the stack advancement in case we have a new
		 * absolute base path. */
		goto restart;
	}

 	output[q] = 0;

	if (output[0] != '/') {
		if (!getcwd(stack, sizeof stack)) return 0;
		l = strlen(stack);
		/* Cancel any initial .. components. */
		p = 0;
		while (nup--) {
			while(l>1 && stack[l-1]!='/') l--;
			if (l>1) l--;
			p += 2;
			if (p<q) p++;
		}
		if (q-p && stack[l-1]!='/') stack[l++] = '/';
		if (l + (q-p) + 1 >= PATH_MAX) goto toolong;
		memmove(output + l, output + p, q - p + 1);
		memcpy(output, stack, l);
		q = l + q-p;
	}

	struct stat st = {0};
	if (resolved) {
		if (stat(resolved, &st) == -1) return NULL;
		return memcpy(resolved, output, q+1);
	}
	if (stat(output, &st) == -1) return NULL;
	return TPL_strdup(output);

toolong:
	errno = ENAMETOOLONG;
	return 0;
}
/* end of code borrowed from musl */
#endif

#ifdef _WIN32
#include <windows.h>

char *realpath(const char *path, char resolved_path[PATH_MAX])
{
  char *return_path = 0;

  if (path) //Else EINVAL
  {
    if (resolved_path)
    {
      return_path = resolved_path;
    }
    else
    {
      //Non standard extension that glibc uses
      return_path = TPL_malloc(PATH_MAX);
    }

    if (return_path) //Else EINVAL
    {
      //This is a Win32 API function similar to what realpath() is supposed to do
      size_t size = GetFullPathNameA(path, PATH_MAX, return_path, 0);

      //GetFullPathNameA() returns a size larger than buffer if buffer is too small
      if (size > PATH_MAX)
      {
        if (return_path != resolved_path) //Malloc'd buffer - Unstandard extension retry
        {
          size_t new_size;

          TPL_free(return_path);
          return_path = TPL_malloc(size);

          if (return_path)
          {
            new_size = GetFullPathNameA(path, size, return_path, 0); //Try again

            if (new_size > size) //If it's still too large, we have a problem, don't try again
            {
              TPL_free(return_path);
              return_path = 0;
              errno = ENAMETOOLONG;
            }
            else
            {
              size = new_size;
            }
          }
          else
          {
            //I wasn't sure what to return here, but the standard does say to return EINVAL
            //if resolved_path is null, and in this case we couldn't TPL_malloc large enough buffer
            errno = EINVAL;
          }
        }
        else //resolved_path buffer isn't big enough
        {
          return_path = 0;
          errno = ENAMETOOLONG;
        }
      }

      //GetFullPathNameA() returns 0 if some path resolve problem occured
      if (!size)
      {
        if (return_path != resolved_path) //Malloc'd buffer
        {
          TPL_free(return_path);
        }

        return_path = 0;

        //Convert MS errors into standard errors
        switch (GetLastError())
        {
          case ERROR_FILE_NOT_FOUND:
            errno = ENOENT;
            break;

          case ERROR_PATH_NOT_FOUND: case ERROR_INVALID_DRIVE:
            errno = ENOTDIR;
            break;

          case ERROR_ACCESS_DENIED:
            errno = EACCES;
            break;

          default: //Unknown Error
            errno = EIO;
            break;
        }
      }

      //If we get to here with a valid return_path, we're still doing good
      if (return_path)
      {
        struct stat stat_buffer;

        //Make sure path exists, stat() returns 0 on success
        if (stat(return_path, &stat_buffer))
        {
          if (return_path != resolved_path)
          {
            TPL_free(return_path);
          }

          return_path = 0;
          //stat() will set the correct errno for us
        }
        //else we succeeded!
      }
    }
    else
    {
      errno = EINVAL;
    }
  }
  else
  {
    errno = EINVAL;
  }

  return return_path;
}
#endif

// FIXME: there should be one overall alias map, not one per stream

static int find_named_stream(prolog *pl, const char *name, size_t len)
{
	prolog_lock(pl);

	for (int i = 0; i < MAX_STREAMS; i++) {
		stream *str = &pl->streams[i];

		if (str->building || !str->fp || !str->alias || str->close_pending)
			continue;

		if (sl_get(str->alias, name, NULL)) {
			prolog_unlock(pl);
			return i;
		}

		if (str->filename && (strlen(str->filename) == len)
			&& !strncmp(str->filename, name, len)) {
			prolog_unlock(pl);
			return i;
		}
	}

	prolog_unlock(pl);
	return -1;
}

int get_named_stream(prolog *pl, const cell *c)
{
	if (!is_slice(c) && !is_bytes(c))
		return find_named_stream(pl, _C_STR(pl, c), _C_STRLEN(pl, c));

	size_t len;
	char *name = dup_text(pl, c, &len);	// has no NUL after it, or isn't UTF-8
	const int n = name ? find_named_stream(pl, name, len) : -1;
	TPL_free(name);
	return n;
}

// Whether this builtin holds stream n already.

static bool stream_held(const query *q, int n)
{
	for (unsigned i = 0; i < q->held_cnt; i++) {
		if (q->held_streams[i] == n)
			return true;
	}

	return false;
}

// A socket or a pipe, which a builtin may wait on, is held till the builtin returns; held first and then looked at,
// so a close by another thread either sees the hold or is seen here. One this builtin held already stays its own,
// though closed since, as its type check looked it up first. A slot is reused at once, so a handle another thread
// closed can name one being built, or built since the lookup began: closed too, as it isn't the stream asked for.

static int held_stream(query *q, int n)
{
	if (stream_held(q, n))
		return n;

	const stream *str = &q->pl->streams[n];
	unsigned gen = str->gen;

	if (str->building)
		return -1;

	stream_hold(q, n);
	return !str->fp || str->close_pending || str->building || (str->gen != gen) ? -1 : n;
}

// An engine's slot too, for the engine builtins and stream_property/2

int get_stream_or_engine(query *q, cell *p1)
{
	if (is_atom(p1)) {
		int n = get_named_stream(q->pl, p1);

		if (n < 0)
			return -1;

		return held_stream(q, n);
	}

	if (p1->tag != TAG_INT)
		return -1;

	if (!(p1->flags & FLAG_INT_STREAM))
		return -1;

	int n = get_smallint(p1);

	if (!q->pl->streams[n].fp)
		return -1;

	return held_stream(q, n);
}

// An engine is no stream to read or write: it has no mode or file, as in SWI

int get_stream(query *q, cell *p1)
{
	int n = get_stream_or_engine(q, p1);
	return (n >= 0) && q->pl->streams[n].is_engine ? -1 : n;
}

// A thread's builtin using a socket or pipe stream holds it till it returns (release_deferred()), as it may wait on
// it. A close by another thread meanwhile takes the stream off its names at once and shuts its socket's reading side,
// so a wait ends at end of file, and leaves the rest to the last hold let go: freed under a waiter, a crash.

void stream_hold(query *q, int n)
{
#if USE_THREADS
	if (!stream_holdable(&q->pl->streams[n]) || stream_held(q, n))
		return;

	if (q->held_cnt == sizeof(q->held_streams) / sizeof(q->held_streams[0]))
		return;

	__atomic_add_fetch(&q->pl->streams[n].busy, 1, __ATOMIC_SEQ_CST);
	q->held_streams[q->held_cnt++] = n;
	q->deferred_frees = true;

	if (q->pl->streams[n].under)
		stream_hold(q, q->pl->streams[n].under->idx);
#else
	(void)q; (void)n;
#endif
}

// As stream_hold(), for a stream given by its address; one outside the table, as a read from text has, isn't held.

void stream_hold_str(query *q, stream *str)
{
	if (stream_holdable(str) && (str >= q->pl->streams) && (str < (q->pl->streams + MAX_STREAMS)))
		stream_hold(q, (int)(str - q->pl->streams));
}

static void stream_free(query *q, int n);

void stream_release(query *q)
{
#if USE_THREADS
	while (q->held_cnt) {
		int n = q->held_streams[--q->held_cnt];
		stream *str = &q->pl->streams[n];

		if (__atomic_sub_fetch(&str->busy, 1, __ATOMIC_SEQ_CST) || !str->close_pending)
			continue;

		prolog_lock(q->pl);
		bool mine = str->close_pending && !__atomic_load_n(&str->busy, __ATOMIC_SEQ_CST) && !str->torn;

		if (mine)
			str->torn = true;

		prolog_unlock(q->pl);

		if (mine)
			stream_free(q, n);
	}
#else
	(void)q;
#endif
}

// For a wait: whether a stream this builtin holds was closed by another thread.

bool stream_held_closing(const query *q)
{
	for (unsigned i = 0; i < q->held_cnt; i++) {
		if (q->pl->streams[q->held_streams[i]].close_pending)
			return true;
	}

	return false;
}

// SWI's user is user_input to read from and user_output to write to, unless a stream has that alias itself.
// close/1, stream_property/2 and the like don't take it, as in SWI, and strict_iso leaves it unknown.

static int get_user_stream(query *q, cell *p1, const char *std)
{
	int n = get_stream(q, p1);

	if ((n >= 0) || !is_atom(p1) || q->st.m->flags.strict_iso || CMP_STRING_TO_CSTR(q, p1, "user"))
		return n;

	return find_named_stream(q->pl, std, strlen(std));
}

int get_input_stream(query *q, cell *p1)
{
	return get_user_stream(q, p1, "user_input");
}

int get_output_stream(query *q, cell *p1)
{
	return get_user_stream(q, p1, "user_output");
}

int new_stream(prolog *pl)
{
	prolog_lock(pl);

	for (int i = 3; i < MAX_STREAMS; i++) {
		stream *str = &pl->streams[i];

		if (str->is_active || __atomic_load_n(&str->busy, __ATOMIC_SEQ_CST))
			continue;

		str->building = true;			// first, and then gen: see held_stream()
		str->gen++;
		str->timeout_ms = -1;
		str->timed_out = false;
		str->is_closing = false;
		str->close_pending = false;
		str->torn = false;
		str->write_cut = str->want_read = false;
		str->under = NULL;
		str->filter = NULL;
		str->close_under = str->has_over = false;
		str->is_pipe = false;
		str->is_popen = false;
		str->is_socket = false;
		str->is_engine = false;
		str->is_string = false;
		str->is_file = false;
		str->ssl = false;				// a recycled slot must not look like its old TLS socket
		str->sslptr = NULL;
		str->idx = i;
		str->bom = false;
		str->repo = false;
		str->binary = false;
		str->at_end_of_file = false;
		stream_clear_unget(str);
		str->srclen = 0;				// nor read a socket's leftover bytes
		TPL_free(str->chunk);			// nor decode as its chunked body
		str->chunk = NULL;
		str->sock_nb = str->sock_eof = str->sock_error = str->chunk_bad = false;
		str->did_getc = false;
		str->mid_line = false;
		str->invalid_pending = false;
		str->fp = str->fp_in = str->fp_out = NULL;
		str->is_active = true;
		prolog_unlock(pl);
		return i;
	}

	prolog_unlock(pl);
	return -1;
}

// The stream in a slot new_stream() gave out is whole, so handles and names may find it. One given up on before that
// needs no call.

void stream_ready(stream *str)
{
	str->fd = str->is_engine ? -1 : stream_fileno(str);
	str->building = false;
}

// isatty() is a syscall, and it was on the path of every line read. It only decides whether to write an
// interactive prompt, so remember it per stream and re-check only if the FILE* changes under us.

static bool stream_is_tty(stream *str, FILE *fp)
{
	if (!fp || str->is_string)
		return false;

	if (str->tty_fp != fp) {
		str->tty_fp = fp;
		str->tty_val = isatty(fileno(fp)) ? true : false;
	}

	return str->tty_val;
}

// The bytes the held-back character took on the stream: one on a binary stream, where it is a byte.

static unsigned stream_unget_len(const stream *str)
{
	return str->binary ? 1 : put_len_utf8(stream_unget_ch(str));
}

// Reads one character ahead and holds it back, unless one is held back already. A binary stream yields a byte:
// a bare tpl_getc() held back the first byte of a text stream's é, which get_char/2 then gave as Ã.

static void stream_read_ahead(stream *str)
{
	if (!stream_has_unget(str))
		stream_unget(str, str->binary ? tpl_getc(str) : xgetc_utf8_lax(tpl_getc, str));
}

// tpl_getline(), but a held-back character starts the line: the line readers read past the one a peek or
// at_end_of_stream/1 had read ahead, and it stayed behind, so at_end_of_stream/1 then answered from it.

static int stream_getline(char **lineptr, size_t *n, query *q, stream *str)
{
	if (!stream_has_unget(str))
		return tpl_getline(lineptr, n, q, str);

	int ch = stream_unget_ch(str);
	char buf[MAX_BYTES_PER_CODEPOINT+1];
	size_t len = str->binary ? 1 : put_char_utf8(buf, ch);

	if (str->binary)
		buf[0] = (char)ch;

	char *rest = NULL;
	size_t rest_n = 0;
	errno = 0;
	int got = ch == '\n' ? 0 : tpl_getline(&rest, &rest_n, q, str);

	// Still held back for the retry after an interrupt or a task's yield; otherwise -1 is the end of the stream.

	if ((got == -1) && ((errno == EINTR) || (q->is_task && !stream_eof(str) && stream_error(str)))) {
		TPL_free(rest);
		return -1;
	}

	if (got < 0)
		got = 0;

	char *line = TPL_malloc(len+got+1);

	if (!line) {
		TPL_free(rest);
		errno = ENOMEM;
		return -1;
	}

	memcpy(line, buf, len);

	if (got)
		memcpy(line+len, rest, got);

	line[len+got] = '\0';
	TPL_free(rest);
	TPL_free(*lineptr);
	*lineptr = line;
	*n = len+got+1;
	stream_clear_unget(str);
	return (int)(len+got);
}

// The parser's next line off the stream, with its length kept, since a NUL in it is a character.

static int parser_getline(query *q, stream *str)
{
	int got = stream_getline(&str->p->save_line, &str->p->n_line, q, str);
	str->p->line_len = got > 0 ? (size_t)got : 0;
	return got;
}

// The bytes left of the line the parser read off the stream, by its length where srcptr is in it. As a C string
// a NUL ended it, and the rest of the line, already taken from the stream, was lost to character reads.

static size_t buffered_left(const stream *str)
{
	const parser *p = str->p;

	if (!p || !p->srcptr)
		return 0;

	uintptr_t s = (uintptr_t)p->srcptr, b = (uintptr_t)p->save_line;
	size_t len = p->line_len < p->n_line ? p->line_len : 0;	// never past the buffer, however stale

	if (p->save_line && len && (s >= b) && (s <= b + len))
		return b + len - s;

	return strlen(p->srcptr);
}

// A line reader's line: what is left of the line read/1 read off the stream comes first, after any character held
// back. The readers went on from the stream after it, so read(S, T), read_line_to_string(S, L) lost the line's rest.
// The parser reads whole lines, so its rest ends the line, or the stream.

static int reader_getline(char **lineptr, size_t *n, query *q, stream *str)
{
	size_t left = str->binary ? 0 : buffered_left(str);
	bool held = stream_has_unget(str);

	if (!left || (held && (stream_unget_ch(str) == '\n')))
		return stream_getline(lineptr, n, q, str);

	char buf[MAX_BYTES_PER_CODEPOINT+1];
	size_t pre = held ? put_char_utf8(buf, stream_unget_ch(str)) : 0;
	const char *src = str->p->srcptr;
	const char *nl = memchr(src, '\n', left);
	size_t take = nl ? (size_t)(nl - src) + 1 : left;
	char *line = TPL_malloc(pre + take + 1);

	if (!line) {
		errno = ENOMEM;
		return -1;
	}

	memcpy(line, buf, pre);
	memcpy(line + pre, src, take);
	line[pre + take] = '\0';
	str->p->srcptr += take;
	stream_clear_unget(str);
	TPL_free(*lineptr);
	*lineptr = line;
	*n = pre + take + 1;
	return (int)(pre + take);
}

bool is_closed_stream(prolog *pl, cell *p1)
{
	if (!is_smallint(p1) || !(p1->flags & FLAG_INT_STREAM))		// a slice has the same flag
		return false;

	stream *str = &pl->streams[get_smallint(p1)];

	if (str->fp && !str->close_pending && !str->building)
		return false;

	return true;
}

// One property of stream n, name(Arg) or name alone, as a Stream-Property item of stream_property/2's list if it can match P.
// Arg is atomic, and made here to be given away.

static bool list_property(query *q, int n, cell *p1, pl_ctx p1_ctx, const char *name, cell *arg)
{
	bool match = true;

	if (!is_var(p1)) {
		match = (get_arity(p1) == (arg != NULL)) && !CMP_STRING_TO_CSTR(q, p1, name);

		if (match && arg) {
			cell *c = deref(q, p1+1, p1_ctx);
			match = is_var(c) || !compare(q, c, q->latest_ctx, arg, q->st.cur_ctx);
		}
	}

	if (!match) {
		if (arg)
			unshare_cell(arg);

		return true;
	}

	cell tmp[4];
	make_instr(tmp, g_minus_s, NULL, 2, arg ? 3 : 2);
	make_int(tmp+1, n);
	tmp[1].flags |= FLAG_INT_STREAM | (q->pl->streams[n].is_engine ? FLAG_INT_ENGINE : 0);
	make_atom(tmp+2, new_atom(q->pl, name));

	if (arg) {
		tmp[2].num_cells = 2;
		set_arity(tmp+2, 1);
		tmp[3] = *arg;
	}

	return append_list(q, tmp) != NULL;
}

static bool list_atom_property(query *q, int n, cell *p1, pl_ctx p1_ctx, const char *name, const char *arg)
{
	cell tmp;
	make_atom(&tmp, new_atom(q->pl, arg));
	return list_property(q, n, p1, p1_ctx, name, &tmp);
}

static bool list_text_property(query *q, int n, cell *p1, pl_ctx p1_ctx, const char *name, const char *arg)
{
	cell tmp;
	make_cstring(&tmp, arg);
	return list_property(q, n, p1, p1_ctx, name, &tmp);
}

static bool list_int_property(query *q, int n, cell *p1, pl_ctx p1_ctx, const char *name, pl_uint arg)
{
	cell tmp;
	make_uint(&tmp, arg);
	return list_property(q, n, p1, p1_ctx, name, &tmp);
}

// The properties of stream n that can match P. Called with the lock held: a close marks the stream before it frees any
// of it (stream_close()). Another thread may be waiting in a read of the stream with its FILE locked, so unless this
// is a regular file, where none waits for long, nothing here calls stdio: listing the streams waited for that read.

static bool list_stream_properties(query *q, int n, cell *p1, pl_ctx p1_ctx, bool at_end)
{
	stream *str = &q->pl->streams[n];
	bool ok = true;
	sliter *iter = sl_first(str->alias);

	while (ok && sl_next(iter, NULL))
		ok = list_text_property(q, n, p1, p1_ctx, "alias", sl_key(iter));

	sl_done(iter);

	if (str->is_engine)
		return ok && list_atom_property(q, n, p1, p1_ctx, "engine", "true");

	const bool reads = !strcmp(str->mode, "read");
	off_t pos = str->is_string ? (off_t)str->str_pos : 0;
	struct stat st;

	if (!str->is_string && !str->is_socket && !fstat(str->fd, &st) && S_ISREG(st.st_mode)) {
		pos = stream_tell(str);

		if (!stream_has_unget(str) && !str->p && (n > 2) && (reads || !strcmp(str->mode, "update"))
			&& (pos >= st.st_size) && (str->eof_action != eof_action_reset))
			at_end = true;

		if (stream_has_unget(str))
			pos -= stream_unget_len(str);
	}

	if (str->filename)
		ok = ok && list_text_property(q, n, p1, p1_ctx, "file_name", str->filename);

	if (!str->is_string)
		ok = ok && list_int_property(q, n, p1, p1_ctx, "file_no", str->fd);

	ok = ok && list_int_property(q, n, p1, p1_ctx, "file", (size_t)str->fp_in);
	ok = ok && list_atom_property(q, n, p1, p1_ctx, "mode", str->mode);
	ok = ok && list_atom_property(q, n, p1, p1_ctx, "type", str->binary ? "binary" : "text");
	ok = ok && list_int_property(q, n, p1, p1_ctx, "line_count", str->p ? str->p->line_num : 1);
	ok = ok && list_int_property(q, n, p1, p1_ctx, "position", pos > 0 ? pos : 0);
	ok = ok && list_atom_property(q, n, p1, p1_ctx, "reposition", (n < 3) || str->is_socket || str->under ? "false" : "true");
	ok = ok && list_atom_property(q, n, p1, p1_ctx, "end_of_stream", str->at_end_of_file ? "past" : at_end ? "at" : "not");
	ok = ok && list_atom_property(q, n, p1, p1_ctx, "eof_action", str->eof_action == eof_action_eof_code ? "eof_code" : str->eof_action == eof_action_error ? "error" : str->eof_action == eof_action_reset ? "reset" : "none");

	if (str->timeout_ms < 0)
		ok = ok && list_atom_property(q, n, p1, p1_ctx, "timeout", "infinite");
	else {
		cell tmp;
		make_float(&tmp, str->timeout_ms / 1000.0);
		ok = ok && list_property(q, n, p1, p1_ctx, "timeout", &tmp);
	}

	if (!str->binary) {
		ok = ok && list_atom_property(q, n, p1, p1_ctx, "bom", str->bom ? "true" : "false");
		ok = ok && list_atom_property(q, n, p1, p1_ctx, "encoding", "UTF-8");
	}

	ok = ok && list_property(q, n, p1, p1_ctx, reads ? "input" : "output", NULL);
	return ok && list_atom_property(q, n, p1, p1_ctx, "newline", "posix");
}

// Whether a stream the caller named is at its end, by reading ahead. Only an input stream is peeked: a failed read on a
// write-only FILE leaves Windows' CRT refusing later writes.

static bool stream_peek_end(stream *str, int n)
{
	if (str->at_end_of_file || (n < 3) || str->is_socket || str->is_engine || str->is_pipe || str->p || !str->filename
		|| !str->mode || (strcmp(str->mode, "read") && strcmp(str->mode, "update")))
		return false;

	stream_read_ahead(str);

	if (stream_has_unget(str) || (!stream_eof(str) && !stream_error(str)))
		return false;

	stream_clearerr(str);
	return str->eof_action != eof_action_reset;
}

// The properties stream_property/2 knows: input and output alone, the rest with one argument; any other is a domain error

static bool is_stream_property(query *q, cell *p)
{
	static const char *props[] = {
		"alias", "file_name", "file_no", "file", "mode", "engine", "bom", "type", "reposition", "encoding",
		"newline", "timeout", "eof_action", "end_of_stream", "position", "line_count", NULL
	};

	if (!is_callable(p))
		return false;

	if (!get_arity(p))
		return !CMP_STRING_TO_CSTR(q, p, "input") || !CMP_STRING_TO_CSTR(q, p, "output");

	if (get_arity(p) != 1)
		return false;

	for (int i = 0; props[i]; i++) {
		if (!CMP_STRING_TO_CSTR(q, p, props[i]))
			return true;
	}

	return false;
}

static bool do_stream_property(query *q, int n)
{
	GET_FIRST_ARG(pstr,any);
	GET_NEXT_ARG(p1,any);
	stream *str = &q->pl->streams[n];

	// An engine has no file, mode or position

	if (!get_arity(p1)) {
		if (!str->mode)
			return false;

		if (!CMP_STRING_TO_CSTR(q, p1, "input"))
			return !strcmp(str->mode, "read");

		return strcmp(str->mode, "read");
	}

	cell *c = deref(q, p1 + 1, p1_ctx);
	pl_ctx c_ctx = q->latest_ctx;

	if (!CMP_STRING_TO_CSTR(q, p1, "file_name")) {
		if (!str->filename)
			return false;

		cell tmp;
		make_cstring(&tmp, str->filename);
		bool ok = unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		return ok;
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "file_no")) {
		if (!str->fp_in || str->is_string)
			return false;

		cell tmp;
		make_int(&tmp, stream_fileno(str));
		bool ok = unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
		return ok;
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "file")) {
		if (!str->fp_in)
			return false;

		cell tmp;
		make_uint(&tmp, (size_t)str->fp_in);
		bool ok = unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
		return ok;
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "alias")) {
		cell tmp;
		sliter *iter = sl_first(str->alias);
		bool ok = false;

		while (sl_next(iter, NULL)) {
			const char *alias = sl_key(iter);
			make_cstring(&tmp, alias);
			ok = unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
			unshare_cell(&tmp);
			if (ok) break;
		}

		sl_done(iter);
		return ok;
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "mode")) {
		if (!str->mode)
			return false;

		cell tmp;
		make_atom(&tmp, new_atom(q->pl, str->mode));
		return unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "engine")) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, str->is_engine?"true":"false"));
		return unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "bom") && !str->binary) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, str->bom?"true":"false"));
		return unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "type")) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, str->binary?"binary":"text"));
		return unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "reposition")) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, str->is_socket || (n <= 2) ? "false" : str->repo ? "true" : "false"));
		return unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "encoding") && !str->binary) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, "UTF-8"));
		return unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "newline")) {
		cell tmp;
		make_atom(&tmp, new_atom(q->pl, "posix"));
		return unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "timeout") && (get_arity(p1) == 1)) {
		cell tmp;

		if (str->timeout_ms < 0)
			make_atom(&tmp, new_atom(q->pl, "infinite"));
		else
			make_float(&tmp, str->timeout_ms / 1000.0);

		return unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "eof_action")) {
		cell tmp;

		if (str->eof_action == eof_action_eof_code)
			make_atom(&tmp, new_atom(q->pl, "eof_code"));
		else if (str->eof_action == eof_action_error)
			make_atom(&tmp, new_atom(q->pl, "error"));
		else if (str->eof_action == eof_action_reset)
			make_atom(&tmp, new_atom(q->pl, "reset"));
		else
			make_atom(&tmp, new_atom(q->pl, "none"));

		return unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "end_of_stream")) {
		bool at_end_of_file = false;

		// A speculative tpl_getc() here would misreport a live, merely
		// idle socket as at EOF: the fd is always non-blocking now (see
		// bif_net.c), so "nothing pending yet" and "peer closed" both
		// leave ferror() set with no data. add_stream_properties() above
		// already excludes sockets from the equivalent peek for the same
		// reason. An engine has no mode and nothing to read.
		if (!str->at_end_of_file && (n > 2) && !stream_base(str)->is_socket
			&& str->mode && (!strcmp(str->mode, "read") || !strcmp(str->mode, "update"))) {
			// Only into an empty slot: a character already held back was overwritten, and lost.

			if (!stream_has_unget(str) && str->p) {
				if (buffered_left(str)) {
					int ch = get_char_utf8((const char**)&str->p->srcptr);
					stream_unget(str, ch);
				}
			}

			stream_read_ahead(str);

			if (!stream_has_unget(str) && (stream_eof(str) || stream_error(str))) {
				stream_clearerr(str);

				if (str->eof_action != eof_action_reset)
					at_end_of_file = true;
			}
		}

		cell tmp;

		if (str->at_end_of_file)
			make_atom(&tmp, new_atom(q->pl, "past"));
		else if (at_end_of_file)
			make_atom(&tmp, new_atom(q->pl, "at"));
		else
			make_atom(&tmp, new_atom(q->pl, "not"));

		return unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "position") && !is_var(pstr)) {
		if (!str->is_string && !str->fp_out)
			return false;

		pl_int pos = stream_tell(str);

		if (stream_has_unget(str))
			pos -= stream_unget_len(str);

		cell tmp;
		make_int(&tmp, pos);
		return unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
	}

	if (!CMP_STRING_TO_CSTR(q, p1, "line_count") && !is_var(pstr)) {
		cell tmp;
		make_int(&tmp, str->p ? str->p->line_num : 1);		// no parser until the stream is first read
		return unify(q, c, c_ctx, &tmp, q->st.cur_ctx);
	}

	return false;
}

// '$stream_property'(S, P, List): the next of List's Stream-Property items at each retry. The list is laid out flat, so
// where the next one starts is kept as an offset.

static bool bif_sys_stream_property_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,list);
	cell *h = p3 + (q->retry ? q->st.v1 : 0) + 1;
	cell *next = h + h->num_cells;

	if (is_iso_list(next)) {
		q->st.v1 = next - p3;
		CHECKED(push_choice(q));
	}

	if (!unify(q, p1, p1_ctx, h+1, q->st.cur_ctx))
		return false;

	p2 = deref(q, p2, p2_ctx);			// S and P may be the same variable
	p2_ctx = q->latest_ctx;
	return unify(q, p2, p2_ctx, h+2, q->st.cur_ctx);
}

static bool bif_iso_stream_property_2(query *q)
{
	GET_FIRST_ARG(pstr,any);
	GET_NEXT_ARG(p1,any);

	const int given = is_var(pstr) ? -1 : get_stream_or_engine(q, pstr);

	if (!is_var(pstr) && (given < 0)) {
		if ((pstr->tag == TAG_INT) && (pstr->flags & FLAG_INT_STREAM))
			return throw_error(q, pstr, q->st.cur_ctx, "existence_error", "stream");
		else
			return throw_error(q, pstr, q->st.cur_ctx, "domain_error", "stream");
	}

	if (!is_var(p1) && !is_stream_property(q, p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "stream_property");

	if (!is_var(pstr) && !is_var(p1))
		return do_stream_property(q, given);

	// What matches is listed first, in the query's own heap: the facts it was kept in were every thread's.

	const bool at_end = (given >= 0) && stream_peek_end(&q->pl->streams[given], given);
	bool ok = init_tmp_heap(q) != NULL;

	for (int i = given < 0 ? 0 : given; ok && (i < (given < 0 ? MAX_STREAMS : given + 1)); i++) {
		stream *str = &q->pl->streams[i];

		if (!str->fp)
			continue;

		prolog_lock(q->pl);

		if (str->fp && !str->close_pending && !str->building)
			ok = list_stream_properties(q, i, p1, p1_ctx, at_end);

		prolog_unlock(q->pl);
	}

	CHECKED(ok);
	cell *l = end_list_made(q);
	CHECKED(l);

	if (is_nil(l))
		return false;

	cell *tmp = alloc_heap(q, 1 + 1 + p1->num_cells + 1 + 1);
	CHECKED(tmp);
	pl_idx num_cells = 0;
	make_instr(tmp+num_cells++, g_sys_stream_property_s, bif_sys_stream_property_3, 3, 1 + p1->num_cells + 1);

	if (given < 0)
		num_cells += dup_cells_by_ref(tmp+num_cells, pstr, pstr_ctx, 1);
	else
		tmp[num_cells++] = l[2];		// it may have been named by an alias

	num_cells += dup_cells_by_ref(tmp+num_cells, p1, p1_ctx, p1->num_cells);
	make_indirect(tmp+num_cells, l, q->st.cur_ctx);
	num_cells++;
	q->noskip = true;
	make_call(q, tmp+num_cells);
	q->st.instr = tmp;
	return true;
}

bool valid_list(query *q, cell *c, pl_ctx c_ctx)
{
	while (is_iso_list(c)) {
		c = c + 1;
		c += c->num_cells;
		c = deref(q, c, c_ctx);
		c_ctx = q->latest_ctx;

		if (!is_iso_list_or_nil_or_var(c))
			return false;
	}

	return true;
}

#ifdef _WIN32
#include <windows.h>
#include <io.h>

/* macro definitions extracted from git/git-compat-util.h */
#define PROT_READ  1
#define PROT_WRITE 2
#define MAP_FAILED ((void*)-1)

/* macro definitions extracted from /usr/include/bits/mman.h */
#define MAP_SHARED	0x01		/* Share changes.  */
#define MAP_PRIVATE	0x02		/* Changes are private.  */

// Windows will not truncate or delete a file while a view of it exists, and
// the mapping now outlives close/1 - hence a private copy, at the file's size.

static void *mmap(void *start, size_t length, int prot, int flags, int fd, off_t offset)
{
	(void)start; (void)prot;
	size_t len;
	struct stat st;

	if (!fstat(fd, &st))
		len = (size_t) st.st_size;
	else {
		fprintf(stderr, "ERROR: mmap could not determine filesize");
		return MAP_FAILED;
	}

	if (!(flags & MAP_PRIVATE) || ((size_t)offset >= len)) {
		fprintf(stderr, "ERROR: Invalid usage of mmap");
		return MAP_FAILED;
	}

	// Refused rather than clamped: the caller sized its slice from its own
	// fstat, so a file that shrank since would read past this buffer.

	if ((length + offset) > len)
		return MAP_FAILED;

	HANDLE hfile = (HANDLE)_get_osfhandle(fd);
	char *dst = TPL_malloc(length + 1);			// with a NUL after it, see bif_iso_open_4()

	if (!dst || (hfile == INVALID_HANDLE_VALUE)) {
		TPL_free(dst);
		return MAP_FAILED;
	}

	// Read through the handle: a view never saw the fd's text mode.

	LARGE_INTEGER save, seek;
	seek.QuadPart = 0;

	if (!SetFilePointerEx(hfile, seek, &save, FILE_CURRENT)) {
		TPL_free(dst);
		return MAP_FAILED;
	}

	seek.QuadPart = offset;
	size_t got = 0;

	if (SetFilePointerEx(hfile, seek, NULL, FILE_BEGIN)) {
		while (got < length) {
			size_t rest = length - got;
			DWORD want = rest > (1u << 30) ? (1u << 30) : (DWORD)rest, n = 0;

			if (!ReadFile(hfile, dst + got, want, &n, NULL) || !n)
				break;

			got += n;
		}
	}

	// The caller's FILE* reads from wherever this leaves the handle, so a
	// restore that failed has to fail the mapping with it.

	if (!SetFilePointerEx(hfile, save, NULL, FILE_BEGIN) || (got < length)) {
		TPL_free(dst);
		return MAP_FAILED;
	}

	dst[length] = '\0';
	return dst;
}

static int munmap(void *addr, size_t length)
{
	// A copy, not a view: it goes back whole, so no length here either.

	(void)length;
	TPL_free(addr);
	return 0;
}
#endif


// Release a stream slot that was handed out by new_stream() but never
// finished being built. open/4 allocates filename, mode and the alias
// skiplist BEFORE parsing options, and the option loop has a dozen
// error exits; each one used to return straight out. The slot stayed
// is_active, so 1024 bad-option opens exhausted MAX_STREAMS and every
// later open/4 raised resource_error(too_many_streams). The paths that
// did clear is_active still leaked the three allocations.
//
// Not stream_close(): that assumes a fully built stream and would
// tpl_close() a NULL fp. Here fp may or may not exist, so close it
// only if it does.

void unwind_stream(query *q, int n)
{
	stream *str = &q->pl->streams[n];

	if (str->is_string) {
		SB_free(str->sb);
	} else if (str->fp && (str->fp != stdin) && (str->fp != stdout) && (str->fp != stderr))
		fclose(str->fp);

	str->fp = str->fp_in = str->fp_out = NULL;
	parser_destroy(str->p);
	str->p = NULL;
	sl_destroy(str->alias);
	str->alias = NULL;
	TPL_free(str->filename);
	str->filename = NULL;
	TPL_free(str->mode);
	str->mode = NULL;
	TPL_free(str->addr);
	str->addr = NULL;
	TPL_free(str->data);
	str->data = NULL;
	TPL_free(str->line_part);
	str->line_part = NULL;
	str->line_part_len = 0;
	TPL_free(str->chunk);
	str->chunk = NULL;
	str->is_active = false;
}

// Text is UTF-8 throughout, and so ASCII, as is SWI's text (the default encoding).

bool is_text_encoding(query *q, const cell *c)
{
	static const char *const names[] = {"UTF-8", "utf-8", "utf8", "UTF8", "US-ASCII", "us-ascii", "ascii", "text", NULL};

	for (int i = 0; names[i]; i++) {
		if (!CMP_STRING_TO_CSTR(q, c, names[i]))
			return true;
	}

	return false;
}

static bool bif_iso_open_4(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,atom);
	GET_NEXT_ARG(p3,var);
	GET_NEXT_ARG(p4,list_or_nil);

	// Everything that can throw happens BEFORE new_stream(), so that a
	// bad call never takes a stream slot it then has to give back. The
	// old shape took the slot first and every one of the twenty-odd
	// error exits had to remember unwind_stream() - see bif_threads.c
	// and bif_os.c for the same change.
	//
	// Order of errors is unchanged, with one deliberate addition: in
	// read mode a missing file is reported here rather than after
	// tpl_fopen() fails, which is the common case and the one that used to
	// allocate a slot, a filename, an alias table and a mode string
	// only to throw them away.
	//
	// Two things need the slot number: alias(current_input/output/error),
	// recorded in std_alias, and a plain alias(A), recorded in alias. Both
	// are applied at the very end, for the reason given there.

	// --- validate the source_sink. Shape only, nothing allocated yet.

	stream *oldstr = NULL;
	cell *oldc = NULL;
	pl_ctx oldc_ctx = 0;
	bool old_repo = false;

	if (is_compound(p1) && (get_arity(p1) == 1) && !CMP_STRING_TO_CSTR(q, p1, "stream")) {
		cell *c = deref(q, p1+1, p1_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (is_var(c))
			return throw_error(q, c, c_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

		int oldn = get_stream(q, c);

		if (oldn < 0)
			return throw_error(q, c, c_ctx, "type_error", "stream_or_alias");

		oldstr = &q->pl->streams[oldn];

		if (oldstr->is_string || oldstr->is_engine)
			return throw_error(q, p1, p1_ctx, "permission_error", "open,source_sink");

		oldc = c;
		oldc_ctx = c_ctx;
		old_repo = (oldn > 2) && !oldstr->is_socket && oldstr->repo;
	} else if (!is_atom(p1) && !is_iso_list(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "source_sink");
	else if (is_iso_list(p1) && !scan_is_chars_list(q, p1, p1_ctx, true))
		return throw_error(q, p1, p1_ctx, "type_error", "atom");

	// --- validate the options, collecting what the commit will need.

	cell *alias = NULL, *octet = NULL;
	pl_ctx octet_ctx = 0;
	int std_alias = 0;			// 0 none, 1 input, 2 output, 3 error
	bool binary = false, repo = true;
	uint8_t eof_action = eof_action_eof_code;
	bool bom_specified = false, use_bom = false, is_alias = false;

#if USE_MMAP
	cell *mmap_var = NULL;
	pl_ctx mmap_ctx = 0;
#endif

	PROLOG_LIST_HANDLER(p4);

	while (is_list(p4)) {
		cell *h = PROLOG_LIST_HEAD(p4);
		cell *c = deref(q, h, p4_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		if (is_var(c))
			return throw_error(q, c, q->latest_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

		// Every option is name(Arg): anything else has no argument to read.

		if (!is_compound(c) || (get_arity(c) != 1))
			return throw_error(q, c, c_ctx, "domain_error", "stream_option");

		cell *name = c + 1;
		name = deref(q, name, c_ctx);

		if (!CMP_STRING_TO_CSTR(q, c, "mmap")) {
#if USE_MMAP
			mmap_var = name;
			mmap_var = deref(q, mmap_var, q->latest_ctx);
			mmap_ctx = q->latest_ctx;
#endif
		} else if (!CMP_STRING_TO_CSTR(q, c, "encoding")) {
			if (is_var(name))
				return throw_error(q, name, q->latest_ctx, "instantiation_error", "stream_option");

			if (!is_atom(name))
				return throw_error(q, c, c_ctx, "domain_error", "stream_option");

			if (!CMP_STRING_TO_CSTR(q, name, "octet")) {
				octet = c;
				octet_ctx = c_ctx;
			} else if (!is_text_encoding(q, name))
				return throw_error(q, c, c_ctx, "domain_error", "stream_option");
		} else if (!CMP_STRING_TO_CSTR(q, c, "alias")) {
			if (is_var(name))
				return throw_error(q, name, q->latest_ctx, "instantiation_error", "stream_option");

			if (!is_atom(name))
				return throw_error(q, c, c_ctx, "domain_error", "stream_option");

			if (get_named_stream(q->pl, name) >= 0)
				return throw_error(q, c, c_ctx, "permission_error", "open,source_sink");

			if (!CMP_STRING_TO_CSTR(q, name, "current_input"))
				std_alias = 1;
			else if (!CMP_STRING_TO_CSTR(q, name, "current_output"))
				std_alias = 2;
			else if (!CMP_STRING_TO_CSTR(q, name, "current_error"))
				std_alias = 3;
			else
				alias = name;
		} else if (!CMP_STRING_TO_CSTR(q, c, "type")) {
			if (is_var(name))
				return throw_error(q, name, q->latest_ctx, "instantiation_error", "stream_option");

			if (!is_atom(name))
				return throw_error(q, c, c_ctx, "domain_error", "stream_option");

			if (!CMP_STRING_TO_CSTR(q, name, "binary"))
				binary = true;
			else if (!CMP_STRING_TO_CSTR(q, name, "text"))
				binary = false;
			else
				return throw_error(q, c, c_ctx, "domain_error", "stream_option");
		} else if (!CMP_STRING_TO_CSTR(q, c, "bom")) {
			if (is_var(name))
				return throw_error(q, name, q->latest_ctx, "instantiation_error", "stream_option");

			if (!is_atom(name))
				return throw_error(q, c, c_ctx, "domain_error", "stream_option");

			bom_specified = true;

			if (!CMP_STRING_TO_CSTR(q, name, "true"))
				use_bom = true;
			else if (!CMP_STRING_TO_CSTR(q, name, "false"))
				use_bom = false;
			else
				return throw_error(q, c, c_ctx, "domain_error", "stream_option");		// was ignored, as for the two below
		} else if (!CMP_STRING_TO_CSTR(q, c, "reposition")) {
			if (is_var(name))
				return throw_error(q, name, q->latest_ctx, "instantiation_error", "stream_option");

			if (!is_atom(name))
				return throw_error(q, c, c_ctx, "domain_error", "stream_option");

			if (!CMP_STRING_TO_CSTR(q, name, "true"))
				repo = true;
			else if (!CMP_STRING_TO_CSTR(q, name, "false"))
				repo = false;
			else
				return throw_error(q, c, c_ctx, "domain_error", "stream_option");
		} else if (!CMP_STRING_TO_CSTR(q, c, "eof_action")) {
			if (is_var(name))
				return throw_error(q, name, q->latest_ctx, "instantiation_error", "stream_option");

			if (!is_atom(name))
				return throw_error(q, c, c_ctx, "domain_error", "stream_option");

			if (!CMP_STRING_TO_CSTR(q, name, "error"))
				eof_action = eof_action_error;
			else if (!CMP_STRING_TO_CSTR(q, name, "eof_code"))
				eof_action = eof_action_eof_code;
			else if (!CMP_STRING_TO_CSTR(q, name, "reset"))
				eof_action = eof_action_reset;
			else
				return throw_error(q, c, c_ctx, "domain_error", "stream_option");
		} else
			return throw_error(q, c, c_ctx, "domain_error", "stream_option");

		p4 = PROLOG_LIST_TAIL(p4);
		p4 = deref(q, p4, p4_ctx);
		p4_ctx = q->latest_ctx;

		if (is_var(p4))
			return throw_error(q, p4, p4_ctx, "instantiation_error", "args_not_sufficiently_instantiated");
	}

	if (octet && !binary)		// only a binary stream reads and writes bytes
		return throw_error(q, octet, octet_ctx, "domain_error", "stream_option");

#if USE_MMAP
	// The mapping is the file from an offset, so both the new stream and
	// any stream it reopens must be repositionable.

	if (mmap_var && oldstr && !old_repo)
		return throw_error(q, oldc, oldc_ctx, "permission_error", "reposition,stream");

	if (mmap_var && !repo)
		return throw_error(q, p1, p1_ctx, "permission_error", "reposition,stream");
#endif

	// --- materialise the filename and stat it. Three exits below still
	// free src by hand; that is three, not twenty, and none of them has
	// a stream slot to worry about.

	char *src = NULL;
	const char *filename;

	if (oldstr)
		filename = oldstr->filename;
	else if (is_atom(p1))
		filename = src = DUP_STRING(q, p1);
	else
		filename = src = chars_list_to_string(q, p1, p1_ctx);

	struct stat st = {0};
	bool statted = !stat(filename, &st);
	int stat_errno = errno;

	// A directory can be handed to tpl_fopen() in read mode on POSIX: it
	// succeeds and only the subsequent reads fail with EISDIR. Catch
	// it here so open/4 reports it like any other unopenable sink.

	if (statted && S_ISDIR(st.st_mode)) {
		TPL_free(src);
		return throw_error(q, p1, p1_ctx, "permission_error", "open,source_sink");
	}

	bool is_read = !CMP_STRING_TO_CSTR(q, p2, "read");

	if (!is_read
		&& CMP_STRING_TO_CSTR(q, p2, "write")
		&& CMP_STRING_TO_CSTR(q, p2, "append")
		&& CMP_STRING_TO_CSTR(q, p2, "update")) {
		TPL_free(src);
		return throw_error(q, p2, p2_ctx, "domain_error", "io_mode");
	}

	// Reading something that is not there. Only ENOENT: if stat failed
	// for any other reason (EACCES on a parent directory, say) fopen is
	// left to produce the error it always did.

	if (is_read && !oldstr && !statted && (stat_errno == ENOENT)) {
		TPL_free(src);
		return throw_error(q, p1, p1_ctx, "existence_error", "source_sink");
	}

	// --- commit. Only fopen/fdopen can fail from here.

	int n = new_stream(q->pl);

	if (n < 0) {
		TPL_free(src);
		return throw_error(q, p1, p1_ctx, "resource_error", "too_many_streams");
	}

	stream *str = &q->pl->streams[n];
	CHECKED(str->filename = TPL_strdup(filename));
	TPL_free(src);
	CHECKED(str->alias = sl_create((void*)fake_strcmp, (void*)keyfree, NULL));
	CHECKED(str->mode = DUP_STRING(q, p2));

	if (!S_ISREG(st.st_mode) && !bom_specified) {
		bom_specified = true;
		use_bom = false;
	}

	str->repo = repo;
	str->binary = binary;
	str->eof_action = eof_action;
	str->bom = false;
	str->did_getc = false;
	str->srclen = 0;
	stream_clear_unget(str);
	str->invalid_pending = false;
	str->at_end_of_file = false;

	// A reopened stream starts where the old one had got to, as the
	// position property reports it.

	off_t start = 0;

	if (oldstr) {
		start = ftello(oldstr->fp);

		if (stream_has_unget(oldstr))
			start -= stream_unget_len(oldstr);

		if (start < 0)
			start = 0;

		int fd = stream_fileno(oldstr);

		if (!strcmp(str->mode, "read"))
			str->fp = fdopen(fd, str->binary?"rb":"r");
		else if (!strcmp(str->mode, "write"))
			str->fp = fdopen(fd, str->binary?"wb":"w");
		else if (!strcmp(str->mode, "append"))
			str->fp = fdopen(fd, str->binary?"ab":"a");
		else
			str->fp = fdopen(fd, str->binary?"rb+":"r+");
	} else {
		if (!strcmp(str->mode, "read"))
			str->fp = tpl_fopen(str->filename, str->binary?"rb":"r");
		else if (!strcmp(str->mode, "write"))
			str->fp = tpl_fopen(str->filename, str->binary?"wb":"w");
		else if (!strcmp(str->mode, "append"))
			str->fp = tpl_fopen(str->filename, str->binary?"ab":"a");
		else
			str->fp = tpl_fopen(str->filename, str->binary?"rb+":"r+");
	}

	if (!str->fp) {
		bool perm = (errno == EACCES)
			|| (!is_read && ((errno == EROFS) || (errno == EISDIR)));
		unwind_stream(q, n);

		if (perm)
			return throw_error(q, p1, p1_ctx, "permission_error", "open,source_sink");
		else
			return throw_error(q, p1, p1_ctx, "existence_error", "source_sink");
	}

	str->fp_out = str->fp;

	if (S_ISFIFO(st.st_mode))
		setvbuf(str->fp, NULL, _IONBF, 0);

	// Not update, where stdio needs a flush between a write and a read
	struct stat fst;
	str->is_file = (!strcmp(str->mode, "write") || !strcmp(str->mode, "append"))
		&& !fstat(fileno(str->fp), &fst) && S_ISREG(fst.st_mode);

	if (start)
		fseeko(str->fp, start, SEEK_SET);

#if USE_MMAP
	size_t offset = start;
#endif

	if (!start && !strcmp(str->mode, "read") && !str->binary && (!bom_specified || use_bom)) {
		int ch = xgetc_utf8_lax(tpl_getc, str);

		if (stream_eof(str))
			stream_clearerr(str);

		if ((unsigned)ch == 0xFEFF) {
			str->bom = true;
#if USE_MMAP
			offset = 3;
#endif
		} else
			fseek(str->fp, 0, SEEK_SET);
	} else if (!strcmp(str->mode, "write") && !str->binary && use_bom) {
		int ch = 0xFEFF;
		char tmpbuf[MAX_BYTES_PER_CODEPOINT+1];
		put_char_utf8(tmpbuf, ch);
		tpl_write(tmpbuf, strlen(tmpbuf), str);
		str->bom = true;
	}

#if USE_MMAP
	int prot = 0;

	if (!strcmp(str->mode, "read"))
		prot = PROT_READ;
	else
		prot = PROT_WRITE;

	if (mmap_var && is_var(mmap_var)) {
		int fd = stream_fileno(str);
		struct stat st = {0};
		fstat(fd, &st);
		size_t len = st.st_size;
		cell tmp = {0};

		// Nothing past the offset is just the empty list, and must not be
		// mapped: mmap() rejects a zero length with MAP_FAILED, which is -1
		// rather than null and so slips past a null check. The stray
		// pointer only bites where munmap() polices its arguments -
		// POSIX ignores it, wasm faults.
		//
		// Otherwise map from 0, as mmap() offsets must be page-aligned,
		// and start the string at the offset (a BOM or reopen position).

		if (len <= offset) {
			make_atom(&tmp, g_nil_s);
		} else {
			void *addr = mmap(0, len, prot, MAP_PRIVATE, fd, 0);

			if (addr == MAP_FAILED)
				addr = NULL;

			// Past new_stream(), so the slot goes back by hand. This used
			// to fail the goal silently and keep the slot: 1024 mappings
			// that could not be made and every later open/4 raised
			// resource_error(too_many_streams).

			if (!addr) {
				// A stream with no read access cannot be mapped at all;
				// anything else here is out of address space.

				bool perm = strcmp(str->mode, "read") && strcmp(str->mode, "update");
				unwind_stream(q, n);

				if (perm)
					return throw_error(q, p1, p1_ctx, "permission_error", "input,stream");

				return throw_error(q, p1, p1_ctx, "resource_error", "memory");
			}

			tmp.tag = TAG_CSTR;
			tmp.flags = FLAG_CSTR_BLOB | FLAG_CSTR_STRING | FLAG_CSTR_SLICE;

			// A binary stream hands back the bytes as they lie. The
			// mapping is still shared, not copied - the flag only
			// changes how the slice is walked.

			if (str->binary)
				tmp.flags |= FLAG_CSTR_BYTES;

			tmp.num_cells = 1;
			set_arity(&tmp, 2);
			tmp.val_str = (char*)addr + offset;
			tmp.str_len = len - offset;

			// Text is read up to a NUL, or to what goes on with its last character. Past a file's end its last page reads as
			// zeros, but a file that fills the page has nothing after it, and wasi-libc's copy anything, so that text is copied.

#if defined(_WIN32)
			const bool ends = true;
#elif defined(__wasi__)
			const bool ends = false;
#else
			const bool ends = len % sysconf(_SC_PAGESIZE);
#endif

			// The query owns this mapping, not the stream: a slice
			// carries no refcount, so close/1 unmapping it would leave
			// every term holding one pointing at nothing. It goes
			// instead when the open/4 is backtracked over, by which
			// point no binding can reach it, or when the query ends.

			if (!ends && unslice_cells(&tmp, 1)) {
				munmap(addr, len);
			} else if (!undo_mmap_on_backtrack(q, addr, len)) {
				munmap(addr, len);
				unwind_stream(q, n);
				return throw_error(q, p1, p1_ctx, "resource_error", "memory");
			}
		}

		unify(q, mmap_var, mmap_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
	}
#endif

	// Named last: an earlier exit would leave current_input on a slot
	// unwind_stream() has released, and a name lets another thread find a
	// stream that is still being built.

	if (std_alias == 1)
		q->pl->current_input = n;
	else if (std_alias == 2)
		q->pl->current_output = n;
	else if (std_alias == 3)
		q->pl->current_error = n;
	else if (alias)
		sl_app(str->alias, DUP_STRING(q, alias), NULL);

	stream_ready(str);

	if (!is_alias) {
		cell tmp ;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
	}

	return true;
}

// Called from the query's undo list, which is where a mapping now lives.

void stream_unmap(void *addr, size_t len)
{
#if USE_MMAP
	munmap(addr, len);
#else
	(void)addr; (void)len;
#endif
}

// Takes the stream off what names it: the current streams and the user aliases it held. Aliases change under the lock
// get_named_stream() reads every stream's under.

static void stream_unname(query *q, int n)
{
	stream *str = &q->pl->streams[n];

	if ((int)q->pl->current_input == n)
		q->pl->current_input = 0;

	if ((int)q->pl->current_output == n)
		q->pl->current_output = 1;

	if ((int)q->pl->current_error == n)
		q->pl->current_error = 2;

	prolog_lock(q->pl);

	if (sl_get(str->alias, "user_input", NULL)) {
		stream *str2 = &q->pl->streams[0];
		sl_app(str2->alias, TPL_strdup("user_input"), NULL);
	}

	if (sl_get(str->alias, "user_output", NULL)) {
		stream *str2 = &q->pl->streams[1];
		sl_app(str2->alias, TPL_strdup("user_output"), NULL);
	}

	if (sl_get(str->alias, "user_error", NULL)) {
		stream *str2 = &q->pl->streams[2];
		sl_app(str2->alias, TPL_strdup("user_error"), NULL);
	}

	prolog_unlock(q->pl);
}

// Closes the stream itself and frees what it holds, leaving the slot free: false if the close failed.

static bool stream_shut(query *q, stream *str)
{
	bool ok = true;

	if (str->is_engine) {
		query_destroy(str->engine);
		free_detached_term(str->cur_yield);
		free_detached_term(str->cur_post);
		str->cur_yield = str->cur_post = NULL;
	} else
		ok = !tpl_close(str);

	// Taken off the stream under the lock, as a lookup by name in another thread may be reading them.

	prolog_lock(q->pl);
	skiplist *alias = str->alias;
	char *filename = str->filename;
	str->alias = NULL;
	str->filename = NULL;
	str->fp_in = str->fp_out = NULL;
	prolog_unlock(q->pl);
	sl_destroy(alias);
	TPL_free(filename);
	TPL_free(str->mode);
	str->mode = NULL;
	TPL_free(str->addr);
	str->addr = NULL;
	TPL_free(str->data);
	str->data = NULL;
	str->data_owner = NULL;
	TPL_free(str->line_part);
	str->line_part = NULL;
	str->line_part_len = 0;
	TPL_free(str->chunk);
	str->chunk = NULL;
	str->at_end_of_file = true;
	prolog_lock(q->pl);				// last, and under new_stream()'s lock, so it finds all of the above done
	str->is_active = false;
	prolog_unlock(q->pl);
	return ok;
}

// A close another thread's hold put off, done by the last to let go.

static void stream_free(query *q, int n)
{
	stream *str = &q->pl->streams[n];
	parser_destroy(str->p);
	str->p = NULL;
	stream_shut(q, str);
}

#if USE_THREADS
enum { CLOSE_NOW, CLOSE_LATER, CLOSE_DONE };

// Whether a close goes ahead now, with no other builtin holding the stream, and this one's own hold let go here;
// is left to the last to let go; or was done by another close.

static int stream_close_now(query *q, int n)
{
	stream *str = &q->pl->streams[n];
	int own = 0;

	for (unsigned i = 0; i < q->held_cnt; i++)
		own += q->held_streams[i] == n;

	prolog_lock(q->pl);
	bool done = str->close_pending;
	str->close_pending = true;
	bool now = !done && (__atomic_load_n(&str->busy, __ATOMIC_SEQ_CST) == own);

	if (now)
		str->torn = true;

	prolog_unlock(q->pl);

	if (done)
		return CLOSE_DONE;

	if (!now)
		return CLOSE_LATER;

	unsigned j = 0;

	for (unsigned i = 0; i < q->held_cnt; i++) {
		if (q->held_streams[i] == n)
			__atomic_sub_fetch(&str->busy, 1, __ATOMIC_SEQ_CST);
		else
			q->held_streams[j++] = q->held_streams[i];
	}

	q->held_cnt = j;
	return CLOSE_NOW;
}
#endif

static bool stream_close_one(query *q, int n)
{
	stream *str = &q->pl->streams[n];

	// One still running, perhaps the caller itself, stays.

	if (str->is_engine && str->engine->engine_busy) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM | FLAG_INT_ENGINE;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "destroy,engine");
	}

	if (str->is_engine)
		engine_discard(q, n);

#if USE_THREADS
	// Held by another thread's builtin, perhaps waiting on it: off its names now, and a wait on its socket ends. The
	// close holds it too meanwhile, so it isn't freed under the close.

	if (stream_holdable(str)) {
		stream_hold(q, n);
		int how = stream_close_now(q, n);

		if (how == CLOSE_DONE)
			return true;

		if (how == CLOSE_LATER) {
			str->is_closing = true;
			stream_unname(q, n);
			ws_detach(q->pl, str);

			if (str->is_socket)
				tpl_shutdown_read(str);

			return true;
		}
	}
#endif

	const bool is_std = (str->fp == stdin) || (str->fp == stdout) || (str->fp == stderr);

	// Marked closed before any of it goes, for stream_property/2's listing; a file two threads close goes once.

	prolog_lock(q->pl);
	const bool done = str->close_pending && !str->torn;
	str->close_pending = !is_std;
	parser *p = str->p;
	str->p = NULL;
	prolog_unlock(q->pl);
	parser_destroy(p);

	if (is_std || done)
		return true;

	stream_unname(q, n);
	ws_detach(q->pl, str);

	if (!stream_shut(q, str))
		return throw_error(q, q->st.instr, q->st.cur_ctx, "system_error", strerror(errno));

	return true;
}

// The hash streams over a stream close first, having nothing left to read or write, and one closed itself may close
// what it is over.

bool stream_close(query *q, int n)
{
	stream *str = &q->pl->streams[n];

	for (int i = 3; str->has_over && (n > 2) && (i < MAX_STREAMS); i++) {
		stream *over = &q->pl->streams[i];
		prolog_lock(q->pl);
		const bool found = over->is_active && !over->building && !over->close_pending && (over->under == str);

		if (found)
			over->close_under = false;

		prolog_unlock(q->pl);

		if (found)
			stream_close(q, i);
	}

	prolog_lock(q->pl);
	stream *under = str->close_under ? str->under : NULL;
	str->close_under = false;
	prolog_unlock(q->pl);
	const bool ok = stream_close_one(q, n);
	return under ? stream_close(q, under->idx) && ok : ok;
}

// There is no io_error class in 7.12.2. An output failure on a stream
// that has gone away -- the far end of a pipe closing, say -- is a
// stream that no longer exists, so report it as such, as other systems
// do (#948).

bool throw_stream_gone(query *q, stream *str)
{
	cell tmp;
	make_int(&tmp, str->idx);
	tmp.flags |= FLAG_INT_STREAM;
	return throw_error(q, &tmp, q->st.cur_ctx, "existence_error", "stream");
}

// An input stream over a copy of the text, read from the stream's own
// stringbuf. SWI-Prolog's open_string/2.

static bool bif_open_string_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,var);
	const char *src;
	size_t len;
	char *tmp = NULL;

	if (is_nil(p1)) {
		src = "";
		len = 0;
	} else if (is_atom(p1) || is_cstring(p1)) {
		CHECKED(plain_text(q, &p1));
		src = C_STR(q, p1);
		len = C_STRLEN(q, p1);
	} else if (scan_is_chars_list(q, p1, p1_ctx, true)) {
		CHECKED(tmp = chars_list_to_string(q, p1, p1_ctx));
		src = tmp;
		len = strlen(tmp);
	} else
		return throw_error(q, p1, p1_ctx, "type_error", "string");

	int n = new_stream(q->pl);

	if (n < 0) {
		TPL_free(tmp);
		return throw_error(q, p1, p1_ctx, "resource_error", "too_many_streams");
	}

	stream *str = &q->pl->streams[n];
	SB_init(str->sb);
	SB_strcatn(str->sb, src, len);
	TPL_free(tmp);
	str->is_string = true;
	str->str_eof = false;
	str->str_pos = 0;
	str->handle = str;					// a live stream has this non-NULL, as an engine's does
	CHECKED(str->alias = sl_create((void*)fake_strcmp, (void*)keyfree, NULL));
	CHECKED(str->mode = TPL_strdup("read"));
	str->eof_action = eof_action_eof_code;
	str->srclen = 0;
	stream_ready(str);
	cell c;
	make_int(&c, n);
	c.flags |= FLAG_INT_STREAM;
	return unify(q, p2, p2_ctx, &c, q->st.cur_ctx);
}

#if TPL_FEATURE_TLS
// A hash stream, crypto_open_hash_stream/3's: a stream with no FILE of its own, each read or write of which is made on
// the stream under it, and what that took or gave hashed. It reads nothing ahead, so what is left unread when it is
// closed is still there to read from the stream under it.

struct hash_filter_ {
	hash_context *hash;
	lock guard;							// writers may share a stream, and any thread may ask for the hash
	char *pre;							// taken off the stream under it but still unread there when this was opened
	size_t pre_len, pre_pos;
	size_t len;
	bool failed;
	unsigned char buf[4096];			// not hashed yet, as a digest a byte at a time is slow
};

static void hash_flush(struct hash_filter_ *f)
{
	if (f->len && !hash_context_add(f->hash, f->buf, f->len))
		f->failed = true;

	f->len = 0;
}

static void hash_bytes(struct hash_filter_ *f, const void *ptr, size_t len)
{
	if (len > (sizeof(f->buf) - f->len))
		hash_flush(f);

	if (len > sizeof(f->buf)) {
		if (!hash_context_add(f->hash, ptr, len))
			f->failed = true;
	} else {
		memcpy(f->buf + f->len, ptr, len);
		f->len += len;
	}
}

// After a read: got bytes are hashed, and how the stream under it stands is how this one does. Keeps errno.

static void hash_did_read(stream *str, const void *ptr, size_t got)
{
	const int err = errno;
	stream *under = str->under;
	str->str_eof = stream_eof(under);
	str->sock_error = stream_error(under);
	str->timed_out = under->timed_out;
	str->chunk_bad = under->chunk_bad;

	if (got) {
		struct hash_filter_ *f = str->filter;
		acquire_lock(&f->guard);
		hash_bytes(f, ptr, got);
		str->str_pos += got;
		release_lock(&f->guard);
	}

	errno = err;
}

// Closed by another thread while this one waited to read it: at its end, as a socket's reads are.

static bool hash_stream_closed(stream *str)
{
	if (str->close_pending)
		str->str_eof = true;

	return str->close_pending;
}

int hash_stream_getc(stream *str)
{
	unsigned char ch;
	struct hash_filter_ *f = str->filter;
	errno = 0;

	if (hash_stream_closed(str))
		return EOF;

	if (f->pre_pos < f->pre_len) {
		ch = f->pre[f->pre_pos++];
	} else {
		const int c = tpl_getc(str->under);

		if (c == EOF) {
			hash_did_read(str, NULL, 0);
			return EOF;
		}

		ch = (unsigned char)c;
	}

	hash_did_read(str, &ch, 1);
	return ch;
}

size_t hash_stream_read(void *ptr, size_t len, stream *str)
{
	struct hash_filter_ *f = str->filter;
	errno = 0;

	if (hash_stream_closed(str))
		return 0;

	size_t got = f->pre_len - f->pre_pos;

	if (got) {
		got = len < got ? len : got;
		memcpy(ptr, f->pre + f->pre_pos, got);
		f->pre_pos += got;
	} else
		got = tpl_read(ptr, len, str->under);

	hash_did_read(str, ptr, got);
	return got;
}

int hash_stream_getline(char **lineptr, size_t *n, query *q, stream *str)
{
	struct hash_filter_ *f = str->filter;
	errno = 0;

	if (hash_stream_closed(str))
		return -1;

	stream_hold_str(q, str);
	const char *pre = f->pre + f->pre_pos;
	size_t left = f->pre_len - f->pre_pos;
	const char *nl = left ? memchr(pre, '\n', left) : NULL;
	int got = 0;

	if (!nl)
		got = tpl_getline(lineptr, n, q, str->under);

	// What was kept stays kept if the rest of its line is still to come

	if ((got < 0) && (!left || (errno == EINTR) || (!stream_eof(str->under) && stream_error(str->under)))) {
		hash_did_read(str, NULL, 0);
		hash_stream_closed(str);
		return -1;
	}

	if (left) {
		const size_t take = nl ? (size_t)(nl - pre) + 1 : left, rest = got > 0 ? got : 0;

		if (!*lineptr || (*n < (take + rest + 1))) {
			char *tmp = TPL_realloc(*lineptr, take + rest + 1);
			ENSURE(tmp);
			*lineptr = tmp;
			*n = take + rest + 1;
		}

		memmove(*lineptr + take, *lineptr, rest);
		memcpy(*lineptr, pre, take);
		f->pre_pos += take;
		got = (int)(take + rest);
		(*lineptr)[got] = '\0';
	}

	hash_did_read(str, *lineptr, got);
	return got;
}

// Written and hashed under the lock, so two threads' writes are hashed in the order they are written.

size_t hash_stream_write(const void *ptr, size_t nbytes, stream *str)
{
	struct hash_filter_ *f = str->filter;

	if (str->close_pending) {
		errno = EPIPE;
		return 0;
	}

	acquire_lock(&f->guard);
	const size_t n = tpl_write(ptr, nbytes, str->under);
	const int err = errno;

	if (n) {
		hash_bytes(f, ptr, n);
		str->str_pos += n;
		str->under->mid_line = ((const char*)ptr)[n-1] != '\n';
	}

	release_lock(&f->guard);
	errno = err;
	return n;
}

// The digest of what has gone through so far: its length, 0 on failure.

size_t hash_stream_digest(stream *str, unsigned char *out)
{
	struct hash_filter_ *f = str->filter;
	acquire_lock(&f->guard);
	hash_flush(f);
	const size_t n = f->failed ? 0 : hash_context_digest(f->hash, out);
	release_lock(&f->guard);
	return n;
}

void hash_stream_free(stream *str)
{
	struct hash_filter_ *f = str->filter;

	if (!f)
		return;

	str->filter = NULL;
	str->under = NULL;
	hash_context_free(f->hash);
	deinit_lock(&f->guard);
	TPL_free(f->pre);
	TPL_free(f);
}

// A hash stream over stream n, with h, which it then owns: its slot, -1 if there is none free. A character n has held
// back, the rest of a line it has read and the bytes a task's read of it kept are the first to be read.

int hash_stream_open(query *q, int n, hash_context *h, bool close_under)
{
	stream *under = &q->pl->streams[n];
	const int n2 = new_stream(q->pl);

	if (n2 < 0)
		return -1;

	stream *str = &q->pl->streams[n2];
	struct hash_filter_ *f = TPL_calloc(1, sizeof(struct hash_filter_));
	ENSURE(f);
	f->hash = h;
	init_lock(&f->guard);
	const size_t rest = under->binary ? 0 : buffered_left(under);
	f->pre = TPL_malloc(MAX_BYTES_PER_CODEPOINT + 1 + rest + under->line_part_len);
	ENSURE(f->pre);

	if (stream_has_unget(under)) {
		const int ch = stream_unget_ch(under);

		if (under->binary)
			f->pre[f->pre_len++] = (char)ch;
		else
			f->pre_len = put_char_utf8(f->pre, ch);

		stream_clear_unget(under);
	}

	if (rest) {
		memcpy(f->pre + f->pre_len, under->p->srcptr, rest);
		f->pre_len += rest;
	}

	if (under->p && !under->binary)
		under->p->srcptr = NULL;

	if (under->line_part) {
		memcpy(f->pre + f->pre_len, under->line_part, under->line_part_len);
		f->pre_len += under->line_part_len;
		TPL_free(under->line_part);
		under->line_part = NULL;
		under->line_part_len = 0;
	}

	SB_init(str->sb);
	str->is_string = true;
	str->str_eof = false;
	str->str_pos = 0;
	str->handle = str;					// as an open_string/2 stream's
	str->alias = sl_create((void*)fake_strcmp, (void*)keyfree, NULL);
	ENSURE(str->alias);
	str->mode = TPL_strdup(under->mode);
	ENSURE(str->mode);
	str->binary = under->binary;
	str->eof_action = under->eof_action;
	str->timeout_ms = under->timeout_ms;
	str->mid_line = under->mid_line;
	str->close_under = close_under;
	str->under = under;
	str->filter = f;
	under->has_over = true;
	stream_ready(str);
	return n2;
}
#endif

// close/1 takes an engine too, destroying it

bool bif_iso_close_1(query *q)
{
	GET_FIRST_ARG(pstr,any);
	int n = get_stream_or_engine(q, pstr);

	if (n < 0)
		return throw_error(q, pstr, pstr_ctx, "type_error", "stream_or_alias");

	// Closing a socket sends what is left for it, and TLS's goodbye. A task waits for the room here, where others can
	// run meanwhile, unless a write to it was given up on.

	stream *str = &q->pl->streams[n];

	stream *base = stream_base(str);

	if (q->is_task && base->is_socket && !base->udp && (q->retry || !base->write_cut)) {
		int r = write_out(q, str, NULL, 0, true);

		if (!r)
			return false;

		if ((r > 0) && base->sslptr && !tpl_has_room(base)) {
			base->write_cut = true;
			errno = EAGAIN;
			return do_yield_on_stream(q, base, true);
		}

		base->write_cut = r < 0;
	}

	return stream_close(q, n);
}

static bool bif_iso_close_2(query *q)
{
	GET_FIRST_ARG(pstr,any);

	if (get_stream_or_engine(q, pstr) < 0)
		return throw_error(q, pstr, pstr_ctx, "type_error", "stream_or_alias");

	GET_NEXT_ARG(p1,list_or_nil);
	PROLOG_LIST_HANDLER(p1);

	while (is_list(p1)) {
		cell *h = PROLOG_LIST_HEAD(p1);
		h = deref(q, h, p1_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (!is_compound(h) || CMP_STRING_TO_CSTR(q, h, "force"))
			return throw_error(q, h, h_ctx, "domain_error", "close_option");

		// The argument is deref'd, since force(F) with F bound elsewhere holds a var cell here. ISO has force(true)
		// and force(false), and the second used to be refused.

		cell *arg = deref(q, h+1, h_ctx);

		if (CMP_STRING_TO_CSTR(q, arg, "true") && CMP_STRING_TO_CSTR(q, arg, "false"))
			return throw_error(q, h, h_ctx, "domain_error", "close_option");

		p1 = PROLOG_LIST_TAIL(p1);
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;
	}

	if (is_var(p1))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "close_option");

	if (!is_nil(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "list");

	return bif_iso_close_1(q);
}

static bool bif_iso_at_end_of_stream_0(query *q)
{
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];
	stream_hold(q, n);

	if (!stream_has_unget(str) && str->p) {
		if (buffered_left(str)) {
			int ch = get_char_utf8((const char**)&str->p->srcptr);
			stream_unget(str, ch);
		}
	}

	if (!stream_has_unget(str) && stream_is_tty(str, str->fp_in))
		return false;

	// A binary stream is read by the byte: decoded as UTF-8, bytes 195,169 came back from get_byte/2 as 233 alone.

	if (!stream_base(str)->is_socket)
		stream_read_ahead(str);

	// A character held back is not the end, though the FILE may be there: a last line with no newline is read
	// to its end by the parser, and at_end_of_stream/1 then claimed the end with the rest of it still unread.

	if (stream_has_unget(str) || (!stream_eof(str) && !stream_error(str)))
		return false;

	if (str->eof_action == eof_action_reset)
		stream_clearerr(str);

	return true;
}

static bool bif_iso_at_end_of_stream_1(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];

	if (strcmp(str->mode, "read") && strcmp(str->mode, "update"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "input,stream");

	if (!stream_has_unget(str) && str->p) {
		if (buffered_left(str)) {
			int ch = get_char_utf8((const char**)&str->p->srcptr);
			stream_unget(str, ch);
		}
	}

	if (!stream_has_unget(str) && stream_is_tty(str, str->fp_in))
		return false;

	// A binary stream is read by the byte: decoded as UTF-8, bytes 195,169 came back from get_byte/2 as 233 alone.

	if (!stream_base(str)->is_socket)
		stream_read_ahead(str);

	// A character held back is not the end, though the FILE may be there: a last line with no newline is read
	// to its end by the parser, and at_end_of_stream/1 then claimed the end with the rest of it still unread.

	if (stream_has_unget(str) || (!stream_eof(str) && !stream_error(str)))
		return false;

	if (str->eof_action == eof_action_reset)
		stream_clearerr(str);

	return true;
}

static void free_wbuf(query *q)
{
	TPL_free(q->wbuf);
	q->wbuf = NULL;
}

// Writes src to str, and with flush sends what is then buffered. A socket with no room for it all is waited for. A task
// parks instead, so the others run, and its goal is run again: what is left is kept on the query, with the stream it is
// for, as current output or an alias may have changed, and src is then ignored.
//
// 1 when done, -1 if the write failed, and 0 if parked or an error was raised: the stream closed meanwhile by another
// thread, a time limit or a cancel. A signal waits till it is done, unless nothing was written, as in flush_output/1:
// one that interrupts the wait runs the goal again after.

int write_out(query *q, stream *str, const char *src, size_t len, bool flush)
{
	const bool mine = resuming_write(q), whole = mine || len;

	if (mine) {
		str = &q->pl->streams[q->wbuf_n];
		src = q->wbuf + q->wbuf_pos;
		len = q->wbuf_len - q->wbuf_pos;

		if (!str->is_active || (str->gen != q->wbuf_gen)) {
			free_wbuf(q);
			throw_stream_gone(q, str);
			return 0;
		}
	} else if (q->wbuf)
		free_wbuf(q);					// left by a write that was given up on

	stream_hold_str(q, str);

	stream *base = stream_base(str);

	if (base->ssl)
		flush = true;					// sent at once, as it always was

	for (;;) {
		if (str->close_pending && !is_captured(q, str)) {
			base->write_cut = true;
			free_wbuf(q);
			throw_stream_gone(q, str);
			return 0;
		}

		errno = 0;

		if (len) {
			const size_t n = stream_write(q, src, len, str);
			src += n;
			len -= n;
		}

		if (!len && (!flush || !tpl_flush(base)))
			break;

		FILE *fp = base->fp_out ? base->fp_out : base->fp;
		clearerr(fp);

		if ((errno != EAGAIN) && (errno != EWOULDBLOCK)) {
			free_wbuf(q);
			return -1;
		}

		if (q->is_task) {
			if (!mine) {
				q->wbuf = TPL_malloc(len + 1);

				if (!q->wbuf) {
					throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
					return 0;
				}

				memcpy(q->wbuf, src, len);
				q->wbuf_len = len;
				q->wbuf_pos = 0;
				q->wbuf_n = str->idx;
				q->wbuf_gen = str->gen;
			} else
				q->wbuf_pos = q->wbuf_len - len;

			base->write_cut = true;		// till it is done, as it may be given up on
			errno = EAGAIN;				// what do_yield_on_stream() parks on the descriptor for
			do_yield_on_stream(q, base, !base->want_read);
			return 0;
		}

		const int fd = fileno(base->is_socket ? base->fp_in : fp);	// on Windows Winsock knows only fp_in's

		if (!(whole ? tpl_wait_fd_rest : tpl_wait_fd_writable)(q, fd, base)) {
			str->close_pending ? throw_stream_gone(q, str) : throw_timeout(q);
			return 0;
		}
	}

	if (flush || mine)
		base->write_cut = false;			// all of it has gone after all

	if (mine)
		free_wbuf(q);

	return 1;
}

bool write_or_throw(query *q, stream *str, const char *src, size_t len, bool flush)
{
	if (resuming_write(q))
		str = &q->pl->streams[q->wbuf_n];

	const int r = write_out(q, str, src, len, flush);
	return r < 0 ? throw_stream_gone(q, str) : r > 0;
}

static bool bif_iso_flush_output_0(query *q)
{
	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];
	return write_or_throw(q, str, NULL, 0, true);
}

static bool bif_iso_flush_output_1(query *q)
{
	GET_FIRST_ARG(pstr,output_stream_or_alias);
	int n = get_output_stream(q, pstr);
	stream *str = &q->pl->streams[n];

	if (!strcmp(str->mode, "read"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,stream");

	return write_or_throw(q, str, NULL, 0, true);
}

static bool bif_iso_nl_0(query *q)
{
	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];

	if (str->binary)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "permission_error", "output,binary_stream");

	return write_or_throw(q, str, "\n", 1, true);
}

static bool bif_iso_nl_1(query *q)
{
	GET_FIRST_ARG(pstr,output_stream_or_alias);
	int n = get_output_stream(q, pstr);
	stream *str = &q->pl->streams[n];

	if (!strcmp(str->mode, "read"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,stream");

	if (str->binary)
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,binary_stream");

	return write_or_throw(q, str, "\n", 1, true);
}

static bool bif_iso_read_1(query *q)
{
	CHECKED(check_frame(q, MAX_VARS));
	GET_FIRST_ARG(p1,any);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	return do_read_term(q, str, p1, p1_ctx, make_nil(), q->st.cur_ctx, NULL);
}

static bool bif_iso_read_2(query *q)
{
	CHECKED(check_frame(q, MAX_VARS));
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,any);

	if (strcmp(str->mode, "read") && strcmp(str->mode, "update"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "input,stream");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	return do_read_term(q, str, p1, p1_ctx, make_nil(), q->st.cur_ctx, NULL);
}

static bool parse_read_params(query *q, stream *str, cell *c, pl_ctx c_ctx, cell **vars, pl_ctx *vars_ctx, cell **varnames, pl_ctx *varnames_ctx, cell **sings, pl_ctx *sings_ctx)
{
	parser *p = str->p;

	if (!is_compound(c)) {
		throw_error(q, c, c_ctx, "domain_error", "read_option");
		return false;
	}

	cell *c1 = deref(q, FIRST_ARG(c), c_ctx);
	pl_ctx c1_ctx = q->latest_ctx;

	if (!CMP_STRING_TO_CSTR(q, c, "character_escapes")) {
		if (is_interned(c1))
			p->flags.character_escapes = !CMP_STRING_TO_CSTR(q, c1, "true");
	} else if (!CMP_STRING_TO_CSTR(q, c, "json")) {
		if (is_interned(c1))
			p->flags.json = !CMP_STRING_TO_CSTR(q, c1, "true");
	} else if (!CMP_STRING_TO_CSTR(q, c, "var_prefix")) {
		if (is_interned(c1))
			p->flags.var_prefix = !CMP_STRING_TO_CSTR(q, c1, "true");
	} else if (!CMP_STRING_TO_CSTR(q, c, "double_quotes")) {
		if (is_interned(c1)) {
			if (!CMP_STRING_TO_CSTR(q, c1, "atom")) {
				p->flags.double_quote_codes = p->flags.double_quote_chars = false;
				p->flags.double_quote_atom = true;
			} else if (!CMP_STRING_TO_CSTR(q, c1, "chars")) {
				p->flags.double_quote_atom = p->flags.double_quote_codes = false;
				p->flags.double_quote_chars = true;
			} else if (!CMP_STRING_TO_CSTR(q, c1, "codes")) {
				p->flags.double_quote_atom = p->flags.double_quote_chars = false;
				p->flags.double_quote_codes = true;
			}
		}
	} else if (!CMP_STRING_TO_CSTR(q, c, "variables")) {
		if ((is_iso_list_or_nil_or_var(c1) && valid_list(q, c1, c1_ctx)) || true) {
			if (vars) *vars = c1;
			if (vars_ctx) *vars_ctx = c1_ctx;
		} else {
			throw_error(q, c, c_ctx, "domain_error", "read_option");
			return false;
		}
	} else if (!CMP_STRING_TO_CSTR(q, c, "variable_names")) {
		if ((is_iso_list_or_nil_or_var(c1) && valid_list(q, c1, c1_ctx)) || true) {
			if (varnames) *varnames = c1;
			if (varnames_ctx) *varnames_ctx = c1_ctx;
		} else {
			throw_error(q, c, c_ctx, "domain_error", "read_option");
			return false;
		}
	} else if (!CMP_STRING_TO_CSTR(q, c, "singletons")) {
		if ((is_iso_list_or_nil_or_var(c1) && valid_list(q, c1, c1_ctx)) || true) {
			if (sings) *sings = c1;
			if (sings_ctx) *sings_ctx = c1_ctx;
		} else {
			throw_error(q, c, c_ctx, "domain_error", "read_option");
			return false;
		}
	} else if (!CMP_STRING_TO_CSTR(q, c, "positions") && (get_arity(c) == 2) && str->fp_out) {
		p->pos_start = stream_tell(str);
	} else if (!CMP_STRING_TO_CSTR(q, c, "line_counts") && (get_arity(c) == 2)) {
	} else {
		throw_error(q, c, c_ctx, "domain_error", "read_option");
		return false;
	}

	return true;
}

// A read that came back interrupted drops the term so far, as SWI does,
// and the next starts on a fresh line: srcptr may point into a save_line
// the interrupted read has since overwritten or moved.

static bool read_term_interrupted(query *q, stream *str)
{
	str->p->error = false;
	str->p->do_read_term = false;
	str->p->did_getline = false;
	str->p->srcptr = NULL;
	stream_clearerr(str);
	return throw_read_timeout(q, str);
}

// An output looked up before an earlier one was bound may be that one: read_term(S, T, [variable_names(T)])

static cell *refresh_output(query *q, cell *c, pl_ctx *c_ctx)
{
	if (!is_var(c))
		return c;

	c = deref(q, c, *c_ctx);
	*c_ctx = q->latest_ctx;
	return c;
}

// The positions/2 and line_counts/2 options, once the term or end of file is read: their arguments may be bound

static bool unify_read_positions(query *q, stream *str, cell *p2, pl_ctx p2_ctx)
{
	cell *p22 = p2;
	pl_ctx p22_ctx = p2_ctx;
	PROLOG_LIST_HANDLER(p22);

	while (is_list(p22)) {
		cell *h = PROLOG_LIST_HEAD(p22);
		h = deref(q, h, p22_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (is_var(h))
			return throw_error(q, p2, p2_ctx, "instantiation_error", "read_option");

		if (!CMP_STRING_TO_CSTR(q, h, "positions") && (get_arity(h) == 2)) {
			cell *p = h+1;
			p = deref(q, p, h_ctx);
			pl_ctx p_ctx = q->latest_ctx;
			cell tmp;
			make_int(&tmp, str->p->pos_start);

			if (!unify(q, p, p_ctx, &tmp, q->st.cur_ctx))
				return false;

			p = h+2;
			p = deref(q, p, h_ctx);
			p_ctx = q->latest_ctx;
			make_int(&tmp, stream_tell(str));

			if (!unify(q, p, p_ctx, &tmp, q->st.cur_ctx))
				return false;
		} else if (!CMP_STRING_TO_CSTR(q, h, "line_counts") && (get_arity(h) == 2)) {
			cell *p = h+1;
			p = deref(q, p, h_ctx);
			pl_ctx p_ctx = q->latest_ctx;
			cell tmp;
			make_int(&tmp, str->p->line_num_start);

			if (!unify(q, p, p_ctx, &tmp, q->st.cur_ctx))
				return false;

			p = h+2;
			p = deref(q, p, h_ctx);
			p_ctx = q->latest_ctx;
			make_int(&tmp, str->p->line_num);

			if (!unify(q, p, p_ctx, &tmp, q->st.cur_ctx))
				return false;
		}

		p22 = PROLOG_LIST_TAIL(p22);
		p22 = deref(q, p22, p22_ctx);
		p22_ctx = q->latest_ctx;
	}

	return true;
}

bool do_read_term(query *q, stream *str, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx, char *src)
{
	// Reading again after end_of_file, as get_char/2 and the rest already check.

	if (!src && str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, (int)(str - q->pl->streams));
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	stream_hold_str(q, str);

	if (!str->p) {
		str->p = parser_create(q->st.m);
		CHECKED(str->p);
		str->p->flags = q->st.m->flags;
		str->p->fp = str->is_string ? NULL : str->fp;
		str->p->strm = str->is_string ? str : NULL;
		str->p->is_socket = str->is_socket;
		str->p->sock = str->p->is_socket ? str : NULL;
		if (q->top) str->p->no_fp = q->top->no_fp;
	} else {
		clear_clause(str->p->cl);		// what an earlier read that errored or returned early left, still counted
		parser_reset(str->p);
	}

	// str->p is reused across calls, possibly by a different query on a
	// long-lived stream, so refresh this every call rather than only
	// where the parser is first created.
	str->p->q = q;

	str->p->do_read_term = true;
	str->p->one_shot = true;
	cell *vars = NULL, *varnames = NULL, *sings = NULL;
	pl_ctx vars_ctx = 0, varnames_ctx = 0, sings_ctx = 0;
	cell *p21 = p2;
	pl_ctx p21_ctx = p2_ctx;

	PROLOG_LIST_HANDLER(p21);

	while (is_list(p21)) {
		cell *h = PROLOG_LIST_HEAD(p21);
		h = deref(q, h, p21_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (is_var(h))
			return throw_error(q, p2, p2_ctx, "instantiation_error", "read_option");

		if (!parse_read_params(q, str, h, h_ctx, &vars, &vars_ctx, &varnames, &varnames_ctx, &sings, &sings_ctx))
			return true;

		p21 = PROLOG_LIST_TAIL(p21);
		p21 = deref(q, p21, p21_ctx);
		p21_ctx = q->latest_ctx;
	}

	if (is_var(p21))
		return throw_error(q, p2, p2_ctx, "instantiation_error", "read_option");

	if (!is_nil(p21))
		return throw_error(q, p2, p2_ctx, "type_error", "list");

	// A held-back character is the stream's next, but the parser reads only its own line: it goes back in front of
	// what is left there. read/1 read past it, so after at_end_of_stream/1 on a fresh file abc. came back as bc,
	// and the stale character kept at_end_of_stream/1 from ever seeing the end. With nothing left, the line it
	// begins is read, just below.

	if (!src && stream_has_unget(str) && buffered_left(str)) {
		char buf[MAX_BYTES_PER_CODEPOINT+1];
		size_t n = put_char_utf8(buf, stream_unget_ch(str));
		size_t len = buffered_left(str);
		char *line = TPL_malloc(n+len+1);
		CHECKED(line);
		memcpy(line, buf, n);
		memcpy(line+n, str->p->srcptr, len);
		line[n+len] = '\0';
		TPL_free(str->p->save_line);
		str->p->save_line = str->p->srcptr = line;
		str->p->n_line = n+len+1;
		str->p->line_len = n+len;
		stream_clear_unget(str);
	} else if (!src && stream_has_unget(str) && str->p->srcptr)
		str->p->srcptr = NULL;

	if (!src && !str->p->srcptr && (str->fp_in || stream_has_unget(str))) {
		if (str->p->no_fp || parser_getline(q, str) == -1) {
			if (q->is_task && !stream_eof(str) && stream_error(str)) {
				stream_clearerr(str);
				return do_yield_on_read(q, str);
			}

			if (errno == EINTR)
				return read_term_interrupted(q, str);

			if (errno == ENOMEM)
				return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

			str->p->srcptr = "";
		} else
			str->p->srcptr = str->p->save_line;
	}

	if (str->p->srcptr) {
		errno = 0;	// FIX: reset before parse read so a stale EINTR isn't misread
		char *src = (char*)eat_space(str->p);

		if (errno == EINTR)
			return read_term_interrupted(q, str);

		if (str->p->error)
			return throw_error(q, q->st.instr, q->st.cur_ctx,
				str->p->error_type?str->p->error_type:"syntax_error",
				str->p->error_desc?str->p->error_desc:"read_term");

		str->p->line_num_start = str->p->line_num;
		str->p->srcptr = src;
	}

	for (;;) {
		if (!src && (!str->p->srcptr || !*str->p->srcptr || (*str->p->srcptr == '\n'))) {
			if (str->p->srcptr && (*str->p->srcptr == '\n'))
				str->p->line_num++;

			if (str->fp && (
				str->p->no_fp || (parser_getline(q, str) == -1))) {
				if (q->is_task && !stream_eof(str) && stream_error(str)) {
					stream_clearerr(str);
					return do_yield_on_read(q, str);
				}

				if (errno == EINTR)
					return read_term_interrupted(q, str);

				str->p->srcptr = "";
				str->at_end_of_file = str->eof_action != eof_action_reset;

				if (str->eof_action == eof_action_reset)
					stream_clearerr(str);

				if (vars) {
					vars = refresh_output(q, vars, &vars_ctx);

					if (!unify(q, vars, vars_ctx, make_nil(), q->st.cur_ctx))
						return false;
				}

				if (varnames) {
					varnames = refresh_output(q, varnames, &varnames_ctx);

					if (!unify(q, varnames, varnames_ctx, make_nil(), q->st.cur_ctx))
						return false;
				}

				if (sings) {
					sings = refresh_output(q, sings, &sings_ctx);

					if (!unify(q, sings, sings_ctx, make_nil(), q->st.cur_ctx))
						return false;
				}

				bool ok = unify_read_positions(q, str, p2, p2_ctx);

				if (!ok || q->did_throw)
					return ok;

				cell tmp;
				make_atom(&tmp, g_eof_s);
				p1 = refresh_output(q, p1, &p1_ctx);
				return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
			}

			//if (!*p->save_line || (*p->save_line == '\r') || (*p->save_line == '\n'))
			//	continue;

			str->p->srcptr = str->p->save_line;
		} else if (src)
			str->p->srcptr = src;

		break;
	}

	if (str->p->did_getline)
		q->is_input = true;

	frame *f = GET_CURR_FRAME();
	str->p->read_term_slots = f->actual_slots;
	str->timed_out = false;
	errno = 0;
	tokenize(str->p, false, false);
	str->p->read_term_slots = 0;

	// A later line of the term that timed out or was interrupted is that, not bad syntax.

	if (str->p->error && (str->timed_out || (errno == EINTR)))
		return read_term_interrupted(q, str);

	if (str->p->error || !str->p->end_of_term) {
		const bool had_error = str->p->error;
		const char *error_type = str->p->error_type;
		char *error_desc = str->p->error_desc;
		str->p->error = false;

		if (!str->p->fp || !isatty(fileno(str->p->fp))) {
			void *save_fp = str->p->fp;
			stream *save_strm = str->p->strm;
			str->p->fp = NULL;
			str->p->strm = NULL;

			while (get_token(str->p, false, false)
				&& SB_strlen(str->p->token) && SB_strcmp(str->p->token, ".")) {
			}

			str->p->fp = save_fp;
			str->p->strm = save_strm;
			str->p->did_getline = false;
		}

		// The first error is the one to report, not a syntax error met skipping the rest of the term, though an octet that is
		// no character is a representation error wherever it is met (8.12.1.3 i)
		if (had_error && (!str->p->error || !str->p->error_type || strcmp(str->p->error_type, "representation_error"))) {
			str->p->error_type = error_type;
			str->p->error_desc = error_desc;
		}

		str->p->do_read_term = false;
		return throw_error(q, make_nil(), q->st.cur_ctx,
			str->p->error_type?str->p->error_type:"syntax_error",
			str->p->error_desc?str->p->error_desc:"read_term");
	}

	str->p->do_read_term = false;

	bool ok = unify_read_positions(q, str, p2, p2_ctx);

	if (!ok || q->did_throw)
		return ok;

	if (!str->p->cl->cidx) {
		cell tmp;
		make_atom(&tmp, g_eof_s);
		p1 = refresh_output(q, p1, &p1_ctx);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	process_clause(str->p->m, str->p->cl);

	if (str->p->num_vars) {
		if (create_vars(q, str->p->num_vars) < 0)
			return throw_error(q, p1, p1_ctx, "resource_error", "stack");
	}

	q->tab_idx = 0;

	if (str->p->num_vars)
		collect_vars(q, str->p->cl->cells, q->st.cur_ctx);

	if (vars) {
		vars = refresh_output(q, vars, &vars_ctx);
		unsigned cnt = q->tab_idx;
		unsigned idx = 0;

		if (cnt) {
			CHECKED(init_tmp_heap(q));
			cell *tmp = alloc_tmp(q, (cnt*2)+1);
			CHECKED(tmp);
			unsigned done = 0;

			for (unsigned i = 0; i < q->tab_idx; i++) {
				make_atom(tmp+idx, g_dot_s);
				set_arity(&tmp[idx], 2);
				tmp[idx++].num_cells = ((cnt-done)*2)+1;
				cell v;
				make_ref(&v, q->tabs[i].var_num, q->st.cur_ctx);
				tmp[idx++] = v;
				done++;
			}

			make_atom(tmp+idx++, g_nil_s);
			set_arity(&tmp[0], 2);
			tmp[0].num_cells = idx;

			cell *save = tmp;
			tmp = alloc_heap(q, idx);
			CHECKED(tmp);
			dup_cells(tmp, save, idx);
			tmp->num_cells = idx;
			if (!unify(q, vars, vars_ctx, tmp, q->st.cur_ctx))
				return false;
		} else {
			if (!unify(q, vars, vars_ctx, make_nil(), q->st.cur_ctx))
				return false;
		}
	}

	if (varnames) {
		varnames = refresh_output(q, varnames, &varnames_ctx);
		unsigned cnt = 0;
		CHECKED(init_tmp_heap(q));
		unsigned idx = 0;

		for (unsigned i = 0; i < q->tab_idx; i++) {
			if (q->tabs[i].is_anon)
				continue;

			cnt++;
		}

		if (cnt) {
			cell *tmp = alloc_tmp(q, (cnt*4)+1);
			CHECKED(tmp);
			unsigned done = 0;

			for (unsigned i = 0; i < q->tab_idx; i++) {
				if (q->tabs[i].is_anon)
					continue;

				make_atom(tmp+idx, g_dot_s);
				set_arity(&tmp[idx], 2);
				tmp[idx++].num_cells = ((cnt-done)*4)+1;
				cell v;
				make_instr(&v, g_unify_s, bif_iso_unify_2, 2, 2);
				SET_OP(&v,OP_XFX);
				tmp[idx++] = v;
				make_atom(&v, q->tabs[i].val_off);
				tmp[idx++] = v;
				make_ref(&v, q->tabs[i].var_num, q->st.cur_ctx);
				tmp[idx++] = v;
				done++;
			}

			make_atom(tmp+idx++, g_nil_s);
			set_arity(&tmp[0], 2);
			tmp[0].num_cells = idx;

			cell *save = tmp;
			tmp = alloc_heap(q, idx);
			CHECKED(tmp);
			dup_cells(tmp, save, idx);
			tmp->num_cells = idx;
			if (!unify(q, varnames, varnames_ctx, tmp, q->st.cur_ctx))
				return false;
		} else {
			if (!unify(q, varnames, varnames_ctx, make_nil(), q->st.cur_ctx))
				return false;
		}
	}

	if (sings) {
		sings = refresh_output(q, sings, &sings_ctx);
		unsigned cnt = 0;
		CHECKED(init_tmp_heap(q));
		unsigned idx = 0;

		for (unsigned i = 0; i < q->tab_idx; i++) {
			if (q->tabs[i].cnt != 1)
				continue;

			if (q->tabs[i].is_anon)
				continue;

			cnt++;
		}

		if (cnt) {
			cell *tmp = alloc_tmp(q, (cnt*4)+1);
			CHECKED(tmp);
			unsigned done = 0;

			for (unsigned i = 0; i < q->tab_idx; i++) {
				if (q->tabs[i].cnt != 1)
					continue;

				if (q->tabs[i].is_anon)
					continue;

				make_atom(tmp+idx, g_dot_s);
				set_arity(&tmp[idx], 2);
				tmp[idx++].num_cells = ((cnt-done)*4)+1;
				cell v;
				make_instr(&v, g_unify_s, bif_iso_unify_2, 2, 2);
				SET_OP(&v,OP_XFX);
				tmp[idx++] = v;
				make_atom(&v, q->tabs[i].val_off);
				tmp[idx++] = v;
				make_ref(&v, q->tabs[i].var_num, q->st.cur_ctx);
				tmp[idx++] = v;
				done++;
			}

			make_atom(tmp+idx++, g_nil_s);
			set_arity(&tmp[0], 2);
			tmp[0].num_cells = idx;

			cell *save = tmp;
			tmp = alloc_heap(q, idx);
			CHECKED(tmp);
			dup_cells(tmp, save, idx);
			tmp->num_cells = idx;
			if (!unify(q, sings, sings_ctx, tmp, q->st.cur_ctx))
				return false;
		} else {
			if (!unify(q, sings, sings_ctx, make_nil(), q->st.cur_ctx))
				return false;
		}
	}

	cell *tmp = alloc_heap(q, str->p->cl->cidx-1);
	CHECKED(tmp);
	dup_cells(tmp, str->p->cl->cells, str->p->cl->cidx-1);

	// A term that is only a variable may be bound by now, by the unifications above.

	cell *t = deref(q, tmp, q->st.cur_ctx);
	pl_ctx t_ctx = q->latest_ctx;
	p1 = refresh_output(q, p1, &p1_ctx);
	ok = unify(q, p1, p1_ctx, t, t_ctx);
	clear_clause(str->p->cl);
	return ok;
}

struct retry_ctx_ { query *q; stream *str; };

// Single-byte source for a non-task query reading a socket stream, which
// is now always non-blocking (see bif_net.c) - so a plain tpl_getc() can
// come back EOF/ferror on EAGAIN alone, with more data to come shortly.
// Waits that out instead of taking it for real EOF or an error, and
// instead of the caller ever blocking the OS thread inside fgetc() the
// way a blocking-mode fd would. A task defers to its own existing
// is_task/ferror check after the call, unchanged, so this returns
// immediately without waiting when q->is_task. Passed to xgetc_utf8() as
// its byte source (rather than tpl_getc directly) so a UTF-8 sequence
// split across two reads gets the same treatment on every continuation
// byte, not just the first.
static int retry_getc(void *ctx0)
{
	struct retry_ctx_ *ctx = ctx0;
	stream *str = ctx->str;
	query *q = ctx->q;

	stream_hold_str(q, str);

	for (;;) {
		int ch = tpl_getc(str);

		if ((ch != EOF) || q->is_task || stream_eof(str) || !stream_error(str) || (errno == EINTR))
			return ch;

		if ((errno != EAGAIN) && (errno != EWOULDBLOCK))
			return ch;

		stream_clearerr(str);

		if (!tpl_wait_fd_readable(q, stream_fileno(str), str))
			return EOF;	// errno == EINTR, set by tpl_wait_fd_readable()
	}
}

static bool bif_iso_read_term_2(query *q)
{
	CHECKED(check_frame(q, MAX_VARS));
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,list_or_nil);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	return do_read_term(q, str, p1, p1_ctx, p2, p2_ctx, NULL);
}

static bool bif_iso_read_term_3(query *q)
{
	CHECKED(check_frame(q, MAX_VARS));
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,any);
	GET_NEXT_ARG(p2,list_or_nil);

	if (strcmp(str->mode, "read") && strcmp(str->mode, "update"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "input,stream");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	return do_read_term(q, str, p1, p1_ctx, p2, p2_ctx, NULL);
}

static bool bif_iso_write_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,binary_stream");
	}

	q->numbervars = true;
	const bool ok = print_term_to_stream(q, str, p1, p1_ctx, 1);
	q->numbervars = false;
	return ok;
}

static bool bif_iso_write_2(query *q)
{
	GET_FIRST_ARG(pstr,output_stream_or_alias);
	int n = get_output_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,any);

	if (!strcmp(str->mode, "read"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,stream");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,binary_stream");
	}

	q->numbervars = true;
	const bool ok = print_term_to_stream(q, str, p1, p1_ctx, 1);
	q->numbervars = false;
	return ok;
}

static bool bif_iso_writeq_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,binary_stream");
	}

	q->quoted = 1;
	q->numbervars = true;
	const bool ok = print_term_to_stream(q, str, p1, p1_ctx, 1);
	q->numbervars = false;
	q->quoted = 0;
	return ok;
}

static bool bif_iso_writeq_2(query *q)
{
	GET_FIRST_ARG(pstr,output_stream_or_alias);
	int n = get_output_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,any);

	if (!strcmp(str->mode, "read"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,stream");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,binary_stream");
	}

	q->quoted = 1;
	q->numbervars = true;
	const bool ok = print_term_to_stream(q, str, p1, p1_ctx, 1);
	q->numbervars = false;
	q->quoted = 0;
	return ok;
}

static bool bif_iso_write_canonical_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,binary_stream");
	}

	return print_canonical_to_stream(q, str, p1, p1_ctx, 1);
}

static bool bif_iso_write_canonical_2(query *q)
{
	GET_FIRST_ARG(pstr,output_stream_or_alias);
	int n = get_output_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,any);

	if (!strcmp(str->mode, "read"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,stream");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,binary_stream");
	}

	return print_canonical_to_stream(q, str, p1, p1_ctx, 1);
}

static bool is_true_or_false(query *q, cell *c)
{
	return is_iso_atom(c) && (!CMP_STRING_TO_CSTR(q, c, "true") || !CMP_STRING_TO_CSTR(q, c, "false"));
}

bool parse_write_params(query *q, cell *c, pl_ctx c_ctx, cell **vnames, pl_ctx *vnames_ctx)
{
	if (is_var(c)) {
		throw_error(q, c, c_ctx, "instantiation_error", "write_option");
		return false;
	}

	if (!is_interned(c) || !is_compound(c)) {
		throw_error(q, c, c_ctx, "domain_error", "write_option");
		return false;
	}

	cell *c1 = deref(q, FIRST_ARG(c), c_ctx);
	pl_ctx c1_ctx = q->latest_ctx;

	if (!CMP_STRING_TO_CSTR(q, c, "max_depth")) {
		if (is_var(c1)) {
			throw_error(q, c1, c_ctx, "instantiation_error", "write_option");
			return false;
		}

		// A bigint's depth was its pointer, and a negative one passed; one past unsigned can't be reached: no limit

		if (is_integer(c1) && !is_negative(c1))
			q->max_depth = is_bigint(c1) || (get_smallint(c1) > (pl_int)UINT_MAX) ? 0 : (unsigned)get_smallint(c1);
		else {
			throw_error(q, c, c_ctx, "domain_error", "write_option");
			return false;
		}
	} else if (!CMP_STRING_TO_CSTR(q, c, "fullstop")) {
		if (is_var(c1)) {
			throw_error(q, c1, c_ctx, "instantiation_error", "write_option");
			return false;
		}

		if (!is_true_or_false(q, c1)) {
			throw_error(q, c, c_ctx, "domain_error", "write_option");
			return false;
		}

		q->fullstop = !CMP_STRING_TO_CSTR(q, c1, "true");
	} else if (!CMP_STRING_TO_CSTR(q, c, "portrayed") || !CMP_STRING_TO_CSTR(q, c, "portray")) {	// portray(Bool) is SWI's name
		if (is_var(c1)) {
			throw_error(q, c1, c_ctx, "instantiation_error", "write_option");
			return false;
		}

		if (!is_true_or_false(q, c1)) {
			throw_error(q, c, c_ctx, "domain_error", "write_option");
			return false;
		}

		q->portrayed = !CMP_STRING_TO_CSTR(q, c1, "true");
	} else if (!CMP_STRING_TO_CSTR(q, c, "nl")) {
		if (is_var(c1)) {
			throw_error(q, c1, c_ctx, "instantiation_error", "write_option");
			return false;
		}

		if (!is_true_or_false(q, c1)) {
			throw_error(q, c, c_ctx, "domain_error", "write_option");
			return false;
		}

		q->nl = !CMP_STRING_TO_CSTR(q, c1, "true");
	} else if (!CMP_STRING_TO_CSTR(q, c, "json")) {
		if (is_var(c1)) {
			throw_error(q, c1, c_ctx, "instantiation_error", "write_option");
			return false;
		}

		if (!is_true_or_false(q, c1)) {
			throw_error(q, c, c_ctx, "domain_error", "write_option");
			return false;
		}

		q->json = !CMP_STRING_TO_CSTR(q, c1, "true");
	} else if (!CMP_STRING_TO_CSTR(q, c, "quoted")) {
		if (is_var(c1)) {
			throw_error(q, c1, c_ctx, "instantiation_error", "write_option");
			return false;
		}

		if (!is_true_or_false(q, c1)) {
			throw_error(q, c, c_ctx, "domain_error", "write_option");
			return false;
		}

		q->quoted = !CMP_STRING_TO_CSTR(q, c1, "true");
	} else if (!CMP_STRING_TO_CSTR(q, c, "double_quotes")) {
		if (is_var(c1)) {
			throw_error(q, c1, c_ctx, "instantiation_error", "write_option");
			return false;
		}

		if (!is_true_or_false(q, c1)) {
			throw_error(q, c, c_ctx, "domain_error", "write_option");
			return false;
		}

		q->double_quotes = !CMP_STRING_TO_CSTR(q, c1, "true");
	} else if (!CMP_STRING_TO_CSTR(q, c, "varnames")) {
		if (is_var(c1)) {
			throw_error(q, c1, c_ctx, "instantiation_error", "write_option");
			return false;
		}

		if (!is_true_or_false(q, c1)) {
			throw_error(q, c, c_ctx, "domain_error", "write_option");
			return false;
		}

		q->varnames = !CMP_STRING_TO_CSTR(q, c1, "true");
	} else if (!CMP_STRING_TO_CSTR(q, c, "priority")) {
		if (is_var(c1)) {
			throw_error(q, c1, c_ctx, "instantiation_error", "write_option");
			return false;
		}

		if (!is_smallint(c1) || (get_smallint(c1) < 0) || (get_smallint(c1) > 1200)) {
			throw_error(q, c, c_ctx, "domain_error", "write_option");
			return false;
		}

		q->write_priority = get_smallint(c1);
		q->has_priority = true;
	} else if (!CMP_STRING_TO_CSTR(q, c, "ignore_ops")) {
		if (is_var(c1)) {
			throw_error(q, c1, c_ctx, "instantiation_error", "write_option");
			return false;
		}

		if (!is_true_or_false(q, c1)) {
			throw_error(q, c, c_ctx, "domain_error", "write_option");
			return false;
		}

		q->ignore_ops = !CMP_STRING_TO_CSTR(q, c1, "true");
	} else if (!CMP_STRING_TO_CSTR(q, c, "numbervars")) {
		if (is_var(c1)) {
			throw_error(q, c1, c_ctx, "instantiation_error", "write_option");
			return false;
		}

		if (!is_true_or_false(q, c1)) {
			throw_error(q, c, c_ctx, "domain_error", "write_option");
			return false;
		}

		q->numbervars = !CMP_STRING_TO_CSTR(q, c1, "true");
	} else if (!CMP_STRING_TO_CSTR(q, c, "variable_names")) {
		if (is_var(c1)) {
			throw_error(q, c1, c_ctx, "instantiation_error", "write_option");
			return false;
		}

		if (!is_iso_list_or_nil(c1)) {
			throw_error(q, c, c_ctx, "domain_error", "write_option");
			return false;
		}

		bool is_partial = false;

		if (!check_list(q, c1, c1_ctx, &is_partial, NULL)) {
			// Must return after throw: falling through re-throws from the
			// element loop (issue #1090 — double error / write-after-error).
			if (is_partial)
				throw_error(q, c1, c1_ctx, "instantiation_error", "write_option");
			else
				throw_error(q, c, c_ctx, "domain_error", "write_option");

			return false;
		}

		cell *c1_orig = c1;
		pl_ctx c1_orig_ctx = c1_ctx;
		bool any1 = false, any2 = false;
		PROLOG_LIST_HANDLER(c1);

		while (is_list(c1)) {
			cell *h = PROLOG_LIST_HEAD(c1);
			pl_ctx h_ctx = c1_ctx;
			h = deref(q, h, h_ctx);
			h_ctx = q->latest_ctx;

			if (is_var(h)) {
				throw_error(q, h, h_ctx, "instantiation_error", "write_option");
				return false;
			}

			if (!is_compound(h)) {
				throw_error(q, c, c_ctx, "domain_error", "write_option");
				return false;
			}

			if (CMP_STRING_TO_CSTR(q, h, "=")) {
				throw_error(q, c, c_ctx, "domain_error", "write_option");
				return false;
			}

			if (is_interned(h)) {
				cell *h1 = deref(q, h+1, h_ctx);

				if (is_var(h1)) {
					throw_error(q, c, c_ctx, "instantiation_error", "write_option");
					return false;
				} else if (!is_atom(h1)) {
					throw_error(q, c, c_ctx, "domain_error", "write_option");
					return false;
				}
			}

			c1 = PROLOG_LIST_TAIL(c1);
			c1 = deref(q, c1, c1_ctx);
			c1_ctx = q->latest_ctx;
		}

		if (vnames) *vnames = c1_orig;
		if (vnames_ctx) *vnames_ctx = c1_orig_ctx;
	} else {
		throw_error(q, c, c_ctx, "domain_error", "write_option");
		return false;
	}

	return true;
}

// A query to run '$portray_hook'(T). A subquery has frames of its own, where a context of ours means nothing, so the goal
// goes over as a copy: bindings resolved, a cycle back to T or to the outer term being printed cut off at ... as writeq
// cuts it, and each variable written as here.

static query *portray_subquery(query *q, cell *c, pl_ctx c_ctx, cell *outer, pl_ctx outer_ctx)
{
	pl_idx num_cells = 1 + c->num_cells;
	cell *staged = TPL_malloc(sizeof(cell) * num_cells);
	if (!staged) return NULL;
	make_instr(staged, new_atom(q->pl, "$portray_hook"), NULL, 1, num_cells-1);
	copy_cells_by_ref(staged+1, c, c_ctx, c->num_cells);
	bool save_cycle_error = q->cycle_error;
	cell *save_root = q->clone_root;
	pl_ctx save_root_ctx = q->clone_root_ctx;
	q->clone_root = is_compound(c) ? c : NULL;		// a reference back to the whole term is a cycle too, as for writeq
	q->clone_root_ctx = c_ctx;
	q->clone_outer = outer && is_compound(outer) ? outer : NULL;
	q->clone_outer_ctx = outer_ctx;
	cell *goal = init_tmp_heap(q) ? clone_term_to_tmp(q, staged, q->st.cur_ctx) : NULL;
	q->clone_outer = NULL;
	q->clone_root = save_root;
	q->clone_root_ctx = save_root_ctx;
	q->cycle_error = save_cycle_error;
	TPL_free(staged);
	if (!goal) return NULL;

	num_cells = goal->num_cells;
	pl_idx *names = TPL_malloc(sizeof(pl_idx) * num_cells);
	if (!names) return NULL;

	for (pl_idx i = 0; i < num_cells; i++) {
		cell *v = goal + i;

		if (!is_var(v))
			continue;

		cell *d = deref(q, v, is_ref(v) ? v->val_ctx : q->st.cur_ctx);
		pl_ctx d_ctx = q->latest_ctx;

		if (!is_var(d)) {						// bound, so where the copy stopped at a cycle
			make_atom(v, new_atom(q->pl, "..."));
			continue;
		}

		names[i] = !d_ctx && (d->var_num < q->num_copy_names) ? q->copy_names[d->var_num]
			: get_actual_slot_num(q, GET_FRAME(d_ctx), d->var_num);
	}

	unsigned num_vars = rebase_term(q, goal, 0, false);
	pl_idx *copy_names = num_vars ? TPL_malloc(sizeof(pl_idx) * num_vars) : NULL;

	if (num_vars && !copy_names) {
		TPL_free(names);
		return NULL;
	}

	for (pl_idx i = 0; i < num_cells; i++) {
		if (is_var(goal+i))
			copy_names[goal[i].var_num] = names[i];
	}

	TPL_free(names);
	query *q2 = query_create_subquery_rebased(q, goal, num_vars);

	if (!q2) {
		TPL_free(copy_names);
		return NULL;
	}

	q2->copy_names = copy_names;
	q2->num_copy_names = num_vars;
	return q2;
}

static bool bif_iso_write_term_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,list_or_nil);
	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,binary_stream");
	}

	q->flags = q->st.m->flags;
	q->numbervars = false;
	cell *p2_orig = p2, *vnames = NULL;
	pl_ctx p2_orig_ctx = p2_ctx, vnames_ctx = 0;
	PROLOG_LIST_HANDLER(p2);

	while (is_iso_list(p2)) {
		cell *h = PROLOG_LIST_HEAD(p2);
		h = deref(q, h, p2_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (!parse_write_params(q, h, h_ctx, &vnames, &vnames_ctx)) {
			clear_write_options(q);
			return true;
		}

		p2 = PROLOG_LIST_TAIL(p2);
		p2 = deref(q, p2, p2_ctx);
		p2_ctx = q->latest_ctx;
	}

	if (is_var(p2)) {
		clear_write_options(q);
		return throw_error(q, p2_orig, p2_orig_ctx, "instantiation_error", "write_option");
	}

	if (!is_nil(p2)) {
		clear_write_options(q);
		return throw_error(q, p2_orig, p2_orig_ctx, "type_error", "list");
	}

	q->variable_names = vnames;
	q->variable_names_ctx = vnames_ctx;

	const bool ok = print_term_to_stream(q, str, p1, p1_ctx, 1);

	clear_write_options(q);
	return ok;
}

static bool bif_iso_write_term_3(query *q)
{
	GET_FIRST_ARG(pstr,output_stream_or_alias);
	int n = get_output_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,any);
	GET_NEXT_ARG(p2,list_or_nil);

	if (!strcmp(str->mode, "read"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,stream");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,binary_stream");
	}

	q->flags = q->st.m->flags;
	q->numbervars = false;
	cell *p2_orig = p2, *vnames = NULL;
	pl_ctx p2_orig_ctx = p2_ctx, vnames_ctx;
	PROLOG_LIST_HANDLER(p2);

	while (is_iso_list(p2)) {
		cell *h = PROLOG_LIST_HEAD(p2);
		h = deref(q, h, p2_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (!parse_write_params(q, h, h_ctx, &vnames, &vnames_ctx)) {
			clear_write_options(q);
			return true;
		}

		p2 = PROLOG_LIST_TAIL(p2);
		p2 = deref(q, p2, p2_ctx);
		p2_ctx = q->latest_ctx;
	}

	if (is_var(p2)) {
		clear_write_options(q);
		return throw_error(q, p2_orig, p2_orig_ctx, "instantiation_error", "write_option");
	}

	if (!is_nil(p2)) {
		clear_write_options(q);
		return throw_error(q, p2_orig, p2_orig_ctx, "type_error", "list");
	}

	q->latest_ctx = p1_ctx;
	q->variable_names = vnames;
	q->variable_names_ctx = vnames_ctx;

	const bool ok = print_term_to_stream(q, str, p1, p1_ctx, 1);

	clear_write_options(q);
	return ok;
}

static bool bif_iso_put_char_1(query *q)
{
	GET_FIRST_ARG(p1,character);
	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];
	size_t len = len_char_utf8(C_STR(q, p1));

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,binary_stream");
	}

	if (len != C_STRLEN(q, p1))
		return throw_error(q, p1, p1_ctx, "type_error", "character");

	const char *src = C_STR(q, p1);
	int ch = get_char_utf8(&src);
	char tmpbuf[MAX_BYTES_PER_CODEPOINT+1];
	size_t n_bytes = put_char_utf8(tmpbuf, ch);		// not strlen(): '\x0\' is a character too
	return write_or_throw(q, str, tmpbuf, n_bytes, false);
}

static bool bif_iso_put_char_2(query *q)
{
	GET_FIRST_ARG(pstr,output_stream_or_alias);
	int n = get_output_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,character);
	size_t len = len_char_utf8(C_STR(q, p1));

	if (!strcmp(str->mode, "read"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,stream");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,binary_stream");
	}

	if (len != C_STRLEN(q, p1))
		return throw_error(q, p1, p1_ctx, "type_error", "character");

	const char *src = C_STR(q, p1);
	int ch = get_char_utf8(&src);
	char tmpbuf[MAX_BYTES_PER_CODEPOINT+1];
	size_t n_bytes = put_char_utf8(tmpbuf, ch);		// not strlen(): '\x0\' is a character too
	return write_or_throw(q, str, tmpbuf, n_bytes, false);
}

static bool bif_iso_put_code_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "representation_error", "character_code");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,binary_stream");
	}

	// Past Unicode nothing was written, and by strlen() a NUL wasn't either

	GET_INT(ch, p1, 0, MAX_CODEPOINT, "representation_error", "character_code", "representation_error", "character_code");
	char tmpbuf[MAX_BYTES_PER_CODEPOINT+1];
	size_t len = put_char_utf8(tmpbuf, ch);
	return write_or_throw(q, str, tmpbuf, len, false);
}

static bool bif_iso_put_code_2(query *q)
{
	GET_FIRST_ARG(pstr,output_stream_or_alias);
	int n = get_output_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,integer);

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "representation_error", "character_code");

	if (!strcmp(str->mode, "read"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,stream");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,binary_stream");
	}

	// Past Unicode nothing was written, and by strlen() a NUL wasn't either

	GET_INT(ch, p1, 0, MAX_CODEPOINT, "representation_error", "character_code", "representation_error", "character_code");
	char tmpbuf[MAX_BYTES_PER_CODEPOINT+1];
	size_t len = put_char_utf8(tmpbuf, ch);
	return write_or_throw(q, str, tmpbuf, len, false);
}

static bool bif_iso_put_byte_1(query *q)
{
	GET_FIRST_ARG(p1,byte);
	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];

	if (!str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "output,text_stream");
	}

	const char byte = (char)get_smallint(p1);
	return write_or_throw(q, str, &byte, 1, false);
}

static bool bif_iso_put_byte_2(query *q)
{
	GET_FIRST_ARG(pstr,output_stream_or_alias);
	int n = get_output_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,byte);

	if (!strcmp(str->mode, "read"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,stream");

	if (!str->binary)
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,text_stream");

	const char byte = (char)get_smallint(p1);
	return write_or_throw(q, str, &byte, 1, false);
}

// ISO 13211-1 8.12.1.3 i (and 8.12.2.3 i): "the entity input from the
// stream is not a character". The culprit is what was read rather than
// any argument, so the error context is just the offending goal...

#define CHECK_UTF8_INPUT(q, str, ch)								\
	if ((ch) == UTF8_INVALID) {										\
		(str)->did_getc = false;									\
		(str)->invalid_pending = false;								\
		stream_clearerr(str);										\
		return throw_error((q), (q)->st.instr, (q)->st.cur_ctx,		\
			"representation_error", "character");					\
	}

// A peek must not consume what it reports on, but by the time the
// sequence is known to be ill-formed its octets have been taken from
// the underlying stream, and there is nowhere to put them back: the
// held-back slot holds one decoded codepoint, and UTF8_INVALID is not one. Nor would a
// single slot do, since an ill-formed sequence may be several octets.
//
// So the stream remembers instead that the character behind it is not a
// character. A later peek throws again without reading anything, and
// the get that finally takes it clears the flag - which is what
// consuming "an entity that is not a character" amounts to. Repeated
// peeks are then idempotent, as peeks should be.

#define CHECK_UTF8_PEEK(q, str, ch)									\
	if ((ch) == UTF8_INVALID) {										\
		(str)->did_getc = false;									\
		(str)->invalid_pending = true;								\
		stream_clearerr(str);										\
		return throw_error((q), (q)->st.instr, (q)->st.cur_ctx,		\
			"representation_error", "character");					\
	}

// Peeking again at a sequence already known to be ill-formed...

#define PEEK_UTF8_PENDING(q, str)									\
	if ((str)->invalid_pending) {									\
		return throw_error((q), (q)->st.instr, (q)->st.cur_ctx,		\
			"representation_error", "character");					\
	}

// ...and reading it, which consumes it.

#define GET_UTF8_PENDING(q, str)									\
	if ((str)->invalid_pending) {									\
		(str)->invalid_pending = false;								\
		return throw_error((q), (q)->st.instr, (q)->st.cur_ctx,		\
			"representation_error", "character");					\
	}

// A character may also come from the line the parser has already read
// off the stream, and those bytes are the stream's bytes: an
// ill-formed sequence among them is no more a character there than it
// is when read directly (issue #1099). The liberal in-memory decoder
// cannot say so - it gives such a byte its own code, as in Latin-1 -
// so the buffer is decoded strictly here too.
//
// Unlike the stream, the buffer can hold an ill-formed sequence back:
// a peek simply does not advance srcptr, so repeated peeks throw
// again on their own and there is no invalid_pending to remember. A
// well-formed character is moved out into the held-back slot, as
// at_end_of_stream/1 does: copied, it was read twice, once from each.

#define TAKE_BUFFERED_CHAR(q, str)									\
	if (!stream_has_unget(str) && buffered_left(str)) {				\
		int _ch = !*(str)->p->srcptr ? ((str)->p->srcptr++, 0)			\
			: get_char_utf8_strict((const char**)&(str)->p->srcptr);	\
		CHECK_UTF8_INPUT((q), (str), _ch);							\
		stream_unget((str), _ch);										\
	}

#define PEEK_BUFFERED_CHAR(q, str)									\
	if (!stream_has_unget(str) && buffered_left(str)) {				\
		int _ch = !*(str)->p->srcptr ? 0								\
			: peek_char_utf8_strict((const char*)(str)->p->srcptr);	\
		if (_ch == UTF8_INVALID)									\
			return throw_error((q), (q)->st.instr, (q)->st.cur_ctx,	\
				"representation_error", "character");				\
		if (!*(str)->p->srcptr)										\
			(str)->p->srcptr++;										\
		else														\
			get_char_utf8_strict((const char**)&(str)->p->srcptr);	\
		stream_unget((str), _ch);										\
	}

static bool bif_iso_get_char_1(query *q)
{
	GET_FIRST_ARG(p1,in_character_or_var);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	if (str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	GET_UTF8_PENDING(q, str);
	TAKE_BUFFERED_CHAR(q, str);

	if (stream_is_tty(str, str->fp_in) && !str->did_getc && !stream_has_unget(str)) {
		fprintf(str->fp_out, "%s", PROMPT);

		if (fflush(str->fp_out))
			return throw_error(q, q->st.instr, q->st.cur_ctx, "system_error", strerror(errno));
	}

	struct retry_ctx_ ctx = { q, str };
	int ch = stream_has_unget(str) ? stream_unget_ch(str) : xgetc_utf8(retry_getc, &ctx);

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	if (q->is_task && !stream_eof(str) && stream_error(str)) {
		stream_clearerr(str);
		return do_yield_on_read(q, str);
	}

	CHECK_UTF8_INPUT(q, str, ch);

	str->did_getc = true;

	if (FEOF(str)) {
		str->did_getc = false;
		str->at_end_of_file = str->eof_action != eof_action_reset;

		if (str->eof_action == eof_action_reset)
			stream_clearerr(str);

		cell tmp;
		make_atom(&tmp, g_eof_s);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	stream_clear_unget(str);

	if (ch == '\n') {
		str->did_getc = false;

		if (str->p)
			str->p->line_num++;
	}

	char tmpbuf[MAX_BYTES_PER_CODEPOINT+1];
	n = put_char_utf8(tmpbuf, ch);
	cell tmp;
	make_smalln(&tmp, tmpbuf, n);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_iso_get_char_2(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,in_character_or_var);

	if (strcmp(str->mode, "read") && strcmp(str->mode, "update"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "input,stream");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	if (str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	GET_UTF8_PENDING(q, str);
	TAKE_BUFFERED_CHAR(q, str);

	if (stream_is_tty(str, str->fp) && !str->did_getc && !stream_has_unget(str)) {
		fprintf(str->fp_out, "%s", PROMPT);

		if (fflush(str->fp_out))
			return throw_error(q, q->st.instr, q->st.cur_ctx, "system_error", strerror(errno));
	}

	struct retry_ctx_ ctx = { q, str };
	int ch = stream_has_unget(str) ? stream_unget_ch(str) : xgetc_utf8(retry_getc, &ctx);

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	if (q->is_task && !stream_eof(str) && stream_error(str)) {
		stream_clearerr(str);
		return do_yield_on_read(q, str);
	}

	CHECK_UTF8_INPUT(q, str, ch);

	str->did_getc = true;

	if (FEOF(str)) {
		str->did_getc = false;
		str->at_end_of_file = str->eof_action != eof_action_reset;

		if (str->eof_action == eof_action_reset)
			stream_clearerr(str);

		cell tmp;
		make_atom(&tmp, g_eof_s);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	stream_clear_unget(str);

	if (ch == '\n') {
		str->did_getc = false;

		if (str->p)
			str->p->line_num++;
	}

	char tmpbuf[MAX_BYTES_PER_CODEPOINT+1];
	n = put_char_utf8(tmpbuf, ch);
	cell tmp;
	make_smalln(&tmp, tmpbuf, n);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_iso_get_code_1(query *q)
{
	GET_FIRST_ARG(p1,integer_or_var);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	if (is_integer(p1) && (get_smallint(p1) < -1))
		return throw_error(q, p1, p1_ctx, "representation_error", "in_character_code");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	if (str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	GET_UTF8_PENDING(q, str);
	TAKE_BUFFERED_CHAR(q, str);

	if (stream_is_tty(str, str->fp) && !str->did_getc && !stream_has_unget(str)) {
		fprintf(str->fp_out, "%s", PROMPT);
		fflush(str->fp_out);
	}

	struct retry_ctx_ ctx = { q, str };
	int ch = stream_has_unget(str) ? stream_unget_ch(str) : xgetc_utf8(retry_getc, &ctx);

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	if (q->is_task && !stream_eof(str) && stream_error(str)) {
		stream_clearerr(str);
		return do_yield_on_read(q, str);
	}

	CHECK_UTF8_INPUT(q, str, ch);

	str->did_getc = true;

	if (FEOF(str)) {
		str->did_getc = false;
		str->at_end_of_file = str->eof_action != eof_action_reset;

		if (str->eof_action == eof_action_reset)
			stream_clearerr(str);

		cell tmp;
		make_int(&tmp, -1);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	stream_clear_unget(str);

	if (ch == '\n') {
		str->did_getc = false;

		if (str->p)
			str->p->line_num++;
	} else if (ch == EOF)
		str->did_getc = false;

	cell tmp;
	make_int(&tmp, ch);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_iso_get_code_2(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,integer_or_var);

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	if (is_integer(p1) && (get_smallint(p1) < -1))
		return throw_error(q, p1, p1_ctx, "representation_error", "in_character_code");

	if (strcmp(str->mode, "read") && strcmp(str->mode, "update"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "input,stream");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	if (str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	GET_UTF8_PENDING(q, str);
	TAKE_BUFFERED_CHAR(q, str);

	if (stream_is_tty(str, str->fp) && !str->did_getc && !stream_has_unget(str)) {
		fprintf(str->fp_out, "%s", PROMPT);
		fflush(str->fp_out);
	}

	struct retry_ctx_ ctx = { q, str };
	int ch = stream_has_unget(str) ? stream_unget_ch(str) : xgetc_utf8(retry_getc, &ctx);

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	if (q->is_task && !stream_eof(str) && stream_error(str)) {
		stream_clearerr(str);
		return do_yield_on_read(q, str);
	}

	CHECK_UTF8_INPUT(q, str, ch);

	str->did_getc = true;

	if (FEOF(str)) {
		str->did_getc = false;
		str->at_end_of_file = str->eof_action != eof_action_reset;

		if (str->eof_action == eof_action_reset)
			stream_clearerr(str);

		cell tmp;
		make_int(&tmp, -1);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	stream_clear_unget(str);

	if (ch == '\n') {
		str->did_getc = false;

		if (str->p)
			str->p->line_num++;
	}

	cell tmp;
	make_int(&tmp, ch);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_iso_get_byte_1(query *q)
{
	GET_FIRST_ARG(p1,in_byte_or_var);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];

	if (!str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,text_stream");
	}

	if (str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	if (!stream_has_unget(str) && str->p) {
		if (buffered_left(str)) {
			int ch = (unsigned char)*str->p->srcptr++;
			stream_unget(str, ch);
		}
	}

	if (stream_is_tty(str, str->fp) && !str->did_getc && !stream_has_unget(str)) {
		fprintf(str->fp_out, "%s", PROMPT);
		fflush(str->fp_out);
	}

	struct retry_ctx_ ctx = { q, str };
	int ch = stream_has_unget(str) ? stream_unget_ch(str) : retry_getc(&ctx);

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	if (q->is_task && !stream_eof(str) && stream_error(str)) {
		stream_clearerr(str);
		return do_yield_on_read(q, str);
	}

	str->did_getc = true;

	if (FEOF(str)) {
		str->did_getc = false;
		str->at_end_of_file = str->eof_action != eof_action_reset;

		if (str->eof_action == eof_action_reset)
			stream_clearerr(str);

		cell tmp;
		make_int(&tmp, -1);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	stream_clear_unget(str);

	cell tmp;
	make_int(&tmp, ch);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_iso_get_byte_2(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,in_byte_or_var);

	if (strcmp(str->mode, "read") && strcmp(str->mode, "update"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "input,stream");

	if (!str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,text_stream");
	}

	if (str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	if (!stream_has_unget(str) && str->p) {
		if (buffered_left(str)) {
			int ch = (unsigned char)*str->p->srcptr++;	// it was left in the buffer too, and read again
			stream_unget(str, ch);
		}
	}

	if (stream_is_tty(str, str->fp) && !str->did_getc && !stream_has_unget(str)) {
		fprintf(str->fp_out, "%s", PROMPT);
		fflush(str->fp_out);
	}

	struct retry_ctx_ ctx = { q, str };
	int ch = stream_has_unget(str) ? stream_unget_ch(str) : retry_getc(&ctx);

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	if (q->is_task && !stream_eof(str) && stream_error(str)) {
		stream_clearerr(str);
		return do_yield_on_read(q, str);
	}

	str->did_getc = true;

	if (FEOF(str)) {
		str->did_getc = false;
		str->at_end_of_file = str->eof_action != eof_action_reset;

		if (str->eof_action == eof_action_reset)
			stream_clearerr(str);

		cell tmp;
		make_int(&tmp, -1);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	stream_clear_unget(str);
	cell tmp;
	make_int(&tmp, ch);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

// The argument is a character, not its code - the type check is
// in_character - so the code point comes out of the atom the way
// put_char/2 takes it. get_smallint() read the val_int arm of the
// cell's union instead, which for an atom is its offset in the symbol
// table: unget_char(S, a) pushed back U+6101, wherever 'a' happened to
// sit.
//
// One character can be held back at a time, the held-back slot being a
// single code point, so ungetting twice without an intervening read
// keeps only the second.

static bool do_unget_char(query *q, stream *str, cell *p1, pl_ctx p1_ctx)
{
	// in_character admits end_of_file, and a get_char/2 that reported
	// it consumed nothing, so putting it back restores nothing: the
	// stream is left exactly as it is, rather than having a genuine
	// end-of-file state cleared under it.

	if (!CMP_STRING_TO_CSTR(q, p1, "end_of_file"))
		return true;

	const char *src = C_STR(q, p1);

	if (!*src)				// '' passes the type check but is no character
		return throw_error(q, p1, p1_ctx, "type_error", "in_character");

	str->did_getc = false;
	str->at_end_of_file = false;
	stream_unget(str, get_char_utf8(&src));
	return true;
}

static bool bif_unget_char_1(query *q)
{
	GET_FIRST_ARG(p1,in_character);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	if (str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	return do_unget_char(q, str, p1, p1_ctx);
}

static bool bif_unget_char_2(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,in_character);

	if (strcmp(str->mode, "read") && strcmp(str->mode, "update"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "input,stream");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	// Nothing is read here, so there is no character to fetch ahead
	// into the held-back slot first: the block that did consumed one out of
	// the parser's line buffer and then had it overwritten below,
	// losing it.

	return do_unget_char(q, str, p1, p1_ctx);
}

static bool bif_unget_code_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];

	GET_INT(ch, p1, -1, MAX_CODEPOINT, "representation_error", "in_character_code", "representation_error", "in_character_code");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	if (ch == -1)		// the end restores nothing, as with unget_char/1's end_of_file
		return true;

	str->did_getc = false;
	str->at_end_of_file = false;
	stream_unget(str, ch);
	return true;
}

static bool bif_unget_code_2(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,integer);

	GET_INT(ch, p1, -1, MAX_CODEPOINT, "representation_error", "in_character_code", "representation_error", "in_character_code");

	if (strcmp(str->mode, "read") && strcmp(str->mode, "update"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "input,stream");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	if (ch == -1)		// the end restores nothing, as with unget_char/1's end_of_file
		return true;

	str->did_getc = false;
	str->at_end_of_file = false;
	stream_unget(str, ch);
	return true;
}

static bool bif_unget_byte_1(query *q)
{
	GET_FIRST_ARG(p1,in_byte);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];

	if (!str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,text_stream");
	}

	if (get_smallint(p1) == -1)		// the end restores nothing, as with unget_char/1's end_of_file
		return true;

	str->did_getc = false;
	str->at_end_of_file = false;
	stream_unget(str, get_smallint(p1));
	return true;
}

static bool bif_unget_byte_2(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,in_byte);

	if (strcmp(str->mode, "read") && strcmp(str->mode, "update"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "input,stream");

	if (!str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,text_stream");
	}

	if (get_smallint(p1) == -1)		// the end restores nothing, as with unget_char/1's end_of_file
		return true;

	str->did_getc = false;
	str->at_end_of_file = false;
	stream_unget(str, get_smallint(p1));
	return true;
}

static bool bif_iso_peek_char_1(query *q)
{
	GET_FIRST_ARG(p1,in_character_or_var);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	if (str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	PEEK_UTF8_PENDING(q, str);
	PEEK_BUFFERED_CHAR(q, str);

	struct retry_ctx_ ctx = { q, str };
	int ch = stream_has_unget(str) ? stream_unget_ch(str) : xgetc_utf8(retry_getc, &ctx);

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	if (q->is_task && !stream_eof(str) && stream_error(str)) {
		stream_clearerr(str);
		return do_yield_on_read(q, str);
	}

	CHECK_UTF8_PEEK(q, str, ch);

	if (FEOF(str)) {
		str->did_getc = false;
		stream_clearerr(str);
		cell tmp;
		make_atom(&tmp, g_eof_s);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	stream_unget(str, ch);
	char tmpbuf[MAX_BYTES_PER_CODEPOINT+1];
	n = put_char_utf8(tmpbuf, ch);
	cell tmp;
	make_smalln(&tmp, tmpbuf, n);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_iso_peek_char_2(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,in_character_or_var);

	if (strcmp(str->mode, "read") && strcmp(str->mode, "update"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "input,stream");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	if (str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	PEEK_UTF8_PENDING(q, str);
	PEEK_BUFFERED_CHAR(q, str);

	struct retry_ctx_ ctx = { q, str };
	int ch = stream_has_unget(str) ? stream_unget_ch(str) : xgetc_utf8(retry_getc, &ctx);

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	if (q->is_task && !stream_eof(str) && stream_error(str)) {
		stream_clearerr(str);
		return do_yield_on_read(q, str);
	}

	CHECK_UTF8_PEEK(q, str, ch);

	if (FEOF(str)) {
		str->did_getc = false;
		stream_clearerr(str);
		cell tmp;
		make_atom(&tmp, g_eof_s);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	stream_unget(str, ch);
	char tmpbuf[MAX_BYTES_PER_CODEPOINT+1];
	n = put_char_utf8(tmpbuf, ch);
	cell tmp;
	make_smalln(&tmp, tmpbuf, n);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_iso_peek_code_1(query *q)
{
	GET_FIRST_ARG(p1,integer_or_var);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	if (is_integer(p1) && (get_smallint(p1) < -1))
		return throw_error(q, p1, p1_ctx, "representation_error", "in_character_code");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	if (str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	PEEK_UTF8_PENDING(q, str);
	PEEK_BUFFERED_CHAR(q, str);

	struct retry_ctx_ ctx = { q, str };
	int ch = stream_has_unget(str) ? stream_unget_ch(str) : xgetc_utf8(retry_getc, &ctx);

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	if (q->is_task && !stream_eof(str) && stream_error(str)) {
		stream_clearerr(str);
		return do_yield_on_read(q, str);
	}

	CHECK_UTF8_PEEK(q, str, ch);

	if (FEOF(str)) {
		str->did_getc = false;
		stream_clearerr(str);
		cell tmp;
		make_int(&tmp, -1);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	stream_unget(str, ch);
	cell tmp;
	make_int(&tmp, ch);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_iso_peek_code_2(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,integer_or_var);

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	if (is_integer(p1) && (get_smallint(p1) < -1))
		return throw_error(q, p1, p1_ctx, "representation_error", "in_character_code");

	if (strcmp(str->mode, "read") && strcmp(str->mode, "update"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "input,stream");

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	if (str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	PEEK_UTF8_PENDING(q, str);
	PEEK_BUFFERED_CHAR(q, str);

	struct retry_ctx_ ctx = { q, str };
	int ch = stream_has_unget(str) ? stream_unget_ch(str) : xgetc_utf8(retry_getc, &ctx);

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	if (q->is_task && !stream_eof(str) && stream_error(str)) {
		stream_clearerr(str);
		return do_yield_on_read(q, str);
	}

	CHECK_UTF8_PEEK(q, str, ch);

	if (FEOF(str)) {
		str->did_getc = false;
		stream_clearerr(str);
		cell tmp;
		make_int(&tmp, -1);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	stream_unget(str, ch);
	cell tmp;
	make_int(&tmp, ch);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_iso_peek_byte_1(query *q)
{
	GET_FIRST_ARG(p1,in_byte_or_var);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];

	if (!str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,text_stream");
	}

	if (str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	if (!stream_has_unget(str) && str->p) {
		if (buffered_left(str)) {
			int ch = (unsigned char)*str->p->srcptr++;	// a byte, moved out: copied, it was read twice
			stream_unget(str, ch);
		}
	}

	struct retry_ctx_ ctx = { q, str };
	int ch = stream_has_unget(str) ? stream_unget_ch(str) : retry_getc(&ctx);

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	if (q->is_task && !stream_eof(str) && stream_error(str)) {
		stream_clearerr(str);
		return do_yield_on_read(q, str);
	}

	if (FEOF(str)) {
		stream_clearerr(str);
		cell tmp;
		make_int(&tmp, -1);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	stream_unget(str, ch);
	cell tmp;
	make_int(&tmp, ch);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_iso_peek_byte_2(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,in_byte_or_var);

	if (strcmp(str->mode, "read") && strcmp(str->mode, "update"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "input,stream");

	if (!str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,text_stream");
	}

	if (str->at_end_of_file && (str->eof_action == eof_action_error)) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,past_end_of_stream");
	}

	if (!stream_has_unget(str) && str->p) {
		if (buffered_left(str)) {
			int ch = (unsigned char)*str->p->srcptr++;	// a byte, moved out: copied, it was read twice
			stream_unget(str, ch);
		}
	}

	struct retry_ctx_ ctx = { q, str };
	int ch = stream_has_unget(str) ? stream_unget_ch(str) : retry_getc(&ctx);

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	if (q->is_task && !stream_eof(str) && stream_error(str)) {
		stream_clearerr(str);
		return do_yield_on_read(q, str);
	}

	if (FEOF(str)) {
		stream_clearerr(str);
		cell tmp;
		make_int(&tmp, -1);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	stream_unget(str, ch);
	cell tmp;
	make_int(&tmp, ch);
	return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_iso_current_input_1(query *q)
{
	GET_FIRST_ARG(pstr,any);

	if (is_var(pstr)) {
		cell tmp;
		make_int(&tmp, q->pl->current_input);
		tmp.flags |= FLAG_INT_STREAM;
		return unify(q, pstr, pstr_ctx, &tmp, q->st.cur_ctx);
	}

	if (!is_stream(pstr))
		return throw_error(q, pstr, q->st.cur_ctx, "domain_error", "stream");

	int n = get_stream(q, pstr);
	return n == (int)q->pl->current_input ? true : false;
}

static bool bif_iso_current_output_1(query *q)
{
	GET_FIRST_ARG(pstr,any);

	if (is_var(pstr)) {
		cell tmp;
		make_int(&tmp, q->pl->current_output);
		tmp.flags |= FLAG_INT_STREAM;
		return unify(q, pstr, pstr_ctx, &tmp, q->st.cur_ctx);
	}

	if (!is_stream(pstr))
		return throw_error(q, pstr, q->st.cur_ctx, "domain_error", "stream");

	int n = get_stream(q, pstr);
	return n == (int)q->pl->current_output ? true : false;
}

static bool bif_iso_current_error_1(query *q)
{
	GET_FIRST_ARG(pstr,any);

	if (is_var(pstr)) {
		cell tmp;
		make_int(&tmp, q->pl->current_error);
		tmp.flags |= FLAG_INT_STREAM;
		return unify(q, pstr, pstr_ctx, &tmp, q->st.cur_ctx);
	}

	if (!is_stream(pstr))
		return throw_error(q, pstr, q->st.cur_ctx, "domain_error", "stream");

	int n = get_stream(q, pstr);
	return n == (int)q->pl->current_error ? true : false;
}

static bool bif_iso_set_input_1(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];

	if (strcmp(str->mode, "read") && strcmp(str->mode, "update"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "input,stream");

	q->pl->current_input = n;
	return true;
}

static bool bif_iso_set_output_1(query *q)
{
	GET_FIRST_ARG(pstr,output_stream_or_alias);
	int n = get_output_stream(q, pstr);
	stream *str = &q->pl->streams[n];

	if (!strcmp(str->mode, "read"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,stream");

	q->pl->current_output = n;
	return true;
}

static bool bif_iso_set_stream_position_2(query *q)
{
	GET_FIRST_ARG(pstr,stream_or_alias);
	int n = get_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,any);

	if (str->is_socket || (n <= 2) || !str->repo)
		return throw_error(q, p1, p1_ctx, "permission_error", "reposition,stream");

	if (!is_smallint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "stream_position");

	off_t pos = get_smallint(p1);

	if (fseeko(str->fp_out, pos, SEEK_SET))
		return throw_error(q, p1, p1_ctx, "domain_error", "position");

	stream_clear_unget(str);
	str->invalid_pending = false;
	str->at_end_of_file = false;

	// Nor the rest of a line read/1 took off the stream: get_char/2 read on from it, not from the new position

	if (str->p) {
		str->p->srcptr = NULL;
		str->p->did_getline = false;
	}

	return true;
}

// True when src holds only whitespace and complete comments, which a stream at its end reads as end_of_file.

static bool is_layout_only(const char *src)
{
	while (*src) {
		int ch = peek_char_utf8_strict(src);

		if ((ch != UTF8_INVALID) && is_space_utf8(ch))
			get_char_utf8(&src);
		else if (*src == '%') {
			while (*src && (*src != '\n'))
				src++;
		} else if ((src[0] == '/') && (src[1] == '*')) {
			const char *end = strstr(src+2, "*/");

			if (!end)
				return false;

			src = end + 2;
		} else
			return false;
	}

	return true;
}

static bool bif_sys_read_term_from_chars_4(query *q)
{
	CHECKED(check_frame(q, MAX_VARS));
	GET_FIRST_ARG(p_term,any);
	GET_NEXT_ARG(p_opts,list_or_nil);
	GET_NEXT_ARG(p_chars,any);
	GET_NEXT_ARG(p_rest,any);
	stream tmps;
	memset(&tmps, 0, sizeof(stream));
	stream *str = &tmps;
	char *src = NULL;
	bool has_var, is_partial, free_src = false;
	size_t srclen;

	if (is_iso_atom(p_chars)) {
		if (!strcmp(C_STR(q, p_chars), "[]")) {
			cell tmp;
			make_atom(&tmp, g_eof_s);

			if (!unify(q, p_rest, p_rest_ctx, make_nil(), q->st.cur_ctx))
				return false;

			return unify(q, p_term, p_term_ctx, &tmp, q->st.cur_ctx);
		} else
			return throw_error(q, p_chars, p_chars_ctx, "type_error", "character");
	} else if (is_string(p_chars)) {
		CHECKED(end_text(q, &p_chars));
		src = C_STR(q, p_chars);
		srclen = C_STRLEN(q, p_chars);
	} else if (!check_list(q, p_chars, p_chars_ctx, &is_partial, NULL)) {
		return throw_error(q, p_chars, p_chars_ctx, "type_error", "list");
	} else if ((srclen = scan_is_chars_list2(q, p_chars, p_chars_ctx, false, &has_var, &is_partial)) > 0) {
		if (!srclen)
			return throw_error(q, p_chars, p_chars_ctx, "type_error", "character");

		src = chars_list_to_string(q, p_chars, p_chars_ctx);
		free_src = true;
	} else {
		if (has_var)
			return throw_error(q, p_chars, p_chars_ctx, "instantiation_error", "var");

		return throw_error(q, p_chars, p_chars_ctx, "type_error", "character");
	}

	str->p = parser_create(q->st.m);

	if (!str->p) {
		if (free_src)
			TPL_free(src);

		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
	}

	str->p->flags = q->st.m->flags;
	str->p->fp = str->fp;
	parser_reset(str->p);
	str->p->srcptr = src;

	if (!src || is_layout_only(src)) {
		parser_destroy(str->p);

		if (free_src)
			TPL_free(src);

		cell tmp;
		make_atom(&tmp, g_eof_s);

		if (!unify(q, p_rest, p_rest_ctx, make_nil(), q->st.cur_ctx))
			return false;

		return unify(q, p_term, p_term_ctx, &tmp, q->st.cur_ctx);
	}

	bool ok = do_read_term(q, str, p_term, p_term_ctx, p_opts, p_opts_ctx, NULL);

	// A caught syntax error has already unwound to its catch/3, releasing the frame p_chars was in.

	if ((ok != true) || q->did_throw) {
		if (free_src)
			TPL_free(src);

		parser_destroy(str->p);
		str->p = NULL;
		return ok;
	}

	// A read that leaves no source behind, as layout-only text once did, has nothing to skip.

	char *rest = "";
	errno = 0;	// FIX: reset before parse read so a stale EINTR isn't misread

	if (str->p->srcptr)
		rest = str->p->srcptr = eat_space(str->p);

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	if (str->p->error) {
		// Note: grab these before the parser (and its strings) go away...
		const char *error_type = str->p->error_type?str->p->error_type:"syntax_error";
		const char *error_desc = str->p->error_desc?str->p->error_desc:"read_term";
		parser_destroy(str->p);
		str->p = NULL;

		if (free_src)
			TPL_free(src);

		return throw_error(q, q->st.instr, q->st.cur_ctx, error_type, error_desc);
	}

	cell tmp;

	// The parser reads src in place, so what is left starts at rest: a search for its text could find it earlier

	if (*rest) {
		if (free_src || (rest < src) || (rest > (src + srclen)))
			make_string(&tmp, rest);
		else
			make_slice(q, &tmp, p_chars, rest - src, srclen - (rest - src));
	} else {
		make_atom(&tmp, g_nil_s);
	}

	parser_destroy(str->p);

	if (free_src)
		TPL_free(src);

	p_rest = refresh_output(q, p_rest, &p_rest_ctx);
	ok = unify(q, p_rest, p_rest_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_read_term_from_chars_3(query *q)
{
	CHECKED(check_frame(q, MAX_VARS));
	GET_FIRST_ARG(p_chars,any);
	GET_NEXT_ARG(p_term,any);
	GET_NEXT_ARG(p_opts,list_or_nil);
	CHECKED(plain_text(q, &p_chars));
	stream tmps;
	memset(&tmps, 0, sizeof(stream));
	stream *str = &tmps;
	char *src = NULL;
	size_t len;
	bool has_var, is_partial;

	if (is_iso_atom(p_chars)) {
		if (!strcmp(C_STR(q, p_chars), "[]")) {
			cell tmp;
			make_atom(&tmp, g_eof_s);
			return unify(q, p_term, p_term_ctx, &tmp, q->st.cur_ctx);
		} else
			return throw_error(q, p_chars, p_chars_ctx, "type_error", "character");
	} else if (is_string(p_chars)) {
		len = C_STRLEN(q, p_chars);
		src = TPL_malloc(len+2+1);		// +2 is to allow adding "\n."
		CHECKED(src);
		memcpy(src, C_STR(q, p_chars), len);
		src[len] = '\0';
	} else if (!check_list(q, p_chars, p_chars_ctx, &is_partial, NULL)) {
		return throw_error(q, p_chars, p_chars_ctx, "type_error", "list");
	} else if ((len = scan_is_chars_list2(q, p_chars, p_chars_ctx, false, &has_var, &is_partial)) > 0) {
		if (!len)
			return throw_error(q, p_chars, p_chars_ctx, "type_error", "character");

		src = chars_list_to_string(q, p_chars, p_chars_ctx);
	} else {
		if (has_var)
			return throw_error(q, p_chars, p_chars_ctx, "instantiation_error", "var");

		return throw_error(q, p_chars, p_chars_ctx, "type_error", "character");
	}

	str->p = parser_create(q->st.m);

	if (!str->p) {
		TPL_free(src);
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");
	}

	str->p->flags = q->st.m->flags;
	str->p->fp = str->fp;
	parser_reset(str->p);
	char *save_src = src;
	str->p->srcptr = src;

	if (!src || is_layout_only(src)) {
		parser_destroy(str->p);
		TPL_free(save_src);
		cell tmp;
		make_atom(&tmp, g_eof_s);
		return unify(q, p_term, p_term_ctx, &tmp, q->st.cur_ctx);
	}

	// Always end with a newline and '.', so a trailing % comment or symbol char (the / of '/') can't swallow it.

	strcat(src, "\n.");

	bool ok = do_read_term(q, str, p_term, p_term_ctx, p_opts, p_opts_ctx, NULL);
	parser_destroy(str->p);
	TPL_free(save_src);

	if (ok != true)
		return false;

	return ok;
}

static bool bif_read_term_from_atom_3(query *q)
{
	CHECKED(check_frame(q, MAX_VARS));
	GET_FIRST_ARG(p_chars,any);
	GET_NEXT_ARG(p_term,any);
	GET_NEXT_ARG(p_opts,list_or_nil);
	CHECKED(plain_text(q, &p_chars));
	stream tmps;
	memset(&tmps, 0, sizeof(stream));
	stream *str = &tmps;
	char *src;
	size_t len;

	if (is_atom(p_chars)) {
		len = C_STRLEN(q, p_chars);
		src = TPL_malloc(len+2+1);	// +2 is to allow adding "\n."
		CHECKED(src);
		memcpy(src, C_STR(q, p_chars), len);
		src[len] = '\0';
	} else if ((len = scan_is_chars_list(q, p_chars, p_chars_ctx, false)) > 0) {
		if (!len)
			return throw_error(q, p_chars, p_chars_ctx, "type_error", "atom");

		src = chars_list_to_string(q, p_chars, p_chars_ctx);
	} else
		return throw_error(q, p_chars, p_chars_ctx, "type_error", "atom");

	if (!src || is_layout_only(src)) {
		TPL_free(src);
		cell tmp;
		make_atom(&tmp, g_eof_s);
		return unify(q, p_term, p_term_ctx, &tmp, q->st.cur_ctx);
	}

	// Always end with a newline and '.', so a trailing % comment or symbol char (the / of '/') can't swallow it.

	strcat(src, "\n.");

	bool ok = do_read_term(q, str, p_term, p_term_ctx, p_opts, p_opts_ctx, src);
	parser_destroy(str->p);
	TPL_free(src);
	return ok;
}

static bool bif_write_term_to_atom_3(query *q)
{
	GET_FIRST_ARG(p_chars,atom_or_var);
	GET_NEXT_ARG(p_term,any);
	GET_NEXT_ARG(p2,list_or_nil);
	cell *vnames = NULL;
	pl_ctx vnames_ctx = 0;
	q->flags = q->st.m->flags;
	PROLOG_LIST_HANDLER(p2);

	while (is_iso_list(p2)) {
		cell *h = PROLOG_LIST_HEAD(p2);
		h = deref(q, h, p2_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		// The error is thrown: going on printed a term the throw may have freed, then bound the output

		if (!parse_write_params(q, h, h_ctx, &vnames, &vnames_ctx)) {
			clear_write_options(q);
			return true;
		}

		p2 = PROLOG_LIST_TAIL(p2);
		p2 = deref(q, p2, p2_ctx);
		p2_ctx = q->latest_ctx;
	}

	q->variable_names = vnames;
	q->variable_names_ctx = vnames_ctx;
	char *dst = print_term_to_strbuf(q, p_term, p_term_ctx, 1);
	clear_write_options(q);
	CHECKED(dst);

	if (q->print_deep) {
		TPL_free(dst);
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "stack");
	}

	cell tmp;
	make_cstring(&tmp, dst);
	TPL_free(dst);
	bool ok = unify(q, p_chars, p_chars_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_write_term_to_chars_3(query *q)
{
	GET_FIRST_ARG(p_term,any);
	GET_NEXT_ARG(p2,list_or_nil);
	GET_NEXT_ARG(p_chars,atom_or_var);
	cell *vnames = NULL;
	pl_ctx vnames_ctx = 0;
	q->flags = q->st.m->flags;
	PROLOG_LIST_HANDLER(p2);

	while (is_iso_list(p2)) {
		cell *h = PROLOG_LIST_HEAD(p2);
		h = deref(q, h, p2_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (!parse_write_params(q, h, h_ctx, &vnames, &vnames_ctx)) {
			clear_write_options(q);
			return true;
		}

		p2 = PROLOG_LIST_TAIL(p2);
		p2 = deref(q, p2, p2_ctx);
		p2_ctx = q->latest_ctx;
	}

	q->variable_names = vnames;
	q->variable_names_ctx = vnames_ctx;
	char *dst = print_term_to_strbuf(q, p_term, p_term_ctx, 1);
	clear_write_options(q);
	CHECKED(dst);

	if (q->print_deep) {
		TPL_free(dst);
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "stack");
	}

	cell tmp;
	make_string(&tmp, dst);
	TPL_free(dst);
	bool ok = unify(q, p_chars, p_chars_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool do_write_canonical_to(query *q, bool to_atom)
{
	GET_FIRST_ARG(p_chars,atom_or_var);
	GET_NEXT_ARG(p_term,any);
	GET_NEXT_ARG(p2,list_or_nil);
	cell *vnames = NULL;
	pl_ctx vnames_ctx = 0;
	q->flags = q->st.m->flags;
	PROLOG_LIST_HANDLER(p2);

	while (is_list(p2)) {
		cell *h = PROLOG_LIST_HEAD(p2);
		h = deref(q, h, p2_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (!parse_write_params(q, h, h_ctx, &vnames, &vnames_ctx)) {
			clear_write_options(q);
			return true;
		}

		p2 = PROLOG_LIST_TAIL(p2);
		p2 = deref(q, p2, p2_ctx);
		p2_ctx = q->latest_ctx;
	}

	char *dst = print_canonical_to_strbuf(q, p_term, p_term_ctx, 1);
	clear_write_options(q);
	CHECKED(dst);

	if (q->print_deep) {
		TPL_free(dst);
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "stack");
	}

	cell tmp;

	if (to_atom)
		make_cstring(&tmp, dst);
	else
		make_string(&tmp, dst);

	TPL_free(dst);
	bool ok = unify(q, p_chars, p_chars_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_write_canonical_to_atom_3(query *q)
{
	return do_write_canonical_to(q, true);
}

static bool bif_write_canonical_to_chars_3(query *q)
{
	return do_write_canonical_to(q, false);
}

static bool bif_edin_redo_1(query *q)
{
	GET_FIRST_ARG(p1,integer);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	if (stream_is_tty(str, str->fp) && !str->did_getc && !stream_has_unget(str)) {
		fprintf(str->fp_out, "%s", PROMPT);
		fflush(str->fp_out);
	}

	for (;;) {
		str->did_getc = true;
		struct retry_ctx_ ctx = { q, str };
		int ch = stream_has_unget(str) ? stream_unget_ch(str) : xgetc_utf8_lax(retry_getc, &ctx);
		stream_clear_unget(str);

		if (errno == EINTR) {
			stream_clearerr(str);
			return throw_read_timeout(q, str);
		}

		if (stream_eof(str)) {
			str->did_getc = false;
			break;
		} else if (ch == '\n')
			str->did_getc = false;

		if (ch == get_smallint(p1))
			break;
	}

	return true;
}

static bool bif_edin_redo_2(query *q)
{
	GET_FIRST_ARG(pstr,stream_or_alias);
	int n = get_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,integer);

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	if (stream_is_tty(str, str->fp) && !str->did_getc && !stream_has_unget(str)) {
		fprintf(str->fp_out, "%s", PROMPT);
		fflush(str->fp_out);
	}

	for (;;) {
		str->did_getc = true;
		struct retry_ctx_ ctx = { q, str };
		int ch = stream_has_unget(str) ? stream_unget_ch(str) : xgetc_utf8_lax(retry_getc, &ctx);
		stream_clear_unget(str);

		if (errno == EINTR) {
			stream_clearerr(str);
			return throw_read_timeout(q, str);
		}

		if (stream_eof(str)) {
			str->did_getc = false;
			break;
		} else if (ch == '\n')
			str->did_getc = false;

		if (ch == get_smallint(p1))
			break;
	}

	return true;
}

static bool bif_edin_tab_1(query *q)
{
	GET_FIRST_ARG(p1_tmp,any);
	cell p1 = eval(q, p1_tmp);

	if (!is_integer(&p1))
		return throw_error(q, &p1, p1_tmp_ctx, "type_error", "integer");

	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];

	if (resuming_write(q))
		return write_or_throw(q, str, NULL, 0, true);

	if (is_bigint(&p1))
		return is_negative(&p1) ? true : throw_error(q, &p1, q->st.cur_ctx, "resource_error", "memory");

	pl_int cnt = get_smallint(&p1);

	if (cnt <= 0)
		return true;

	char *buf = TPL_malloc(cnt);
	CHECKED(buf);
	memset(buf, ' ', cnt);
	bool ok = write_or_throw(q, str, buf, cnt, true);
	TPL_free(buf);
	return ok;
}

static bool bif_edin_tab_2(query *q)
{
	GET_FIRST_ARG(pstr,output_stream_or_alias);
	GET_NEXT_ARG(p1_tmp,any);
	cell p1 = eval(q, p1_tmp);

	if (!is_integer(&p1))
		return throw_error(q, &p1, p1_tmp_ctx, "type_error", "integer");

	int n = get_output_stream(q, pstr);
	stream *str = &q->pl->streams[n];

	if (!strcmp(str->mode, "read"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,stream");

	if (str->binary)
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,binary_stream");

	if (resuming_write(q))
		return write_or_throw(q, str, NULL, 0, true);

	if (is_bigint(&p1))
		return is_negative(&p1) ? true : throw_error(q, &p1, q->st.cur_ctx, "resource_error", "memory");

	pl_int cnt = get_smallint(&p1);

	if (cnt <= 0)
		return true;

	char *buf = TPL_malloc(cnt);
	CHECKED(buf);
	memset(buf, ' ', cnt);
	bool ok = write_or_throw(q, str, buf, cnt, true);
	TPL_free(buf);
	return ok;
}

static bool bif_edin_seen_0(query *q)
{
	int n = q->pl->current_input;
	return n < 3 ? true : stream_close(q, n);
}

static bool bif_edin_told_0(query *q)
{
	int n = q->pl->current_output;
	return n < 3 ? true : stream_close(q, n);
}

// user for the standard stream, else the first alias, else the stream as in SWI.

static bool unify_edinburgh_name(query *q, cell *p1, pl_ctx p1_ctx, int n, int user_n)
{
	stream *str = &q->pl->streams[n];
	const char *alias = NULL;
	cell tmp;

	if (str->alias) {
		sliter *iter = sl_first(str->alias);

		if (sl_next(iter, NULL))
			alias = sl_key(iter);

		sl_done(iter);
	}

	if (n == user_n)
		make_atom(&tmp, new_atom(q->pl, "user"));
	else if (alias)
		make_cstring(&tmp, alias);
	else {
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
	}

	bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_edin_seeing_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return unify_edinburgh_name(q, p1, p1_ctx, q->pl->current_input, 0);
}

static bool bif_edin_telling_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return unify_edinburgh_name(q, p1, p1_ctx, q->pl->current_output, 1);
}

// A line read as a string, without its newline and a carriage return before that unless kept. An empty line is "",
// which is [], where make_stringn() gives '': read_line_to_string(S, "") failed on one. getline/2,3 looked before
// the line for the carriage return once an empty line's newline was gone.

static void make_line(cell *tmp, const char *line, size_t len, bool keep)
{
	if (!keep && len && (line[len-1] == '\n'))
		len--;

	if (!keep && len && (line[len-1] == '\r'))
		len--;

	if (!len)
		make_atom(tmp, g_nil_s);
	else
		make_stringn(tmp, line, len);
}

static bool bif_read_line_to_string_2(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	GET_NEXT_ARG(p1,any);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	char *line = NULL;
	size_t len = 0;

	if (stream_is_tty(str, str->fp)) {
		fprintf(str->fp_out, "%s", PROMPT);
		fflush(str->fp_out);
	}

	int got = reader_getline(&line, &len, q, str);	// by its count: a NUL in the line ended it as a C string

	if (got == -1) {
		TPL_free(line);

		if (q->is_task && !stream_eof(str) && stream_error(str)) {
			stream_clearerr(str);
			return do_yield_on_read(q, str);
		}

		if (errno == EINTR) {
			stream_clearerr(str);
			return throw_read_timeout(q, str);
		}

		cell tmp;
		make_atom(&tmp, g_eof_s);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}


	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	len = (size_t)got;

	cell tmp;
	make_line(&tmp, line, len, false);
	TPL_free(line);
	bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_read_line_to_codes_2(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	GET_NEXT_ARG(p1,any);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	char *line = NULL;
	size_t len = 0;

	if (stream_is_tty(str, str->fp)) {
		fprintf(str->fp_out, "%s", PROMPT);
		fflush(str->fp_out);
	}

	int got = reader_getline(&line, &len, q, str);	// by its count: a NUL in the line ended it as a C string

	if (got == -1) {
		TPL_free(line);

		if (q->is_task && !stream_eof(str) && stream_error(str)) {
			stream_clearerr(str);
			return do_yield_on_read(q, str);
		}

		if (errno == EINTR) {
			stream_clearerr(str);
			return throw_read_timeout(q, str);
		}

		cell tmp;
		make_atom(&tmp, g_eof_s);
		return unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}


	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	len = (size_t)got;

	cell tmp;
	make_line(&tmp, line, len, false);

	if (is_string(&tmp))
		tmp.flags |= FLAG_CSTR_CODES;
	TPL_free(line);
	bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_read_file_to_string_3(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,var);
	GET_NEXT_ARG(p3,list_or_nil);

	if (is_iso_list(p1) && !scan_is_chars_list(q, p1, p1_ctx, true))
		return throw_error(q, p1, p1_ctx, "type_error", "atom");

	bool bom_specified = false, use_bom = false, is_binary = false;
	PROLOG_LIST_HANDLER(p3);

	while (is_list(p3)) {
		cell *h = PROLOG_LIST_HEAD(p3);
		cell *c = deref(q, h, p3_ctx);

		if (is_var(c))
			return throw_error(q, c, q->latest_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

		if (is_compound(c) && (get_arity(c) == 1)) {
			cell *name = c + 1;
			name = deref(q, name, q->latest_ctx);

			if (!CMP_STRING_TO_CSTR(q, c, "type")) {
				if (is_atom(name) && !CMP_STRING_TO_CSTR(q, name, "binary")) {
					is_binary = true;
				} else if (is_atom(name) && !CMP_STRING_TO_CSTR(q, name, "text"))
					is_binary = false;
				else
					return throw_error(q, c, q->latest_ctx, "domain_error", "stream_option");
			} else if (!CMP_STRING_TO_CSTR(q, c, "bom")) {
				bom_specified = true;

				if (is_atom(name) && !CMP_STRING_TO_CSTR(q, name, "true"))
					use_bom = true;
				else if (is_atom(name) && !CMP_STRING_TO_CSTR(q, name, "false"))
					use_bom = false;
			}
		} else
			return throw_error(q, c, q->latest_ctx, "domain_error", "stream_option");

		p3 = PROLOG_LIST_TAIL(p3);
		p3 = deref(q, p3, p3_ctx);
		p3_ctx = q->latest_ctx;

		if (is_var(p3))
			return throw_error(q, p3, p3_ctx, "instantiation_error", "args_not_sufficiently_instantiated");
	}

	// The name copied once the options are read: copied first, it was lost to an option's error

	char *src = is_iso_list(p1) ? chars_list_to_string(q, p1, p1_ctx) : DUP_STRING(q, p1);
	CHECKED(src);
	const char *filename = src;
	FILE *fp = tpl_fopen(filename, is_binary?"rb":"r");
	TPL_free(src);

	if (!fp)
		return throw_error(q, p1, p1_ctx, "existence_error", "cannot_open_file");

	// Check for a BOM

	size_t offset = 0;

	if (!is_binary && (!bom_specified || use_bom)) {
		int ch = getc_utf8(fp);

		if ((unsigned)ch != 0xFEFF)
			fseek(fp, 0, SEEK_SET);
		else
			offset = 3;
	}

	struct stat st = {0};

	if (fstat(fileno(fp), &st)) {
		fclose(fp);	// FIX: don't leak fp on fstat failure
		return false;
	}

	size_t len = st.st_size - offset;
	char *s = TPL_malloc(len+1);
	CHECKED(s, fclose(fp));

	size_t got = fread(s, 1, len, fp);

	// Text mode on Windows reads CRLF as LF, so fewer bytes than the file's size is no error there.
	if ((got != len) && ferror(fp)) {
		TPL_free(s);
		fclose(fp);
		return throw_error(q, p1, p1_ctx, "domain_error", "cannot_read");
	}

	len = got;

	s[len] = '\0';	// FIX: buffer is (st_size-offset)+1; s[st.st_size] overruns by 'offset' bytes when a BOM is present
	fclose(fp);
	cell tmp;
	make_stringn(&tmp, s, len);
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	TPL_free(s);
	return ok;
}

// consult/1 reads a file again, ensure_loaded/1 only if it is not yet loaded; either way a module file's exports come in

static bool load_one_file(query *q, cell *p1, pl_ctx p1_ctx, bool reload)
{
	if (is_atom(p1)) {
		module *into = running_module(q);
		const uint32_t mid = q->st.mid;

		if (into == q->pl->gone_m)
			return throw_module_gone(q);

		char *src = DUP_STRING(q, p1);
		char *filename = relative_to(loading_base(into), src);
		TPL_free(src);
		module *m = reload ? reload_file(into, filename) : load_file(into, filename, false, true);
		TPL_free(filename);

		if (!m)
			return throw_error(q, p1, p1_ctx, "existence_error", "source_sink");

		import_module_file(into, mid, m);
		return loaded_into(q, into, mid, true);
	}

	if (!is_compound(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "atom");

	if (CMP_STRING_TO_CSTR(q, p1, ":"))
		return throw_error(q, p1, p1_ctx, "type_error", "atom");

	cell *mod = deref(q, p1+1, p1_ctx);
	cell *file = deref(q, p1+2, p1_ctx);

	if (!is_atom(mod) || !is_atom(file))
		return throw_error(q, p1, p1_ctx, "type_error", "atom");

	// Into the module of that name if there is one: a new one each time made a second user, which user code never saw. One
	// made here stays if the load fails, as in SWI, as another thread can have found it.

	module *tmp_m = module_need_of(q->pl, mod);
	CHECKED(tmp_m);
	const uint32_t mid = tmp_m->id;

	char *src = DUP_STRING(q, file);
	char *filename = relative_to(loading_base(q->st.m), src);
	TPL_free(src);
	module *m = reload ? reload_file(tmp_m, filename) : load_file(tmp_m, filename, false, true);
	TPL_free(filename);

	if (!m)
		return throw_error(q, p1, p1_ctx, "existence_error", "source_sink");

	import_module_file(tmp_m, mid, m);
	return loaded_into(q, tmp_m, mid, true);
}

bool do_load_file(query *q, cell *p1, pl_ctx p1_ctx)
{
	return load_one_file(q, p1, p1_ctx, true);
}

static bool do_unload_file(query *q, cell *p1, pl_ctx p1_ctx)
{
	module *m = running_module(q);
	cell *file = p1;

	if (is_compound(p1) && !CMP_STRING_TO_CSTR(q, p1, ":")) {
		cell *mod = deref(q, p1+1, p1_ctx), *id = deref(q, p1+2, p1_ctx);

		if (is_atom(mod) && is_atom(id)) {
			m = find_module_of(q->pl, mod);
			file = id;
		}

		if (!m)
			return true;
	}

	if (!is_atom(file))
		return throw_error(q, p1, p1_ctx, "type_error", "source_sink");

	char *src = DUP_STRING(q, file);
	char *filename = relative_to(is_loaded(m, src) ? NULL : loading_base(q->st.m), src);	// as it is if from a stream
	TPL_free(src);
	unload_file(m, filename);
	forget_file(m, filename);
	TPL_free(filename);
	return true;
}

static bool load_from_stream(query *q, cell *p1, pl_ctx p1_ctx, cell *pstr);

static bool bif_load_files_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,list_or_nil);
	PROLOG_LIST_HANDLER(p2);

	while (is_list(p2)) {
		cell *h = deref(q, PROLOG_LIST_HEAD(p2), p2_ctx);

		if (is_compound(h) && (get_arity(h) == 1) && !CMP_STRING_TO_CSTR(q, h, "stream")) {
			cell *c = deref(q, h+1, q->latest_ctx);
			pl_ctx c_ctx = q->latest_ctx;

			if (!is_input_stream_or_alias(c))
				return q->did_throw ? false : throw_error(q, c, c_ctx, "type_error", "input_stream_or_alias");

			return load_from_stream(q, p1, p1_ctx, c);
		}

		p2 = PROLOG_LIST_TAIL(p2);
		p2 = deref(q, p2, p2_ctx);
		p2_ctx = q->latest_ctx;
	}

	if (!is_source_sink(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "source_sink");

	if (!is_iso_list(p1))		// a file or Module:File, which was taken as an empty list
		return do_load_file(q, p1, p1_ctx);

	PROLOG_LIST_HANDLER(p1);

	while (is_list(p1)) {
		cell *h = PROLOG_LIST_HEAD(p1);
		cell *c = deref(q, h, p1_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		bool ok = do_load_file(q, c, c_ctx);

		if (!ok || q->did_throw)		// a caught error comes back true
			return ok;

		p1 = PROLOG_LIST_TAIL(p1);
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;
	}

	return true;
}

// ensure_loaded/1 as a goal, as SWI has it: library(Name) as use_module/1, a file or M:File read only once

static bool ensure_loaded_one(query *q, cell *c, pl_ctx c_ctx)
{
	if (is_var(c))
		return throw_error(q, c, c_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (is_compound(c) && (get_arity(c) == 1) && !CMP_STRING_TO_CSTR(q, c, "library")) {
		CHECKED(init_tmp_heap(q));
		cell *tmp = alloc_tmp(q, 1);			// do_use_module_1() reads its argument after a functor
		CHECKED(tmp);
		make_atom(tmp, new_atom(q->pl, "use_module"));
		CHECKED(append_to_tmp(q, c, c_ctx));
		tmp = get_tmp_heap(q, 0);
		tmp->num_cells = tmp_heap_used(q);
		set_arity(tmp, 1);
		module *m = running_module(q);
		return loaded_into(q, m, q->st.mid, do_use_module_1(m, q->st.mid, tmp));
	}

	return load_one_file(q, c, c_ctx, false);
}

static bool bif_ensure_loaded_1(query *q)
{
	GET_FIRST_ARG(p1,any);

	if (is_nil(p1))
		return true;

	if (!is_iso_list(p1))
		return ensure_loaded_one(q, p1, p1_ctx);

	PROLOG_LIST_HANDLER(p1);

	while (is_iso_list(p1)) {
		cell *h = PROLOG_LIST_HEAD(p1);
		cell *c = deref(q, h, p1_ctx);
		pl_ctx c_ctx = q->latest_ctx;
		bool ok = ensure_loaded_one(q, c, c_ctx);

		if (!ok || q->did_throw)		// a caught error comes back true
			return ok;

		p1 = PROLOG_LIST_TAIL(p1);
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;
	}

	return true;
}

// SWI's, for one file: unload_files/1 takes a list as well.

static bool bif_unload_file_1(query *q)
{
	GET_FIRST_ARG(p1,source_sink);

	if (is_iso_list(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "source_sink");

	return do_unload_file(q, p1, p1_ctx);
}

static bool bif_unload_files_1(query *q)
{
	GET_FIRST_ARG(p1,source_sink);

	if (is_atom(p1) || !is_list(p1))		// M:File is neither
		return do_unload_file(q, p1, p1_ctx);

	PROLOG_LIST_HANDLER(p1);

	while (is_list(p1)) {
		cell *h = PROLOG_LIST_HEAD(p1);
		cell *c = deref(q, h, p1_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		bool ok = do_unload_file(q, c, c_ctx);

		if (!ok || q->did_throw)		// a caught error comes back true
			return ok;

		p1 = PROLOG_LIST_TAIL(p1);
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;
	}

	return true;
}

static bool bif_make_0(query *q)
{
	for (module *m = list_front(&q->pl->modules);
		m; m = list_next(m)) {
		make(m);
	}

	return true;
}

static bool bif_savefile_2(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,atom);
	char *filename;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	FILE *fp = tpl_fopen(filename, "wb");
	CHECKED(fp, TPL_free(filename));	// FIX: free filename if open fails
	fwrite(C_STR(q, p2), 1, C_STRLEN(q, p2), fp);
	fclose(fp);
	TPL_free(filename);
	return true;
}

static bool bif_loadfile_2(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,var);
	char *filename;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	FILE *fp = tpl_fopen(filename, "rb");
	TPL_free(filename);

	if (!fp)
		return throw_error(q, p1, p1_ctx, "existence_error", "cannot_open_file");

	// Check for a BOM

	int ch = getc_utf8(fp), offset = 0;

	if ((unsigned)ch != 0xFEFF)
		fseek(fp, 0, SEEK_SET);
	else
		offset = 3;

	struct stat st = {0};

	if (fstat(fileno(fp), &st)) {
		fclose(fp);	// FIX: don't leak fp on fstat failure
		return false;
	}

	size_t len = st.st_size - offset;
	char *s = TPL_malloc(len+1);
	CHECKED(s, fclose(fp));

	if (fread(s, 1, len, fp) != (size_t)len) {
		TPL_free(s);
		fclose(fp);
		return throw_error(q, p1, p1_ctx, "domain_error", "cannot_read");
	}

	s[len] = '\0';	// FIX: buffer is (st_size-offset)+1; s[st.st_size] overruns by 'offset' bytes when a BOM is present
	fclose(fp);
	cell tmp;

	if (!len)
		make_atom(&tmp, g_nil_s);
	else
		make_stringn(&tmp, s, len);

	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	TPL_free(s);
	return ok;
}

static bool bif_getfile_2(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,var);
	char *filename;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	FILE *fp = tpl_fopen(filename, "r");
	TPL_free(filename);

	if (!fp)
		return throw_error(q, p1, p1_ctx, "existence_error", "cannot_open_file");

	// Check for a BOM

	int ch = getc_utf8(fp);

	if ((unsigned)ch != 0xFEFF)
		fseek(fp, 0, SEEK_SET);

	char *line = NULL;
	size_t len = 0;
	CHECKED(init_tmp_heap(q));

	while (tpl_getline_fp(&line, &len, fp) != -1) {
		int len = strlen(line);

		if (len && (line[len-1] == '\n')) {
			line[len-1] = '\0';
			len--;
		}

		if (len && (line[len-1] == '\r')) {
			line[len-1] = '\0';
			len--;
		}

		cell tmp;
		make_stringn(&tmp, line, len);
		append_list(q, &tmp);
	}

	TPL_free(line);
	fclose(fp);
	cell *l = end_list_made(q);
	CHECKED(l);
	unify(q, p2, p2_ctx, l, q->st.cur_ctx);
	return true;
}

static bool get_terminator(query *q, cell *l, pl_ctx l_ctx)
{
	bool terminator = false;
	PROLOG_LIST_HANDLER(l);

	while (is_iso_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (is_compound(h)) {
			if (!CMP_STRING_TO_CSTR(q, h, "terminator")) {
				h = h + 1;
				h = deref(q, h, h_ctx);

				if (is_atom(h))
					terminator = !CMP_STRING_TO_CSTR(q, h, "true");
			}
		}

		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	return terminator;
}

static bool get_empty(query *q, cell *l, pl_ctx l_ctx)
{
	bool empty = false;
	PROLOG_LIST_HANDLER(l);

	while (is_iso_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (is_compound(h)) {
			if (!CMP_STRING_TO_CSTR(q, h, "empty")) {
				h = h + 1;
				h = deref(q, h, h_ctx);

				if (is_atom(h))
					empty = !CMP_STRING_TO_CSTR(q, h, "true");
			}
		}

		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	return empty;
}

static bool bif_getfile_3(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,var);
	GET_NEXT_ARG(p3,list_or_nil);
	char *filename;
	bool terminator = get_terminator(q, p3, p3_ctx);

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	FILE *fp = tpl_fopen(filename, "r");
	TPL_free(filename);

	if (!fp)
		return throw_error(q, p1, p1_ctx, "existence_error", "cannot_open_file");

	// Check for a BOM

	int ch = getc_utf8(fp);

	if ((unsigned)ch != 0xFEFF)
		fseek(fp, 0, SEEK_SET);

	char *line = NULL;
	size_t len = 0;
	CHECKED(init_tmp_heap(q));

	while (tpl_getline_fp(&line, &len, fp) != -1) {
		int len = strlen(line);

		if (!terminator) {
			if (len && (line[len-1] == '\n')) {
				line[len-1] = '\0';
				len--;
			}

			if (len && (line[len-1] == '\r')) {
				line[len-1] = '\0';
				len--;
			}
		}

		cell tmp;
		make_stringn(&tmp, line, len);
		append_list(q, &tmp);
	}

	TPL_free(line);
	fclose(fp);
	cell *l = end_list_made(q);
	CHECKED(l);
	unify(q, p2, p2_ctx, l, q->st.cur_ctx);
	return true;
}

static bool bif_getlines_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];
	char *line = NULL;
	size_t len = 0;
	CHECKED(init_tmp_heap(q));

	int got;

	while ((got = reader_getline(&line, &len, q, str)) != -1) {
		int len = got;		// by its count: a NUL in the line ended it as a C string

		cell tmp;
		make_line(&tmp, line, len, false);
		append_list(q, &tmp);
	}

	TPL_free(line);

	if (errno == EINTR) {
		abandon_list_made(q);
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	cell *l = end_list_made(q);
	CHECKED(l);
	unify(q, p1, p1_ctx, l, q->st.cur_ctx);
	return true;
}

static bool bif_getlines_2(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	GET_NEXT_ARG(p1,var);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	char *line = NULL;
	size_t len = 0;
	CHECKED(init_tmp_heap(q));

	int got;

	while ((got = reader_getline(&line, &len, q, str)) != -1) {
		int len = got;		// by its count: a NUL in the line ended it as a C string

		cell tmp;
		make_line(&tmp, line, len, false);
		append_list(q, &tmp);
	}

	TPL_free(line);

	if (errno == EINTR) {
		abandon_list_made(q);
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	cell *l = end_list_made(q);
	CHECKED(l);
	unify(q, p1, p1_ctx, l, q->st.cur_ctx);
	return true;
}

static bool bif_getlines_3(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	GET_NEXT_ARG(p1,var);
	GET_NEXT_ARG(p2,list_or_nil);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	char *line = NULL;
	size_t len = 0;
	bool terminator = get_terminator(q, p2, p2_ctx);
	bool empty = get_empty(q, p2, p2_ctx);
	CHECKED(init_tmp_heap(q));

	int got;

	while ((got = reader_getline(&line, &len, q, str)) != -1) {
		int len = got;		// by its count: a NUL in the line ended it as a C string

		if (empty) {
			if (!len || !strcmp(line, "\n") || !strcmp(line, "\r\n"))
				break;
		}

		cell tmp;
		make_line(&tmp, line, len, terminator);
		append_list(q, &tmp);
	}

	TPL_free(line);

	if (errno == EINTR) {
		abandon_list_made(q);
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	cell *l = end_list_made(q);
	CHECKED(l);
	unify(q, p1, p1_ctx, l, q->st.cur_ctx);
	return true;
}

// Resolves the . and .. segments of a path realpath() can't, as it doesn't exist. As in SWI a .. at the root stays
// there, repeated separators are one and a trailing one is kept. Only whole segments count: '/a./b' is left alone.

#define IS_PATH_SEP(ch) (((ch) == '/') || ((ch) == '\\'))

static char *fixup(const char *src)
{
	size_t len = strlen(src);
	char trailing = len && IS_PATH_SEP(src[len-1]) ? src[len-1] : '\0';
	char *tmpbuf = TPL_malloc(len + 1);

	if (!tmpbuf)
		return NULL;

	char *dst = tmpbuf;

#ifdef _WIN32
	if (isalpha((unsigned char)src[0]) && (src[1] == ':')) {
		*dst++ = *src++;
		*dst++ = *src++;
	}

	while (IS_PATH_SEP(*src))
		*dst++ = *src++;
#else
	if (IS_PATH_SEP(*src))
		*dst++ = *src++;
#endif

	char *base = dst;		// the root, if any, is never backed over
	bool absolute = (dst != tmpbuf) && IS_PATH_SEP(dst[-1]);
	char sep = absolute ? dst[-1] : '/';

	while (*src) {
		while (IS_PATH_SEP(*src))
			sep = *src++;

		if (!*src)
			break;

		const char *end = src;

		while (*end && !IS_PATH_SEP(*end))
			end++;

		size_t n = end - src;

		if ((n == 2) && (src[0] == '.') && (src[1] == '.')) {
			char *last = dst;

			while ((last > base) && !IS_PATH_SEP(last[-1]))
				last--;

			bool last_is_up = ((dst - last) == 2) && (last[0] == '.') && (last[1] == '.');

			if ((dst > base) && !last_is_up)
				dst = last > base ? last - 1 : base;
			else if (!absolute) {
				if (dst > base)
					*dst++ = sep;

				*dst++ = '.';
				*dst++ = '.';
			}
		} else if ((n != 1) || (src[0] != '.')) {
			if (dst > base)
				*dst++ = sep;

			memcpy(dst, src, n);
			dst += n;
		}

		src = end;
	}

	if (trailing && (dst > base))
		*dst++ = trailing;

	*dst = '\0';
	return tmpbuf;
}

static bool bif_is_absolute_file_name_1(query *q)
{
	GET_FIRST_ARG(p1,atom);
	const char *filename = C_STR(q, p1);
	return (*filename != '~') && is_absolute_path(filename);	// consult expands ~, but SWI calls it relative
}

// Like SWI: the same term on POSIX, and on Windows '/' to '\' going out and back again coming in.

static bool bif_prolog_to_os_filename_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	GET_NEXT_ARG(p2,any);

	if (is_var(p1) && is_var(p2))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "not_sufficiently_instantiated");

	if (!is_var(p1) && !is_atom(p1) && !is_string(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "atom");

	if (!is_var(p2) && !is_atom(p2) && !is_string(p2))
		return throw_error(q, p2, p2_ctx, "type_error", "atom");

#ifdef _WIN32
	char *path = DUP_STRING(q, is_var(p1) ? p2 : p1);
	CHECKED(path);

	for (char *s = path; *s; s++) {
		if (is_var(p1) && (*s == '\\'))
			*s = '/';
		else if (!is_var(p1) && (*s == '/'))
			*s = '\\';
	}

	cell tmp;
	make_cstring(&tmp, path);
	TPL_free(path);
	bool ok = is_var(p1) ? unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx) : unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
#else
	return unify(q, p1, p1_ctx, p2, p2_ctx);
#endif
}

static bool bif_absolute_file_name_3(query *q)
{
	GET_FIRST_ARG(p1,atom);
	GET_NEXT_ARG(p2,atom_or_var);
	GET_NEXT_ARG(p_opts,list_or_nil);
	bool expand = false;
	char *filename = NULL;
	char cwdbuf[1024*4];
	const char *cwd0 = getcwd(cwdbuf, sizeof(cwdbuf));	// FIX: getcwd may fail; don't TPL_strdup(NULL)
	if (!cwd0)
		return throw_error(q, p1, p1_ctx, "system_error", "getcwd");
	char *here = TPL_strdup(cwd0);
	CHECKED(here);
	char *cwd = here;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len) {
			TPL_free(here);
			return throw_error(q, p1, p1_ctx, "type_error", "atom");
		}

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	PROLOG_LIST_HANDLER(p_opts);

	while (is_list(p_opts)) {
		cell *h = PROLOG_LIST_HEAD(p_opts);
		h = deref(q, h, p_opts_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if (is_compound(h) && (get_arity(h) == 1)) {
			// The argument is deref'd, since relative_to(D) with D bound elsewhere holds a var cell here.

			cell *arg = deref(q, h+1, h_ctx);

			if (!CMP_STRING_TO_CSTR(q, h, "expand")) {
				if (is_interned(arg)) {
					if (!CMP_STRING_TO_CSTR(q, arg, "true"))
						expand = true;
				}
			} else if (!CMP_STRING_TO_CSTR(q, h, "relative_to")) {
				if (is_atom(arg))
					cwd = DUP_STRING(q, arg);
			}
		}

		p_opts = PROLOG_LIST_TAIL(p_opts);
		p_opts = deref(q, p_opts, p_opts_ctx);
		p_opts_ctx = q->latest_ctx;
	}

	char *tmpbuf = NULL;
	const char *s = filename;

	if (expand && (*s == '$')) {
		char envbuf[PATH_MAX];
		char *dst = envbuf;
		s++;

		while (*s && (*s != '/') && (*s != '\\') && ((size_t)(dst - envbuf) < (sizeof(envbuf) - 1)))
			*dst++ = *s++;

		// A name too long for the buffer names no variable: the bound let it run two bytes past
		bool too_long = *s && (*s != '/') && (*s != '\\');

		if ((*s == '\\') || (*s == '/'))
			s++;

		*dst = '\0';
		char *ptr = too_long ? NULL : getenv(envbuf);

		if (!ptr) {
			TPL_free(here);
			TPL_free(filename);
			return throw_error(q, p1, p1_ctx, "existence_error", "environment_variable");
		}

		size_t buflen = strlen(ptr)+1+strlen(s)+1;
		tmpbuf = TPL_malloc(buflen);
		CHECKED(tmpbuf);
		snprintf(tmpbuf, buflen, "%s/%s", ptr, s);
		char *tmpbuf2;

		if ((tmpbuf2 = tpl_realpath(tmpbuf)) == NULL) {
		} else {
			TPL_free(tmpbuf);
			tmpbuf = tmpbuf2;
		}
	} else {
		if ((tmpbuf = tpl_realpath(s)) == NULL) {
			if ((tmpbuf = tpl_realpath(cwd)) == NULL)
				tmpbuf = tpl_realpath(".");

			CHECKED(tmpbuf);

			if ((*s != '/') && (*s != '\\')
#ifdef _WIN32
				&& (s[1] != ':')
#endif
				) {
				size_t buflen = strlen(tmpbuf)+1+strlen(s)+1;
				char *tmp = TPL_malloc(buflen);
				CHECKED(tmp, TPL_free(tmpbuf));
				snprintf(tmp, buflen, "%s/%s", tmpbuf, s);
				TPL_free(tmpbuf);
				tmpbuf = fixup(tmp);
				CHECKED(tmpbuf);
				TPL_free(tmp);
			} else {
				TPL_free(tmpbuf);
				tmpbuf = fixup(s);
				CHECKED(tmpbuf);
			}
		}
	}

	if (cwd != here)
		TPL_free(cwd);

	TPL_free(filename);
	TPL_free(here);
	tpl_prolog_path(tmpbuf);
	cell tmp;

	if (is_string(p1))
		make_string(&tmp, tmpbuf);
	else
		make_cstring(&tmp, tmpbuf);

	TPL_free(tmpbuf);
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_getline_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	int n = q->pl->current_input;
	stream *str = &q->pl->streams[n];
	char *line = NULL;
	size_t len = 0;

	if (stream_is_tty(str, str->fp)) {
		fprintf(str->fp_out, "%s", PROMPT);
		fflush(str->fp_out);
	}

	int got = reader_getline(&line, &len, q, str);	// by its count: a NUL in the line ended it as a C string

	if (got == -1) {
		TPL_free(line);

		if (q->is_task && !stream_eof(str) && stream_error(str)) {
			stream_clearerr(str);
			return do_yield_on_read(q, str);
		}

		if (errno == EINTR) {
			stream_clearerr(str);
			return throw_read_timeout(q, str);
		}

		return false;
	}

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	len = (size_t)got;

	cell tmp;
	make_line(&tmp, line, len, false);
	TPL_free(line);
	bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_getline_2(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	GET_NEXT_ARG(p1,any);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	char *line = NULL;
	size_t len = 0;

	if (stream_is_tty(str, str->fp)) {
		fprintf(str->fp_out, "%s", PROMPT);
		fflush(str->fp_out);
	}

	int got = reader_getline(&line, &len, q, str);	// by its count: a NUL in the line ended it as a C string

	if (got == -1) {
		TPL_free(line);

		if (q->is_task && !stream_eof(str) && stream_error(str)) {
			stream_clearerr(str);
			return do_yield_on_read(q, str);
		}

		if (errno == EINTR) {
			stream_clearerr(str);
			return throw_read_timeout(q, str);
		}

		return false;
	}

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	len = (size_t)got;

	cell tmp;
	make_line(&tmp, line, len, false);
	TPL_free(line);
	bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_getline_3(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	GET_NEXT_ARG(p1,any);
	GET_NEXT_ARG(p2,list_or_nil);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	char *line = NULL;
	size_t len = 0;
	bool terminator = get_terminator(q, p2, p2_ctx);

	if (stream_is_tty(str, str->fp)) {
		fprintf(str->fp_out, "%s", PROMPT);
		fflush(str->fp_out);
	}

	int got = reader_getline(&line, &len, q, str);	// by its count: a NUL in the line ended it as a C string

	if (got == -1) {
		TPL_free(line);

		if (q->is_task && !stream_eof(str) && stream_error(str)) {
			stream_clearerr(str);
			return do_yield_on_read(q, str);
		}

		if (errno == EINTR) {
			stream_clearerr(str);
			return throw_read_timeout(q, str);
		}

		return false;
	}

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	len = (size_t)got;

	cell tmp;
	make_line(&tmp, line, len, terminator);
	TPL_free(line);
	bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

#ifdef _WIN32
// Windows has no execute bit: a file is executable when its extension is one PATHEXT lists.
static bool win_executable_ext(const char *filename)
{
	const char *base = filename;

	for (const char *s = filename; *s; s++) {
		if ((*s == '/') || (*s == '\\'))
			base = s + 1;
	}

	const char *ext = strrchr(base, '.');

	if (!ext)
		return false;

	const char *list = getenv("PATHEXT");

	if (!list || !*list)
		list = ".COM;.EXE;.BAT;.CMD";

	size_t len = strlen(ext);

	for (const char *s = list; *s; ) {
		const char *end = strchr(s, ';');
		size_t n = end ? (size_t)(end - s) : strlen(s);

		if ((n == len) && !_strnicmp(s, ext, n))
			return true;

		s += n + (end ? 1 : 0);
	}

	return false;
}
#endif

static bool bif_access_file_2(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,atom);
	char *filename;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	int amode = R_OK;

	if (!CMP_STRING_TO_CSTR(q, p2, "read"))
		amode = R_OK;
	else if (!CMP_STRING_TO_CSTR(q, p2, "write"))
		amode = W_OK;
	else if (!CMP_STRING_TO_CSTR(q, p2, "append"))
		amode = W_OK;
	else if (!CMP_STRING_TO_CSTR(q, p2, "execute") || !CMP_STRING_TO_CSTR(q, p2, "search"))
		amode = X_OK;
	else if (!CMP_STRING_TO_CSTR(q, p2, "exist"))	// as in SWI, with search: tested below, they were a domain_error
		amode = F_OK;
	else if (!CMP_STRING_TO_CSTR(q, p2, "none")) {
		TPL_free(filename);
		return true;
	} else {
		TPL_free(filename);
		return throw_error(q, p2, p2_ctx, "domain_error", "mode");
	}

	struct stat st = {0};
	int status = stat(filename, &st);

	if (status && (!CMP_STRING_TO_CSTR(q, p2, "read") || !CMP_STRING_TO_CSTR(q, p2, "exist") || !CMP_STRING_TO_CSTR(q, p2, "execute") || !CMP_STRING_TO_CSTR(q, p2, "search") || !CMP_STRING_TO_CSTR(q, p2, "none"))) {
		TPL_free(filename);
		return false;
	}

	if ((amode == F_OK) || (!CMP_STRING_TO_CSTR(q, p2, "search") && !S_ISDIR(st.st_mode))) {
		TPL_free(filename);
		return amode == F_OK;
	}

	if (status && (!CMP_STRING_TO_CSTR(q, p2, "write") || !CMP_STRING_TO_CSTR(q, p2, "append"))) {
		TPL_free(filename);
		return true;
	}

#ifdef _WIN32
	// access() takes X_OK as mere existence there, so directories (searchable) and PATHEXT files stand in for it.
	if (amode == X_OK) {
		bool ok = S_ISDIR(st.st_mode) || win_executable_ext(filename);
		TPL_free(filename);
		return ok;
	}
#endif

	int ok = !access(filename, amode);

#ifdef S_IXUSR
	// Root passes access(X_OK) on a file without execute bits on illumos, though nothing can run it.
	if (ok && (amode == X_OK) && !S_ISDIR(st.st_mode) && !(st.st_mode & (S_IXUSR|S_IXGRP|S_IXOTH)))
		ok = 0;
#endif

	TPL_free(filename);
	return ok;
}

static bool bif_exists_file_1(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	char *filename;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	struct stat st = {0};

	if (stat(filename, &st)) {
		TPL_free(filename);
		return false;
	}

	TPL_free(filename);

	if ((st.st_mode & S_IFMT) != S_IFREG)
		return false;

	return true;
}

#if TPL_FEATURE_FILESYSTEM
static bool bif_directory_files_2(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,var);
	char *filename;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	struct stat st = {0};

	if (stat(filename, &st)) {
		TPL_free(filename);
		return throw_error(q, p1, p1_ctx, "existence_error", "directory");
	}

	DIR *dirp = opendir(filename);

	if (!dirp) {
		TPL_free(filename);
		return throw_error(q, p1, p1_ctx, "existence_error", "directory");
	}

	struct dirent *dire;
	bool first = true;
	cell tmp;

	// readdir() can return NULL at once, e.g. EOVERFLOW on 32-bit without large-file offsets
	while (errno = 0, (dire = readdir(dirp)) != NULL) {
		if (is_string(p1))
			make_string(&tmp, dire->d_name);
		else
			make_cstring(&tmp, dire->d_name);

		if (first)
			allocate_list(q, &tmp);
		else
			append_list(q, &tmp);

		first = false;
	}

	bool failed = errno != 0;
	closedir(dirp);
	TPL_free(filename);

	if (failed) {
		abandon_list_made(q);
		return throw_error(q, p1, p1_ctx, "existence_error", "directory");
	}

	if (first) {
		make_atom(&tmp, g_nil_s);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	cell *l = end_list_made(q);
	bool ok = unify(q, p2, p2_ctx, l, q->st.cur_ctx);
	return ok;
}
#endif

static bool bif_delete_file_1(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	char *filename;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	struct stat st = {0};

	if (stat(filename, &st)) {
		TPL_free(filename);
		return throw_error(q, p1, p1_ctx, "existence_error", "file");
	}

	int err = remove(filename);

	// POSIX remove() takes an empty directory too; Windows' does not, nor WASI's on a macOS host.
	if (err && S_ISDIR(st.st_mode))
		err = rmdir(filename);

	TPL_free(filename);

	if (err)
		return throw_error(q, p1, p1_ctx, "permission_error", "delete,file");

	return true;
}

static bool bif_rename_file_2(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,source_sink);
	char *filename1, *filename2;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename1 = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename1 = DUP_STRING(q, p1);

	if (is_iso_list(p2)) {
		size_t len = scan_is_chars_list(q, p2, p2_ctx, true);

		if (!len) {
			TPL_free(filename1);
			return throw_error(q, p2, p2_ctx, "type_error", "atom");
		}

		filename2 = chars_list_to_string(q, p2, p2_ctx);
	} else
		filename2 = DUP_STRING(q, p2);

	struct stat st = {0};

	if (stat(filename1, &st)) {
		TPL_free(filename1);
		TPL_free(filename2);
		return throw_error(q, p1, p1_ctx, "existence_error", "file");
	}

	bool ok = !rename(filename1, filename2);
	TPL_free(filename1);
	TPL_free(filename2);
	return ok ? true : false;
}

static bool bif_copy_file_2(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,source_sink);
	char *filename1, *filename2;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename1 = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename1 = DUP_STRING(q, p1);

	if (is_iso_list(p2)) {
		size_t len = scan_is_chars_list(q, p2, p2_ctx, true);

		if (!len) {
			TPL_free(filename1);
			return throw_error(q, p2, p2_ctx, "type_error", "atom");
		}

		filename2 = chars_list_to_string(q, p2, p2_ctx);
	} else
		filename2 = DUP_STRING(q, p2);

	FILE *fp1 = tpl_fopen(filename1, "rb");

	if (!fp1) {
		TPL_free(filename1);
		TPL_free(filename2);
		return throw_error(q, p1, p1_ctx, "existence_error", "file");
	}

	TPL_free(filename1);
	FILE *fp2 = tpl_fopen(filename2, "wb");

	if (!fp2) {
		fclose(fp1);
		TPL_free(filename2);
		return throw_error(q, p2, p2_ctx, "permission_error", "file");
	}

	TPL_free(filename2);
	char buffer[1024];
	size_t n;

	while ((n = fread(buffer, 1, sizeof(buffer), fp1)) > 0) {
		if (fwrite(buffer, 1, n, fp2) != n) {
			fclose(fp2);
			fclose(fp1);
			return throw_error(q, p2, p2_ctx, "system_error", "file");
		}
	}

	fclose(fp2);

	if (!feof(fp1)) {
		fclose(fp1);
		return throw_error(q, p1, p1_ctx, "system_error", "file");
	}

	fclose(fp1);
	return true;
}

static bool bif_time_file_2(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,var);
	char *filename;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	struct stat st = {0};

	if (stat(filename, &st)) {
		TPL_free(filename);
		return throw_error(q, p1, p1_ctx, "existence_error", "file");
	}

	TPL_free(filename);
	cell tmp;
	make_float(&tmp, st.st_mtime);
	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_size_file_2(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	GET_NEXT_ARG(p2,integer_or_var);
	char *filename;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	struct stat st = {0};

	if (stat(filename, &st)) {
		TPL_free(filename);
		return throw_error(q, p1, p1_ctx, "existence_error", "file");
	}

	TPL_free(filename);
	cell tmp;
	make_int(&tmp, st.st_size);
	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}

static bool bif_exists_directory_1(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	char *filename;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	struct stat st = {0};

	if (stat(filename, &st)) {
		TPL_free(filename);
		return false;
	}

	TPL_free(filename);

	if ((st.st_mode & S_IFMT) != S_IFDIR)
		return false;

	return true;
}

static bool bif_make_directory_1(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	char *filename;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	struct stat st = {0};

	if (!stat(filename, &st)) {
		TPL_free(filename);
		return throw_error(q, p1, p1_ctx, "existence_error", "file");
	}

	if (mkdir(filename, 0777)) {
		TPL_free(filename);
		return throw_error(q, p1, p1_ctx, "permission_error", "file");
	}

	TPL_free(filename);
	return true;
}

static bool is_path_sep(int ch)
{
#ifdef _WIN32
	return (ch == '/') || (ch == '\\');
#else
	return ch == '/';
#endif
}

static bool bif_make_directory_path_1(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	char *filename;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	struct stat st = {0};
	char *ptr = *filename ? filename + 1 : filename;

#ifdef _WIN32
	// A drive or //server/share prefix is never made, and stat() and mkdir() refuse it on its own.

	if (isalpha((unsigned char)filename[0]) && (filename[1] == ':'))
		ptr = filename + 2 + (is_path_sep(filename[2]) ? 1 : 0);
	else if (is_path_sep(filename[0]) && is_path_sep(filename[1])) {
		ptr = filename + 2;

		for (int parts = 0; *ptr && (parts < 2); ptr++) {
			if (is_path_sep(*ptr))
				parts++;
		}
	}
#endif

	for (; *ptr; ptr++) {
		if (is_path_sep(*ptr) && !is_path_sep(ptr[-1])) {
			char sep = *ptr;
			*ptr = '\0';

			if (stat(filename, &st)) {
				if (mkdir(filename, 0777) && (errno != EEXIST)) {
					TPL_free(filename);
					return throw_error(q, p1, p1_ctx, "permission_error", "directory");
				}
			}

			*ptr = sep;
		}
	}

	if (!stat(filename, &st)) {
		TPL_free(filename);

		if (!S_ISDIR(st.st_mode))
			return throw_error(q, p1, p1_ctx, "existence_error", "file");

		return true;
	}

	if (mkdir(filename, 0777) && (errno != EEXIST)) {
		TPL_free(filename);
		return throw_error(q, p1, p1_ctx, "permission_error", "directory");
	}

	TPL_free(filename);
	return true;
}

static bool bif_delete_directory_1(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	char *filename;

	if (is_iso_list(p1)) {
		size_t len = scan_is_chars_list(q, p1, p1_ctx, true);

		if (!len)
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	struct stat st = {0};

	if (stat(filename, &st) || !S_ISDIR(st.st_mode)) {
		TPL_free(filename);
		return throw_error(q, p1, p1_ctx, "existence_error", "directory");
	}

	if (rmdir(filename)) {
		TPL_free(filename);
		return throw_error(q, p1, p1_ctx, "permission_error", "delete,directory");
	}

	TPL_free(filename);
	return true;
}

static bool bif_working_directory_2(query *q)
{
	GET_FIRST_ARG(p_old,var);
	GET_NEXT_ARG(p_new,atom_or_list_or_var);
	char tmpbuf[PATH_MAX], tmpbuf2[PATH_MAX];
	char *oldpath = getcwd(tmpbuf, sizeof(tmpbuf));

	if (!oldpath)	// FIX: getcwd may fail
		return throw_error(q, p_old, p_old_ctx, "system_error", "getcwd");

	tpl_prolog_path(oldpath);
	snprintf(tmpbuf2, sizeof(tmpbuf2), "%s/", oldpath);
	oldpath = tmpbuf2;
	cell tmp;
	make_string(&tmp, oldpath);

	if (is_atom_or_list(p_new)) {
		char *filename;

		if (is_iso_list(p_new)) {
			size_t len = scan_is_chars_list(q, p_new, p_new_ctx, true);

			if (!len) {
				unshare_cell(&tmp);
				return throw_error(q, p_new, p_new_ctx, "type_error", "atom");
			}

			filename = chars_list_to_string(q, p_new, p_new_ctx);
		} else
			filename = DUP_STRING(q, p_new);

		if (chdir(filename)) {
			TPL_free(filename);	// FIX: free filename on chdir failure
			unshare_cell(&tmp);
			return throw_error(q, p_new, p_new_ctx, "existence_error", "path");
		}

		TPL_free(filename);
	}

	bool ok = unify(q, p_old, p_old_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_chdir_1(query *q)
{
	GET_FIRST_ARG(p1,source_sink);
	char *filename;

	if (is_iso_list(p1)) {
		filename = chars_list_to_string(q, p1, p1_ctx);
	} else
		filename = DUP_STRING(q, p1);

	bool ok = !chdir(filename);
	TPL_free(filename);
	return ok;
}

// read_string/3,5 take characters as get_char/2 would: one held back, then the rest of the line the parser
// read, then the bytes a task's read cut short kept (see tpl_getline_task()), then the stream, a file under one
// lock and a socket by retry_getc(). Ill-formed UTF-8 reads as U+FFFD, as in '$get_chars'/3; binary gives octets.

typedef struct {
	query *q;
	stream *str;
	FILE *locked;						// a file's lock, held for the read, see TPL_FLOCK
	char *part, *data, *seps, *pads;	// all owned, freed by rs_free()
	size_t part_len, part_off, len, size;
	unsigned char cur[MAX_BYTES_PER_CODEPOINT];	// the bytes of the character being read
	unsigned cur_len;
	int last;
} rs_read;

static void rs_unlock(rs_read *r)
{
	if (r->locked)
		TPL_FUNLOCK(r->locked);

	r->locked = NULL;
}

static void rs_free(rs_read *r)
{
	rs_unlock(r);
	TPL_free(r->part);
	TPL_free(r->data);
	TPL_free(r->seps);
	TPL_free(r->pads);
}

static bool rs_start(query *q, rs_read *r, stream *str, cell *pstr)
{
	if (strcmp(str->mode, "read") && strcmp(str->mode, "update"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "input,stream");

	r->q = q;
	r->str = str;
	r->last = EOF;
	r->len = 0;
	r->size = 256;
	r->data = TPL_malloc(r->size);
	CHECKED(r->data);

	if (str->line_part) {
		r->part = str->line_part;
		r->part_len = str->line_part_len;
		str->line_part = NULL;
		str->line_part_len = 0;
	}

	if (stream_is_tty(str, str->fp) && !str->did_getc && !stream_has_unget(str) && !buffered_left(str) && !r->part) {
		fprintf(str->fp_out, "%s", PROMPT);
		fflush(str->fp_out);
	}

	if (!str->is_string && !str->is_socket && str->fp_in) {
		r->locked = str->fp_in;
		TPL_FLOCK(r->locked);
		errno = 0;
	}

	return true;
}

// A byte of the kept part, else of the stream, also kept in cur so a character cut short can be put back whole.

static int rs_byte(void *p)
{
	rs_read *r = p;
	int ch;

	if (r->part_off < r->part_len)
		ch = (unsigned char)r->part[r->part_off++];
	else if (r->locked)
		ch = TPL_GETC_UNLOCKED(r->locked);
	else {
		struct retry_ctx_ ctx = { r->q, r->str };
		ch = retry_getc(&ctx);
	}

	if ((ch != EOF) && (r->cur_len < sizeof(r->cur)))
		r->cur[r->cur_len++] = (unsigned char)ch;

	return ch;
}

// The next character, or EOF at the end or, in a task, for want of a byte.

static int rs_getc(rs_read *r)
{
	stream *str = r->str;
	int ch;

	if (stream_has_unget(str)) {
		ch = stream_unget_ch(str);
		stream_clear_unget(str);
	} else if (!str->binary && buffered_left(str)) {
		const char **src = (const char**)&str->p->srcptr;
		ch = !**src ? ((*src)++, 0) : get_char_utf8_strict(src);
	} else {
		bool kept = r->part_off < r->part_len;	// its lines counted when this read first took it
		r->cur_len = 0;
		ch = str->binary ? rs_byte(r) : xgetc_utf8(rs_byte, r);

		if ((ch != EOF) && r->q->is_task && !stream_eof(str) && stream_error(str))
			ch = EOF;							// cut short, kept in cur

		if (ch == EOF) {
			rs_unlock(r);
			return EOF;
		}

		if (kept)
			return ch == UTF8_INVALID ? REPLACEMENT_CHAR : ch;
	}

	if ((ch == '\n') && str->p)
		str->p->line_num++;

	return ch == UTF8_INVALID ? REPLACEMENT_CHAR : ch;
}

// At EOF from rs_getc(): -1 at the end of the input, else what the builtin returns. A task yields for more, with
// what it read so far kept on the stream as a line cut short is, to be read again on its retry.

static int rs_eof(query *q, rs_read *r)
{
	stream *str = r->str;

	if (errno == EINTR) {
		stream_clearerr(str);
		return throw_read_timeout(q, str);
	}

	if (q->is_task && !stream_eof(str) && stream_error(str)) {
		stream_clearerr(str);

		if (r->len + r->cur_len) {
			str->line_part_len = r->len + r->cur_len;
			str->line_part = TPL_malloc(str->line_part_len);
			ENSURE(str->line_part);
			memcpy(str->line_part, r->data, r->len);
			memcpy(str->line_part + r->len, r->cur, r->cur_len);
		}

		return do_yield_on_read(q, str);
	}

	stream_clearerr(str);
	return -1;
}

static bool rs_put(query *q, rs_read *r, int ch)
{
	if ((r->len + MAX_BYTES_PER_CODEPOINT + 1) >= r->size) {
		char *tmp = TPL_realloc(r->data, r->size * 2);
		CHECKED(tmp);
		r->data = tmp;
		r->size *= 2;
	}

	if (r->str->binary)
		r->data[r->len++] = (char)ch;
	else
		r->len += put_char_utf8(r->data + r->len, ch);

	return true;
}

// Puts back what a cut short read kept that this one did not reach, whether or not its string unifies.

static void rs_done(rs_read *r)
{
	stream *str = r->str;

	if (r->part_off < r->part_len) {
		str->line_part_len = r->part_len - r->part_off;
		str->line_part = TPL_malloc(str->line_part_len);
		ENSURE(str->line_part);
		memcpy(str->line_part, r->part + r->part_off, str->line_part_len);
	}

	str->did_getc = (r->last != EOF) && (r->last != '\n');
}

// A binary stream's octets are the characters of those codes, as in SWI-Prolog: as a byte string they were octets
// only to a list walk, and string_codes/2, string_length/2 and the rest read them as UTF-8.

static bool rs_string(query *q, rs_read *r, cell *p, pl_ctx p_ctx, size_t len)
{
	char *text = r->data;
	cell tmp;

	if (!len) {
		make_atom(&tmp, g_nil_s);
		return unify(q, p, p_ctx, &tmp, q->st.cur_ctx);
	}

	if (r->str->binary) {
		size_t high = 0;

		for (size_t i = 0; i < len; i++)
			high += (unsigned char)r->data[i] >= 0x80;

		if (high) {
			text = TPL_malloc(len + high + 1);
			CHECKED(text);
			size_t n = 0;

			for (size_t i = 0; i < len; i++)
				n += put_char_utf8(text + n, (unsigned char)r->data[i]);

			len = n;
		}
	}

	make_stringn(&tmp, text, len);

	if (text != r->data)
		TPL_free(text);

	bool ok = unify(q, p, p_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

// Up to max characters, counted. -1 once they are read, else what the builtin returns, with r freed.

static int rs_text(query *q, rs_read *r, stream *str, cell *pstr, size_t max, size_t *count)
{
	bool ok = rs_start(q, r, str, pstr);

	while (ok && !q->did_throw && (*count < max)) {
		int ch = rs_getc(r);

		if (ch == EOF) {
			int res = rs_eof(q, r);

			if (res >= 0) {
				rs_free(r);
				return res;
			}

			break;
		}

		ok = rs_put(q, r, ch);
		r->last = ch;
		(*count)++;
	}

	if (!ok || q->did_throw) {
		rs_free(r);
		return ok;
	}

	rs_done(r);
	return -1;
}

// load_files(Id, [stream(S)]), as in SWI: the rest of S is the source called Id, a path or not, in place of what was
// loaded as that. It is read first, so a task can wait for it. S stays open, at its end.

static bool load_from_stream(query *q, cell *p1, pl_ctx p1_ctx, cell *pstr)
{
	module *m = running_module(q);
	uint32_t mid = q->st.mid;

	if (is_var(p1))
		return throw_error(q, p1, p1_ctx, "instantiation_error", "source_sink");

	if (is_compound(p1) && !is_iso_list(p1) && (get_arity(p1) == 2) && !CMP_STRING_TO_CSTR(q, p1, ":")) {
		cell *mod = deref(q, p1+1, p1_ctx);
		cell *id = deref(q, p1+2, p1_ctx);

		if (!is_atom(mod) || !is_atom(id))
			return throw_error(q, p1, p1_ctx, "type_error", "atom");

		m = module_need_of(q->pl, mod);
		CHECKED(m);
		mid = m->id;
		p1 = id;
	}

	if (!is_atom(p1))
		return throw_error(q, p1, p1_ctx, "type_error", "atom");

	if (is_module_gone(m, mid))
		return throw_module_gone(q);

	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];

	if (str->binary) {
		cell tmp;
		make_int(&tmp, n);
		tmp.flags |= FLAG_INT_STREAM;
		return throw_error(q, &tmp, q->st.cur_ctx, "permission_error", "input,binary_stream");
	}

	rs_read r = {0};
	size_t count = 0;
	int res = rs_text(q, &r, str, pstr, SIZE_MAX, &count);

	if (res >= 0)
		return res;

	r.data[r.len] = '\0';					// rs_put() leaves room

	if (strlen(r.data) != r.len) {			// a NUL would end it
		rs_free(&r);
		return throw_error(q, p1, p1_ctx, "syntax_error", "illegal_character");
	}

	char *id = DUP_STRING(q, p1);
	module *m2 = load_stream(m, r.data, id);
	TPL_free(id);
	rs_free(&r);
	import_module_file(m, mid, m2);
	return loaded_into(q, m, mid, true);
}

// Length characters, fewer at the end, or all to the end, counted: read_string/3 and get_n_chars/3.

static bool do_read_string(query *q, cell *pstr, cell *p1, pl_ctx p1_ctx, cell *p2, pl_ctx p2_ctx)
{
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	size_t max = is_smallint(p1) ? (size_t)get_smallint(p1) : SIZE_MAX, count = 0;

	if (!max) {
		cell tmp;
		make_atom(&tmp, g_nil_s);
		return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	}

	rs_read r = {0};
	int res = rs_text(q, &r, str, pstr, max, &count);

	if (res >= 0)
		return res;

	bool ok = true;

	if (is_var(p1)) {
		cell tmp;
		make_uint(&tmp, count);
		ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	}

	ok = ok && rs_string(q, &r, p2, p2_ctx, r.len);
	rs_free(&r);
	return ok;
}

// read_string(+Stream, ?Length, -String)

static bool bif_read_string_3(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	GET_NEXT_ARG(p1,integer_or_var);
	GET_NEXT_ARG(p2,any);

	if (is_negative(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "not_less_than_zero");

	return do_read_string(q, pstr, p1, p1_ctx, p2, p2_ctx);
}

// '$get_chars'(+Stream, ?Length, -Chars), get_n_chars/3 of library(charsio): as read_string/3, but a negative
// Length fails. It read only the stream, after a held-back character, and lost what read/1 had read of the line.

static bool bif_sys_get_chars_3(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	GET_NEXT_ARG(p1,integer_or_var);
	GET_NEXT_ARG(p2,var);

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	if (is_negative(p1))
		return false;

	return do_read_string(q, pstr, p1, p1_ctx, p2, p2_ctx);
}

// The characters of any text, an atom, a string or a list of characters or codes, copied to *buf.

static bool rs_char_set(query *q, cell *p, pl_ctx p_ctx, char **buf, size_t *len)
{
	if (is_var(p))
		return throw_error(q, p, p_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

	if (is_nil(p)) {
		*buf = TPL_strdup("");
		CHECKED(*buf);
		*len = 0;
		return true;
	}

	if (is_atom(p) || is_string(p)) {
		*buf = dup_text(q->pl, p, len);
		CHECKED(*buf);
		return true;
	}

	if (is_list(p) && !is_cyclic_term(q, p, p_ctx)) {
		bool has_var = false, is_partial = false;
		size_t n = scan_is_chars_list2(q, p, p_ctx, true, &has_var, &is_partial);

		if (has_var || is_partial)
			return throw_error(q, p, p_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

		if (n) {
			*buf = chars_list_to_string(q, p, p_ctx);
			CHECKED(*buf);
			*len = strlen(*buf);
			return true;
		}
	}

	return throw_error(q, p, p_ctx, "type_error", "string");
}

// read_string(+Stream, +SepChars, +PadChars, -Sep, -String): to the first of SepChars, or the end when Sep is -1,
// with PadChars skipped before and dropped after, as split_string/4 splits.

static bool bif_read_string_5(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	GET_NEXT_ARG(p1,any);
	GET_NEXT_ARG(p2,any);
	GET_NEXT_ARG(p3,any);
	GET_NEXT_ARG(p4,any);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	rs_read r = {0};
	size_t seps_len = 0, pads_len = 0, end = 0;
	bool ok = rs_char_set(q, p1, p1_ctx, &r.seps, &seps_len);

	if (ok && !q->did_throw)
		ok = rs_char_set(q, p2, p2_ctx, &r.pads, &pads_len);

	if (ok && !q->did_throw)
		ok = rs_start(q, &r, str, pstr);

	bool skipping = true;
	int sep = EOF;

	while (ok && !q->did_throw) {
		int ch = rs_getc(&r);

		if (ch == EOF) {
			int res = rs_eof(q, &r);

			if (res >= 0) {
				rs_free(&r);
				return res;
			}

			break;
		}

		r.last = ch;

		if (skipping && char_in_set(r.pads, pads_len, ch))
			continue;

		skipping = false;

		if (char_in_set(r.seps, seps_len, ch)) {
			sep = ch;
			break;
		}

		ok = rs_put(q, &r, ch);

		if (!char_in_set(r.pads, pads_len, ch))
			end = r.len;
	}

	if (!ok || q->did_throw) {
		rs_free(&r);
		return ok;
	}

	rs_done(&r);
	cell tmp;
	make_int(&tmp, sep);
	ok = unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx) && rs_string(q, &r, p4, p4_ctx, end);
	rs_free(&r);
	return ok;
}

// Moves a held-back character onto the end of str->data, as the bytes it took on the stream. It was put at the
// front, over a partial read kept across a task's yield.

static void unget_into_data(stream *str)
{
	if (!stream_has_unget(str))
		return;

	char *dst = str->data + str->data_len;

	if (str->binary) {
		*dst = (char)stream_unget_ch(str);
		str->data_len++;
	} else
		str->data_len += put_char_utf8(dst, stream_unget_ch(str));

	stream_clear_unget(str);
}

static bool bif_sys_bread_3(query *q)
{
	GET_FIRST_ARG(pstr,input_stream_or_alias);
	GET_NEXT_ARG(p1,integer_or_var);
	GET_NEXT_ARG(p2,var);
	int n = get_input_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	size_t len;

	if (is_bigint(p1))
		return throw_error(q, p1, p1_ctx, "domain_error", "small_integer_range");

	// str->data holds a partial read across a task's yields below, so a
	// second query arriving mid-read would append to - and mis-size - the
	// first one's buffer: the `Want - data_len` remaining-length is
	// unsigned, so a shorter second request underflows it into a huge
	// read straight past the end of that buffer. Two readers on one
	// stream have no coherent meaning anyway, so refuse rather than
	// corrupt. Writers are different, and allowed - see write_out().
	if (str->data && (str->data_owner != q))
		return throw_error(q, pstr, pstr_ctx, "permission_error", "input,busy_stream");

	str->data_owner = q;

	if (is_integer(p1) && is_positive(p1)) {
		// A partial read kept for a task's retry is grown to this count: one sized for a smaller count was overrun

		const size_t want = (size_t)get_smallint(p1);

		if (!str->data || (str->alloc_nbytes < want)) {
			char *tmp = TPL_realloc(str->data, want+MAX_BYTES_PER_CODEPOINT+1);
			CHECKED(tmp);

			if (!str->data)
				str->data_len = 0;

			str->data = tmp;
			str->alloc_nbytes = want;
		}

		unget_into_data(str);

		for (;;) {
			// A held-back character may already be longer than the count, and len would wrap.

			if (str->data_len >= (size_t)get_smallint(p1))
				break;

			len = get_smallint(p1) - str->data_len;
			size_t nbytes = tpl_read(str->data+str->data_len, len, str);

			if (errno == EINTR) {			// dropped, as the other counts drop theirs
				stream_clearerr(str);
				TPL_free(str->data);
				str->data = NULL;
				return throw_read_timeout(q, str);
			}

			str->data_len += nbytes;
			str->data[str->data_len] = '\0';

			if (nbytes == len)
				break;

			if (stream_eof(str)) {
				stream_clearerr(str);
				TPL_free(str->data);
				str->data = NULL;
				return false;
			}

			if (q->is_task) {
				stream_clearerr(str);
				return do_yield_on_read(q, str);
			}

			// A non-task socket is non-blocking now (see bif_net.c), so a
			// short, non-EOF read here is routinely just EAGAIN - nothing
			// more arrived *yet* - not a real error. Without this, the
			// loop above spins at full CPU re-issuing tpl_read() until
			// data shows up, instead of waiting for it: this predicate
			// backs library(http)'s Content-Length and chunked body
			// reads, both of which pass a real positive Len and hit this
			// path on every ordinary POST/PUT or chunked response.
			if (stream_error(str) && ((errno == EAGAIN) || (errno == EWOULDBLOCK))) {
				stream_clearerr(str);

				if (!tpl_wait_fd_readable(q, stream_fileno(str), str)) {
					TPL_free(str->data);
					str->data = NULL;
					return throw_read_timeout(q, str);	// errno == EINTR
				}
			}
		}

		cell tmp;
		make_stringn(&tmp, str->data, str->data_len);
		bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		TPL_free(str->data);
		str->data = NULL;
		return ok;
	}

	if (is_integer(p1)) {
		if (!str->data) {
			str->data = TPL_malloc((str->alloc_nbytes=1024)+1);
			CHECKED(str->data);
			str->data_len = 0;
		}

		unget_into_data(str);

		// After any held-back character: this read started at the front of data, over it.

		size_t room = str->alloc_nbytes > str->data_len ? str->alloc_nbytes - str->data_len : 0;
		size_t nbytes = tpl_read(str->data+str->data_len, room, str);

		if (errno == EINTR) {
			stream_clearerr(str);
			TPL_free(str->data);
			str->data = NULL;
			return throw_read_timeout(q, str);
		}

		str->data_len += nbytes;
		str->data[str->data_len] = '\0';
		str->data = TPL_realloc(str->data, str->data_len+1);
		CHECKED(str->data);
		cell tmp;
		make_stringn(&tmp, str->data, str->data_len);
		bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
		unshare_cell(&tmp);
		TPL_free(str->data);
		str->data = NULL;
		return ok;
	}

	if (!str->data) {
		str->data = TPL_malloc((str->alloc_nbytes=1024)+1);
		CHECKED(str->data);
		str->data_len = 0;
	}

	unget_into_data(str);

	for (;;) {
		if (str->data_len >= str->alloc_nbytes) {	// full, or over with a held-back character: len wrapped
			char *tmp = TPL_realloc(str->data, (str->alloc_nbytes = (str->data_len * 2) + 1024) + MAX_BYTES_PER_CODEPOINT + 1);
			CHECKED(tmp);
			str->data = tmp;
		}

		size_t len = str->alloc_nbytes - str->data_len;
		size_t nbytes = tpl_read(str->data+str->data_len, len, str);

		if (errno == EINTR) {
			stream_clearerr(str);
			TPL_free(str->data);
			str->data = NULL;
			return throw_read_timeout(q, str);
		}

		str->data_len += nbytes;
		str->data[str->data_len] = '\0';

		if (stream_eof(str))
			break;

		// A non-blocking socket reads zero on EAGAIN long before EOF.
		if (!nbytes && stream_error(str) && ((errno == EAGAIN) || (errno == EWOULDBLOCK))) {
			stream_clearerr(str);

			if (q->is_task)
				return do_yield_on_read(q, str);

			if (!tpl_wait_fd_readable(q, stream_fileno(str), str)) {
				TPL_free(str->data);
				str->data = NULL;
				return throw_read_timeout(q, str);
			}

			continue;
		}

		if (!nbytes)
			break;
	}

	cell tmp1;
	make_int(&tmp1, str->data_len);
	unify(q, p1, p1_ctx, &tmp1, q->st.cur_ctx);
	cell tmp2;

	if (str->data_len)
		make_stringn(&tmp2, str->data, str->data_len);
	else
		make_atom(&tmp2, g_nil_s);

	bool ok = unify(q, p2, p2_ctx, &tmp2, q->st.cur_ctx);
	unshare_cell(&tmp2);
	TPL_free(str->data);
	str->data = NULL;
	return ok;
}

static bool bif_sys_bwrite_2(query *q)
{
	GET_FIRST_ARG(pstr,output_stream_or_alias);
	GET_NEXT_ARG(p1,atom);
	int n = get_output_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	return write_or_throw(q, str, C_STR(q, p1), C_STRLEN(q, p1), false);
}

static bool bif_sys_readline_2(query *q)
{
	GET_FIRST_ARG(p1,string);
	GET_NEXT_ARG(p2,var);
	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];
	char *s = history_readline_eol(q->pl, C_STR(q, p1), '.');
	if (!s) return false;
	cell tmp;
	make_string(&tmp, s);
	TPL_free(s);
	bool ok = unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_sys_put_chars_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];

	if (resuming_write(q))
		return write_or_throw(q, str, NULL, 0, false);

	if (is_cstring(p1)) {
		CHECKED(str->binary || plain_text(q, &p1));		// a byte is a character
		const char *src = C_STR(q, p1);
		size_t len = C_STRLEN(q, p1);
		return write_or_throw(q, str, src, len, false);
	} else if ((scan_is_chars_list(q, p1, p1_ctx, true)) > 0) {
		char *src = chars_list_to_string(q, p1, p1_ctx);
		bool ok = write_or_throw(q, str, src, strlen(src), false);
		TPL_free(src);
		return ok;
	} else if (is_nil(p1)) {
		;
	} else
		return throw_error(q, p1, p1_ctx, "type_error", "cchars");

	return true;
}

static bool bif_sys_put_chars_2(query *q)
{
	GET_FIRST_ARG(pstr,output_stream_or_alias);
	int n = get_output_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,list_or_nil);

	if (resuming_write(q))
		return write_or_throw(q, str, NULL, 0, false);

	if (is_cstring(p1)) {
		CHECKED(str->binary || plain_text(q, &p1));		// a byte is a character
		const char *src = C_STR(q, p1);
		size_t len = C_STRLEN(q, p1);
		return write_or_throw(q, str, src, len, false);
	} else if ((scan_is_chars_list(q, p1, p1_ctx, true)) > 0) {
		char *src = chars_list_to_string(q, p1, p1_ctx);
		bool ok = write_or_throw(q, str, src, strlen(src), false);
		TPL_free(src);
		return ok;
	} else if (is_nil(p1)) {
		;
	} else
		return throw_error(q, p1, p1_ctx, "type_error", "chars");

	return true;
}

// The capture a write to str by q lands in: q's or that of whoever q writes for, see out_of, innermost first.

static capture *find_capture(query *q, stream *str)
{
	for (; q; q = q->out_of) {
		for (capture *c = q->captures; c; c = c->prev) {
			if ((c->str == str) && (c->gen == str->gen))
				return c;
		}

		capture *c = q->inherited;

		if (c && (c->str == str) && (c->gen == str->gen))
			return c;
	}

	return NULL;
}

bool is_captured(query *q, stream *str)
{
	return find_capture(q, str) != NULL;
}

static void lock_capture(capture *c)
{
	if (c->shared)
		acquire_lock(&c->guard);
}

static void unlock_capture(capture *c)
{
	if (c->shared)
		release_lock(&c->guard);
}

static void unref_capture(capture *c)
{
	lock_capture(c);
	bool last = !--c->refs;
	unlock_capture(c);

	if (!last)
		return;

	if (c->shared)
		deinit_lock(&c->guard);

	SB_free(c->sb);
	TPL_free(c);
}

// Write to str, or into its capture; one that has ended, as a thread's creator's can, takes no more.

size_t stream_write(query *q, const void *ptr, size_t nbytes, stream *str)
{
	stream_hold_str(q, str);
	capture *c = find_capture(q, str);

	if (c) {
		lock_capture(c);
		bool ok = !c->ended;

		if (ok) {
			SB_fwrite(c->sb, ptr, nbytes);

			if (nbytes)
				c->mid_line = ((const char*)ptr)[nbytes-1] != '\n';
		}

		unlock_capture(c);

		if (ok)
			return nbytes;
	}

	size_t n = tpl_write(ptr, nbytes, str);

	if (n)
		str->mid_line = ((const char*)ptr)[n-1] != '\n';

	return n;
}

// Whether what was last written to str, or to what captures it, ended other than with a newline.

bool stream_mid_line(query *q, stream *str)
{
	capture *c = find_capture(q, str);

	if (!c)
		return str->mid_line;

	lock_capture(c);
	bool mid_line = c->mid_line;
	unlock_capture(c);
	return mid_line;
}

// For a thread made by q: it writes into what q's current output is captured by, as in SWI.

capture *inherit_capture(query *q)
{
	capture *c = find_capture(q, &q->pl->streams[q->pl->current_output]);

	if (!c)
		return NULL;

	if (!c->shared) {					// so still q's thread's alone
		init_lock(&c->guard);
		c->shared = true;
	}

	lock_capture(c);
	c->refs++;
	unlock_capture(c);
	return c;
}

bool begin_capture(query *q, stream *str)
{
	capture *c = TPL_malloc(sizeof(capture));

	if (!c)
		return throw_error(q, q->st.instr, q->st.cur_ctx, "resource_error", "memory");

	c->str = str;
	c->gen = str->gen;
	c->refs = 1;
	c->shared = c->ended = c->mid_line = false;
	SB_init(c->sb);
	c->prev = q->captures;
	q->captures = c;
	return true;
}

// The innermost capture, unlinked, or NULL when unpaired; the goal may have changed current output since.

static capture *pop_capture(query *q)
{
	capture *c = q->captures;

	if (c)
		q->captures = c->prev;

	return c;
}

// Those a query ends with, its goal never having reached the cleanup, and any it inherited.

void free_captures(query *q)
{
	while (q->captures) {
		capture *c = pop_capture(q);
		lock_capture(c);
		c->ended = true;
		unlock_capture(c);
		unref_capture(c);
	}

	if (q->inherited) {
		unref_capture(q->inherited);
		q->inherited = NULL;
	}
}

// End the innermost capture and write its text to what it captured.

bool end_capture_to_stream(query *q)
{
	capture *c = pop_capture(q);
	bool ok = write_or_throw(q, c->str, SB_cstr(c->sb), SB_strlen(c->sb), true);
	unref_capture(c);
	return ok;
}

// End the innermost capture and unify its text: as characters, none is [] where make_stringn() would give ''.

static bool end_capture(query *q, cell *p1, pl_ctx p1_ctx, bool as_chars)
{
	capture *c = pop_capture(q);
	const char *src = "";
	size_t len = 0;
	cell tmp;

	if (c) {
		lock_capture(c);
		c->ended = true;
		src = SB_cstr(c->sb);
		len = SB_strlen(c->sb);
	}

	if (!as_chars)
		make_cstringn(&tmp, src, len);
	else if (len)
		make_stringn(&tmp, src, len);
	else
		make_atom(&tmp, g_nil_s);

	if (c) {
		unlock_capture(c);
		unref_capture(c);
	}

	bool ok = unify(q, p1, p1_ctx, &tmp, q->st.cur_ctx);
	unshare_cell(&tmp);
	return ok;
}

static bool bif_sys_capture_output_0(query *q)
{
	return begin_capture(q, &q->pl->streams[q->pl->current_output]);
}

static bool bif_sys_capture_error_0(query *q)
{
	return begin_capture(q, &q->pl->streams[q->pl->current_error]);
}

// Ending a capture takes the innermost whichever stream it is on, so output and error share these.

static bool bif_sys_capture_to_chars_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	return end_capture(q, p1, p1_ctx, true);
}

static bool bif_sys_capture_to_atom_1(query *q)
{
	GET_FIRST_ARG(p1,var);
	return end_capture(q, p1, p1_ctx, false);
}

// Offer c, a subterm of outer, to portray/1 with current output captured: true when it took c, its text in *text to free.

bool portray_hook(query *q, cell *c, pl_ctx c_ctx, cell *outer, pl_ctx outer_ctx, char **text, size_t *len)
{
	stream *str = &q->pl->streams[q->pl->current_output];

	if (!begin_capture(q, str))
		return false;

	query *q2 = portray_subquery(q, c, c_ctx, outer, outer_ctx);
	bool ok = false;

	if (q2) {
		start(q2);
		ok = q2->status;
		query_destroy(q2);
	}

	capture *cap = pop_capture(q);

	if (!cap)
		return false;

	lock_capture(cap);
	cap->ended = true;
	*len = SB_strlen(cap->sb);
	*text = ok ? TPL_malloc(*len+1) : NULL;

	if (*text) {
		const char *buf = SB_cstr(cap->sb);		// a conditional expression, so bind it first
		memcpy(*text, buf, *len);
		(*text)[*len] = '\0';
	}

	unlock_capture(cap);
	unref_capture(cap);
	return *text != NULL;
}

typedef struct {
	size_t size1, stride;
	double *data;
	void *gsl_block;
	int owner;
} gsl_vector;

// A GSL object's address: a live handle of the type named or a bare address, as a view's is; NULL for gsl_object_error().

static void *gsl_object(query *q, const cell *c, const char *type)
{
	if (is_smallint(c))
		return (void*)(size_t)get_smalluint(c);

	if (!is_foreign(c))
		return NULL;

	pl_idx t = new_atom(q->pl, type);
	return (t != ERR_IDX) && foreign_usable(c, t) ? c->val_blob->ptr : NULL;
}

static bool gsl_object_error(query *q, cell *c, pl_ctx c_ctx, const char *type)
{
	if (!is_foreign(c))
		return throw_error(q, c, c_ctx, is_var(c) ? "instantiation_error" : "type_error", type);

	pl_idx t = new_atom(q->pl, type);

	if (t == ERR_IDX)
		return throw_error(q, c, c_ctx, "resource_error", "memory");

	return throw_foreign_error(q, c, c_ctx, t);
}

// mat_write/2 and vec_write/2: a "#Count,RowsxCols,0.0" header, then lines of comma-separated values, to the
// stream given rather than the current output, each value in the fewest digits that read back the same, not %g's six.

static bool gsl_write(query *q, cell *pstr, size_t rows, size_t cols, const double *data, size_t lines, size_t per_line, size_t line_step, size_t step)
{
	int n = get_stream(q, pstr);
	stream *str = &q->pl->streams[n];

	if (!strcmp(str->mode, "read"))
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,stream");

	if (str->binary)
		return throw_error(q, pstr, q->st.cur_ctx, "permission_error", "output,binary_stream");

	SB(pr);
	SB_sprintf(pr, "#%llu,%llux%llu,0.0\n", (unsigned long long)(rows * cols), (unsigned long long)rows, (unsigned long long)cols);

	for (size_t i = 0; i < lines; i++) {
		for (size_t j = 0; j < per_line; j++) {
			double val = data[i * line_step + j * step];
			char tmpbuf[64];

			if (isfinite(val))
				format_double(val, tmpbuf, sizeof(tmpbuf));
			else
				snprintf(tmpbuf, sizeof(tmpbuf), "%g", val);

			SB_sprintf(pr, "%s%s", j ? "," : "", tmpbuf);
		}

		SB_putchar(pr, '\n');
	}

	bool ok = write_or_throw(q, str, SB_cstr(pr), SB_strlen(pr), true);
	SB_free(pr);
	return ok;
}

static bool bif_sys_gsl_vector_write_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	gsl_vector *v = gsl_object(q, p1, "gsl_vector");

	if (!v)
		return gsl_object_error(q, p1, p1_ctx, "gsl_vector");

	GET_NEXT_ARG(p2,stream);
	return gsl_write(q, p2, v->size1, 1, v->data, 1, v->size1, 0, v->stride);
}

static bool bif_sys_gsl_vector_alloc_2(query *q)
{
	GET_FIRST_ARG(p1,stream);
	int n = get_stream(q, p1);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p2,var);

	if (str->is_string)
		return throw_error(q, p1, p1_ctx, "permission_error", "input,string_stream");

	unsigned long long tot = 0;
	unsigned rows = 0, cols = 0;
	double def_value = 0.0;
	char tmpbuf[128];
	tmpbuf[0] = '\0';

	char sep1, sep2;	// read, not skipped with %*c, which Cosmopolitan's fscanf() fails

	if ((n = fscanf(str->fp, "%c%llu,%u%c%u,%lg,%127s\n", &sep1, &tot, &rows, &sep2, &cols, &def_value, tmpbuf)) < 5)
		return throw_error(q, p1, p1_ctx, "domain_error", "header_error");

	tmpbuf[sizeof(tmpbuf)-1] = '\0';
	cell tmp;
	make_uint(&tmp, rows);
	unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	return true;
}

static bool bif_sys_gsl_vector_read_2(query *q)
{
	GET_FIRST_ARG(p0,any);
	gsl_vector *v = gsl_object(q, p0, "gsl_vector");

	if (!v)
		return gsl_object_error(q, p0, p0_ctx, "gsl_vector");

	GET_NEXT_ARG(p1,stream);
	int n = get_stream(q, p1);
	stream *str = &q->pl->streams[n];

	for (unsigned i = 0; i < v->size1; i++) {
		double val;

		if (fscanf(str->fp, "%lg", &val) <= 0)
			return false;

		v->data[i * v->stride] = val;

		int ch = fgetc(str->fp);

		if (ch == '\r')
			fgetc(str->fp);
	}

	return true;
}

static bool bif_sys_gsl_vector_size_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	gsl_vector *v = gsl_object(q, p1, "gsl_vector");

	if (!v)
		return gsl_object_error(q, p1, p1_ctx, "gsl_vector");

	GET_NEXT_ARG(p2,integer_or_var);
	cell tmp;
	make_uint(&tmp, v->size1);
	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}

typedef struct {
	size_t size1, size2, tda;
	double *data;
	void *gsl_block;
	int owner;
} gsl_matrix;

static bool bif_sys_gsl_matrix_write_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	gsl_matrix *m = gsl_object(q, p1, "gsl_matrix");

	if (!m)
		return gsl_object_error(q, p1, p1_ctx, "gsl_matrix");

	GET_NEXT_ARG(p2,stream);
	return gsl_write(q, p2, m->size1, m->size2, m->data, m->size1, m->size2, m->tda, 1);
}

static bool bif_sys_gsl_matrix_alloc_3(query *q)
{
	GET_FIRST_ARG(p1,stream);
	int n = get_stream(q, p1);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p2,var);
	GET_NEXT_ARG(p3,var);

	if (str->is_string)
		return throw_error(q, p1, p1_ctx, "permission_error", "input,string_stream");

	unsigned long long tot = 0;
	long rows = 0, cols = 0;
	double def_value = 0.0;
	char tmpbuf[128];
	tmpbuf[0] = '\0';

	char sep1, sep2;	// read, not skipped with %*c, which Cosmopolitan's fscanf() fails

	if ((n = fscanf(str->fp, "%c%llu,%ld%c%ld,%lg,%127s\n", &sep1, &tot, &rows, &sep2, &cols, &def_value, tmpbuf)) < 5)
		return throw_error(q, p1, p1_ctx, "domain_error", "header_error");

	if ((rows <= 0) || (cols <= 0))
		return throw_error(q, p1, p1_ctx, "domain_error", "matrix_dimensions");

	if ((rows >= INT32_MAX) || (cols >= INT32_MAX))
		return throw_error(q, p1, p1_ctx, "domain_error", "matrix_dimensions");

	tmpbuf[sizeof(tmpbuf)-1] = '\0';
	cell tmp;
	make_int(&tmp, rows);
	unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
	make_int(&tmp, cols);
	unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
	return true;
}

static bool bif_sys_gsl_matrix_read_2(query *q)
{
	GET_FIRST_ARG(p0,any);
	gsl_matrix *m = gsl_object(q, p0, "gsl_matrix");

	if (!m)
		return gsl_object_error(q, p0, p0_ctx, "gsl_matrix");

	GET_NEXT_ARG(p1,stream);
	int n = get_stream(q, p1);
	stream *str = &q->pl->streams[n];

	for (unsigned i = 0; i < m->size1; i++) {
		for (unsigned j = 0; j < m->size2; j++) {
			double val;

			if (fscanf(str->fp, "%lg", &val) <= 0)
				return false;

			m->data[i * m->tda + j] = val;

			int ch = fgetc(str->fp);

			if (ch == '\r')
				fgetc(str->fp);
		}
	}

	return true;
}

static bool bif_sys_gsl_matrix_size_3(query *q)
{
	GET_FIRST_ARG(p1,any);
	gsl_matrix *m = gsl_object(q, p1, "gsl_matrix");

	if (!m)
		return gsl_object_error(q, p1, p1_ctx, "gsl_matrix");

	GET_NEXT_ARG(p2,integer_or_var);
	GET_NEXT_ARG(p3,integer_or_var);
	cell tmp;
	make_uint(&tmp, m->size1);

	if (!unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx))
		return false;

	make_uint(&tmp, m->size2);
	return unify(q, p3, p3_ctx, &tmp, q->st.cur_ctx);
}

// The numbers in list l, at most n of them, into data a step apart, or only checked when data is NULL. Anything
// but a proper list of integers and floats is refused, for the caller's per-element path, which evaluates.

static bool gsl_fill(query *q, cell *l, pl_ctx l_ctx, double *data, size_t n, size_t step)
{
	size_t i = 0;
	PROLOG_LIST_HANDLER(l);

	while (is_iso_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);

		if ((i == n) || !(is_smallint(h) || is_float(h)))
			return false;

		if (data)
			data[i * step] = is_float(h) ? get_float(h) : (double)get_smallint(h);

		i++;
		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	return is_nil(l);
}

// vec_from_list/2's list into a vector just allocated; fails, writing nothing, on what gsl_fill() refuses

static bool bif_sys_gsl_vector_from_list_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	gsl_vector *v = gsl_object(q, p1, "gsl_vector");

	if (!v)
		return gsl_object_error(q, p1, p1_ctx, "gsl_vector");

	GET_NEXT_ARG(p2,any);

	if (!gsl_fill(q, p2, p2_ctx, NULL, v->size1, v->stride))
		return false;

	return gsl_fill(q, p2, p2_ctx, v->data, v->size1, v->stride);
}

// mat_from_list/2's rows into a matrix just allocated, a row at a time; fails, writing nothing, if any is refused

static bool gsl_fill_rows(query *q, cell *l, pl_ctx l_ctx, gsl_matrix *m, bool write)
{
	size_t i = 0;
	PROLOG_LIST_HANDLER(l);

	while (is_iso_list(l)) {
		cell *h = PROLOG_LIST_HEAD(l);
		h = deref(q, h, l_ctx);
		pl_ctx h_ctx = q->latest_ctx;

		if ((i == m->size1) || !gsl_fill(q, h, h_ctx, write ? m->data + i * m->tda : NULL, m->size2, 1))
			return false;

		i++;
		l = PROLOG_LIST_TAIL(l);
		l = deref(q, l, l_ctx);
		l_ctx = q->latest_ctx;
	}

	return is_nil(l);
}

static bool bif_sys_gsl_matrix_from_list_2(query *q)
{
	GET_FIRST_ARG(p1,any);
	gsl_matrix *m = gsl_object(q, p1, "gsl_matrix");

	if (!m)
		return gsl_object_error(q, p1, p1_ctx, "gsl_matrix");

	GET_NEXT_ARG(p2,any);

	if (!gsl_fill_rows(q, p2, p2_ctx, m, false))
		return false;

	return gsl_fill_rows(q, p2, p2_ctx, m, true);
}

// One set_stream/2 property, for the single and the list form alike: two copies had drifted, and only the list form refused another stream's alias.

static bool set_stream_property(query *q, int n, cell *c, pl_ctx c_ctx)
{
	stream *str = &q->pl->streams[n];

	if (is_var(c))
		return throw_error(q, c, c_ctx, "instantiation_error", "args_not_sufficiently_instantiated");

	// Every property is name(Arg): anything else has no argument to read.

	if (!is_compound(c) || (get_arity(c) != 1))
		return throw_error(q, c, c_ctx, "domain_error", "stream_property");

	cell *name = c + 1;
	name = deref(q, name, c_ctx);
	pl_ctx name_ctx = q->latest_ctx;

	if (!CMP_STRING_TO_CSTR(q, c, "alias")) {
		if (is_var(name))
			return throw_error(q, name, name_ctx, "instantiation_error", "stream_option");

		if (!is_atom(name))
			return throw_error(q, c, c_ctx, "domain_error", "stream_property");

		if (!CMP_STRING_TO_CSTR(q, name, "current_input")) {
			q->pl->current_input = n;
		} else if (!CMP_STRING_TO_CSTR(q, name, "current_output")) {
			q->pl->current_output = n;
		} else if (!CMP_STRING_TO_CSTR(q, name, "current_error")) {
			q->pl->current_error = n;
		} else {
			prolog_lock(q->pl);
			int n2 = get_named_stream(q->pl, name);
			bool refused = false;

			// The three standard aliases move to the new stream, as in SWI:
			// pointing user_output or user_error at a stream of one's own is
			// what set_stream/2 is mostly used for, and stream_close() hands
			// the name back to stdin/stdout/stderr when that stream closes.
			//
			// Any other alias held by a DIFFERENT stream is refused, as open/4
			// refuses it: it used to be sl_del()'d from that stream and handed
			// over silently, so a typo'd alias stole an open stream's identity.

			bool is_std = !CMP_STRING_TO_CSTR(q, name, "user_input")
				|| !CMP_STRING_TO_CSTR(q, name, "user_output")
				|| !CMP_STRING_TO_CSTR(q, name, "user_error");

			if (n2 < 0)
				sl_app(str->alias, DUP_STRING(q, name), NULL);
			else if (n2 == n) {
				// Re-aliasing to a name it already holds: no error, and no second entry.
			} else if (is_std) {
				char *std = DUP_STRING(q, name);
				if (std) sl_del(q->pl->streams[n2].alias, std);
				TPL_free(std);
				sl_app(str->alias, DUP_STRING(q, name), NULL);
			} else
				refused = true;

			prolog_unlock(q->pl);

			if (refused)
				return throw_error(q, c, c_ctx, "permission_error", "modify,stream_alias");
		}
	} else if (!CMP_STRING_TO_CSTR(q, c, "type")) {
		if (is_var(name))
			return throw_error(q, name, name_ctx, "instantiation_error", "stream_option");

		if (!is_atom(name))
			return throw_error(q, c, c_ctx, "domain_error", "stream_property");

		if (!CMP_STRING_TO_CSTR(q, name, "binary")) {
			str->binary = true;
		} else if (!CMP_STRING_TO_CSTR(q, name, "text")) {
			str->binary = false;
		}
	} else if (!CMP_STRING_TO_CSTR(q, c, "timeout")) {
		if (is_var(name))
			return throw_error(q, name, name_ctx, "instantiation_error", "stream_option");

		if (is_atom(name) && !CMP_STRING_TO_CSTR(q, name, "infinite")) {
			for (; str; str = str->under)
				str->timeout_ms = -1;

			return true;
		}

		if (!is_number(name))
			return throw_error(q, name, name_ctx, "type_error", "float");

		// As in SWI: whole milliseconds, capped at INT_MAX of them, and
		// zero, negative or NaN times out at once if nothing is waiting.

		double secs;

		if (is_float(name))
			secs = get_float(name);
		else if (is_rational(name)) {
			double num, den;
			mp_int_to_double(&name->val_bigint->irat.num, &num);
			mp_int_to_double(&name->val_bigint->irat.den, &den);
			secs = num / den;
		} else if (is_bigint(name))
			mp_int_to_double(&name->val_bigint->ival, &secs);
		else
			secs = get_smallint(name);

		double ms = secs * 1000;

		for (; str; str = str->under)
			str->timeout_ms = !(ms > 0) ? 0 : (ms >= INT_MAX) ? INT_MAX : (int)ms;
	}

	return true;
}

static bool bif_set_stream_2(query *q)
{
	GET_FIRST_ARG(pstr,stream_or_alias);
	int n = get_stream(q, pstr);
	GET_NEXT_ARG(p1,any);

	if (is_nil(p1))
		return true;

	if (!is_iso_list(p1))
		return set_stream_property(q, n, p1, p1_ctx);

	PROLOG_LIST_HANDLER(p1);

	while (is_iso_list(p1)) {
		cell *h = PROLOG_LIST_HEAD(p1);
		cell *c = deref(q, h, p1_ctx);
		pl_ctx c_ctx = q->latest_ctx;

		// On to the next property unless this one threw: an alias or a type used to end the list.

		bool ok = set_stream_property(q, n, c, c_ctx);

		if (q->did_throw)
			return ok;

		p1 = PROLOG_LIST_TAIL(p1);
		p1 = deref(q, p1, p1_ctx);
		p1_ctx = q->latest_ctx;

		if (is_var(p1))
			return throw_error(q, p1, p1_ctx, "instantiation_error", "args_not_sufficiently_instantiated");
	}

	return true;
}

static bool bif_portray_clause_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	int n = q->pl->current_output;
	stream *str = &q->pl->streams[n];
	q->quoted = 1;
	q->portray_vars = true;
	q->print_idx = q->name_idx = 0;
	q->double_quotes = true;
	q->max_depth = 0;
	q->fullstop = q->nl = true;
	const bool ok = print_term_to_stream(q, str, p1, p1_ctx, 1);
	q->quoted = 0;
	q->portray_vars = false;
	clear_write_options(q);
	return ok;
}

static bool bif_portray_clause_2(query *q)
{
	GET_FIRST_ARG(pstr,output_stream_or_alias);
	int n = get_output_stream(q, pstr);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p1,any);
	q->quoted = 1;
	q->portray_vars = true;
	q->print_idx = q->name_idx = 0;
	q->max_depth = 0;
	q->fullstop = q->nl = true;
	const bool ok = print_term_to_stream(q, str, p1, p1_ctx, 1);
	q->quoted = 0;
	q->portray_vars = false;
	clear_write_options(q);
	return ok;
}

static bool bif_is_stream_1(query *q)
{
	GET_FIRST_ARG(p1,any);
	return is_stream(p1);
}

static bool bif_sys_stream_to_file_2(query *q)
{
	GET_FIRST_ARG(p1,stream);
	int n = get_stream(q, p1);
	stream *str = &q->pl->streams[n];
	GET_NEXT_ARG(p2,var);
	cell tmp;
	make_ptr(&tmp, str->fp);
	return unify(q, p2, p2_ctx, &tmp, q->st.cur_ctx);
}

builtins g_streams_bifs[] =
{
	// ISO...

#if TPL_FEATURE_FILESYSTEM
	{"open", 4, bif_iso_open_4, "+source_sink,+mode,--stream,+list", true, false, BLAH},
	{"open_string", 2, bif_open_string_2, "+string,--stream", false, false, BLAH},
#endif
	{"close", 1, bif_iso_close_1, "+stream", true, false, BLAH},
	{"close", 2, bif_iso_close_2, "+stream,+opts", true, false, BLAH},
	{"read_term", 2, bif_iso_read_term_2, "+stream,-term", true, false, BLAH},
	{"read_term", 3, bif_iso_read_term_3, "+stream,-term,+list", true, false, BLAH},
	{"read", 1, bif_iso_read_1, "-term", true, false, BLAH},
	{"read", 2, bif_iso_read_2, "+stream,-term", true, false, BLAH},
	{"write_canonical", 1, bif_iso_write_canonical_1, "+term", true, false, BLAH},
	{"write_canonical", 2, bif_iso_write_canonical_2, "+stream,+term", true, false, BLAH},
	{"write_term", 2, bif_iso_write_term_2, "+stream,+term", true, false, BLAH},
	{"write_term", 3, bif_iso_write_term_3, "+stream,+term,+list", true, false, BLAH},
	{"writeq", 1, bif_iso_writeq_1, "+term", true, false, BLAH},
	{"writeq", 2, bif_iso_writeq_2, "+stream,+term", true, false, BLAH},
	{"write", 1, bif_iso_write_1, "+term", true, false, BLAH},
	{"write", 2, bif_iso_write_2, "+stream,+term", true, false, BLAH},
	{"nl", 0, bif_iso_nl_0, NULL, true, false, BLAH},
	{"nl", 1, bif_iso_nl_1, "+stream", true, false, BLAH},
	{"at_end_of_stream", 0, bif_iso_at_end_of_stream_0, NULL, true, false, BLAH},
	{"at_end_of_stream", 1, bif_iso_at_end_of_stream_1, "+stream", true, false, BLAH},
	{"set_stream_position", 2, bif_iso_set_stream_position_2, "+stream,+integer", true, false, BLAH},
	{"flush_output", 0, bif_iso_flush_output_0, NULL, true, false, BLAH},
	{"flush_output", 1, bif_iso_flush_output_1, "+stream", true, false, BLAH},
	{"put_char", 1, bif_iso_put_char_1, "+integer", true, false, BLAH},
	{"put_char", 2, bif_iso_put_char_2, "+stream,+integer", true, false, BLAH},
	{"put_code", 1, bif_iso_put_code_1, "+integer", true, false, BLAH},
	{"put_code", 2, bif_iso_put_code_2, "+stream,+integer", true, false, BLAH},
	{"put_byte", 1, bif_iso_put_byte_1, "+integer", true, false, BLAH},
	{"put_byte", 2, bif_iso_put_byte_2, "+stream,+integer", true, false, BLAH},
	{"get_char", 1, bif_iso_get_char_1, "-integer", true, false, BLAH},
	{"get_char", 2, bif_iso_get_char_2, "+stream,-integer", true, false, BLAH},
	{"get_code", 1, bif_iso_get_code_1, "-integer", true, false, BLAH},
	{"get_code", 2, bif_iso_get_code_2, "+stream,-integer", true, false, BLAH},
	{"get_byte", 1, bif_iso_get_byte_1, "-integer", true, false, BLAH},
	{"get_byte", 2, bif_iso_get_byte_2, "+stream,-integer", true, false, BLAH},
	{"peek_char", 1, bif_iso_peek_char_1, "-integer", true, false, BLAH},
	{"peek_char", 2, bif_iso_peek_char_2, "+stream,-integer", true, false, BLAH},
	{"peek_code", 1, bif_iso_peek_code_1, "-integer", true, false, BLAH},
	{"peek_code", 2, bif_iso_peek_code_2, "+stream,-integer", true, false, BLAH},
	{"peek_byte", 1, bif_iso_peek_byte_1, "-integer", true, false, BLAH},
	{"peek_byte", 2, bif_iso_peek_byte_2, "+stream,-integer", true, false, BLAH},
	{"current_input", 1, bif_iso_current_input_1, "--stream", true, false, BLAH},
	{"current_output", 1, bif_iso_current_output_1, "--stream", true, false, BLAH},
	{"current_error", 1, bif_iso_current_error_1, "--stream", true, false, BLAH},
	{"set_input", 1, bif_iso_set_input_1, "+stream", true, false, BLAH},
	{"set_output", 1, bif_iso_set_output_1, "+stream", true, false, BLAH},
	{"set_error", 1, bif_iso_set_output_1, "+stream", true, false, BLAH},
	{"stream_property", 2, bif_iso_stream_property_2, "+stream,-compound", true, false, BLAH},
	{"$stream_property", 3, bif_sys_stream_property_3, NULL, false, false, BLAH},


	// Edinburgh...

#if TPL_FEATURE_FILESYSTEM
	{"seeing", 1, bif_edin_seeing_1, "?term", false, false, BLAH},
	{"telling", 1, bif_edin_telling_1, "?term", false, false, BLAH},
	{"seen", 0, bif_edin_seen_0, NULL, false, false, BLAH},
	{"told", 0, bif_edin_told_0, NULL, false, false, BLAH},
#endif
	{"redo", 1, bif_edin_redo_1, "+integer", false, false, BLAH},
	{"redo", 2, bif_edin_redo_2, "+stream,+integer", false, false, BLAH},
	{"tab", 1, bif_edin_tab_1, "+integer", false, false, BLAH},
	{"tab", 2, bif_edin_tab_2, "+stream,+integer", false, false, BLAH},
	{"portray_clause", 1, bif_portray_clause_1, "+term", false, false, BLAH},
	{"portray_clause", 2, bif_portray_clause_2, "+stream,+term", false, false, BLAH},

	// Other...

	{"is_stream", 1, bif_is_stream_1, "+term", false, false, BLAH},
	{"unget_char", 1, bif_unget_char_1, "+character", true, false, BLAH},
	{"unget_char", 2, bif_unget_char_2, "+stream,+character", true, false, BLAH},
	{"unget_code", 1, bif_unget_code_1, "+integer", true, false, BLAH},
	{"unget_code", 2, bif_unget_code_2, "+stream,+integer", true, false, BLAH},
	{"unget_byte", 1, bif_unget_byte_1, "+integer", true, false, BLAH},
	{"unget_byte", 2, bif_unget_byte_2, "+stream,+integer", true, false, BLAH},
	{"set_stream", 2, bif_set_stream_2, "+stream,+term", true, false, BLAH},
	{"getline", 1, bif_getline_1, "-atom", false, false, BLAH},
	{"getline", 2, bif_getline_2, "+stream,-string", false, false, BLAH},
	{"getline", 3, bif_getline_3, "+stream,-string,+list", false, false, BLAH},
	{"getlines", 1, bif_getlines_1, "-list", false, false, BLAH},
	{"getlines", 2, bif_getlines_2, "+stream,-list", false, false, BLAH},
	{"getlines", 3, bif_getlines_3, "+stream,-list,+list", false, false, BLAH},
#if TPL_FEATURE_FILESYSTEM
	{"load_files", 2, bif_load_files_2, "+atom,+list", false, false, BLAH},
	{"ensure_loaded", 1, bif_ensure_loaded_1, "+term", false, false, BLAH},
	{"unload_file", 1, bif_unload_file_1, "+source_sink", false, false, BLAH},
	{"unload_files", 1, bif_unload_files_1, "+atom", false, false, BLAH},
	{"make", 0, bif_make_0, NULL, false, false, BLAH},
	{"getfile", 2, bif_getfile_2, "+source_sink,-list", false, false, BLAH},
	{"getfile", 3, bif_getfile_3, "+source_sink,-list,+list", false, false, BLAH},
	{"loadfile", 2, bif_loadfile_2, "+source_sink,-atom", false, false, BLAH},
	{"savefile", 2, bif_savefile_2, "+source_sink,+source_sink", false, false, BLAH},
	{"rename_file", 2, bif_rename_file_2, "+source_sink,+source_sink", false, false, BLAH},
	{"copy_file", 2, bif_copy_file_2, "+source_sink,+source_sink", false, false, BLAH},
	{"directory_files", 2, bif_directory_files_2, "+source_sink,-list", false, false, BLAH},
	{"delete_file", 1, bif_delete_file_1, "+source_sink", false, false, BLAH},
	{"exists_file", 1, bif_exists_file_1, "+source_sink", false, false, BLAH},
	{"access_file", 2, bif_access_file_2, "+source_sink,+atom", false, false, BLAH},
	{"time_file", 2, bif_time_file_2, "+source_sink,-float", false, false, BLAH},
	{"size_file", 2, bif_size_file_2, "+source_sink,-integer", false, false, BLAH},
	{"exists_directory", 1, bif_exists_directory_1, "+source_sink", false, false, BLAH},
	{"make_directory", 1, bif_make_directory_1, "+source_sink", false, false, BLAH},
	{"make_directory_path", 1, bif_make_directory_path_1, "+source_sink", false, false, BLAH},
	{"delete_directory", 1, bif_delete_directory_1, "+source_sink", false, false, BLAH},
	{"working_directory", 2, bif_working_directory_2, "-atom,+source_sink", false, false, BLAH},
	{"absolute_file_name", 3, bif_absolute_file_name_3, "+source_sink,-atom,+list", false, false, BLAH},
	{"is_absolute_file_name", 1, bif_is_absolute_file_name_1, "+source_sink", false, false, BLAH},
	{"prolog_to_os_filename", 2, bif_prolog_to_os_filename_2, "?atom,?atom", false, false, BLAH},
	{"chdir", 1, bif_chdir_1, "+source_sink", false, false, BLAH},
#endif
	{"$put_chars", 1, bif_sys_put_chars_1, "+string", false, false, BLAH},
	{"$put_chars", 2, bif_sys_put_chars_2, "+stream,+string", false, false, BLAH},
	{"read_term_from_atom", 3, bif_read_term_from_atom_3, "+atom,?term,+list", false, false, BLAH},
	{"read_term_from_chars", 3, bif_read_term_from_chars_3, "+string,?term,+list", false, false, BLAH},
	{"$read_term_from_chars", 4, bif_sys_read_term_from_chars_4, "?term,+list,+string,-string", false, false, BLAH},
	{"write_term_to_atom", 3, bif_write_term_to_atom_3, "?atom,?term,+list", false, false, BLAH},
	{"write_canonical_to_atom", 3, bif_write_canonical_to_atom_3, "?atom,?term,+list", false, false, BLAH},
	{"write_term_to_chars", 3, bif_write_term_to_chars_3, "?term,+list,?string", false, false, BLAH},
	{"write_canonical_to_chars", 3, bif_write_canonical_to_chars_3, "?string,?term,+list", false, false, BLAH},
	{"read_line_to_codes", 2, bif_read_line_to_codes_2, "+stream,-list", false, false, BLAH},
	{"read_line_to_string", 2, bif_read_line_to_string_2, "+stream,-string", false, false, BLAH},
#if TPL_FEATURE_FILESYSTEM
	{"read_file_to_string", 3, bif_read_file_to_string_3, "+source_sink,-string,+options", false, false, BLAH},
#endif

#if TPL_FEATURE_FILESYSTEM
	{"$stream_to_file", 2, bif_sys_stream_to_file_2, "+stream,-integer", false, false, BLAH},
#endif
	{"$capture_output", 0, bif_sys_capture_output_0, NULL, false, false, BLAH},
	{"$capture_output_to_chars", 1, bif_sys_capture_to_chars_1, "-string", false, false, BLAH},
	{"$capture_output_to_atom", 1, bif_sys_capture_to_atom_1, "-atom", false, false, BLAH},
	{"$capture_error", 0, bif_sys_capture_error_0, NULL, false, false, BLAH},
	{"$capture_error_to_chars", 1, bif_sys_capture_to_chars_1, "-string", false, false, BLAH},
	{"$capture_error_to_atom", 1, bif_sys_capture_to_atom_1, "-atom", false, false, BLAH},
	{"$readline", 2, bif_sys_readline_2, "+string,-string", false, false, BLAH},
	{"$get_chars", 3, bif_sys_get_chars_3, "+stream,+integer,-string", false, false, BLAH},
	{"read_string", 3, bif_read_string_3, "+stream,?integer,-string", false, false, BLAH},
	{"read_string", 5, bif_read_string_5, "+stream,+string,+string,-integer,-string", false, false, BLAH},
	{"$bread", 3, bif_sys_bread_3, "+stream,+integer,-string", false, false, BLAH},
	{"$bwrite", 2, bif_sys_bwrite_2, "+stream,-string", false, false, BLAH},

	{"$gsl_vector_write", 2, bif_sys_gsl_vector_write_2, "+integer,+stream", false, false, BLAH},
	{"$gsl_vector_alloc", 2, bif_sys_gsl_vector_alloc_2, "+stream,-integer", false, false, BLAH},
	{"$gsl_vector_read", 2, bif_sys_gsl_vector_read_2, "+integer,+stream", false, false, BLAH},
	{"$gsl_vector_size", 2, bif_sys_gsl_vector_size_2, "+integer,-integer", false, false, BLAH},

	{"$gsl_matrix_write", 2, bif_sys_gsl_matrix_write_2, "+integer,+stream", false, false, BLAH},
	{"$gsl_matrix_alloc", 3, bif_sys_gsl_matrix_alloc_3, "+stream,-integer,-integer", false, false, BLAH},
	{"$gsl_matrix_read", 2, bif_sys_gsl_matrix_read_2, "+integer,+stream", false, false, BLAH},
	{"$gsl_matrix_size", 3, bif_sys_gsl_matrix_size_3, "+integer,-integer,-integer", false, false, BLAH},
	{"$gsl_vector_from_list", 2, bif_sys_gsl_vector_from_list_2, "+integer,+list", false, false, BLAH},
	{"$gsl_matrix_from_list", 2, bif_sys_gsl_matrix_from_list_2, "+integer,+list", false, false, BLAH},

	{0}
};
