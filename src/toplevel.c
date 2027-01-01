#include <stdlib.h>
#include <stdio.h>
#include <errno.h>
#include <signal.h>

#include "history.h"
#include "module.h"
#include "prolog.h"
#include "query.h"

static void show_goals(query *q, int num)
{
	frame *f = GET_CURR_FRAME();
	cell *c = q->st.instr;
	pl_ctx c_ctx = q->st.cur_ctx;

	while (c && num--) {
		printf(" [%llu] ", (long long unsigned)c_ctx);
		unsigned save = q->max_depth;
		q->max_depth = 5;
		q->quoted = true;
		print_term(q, stdout, c, c_ctx, 1);
		q->max_depth = save;
		q->quoted = false;
		printf("\n");

		if (f->prev == CTX_NUL)
			break;

		c = f->instr;
		c_ctx = f->prev;
		f = GET_FRAME(c_ctx);
	}
}

int check_interrupt(query *q)
{
	thread *self = q->thread_ptr ? q->thread_ptr : q->pl->main_thread;

	if (self->timedout) {
		self->timedout = 0;
		self->timedout_by = NULL;

		if (!throw_error(q, q->st.instr, q->st.cur_ctx, "time_limit_exceeded", "timed_out"))
			q->retry = true;

		return 2;   // timeout handled: break C-level loops, WAM loop continues
	}

#if !defined(__wasi__) && !defined(_WIN32)
	if (g_tpl_interrupt == SIGALRM) {
		g_tpl_interrupt = 0;

		if (!throw_error(q, q->st.instr, q->st.cur_ctx, "time_limit_exceeded", "timed_out"))
			q->retry = true;

		return 2;   // timeout handled: break C-level loops, WAM loop continues
	}
#endif

	if (!q || !q->top || !q->top->interactive) {
		q->halt = true;
		return 1;
	}

	g_tpl_interrupt = 0;
	signal(SIGINT, &g_sigfn);

	for (;;) {
		printf("\nAction or (h)elp: ");

		LOOP:

		fflush(stdout);
		int ch = history_getch();

		if (ch == EOF) {			// no input left: abort, don't re-prompt forever
			printf("\n");
			q->is_redo = true;
			q->retry = QUERY_RETRY;
			q->pl->did_dump_vars = false;
			q->noretry = true;
			q->noretry_cp = q->st.cp;
			break;
		}

#ifndef __wasi__
		printf("%c\n", ch);
#endif

		if (ch == 'h') {
			printf("Action:\n"
				"\tENTER,.     abort        - abort current query\n"
				"\ta         abort        - abort current query\n"
				"\tc         continue     - resume current query\n"
				"\te         exit         - exit top-level\n"
				"\tt         trace        - toggle tracing (creeping)\n"
				"\tg         goals        - show goals\n"
				"\ts         statistics   - show stats\n"
				"\th         help         - display this help\n"
				"");
			goto LOOP;
		}


		if (ch == 't') {
			q->trace = q->creep = !q->creep;
			break;
		}

		if (ch == 'g') {
			show_goals(q, 7);
			goto LOOP;
		}

		if (ch == 's') {
			bif_statistics_0(q);
			goto LOOP;
		}

		if (is_ascii_digit(ch)) {
			q->fail_on_retry = true;
			q->autofail_n = is_ascii_digit(ch) ? (unsigned)ch - '0' : INT_MAX;
			break;
		}

		if ((ch == ';') || (ch == ' ') || (ch == 'r') || (ch == 'c')) {
			break;
		}

#ifndef __wasi__
		if ((ch == '\n') || (ch == 'a') || (ch == '.')) {
			//printf(";  ... .\n");
			printf("  ... .\n");
			q->is_redo = true;
			q->retry = QUERY_RETRY;
			q->pl->did_dump_vars = false;
			q->noretry = true;
			q->noretry_cp = q->st.cp;
			break;
		}
#endif

		if (ch == 'e') {
			if (!q->run_init)
				printf("\n");

			signal(SIGINT, NULL);
			q->halt = true;
			return 1;
		}
	}

	return 0;
}

bool check_redo(query *q)
{
	if (q->in_attvar_print)
		return true;

	q->retries++;

	if (q->do_dump_vars && q->st.cp) {
		dump_vars(q, true);

		if (!q->pl->did_dump_vars) {
			if (q->is_redo)
				printf(" ");
			else
				printf("   ");

			printf("true");
		}
	}

	fflush(stdout);

	if (q->pl->is_query)
		return q->st.cp;

	if (q->pl->autofail || (q->fail_on_retry && (q->autofail_n > 1))) {
		q->autofail_n--;
		printf("\n; ");
		fflush(stdout);
		q->is_redo = true;
		q->retry = QUERY_RETRY;
		q->pl->did_dump_vars = false;
		return false;
	}

	q->autofail_n = 0;

	for (;;) {
		printf("\n;");
		fflush(stdout);
		int ch = history_getch();

		if (ch == EOF) {			// no input left: stop enumerating, don't re-prompt forever
			printf("  ... .\n");
			q->is_redo = true;
			q->retry = QUERY_RETRY;
			q->pl->did_dump_vars = true;
			q->noretry = true;
			q->noretry_cp = q->st.cp;
			break;
		}

		if ((ch == 'h') || (ch == '?')) {
			printf("Action:\n"
				"\tENTER,.     abort        - abort current query\n"
				"\te         exit         - exit top-level\n"
				"\tt         trace        - toggle tracing (creeping)\n"
				"\t;         next         - display next solution\n"
				"\tf         digit        - display 5 solutions\n"
				"\t#         digit        - display # solutions\n"
				"\ta         all          - display all solutions\n"
				"\ts         statistics   - display stats\n"
				"\th         help         - display this help\n"
			"");
			fflush(stdout);
			continue;
		}

#ifdef __wasi__
	printf(" ");
#endif

		if ((ch == 'a') || (ch == 'f') || is_ascii_digit(ch)) {
			printf(" ");
			fflush(stdout);
			q->is_redo = true;
			q->retry = QUERY_RETRY;
			q->pl->did_dump_vars = false;
			q->fail_on_retry = true;
			q->autofail_n = is_ascii_digit(ch) ? (unsigned)ch - '0' : ch == 'f' ? 5-(q->retries%5) : INT_MAX;
			break;
		}

		if ((ch == ' ') || (ch == ';') || (ch == 'r')) {
			printf(" ");
			fflush(stdout);
			q->is_redo = true;
			q->retry = QUERY_RETRY;
			q->pl->did_dump_vars = false;
			break;
		}

#ifndef __wasi__
		if ((ch == '\n') || (ch == '.')) {
#else
		// WASI always sends buffered input with a linebreak, so use '.' instead
		if (ch == '.') {
#endif
			//printf(";  ... .\n");
			printf("  ... .\n");
			q->is_redo = true;
			q->retry = QUERY_RETRY;
			q->pl->did_dump_vars = true;
			q->noretry = true;
			q->noretry_cp = q->st.cp;
			break;
		}

		if (is_ascii_digit(ch)) {
			q->fail_on_retry = true;
			q->autofail_n = is_ascii_digit(ch) ? (unsigned)ch - '0' : INT_MAX;
			break;
		}

		if (ch == '!') {
			abort();
		}

		if (ch == 's') {
			bif_statistics_0(q);
			return false;
		}

		if (ch == 'e') {
			if (!q->run_init)
				printf("\n");

			signal(SIGINT, NULL);
			q->error = q->halt = true;
			return true;
		}
	}

	return false;
}

typedef struct item_ item;

struct item_ {
	cell *c;
	pl_ctx c_ctx;
	int num;
	item *next;
};

static item *g_items = NULL;

static void	clear_results()
{
	while (g_items) {
		item *save = g_items;
		g_items = g_items->next;
		TPL_free(save);
	}
}

static void add_result(int num, cell *c, pl_ctx c_ctx)
{
	item *ptr = TPL_malloc(sizeof(item));

	if (!ptr)
		return;								// it is only printed again if it comes again

	ptr->c = c;
	ptr->c_ctx = c_ctx;
	ptr->num = num;
	ptr->next = g_items;
	g_items = ptr;
}

static int check_duplicate_result(query *q, int num, cell *c, pl_ctx c_ctx)
{
	return -1;

	if (is_cyclic_term(q, c, c_ctx))
		return -1;

	const item *ptr = g_items;

	while (ptr) {
		if (!compare(q, c, c_ctx, ptr->c, ptr->c_ctx))
			return ptr->num;

		ptr = ptr->next;
	}

	if (!is_atomic(c))
		add_result(num, c, c_ctx);

	return -1;
}

static int varunformat(const char *s)
{
	if ((*s < 'A') || (*s > 'Z'))
		return -1;

	char ch = 0;
	unsigned i = 0;
	sscanf(s, "%c%u", &ch, &i);

	if (i > 26)
		return -1;

	unsigned j = ch - 'A' + (i * 26);
	return (int)j;
}

bool query_redo(query *q)
{
	if (!q->st.cp)
		return false;

	q->is_redo = true;
	q->retry = QUERY_RETRY;
	q->pl->did_dump_vars = false;
	return start(q);
}

// Leave an answer half-written, after a print that threw.

static void end_dump(query *q)
{
	fprintf(stdout, "\n");
	fflush(stdout);
	q->is_dump_vars = q->is_input = false;
	q->pl->did_dump_vars = true;
	clear_write_options(q);
	clear_results();
}

// Run a printing goal of the toplevel's own, in a subquery: run in the
// query itself, as the residual goals of attributed variables are, the
// first of the two left an answer with choicepoints unable to run the
// second.

static void call_dump_goal(query *q, const char *name, pl_idx arg)
{
	cell p1[2];
	make_instr(p1+0, new_atom(q->pl, name), NULL, 1, 1);
	make_atom(p1+1, arg);
	cell *tmp = prepare_call(q, CALL_SKIP, p1, q->st.cur_ctx, 1);

	if (!tmp)
		return;

	pl_idx num_cells = 2;
	make_end(tmp+num_cells);
	query *q2 = query_create_subquery(q, tmp);

	if (!q2)
		return;

	q2->in_attvar_print = true;
	start(q2);
	query_destroy(q2);
}

void dump_vars(query *q, bool partial)
{
	if (q->in_attvar_print)
		return;

	// An undefined answer, one still conditional on delays, comes after
	// its residual program and shows its delays for true, as in SWI. On a
	// redo the program starts on a line of its own, and so does what follows.

	bool undefined = tbl_answer_undefined(q), fresh = false;

	if (undefined) {
		if (q->is_redo && !q->is_input) {
			fprintf(stdout, "\n");
			fresh = true;
		}

		call_dump_goal(q, "$tbl_dump_delays", new_atom(q->pl, "program"));
	}

	parser *p = q->top;
	const frame *f = GET_FRAME(0);
	q->is_dump_vars = true;
	q->tab_idx = 0;
	q->num_cycle_vars = 0;
	clear_write_options(q);

	for (unsigned i = 0; i < p->num_vars; i++) {
		int j;

		if ((GET_POOL(q, vartab_off(p, i))[0] == '_')
			&& isalpha((unsigned char)GET_POOL(q, vartab_off(p, i))[1])
			&& ((j = varunformat(GET_POOL(q, vartab_off(p, i))+1)) != -1))
			ignore_name(q, j);
	}

	// Name = Var for each variable, which also names one of a predicate's that it is bound to: first those reported,
	// then under -q the ones with a _

	init_tmp_heap(q);

	for (int hidden = 0; hidden <= 1; hidden++) {
		for (unsigned i = 0; i < p->num_vars; i++) {
			const char *name = GET_POOL(q, vartab_off(p, i));

			if (!strcmp(name, "_") || !strcmp(name, "__G_") || ((q->pl->quiet && (*name == '_')) != hidden))
				continue;

			cell tmp[3];
			make_instr(tmp, g_eq_s, NULL, 2, 2);
			make_atom(tmp+1, vartab_off(p, i));
			make_var(tmp+2, vartab_off(p, i), i);
			append_list(q, tmp);
		}
	}

	// Now go through the variables (slots actually) and
	// dump them out...

	cell *vlist = end_list(q);
	bool want_space = false, any = false, anons = false;
	q->variable_names = vlist;
	q->variable_names_ctx = 0;
	q->print_idx = q->name_idx = 0;

	for (unsigned i = 0; i < p->num_vars; i++) {
		if (!strcmp(GET_POOL(q, vartab_off(p, i)), "__G_"))
			continue;

		if (!strcmp(GET_POOL(q, vartab_off(p, i)), "_")) {
			anons = true;
			continue;
		}

		if (q->pl->quiet && GET_POOL(q, vartab_off(p, i))[0] == '_')
			continue;

		slot *e = get_slot(q, f, i);

		if (is_empty(&e->c))
			continue;

		cell *c = deref(q, &e->c, 0);
		pl_ctx c_ctx = q->latest_ctx;

		if (is_var(c)) {
			const char *name = answer_name(q, c, c_ctx);

			if (is_anon(c) || (name && !strcmp(name, GET_POOL(q, vartab_off(p, i)))))
				continue;
		}

		if (any)
			fprintf(stdout, ", ");
		else if (!q->is_redo || q->is_input || fresh)
			fprintf(stdout, "   ");
		else
			fprintf(stdout, " ");

		if (is_rational(c))
			fprintf(stdout, "%s is ", GET_POOL(q, vartab_off(p, i)));
		else
			fprintf(stdout, "%s = ", GET_POOL(q, vartab_off(p, i)));

		int j = check_duplicate_result(q, i, c, c_ctx);

		if ((j >= 0) && ((unsigned)j != i)) {
			fprintf(stdout, "%s", GET_POOL(q, vartab_off(p, j)));
			any = true;
			continue;
		}

		bool parens = false;
		want_space = false;

		if (is_compound(c)) {
			unsigned pri = match_op(q->st.m, C_STR(q, c), NULL, get_arity(c));

			if (pri >= 700)
				parens = true;
		}

		if (is_atom(c)
			&& !is_string(c)
			//&& C_STRLEN(q, c)
			&& !is_nil(c)) {
			if (match_op(q->st.m, C_STR(q, c), NULL, false)
				//&& !needs_quoting(q->st.m, C_STR(q, c), C_STRLEN(q, c))
				)
				parens = true;

			if (!parens) {
				const char *src = C_STR(q, c);
				int ch = peek_char_utf8(src);

				if (!uni_isalpha(ch) && (ch != '_'))
					want_space = true;
			}
		}

		if (is_postfix(c)) {
			const char *src = C_STR(q, c);
			int ch = peek_char_utf8(src);

			if (!uni_isalpha(ch) && (ch != '_'))
				want_space = true;
		}

		if (parens) fputc('(', stdout);
		q->max_depth = q->pl->def_max_depth;
		q->double_quotes = q->pl->def_double_quotes;
		q->quoted = q->pl->def_quoted ? 1 : 0;
		q->numbervars = true;

		// An answer too big to print throws (issue #801): stop here
		// rather than carry on with half a binding written.

		if (!print_term(q, stdout, c, c_ctx, 1)) {
			end_dump(q);
			return;
		}

		if (parens) fputc(')', stdout);
		if (q->ends_in_symbol) want_space = true;
		if (q->ends_in_quote) want_space = false;
		any = true;
	}

	// A cyclic answer whose cycle starts below the reported variable
	// closed the loop on a name of its own (issue #1138); give each one
	// its equation, so S = "zabcdef"||_S1 says which string _S1 is.
	// Printing an equation can meet a further cycle entry, so walk by
	// index rather than caching the count.

	for (unsigned i = 0; i < q->num_cycle_vars; i++) {
		const frame *cf = GET_FRAME(q->cycle_vars[i].ctx);
		slot *ce = get_slot(q, cf, q->cycle_vars[i].var_num);
		cell *cc = deref(q, &ce->c, ce->c.val_ctx);
		pl_ctx cc_ctx = q->latest_ctx;

		if (any)
			fprintf(stdout, ", ");
		else if (!q->is_redo || q->is_input || fresh)
			fprintf(stdout, "   ");
		else
			fprintf(stdout, " ");

		char nbuf[256];
		fprintf(stdout, "%s = ", cycle_slot_name(q, i + 1, nbuf));
		q->max_depth = q->pl->def_max_depth;
		q->double_quotes = q->pl->def_double_quotes;
		q->quoted = q->pl->def_quoted ? 1 : 0;
		q->numbervars = true;

		if (!print_term(q, stdout, cc, cc_ctx, 1)) {
			end_dump(q);
			return;
		}

		any = true;
		want_space = false;
	}

	bool any_atts = /*any &&*/ p->num_vars && any_attributed(q);

	if (any && any_atts)
		fprintf(stdout, "%s", "");
	else if (any_atts && (!q->is_redo || fresh))
		fprintf(stdout, "%s", "   ");
	else if (any_atts)
		fprintf(stdout, "%s", " ");

	// Print residual goals of attributed variables, with the names the answer gave them

	partial_clear_write_options(q);
	q->variable_names = vlist;
	q->variable_names_ctx = 0;

	if (any_atts) {
		cell p1[2];
		make_instr(p1+0, new_atom(q->pl, "dump_attvars_"), NULL, 1, 1);
		make_atom(p1+1, any ? g_true_s : g_false_s);
		cell *tmp = prepare_call(q, CALL_SKIP, p1, q->st.cur_ctx, 1);

		if (tmp) {
			pl_idx num_cells = 2;
			make_end(tmp+num_cells);
			q->st.instr = tmp;
			q->in_attvar_print = true;
			bool save_trace = q->trace;
			//q->trace = false;
			start(q);
			q->in_attvar_print = false;
			q->trace = save_trace;
		} else
			fprintf(stdout, "resource_error(memory)");

		any = true;
	}

	if (undefined) {
		if (any)
			fprintf(stdout, ",\n   ");
		else if (!q->is_redo || q->is_input || fresh)
			fprintf(stdout, "   ");
		else
			fprintf(stdout, " ");

		call_dump_goal(q, "$tbl_dump_delays", new_atom(q->pl, "goal"));
		any = true;
		want_space = false;
	}

	q->is_dump_vars = false;
	q->is_input = false;

	if (any && !partial) {
		if (want_space) fprintf(stdout, " ");
		fprintf(stdout, ".\n");
	}

	fflush(stdout);
	q->pl->did_dump_vars = any;
	clear_write_options(q);
	clear_results();
}
