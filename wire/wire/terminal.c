/* $Id$ */

/*
 *  Copyright (c) 2004-2007 Axel Andersson
 *  All rights reserved.
 *
 *  Redistribution and use in source and binary forms, with or without
 *  modification, are permitted provided that the following conditions
 *  are met:
 *  1. Redistributions of source code must retain the above copyright
 *     notice, this list of conditions and the following disclaimer.
 *  2. Redistributions in binary form must reproduce the above copyright
 *     notice, this list of conditions and the following disclaimer in the
 *     documentation and/or other materials provided with the distribution.
 *
 * THIS SOFTWARE IS PROVIDED BY THE AUTHOR ``AS IS'' AND ANY EXPRESS OR
 * IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
 * WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 * DISCLAIMED.  IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY DIRECT,
 * INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
 * (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
 * SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION)
 * HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT,
 * STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN
 * ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
 * POSSIBILITY OF SUCH DAMAGE.
 */

#include "config.h"

#include <ctype.h>
#include <curses.h>
#include <term.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <readline/readline.h>
#include <readline/history.h>
#include <wired/wired.h>

#include "buffers.h"
#include "client.h"
#include "commands.h"
#include "ignores.h"
#include "main.h"
#include "terminal.h"
#include "text.h"
#include "transfers.h"
#include "windows.h"

/* characters that have a meaning in arguments, and wildcards */
#define WR_READLINE_QUOTED			" \t\\\"'" WR_FILES_WILDCARDS


static void							wr_terminal_update_size(void);
static void							wr_terminal_draw(void);

static void							wr_readline_callback(char *);
static void							wr_readline_redisplay(void);
static int							wr_readline_char_is_quoted(char *, int);
static int							wr_readline_redraw(int, int);
static int							wr_readline_next(int, int);
static int							wr_readline_previous(int, int);
static int							wr_readline_pageup(int, int);
static int							wr_readline_pagedown(int, int);
static int							wr_readline_home(int, int);
static int							wr_readline_end(int, int);
static char **						wr_readline_completion_function(const char *, int, int);
#if HAVE_DECL_RL_COMPLETION_DISPLAY_MATCHES_HOOK
static void							wr_readline_completion_display_matches(char **, int, int);
#endif
static char *						wr_readline_filename_quoting_function(char *, int, char *);
static char *						wr_readline_filename_dequoting_function(char *, int);


wi_terminal_t						*wr_terminal;

static wr_readline_password_func_t	*wr_readline_password_callback;


wi_boolean_t wr_terminal_init(void) {
	wr_terminal = wi_terminal_init(wi_terminal_alloc());
	
	if(!wr_terminal || !tgetstr("cm", NULL) || !tgetstr("cs", NULL) || !tgetstr("cl", NULL) || !tgetstr("ce", NULL))
		return false;
	
	wr_terminal_update_size();
	wi_terminal_clear_screen(wr_terminal);
	
	return true;
}



void wr_terminal_close(void) {
	wi_terminal_close(wr_terminal);
}



#pragma mark -

static void wr_terminal_update_size(void) {
	wi_size_t		size;
	
	size = wi_terminal_lookup_size(wr_terminal);
	
	if(size.width == 0 || size.height == 0)
		size = wi_terminal_size(wr_terminal);
	
	/* smaller terminals cut off a part, but the calculations can rely on a minimum */
	size.width	= WI_MAX(size.width, WR_TERMINAL_MIN_WIDTH);
	size.height	= WI_MAX(size.height, WR_TERMINAL_MIN_HEIGHT);

	wi_terminal_set_size(wr_terminal, size);
	wr_terminal_update_scroll();
}



/* the header and the transfers are above the scrolling part, the divider and two lines for input below */
void wr_terminal_update_scroll(void) {
	wi_terminal_set_scroll(wr_terminal, wi_make_range(1 + wr_visible_transfers(), wi_terminal_size(wr_terminal).height - 4));
}



void wr_terminal_resize(void) {
	wr_terminal_update_size();
	wr_windows_rewrap();

	rl_resize_terminal();
	
	wr_terminal_redraw();
}



void wr_terminal_redraw(void) {
	wr_terminal_update_scroll();
	wi_terminal_clear_screen(wr_terminal);
	wr_buffer_redraw(wr_current_window->buffer);
	wr_terminal_draw();
}



void wr_terminal_clear(void) {
	wr_buffer_clear(wr_current_window->buffer);
	wr_terminal_redraw();
}



static void wr_terminal_draw(void) {
	wr_draw_header();
	wr_draw_divider();
	wr_draw_transfers(true);
}



/* everything that writes to the screen has to end with this */
void wr_terminal_reset_location(void) {
	wi_terminal_move(wr_terminal, wi_make_point(0, wi_terminal_size(wr_terminal).height - 2));
	wi_terminal_clear_line(wr_terminal);
	
	rl_on_new_line();
	(*rl_redisplay_function)();
	fflush(rl_outstream);
}



#pragma mark -

void wr_readline_init(void) {
	rl_readline_name = "wire";
	
	/* wire handles the signals and the size of the terminal itself */
	rl_catch_signals = 0;
	rl_catch_sigwinch = 0;
	rl_change_environment = 0;
	
	rl_initialize();
	using_history();
	
	/* long lines must not wrap over the rest of the screen */
	rl_variable_bind("horizontal-scroll-mode", "on");

	rl_redisplay_function = wr_readline_redisplay;
	
	/* stay in raw mode during commands, or the terminal would echo what the user types ahead */
	rl_deprep_term_function = NULL;

	rl_completer_quote_characters = "'\"";
	rl_filename_quote_characters = WR_READLINE_QUOTED;
	rl_char_is_quoted_p = wr_readline_char_is_quoted;

	rl_attempted_completion_function = wr_readline_completion_function;
#if HAVE_DECL_RL_COMPLETION_DISPLAY_MATCHES_HOOK
	rl_completion_display_matches_hook = wr_readline_completion_display_matches;
#endif
	rl_filename_quoting_function = wr_readline_filename_quoting_function;
	rl_filename_dequoting_function = wr_readline_filename_dequoting_function;

	wi_terminal_move(wr_terminal, wi_make_point(0, wi_terminal_size(wr_terminal).height - 2));
	rl_callback_handler_install("", wr_readline_callback);

	rl_bind_key(0x0C, wr_readline_redraw);
	rl_bind_key(0x0E, wr_readline_next);
	rl_bind_key(0x10, wr_readline_previous);

	rl_bind_keyseq("\033[5~", wr_readline_pageup);
	rl_bind_keyseq("\033[6~", wr_readline_pagedown);
	rl_bind_keyseq("\033[1~", wr_readline_home);
	rl_bind_keyseq("\033[4~", wr_readline_end);
}



void wr_readline_close(void) {
	rl_callback_handler_remove();
	rl_deprep_terminal();
}



/* the shell may have changed the terminal while wire was suspended */
void wr_readline_resume(void) {
	rl_deprep_terminal();
	rl_prep_terminal(1);
}



#pragma mark -

void wr_readline_read(void) {
	rl_callback_read_char();
	fflush(rl_outstream);
}



void wr_readline_ask_password(wr_readline_password_func_t *callback) {
	wr_readline_password_callback = callback;
	
	wr_terminal_reset_location();
}



#pragma mark -

static void wr_readline_callback(char *line) {
	wr_readline_password_func_t		*callback;
	
	/* readline keeps the line until the next one starts, and output during the command would display it again */
	memset_s(rl_line_buffer, rl_end, 0, rl_end);
	rl_replace_line("", 0);
	
	if(!line) {
		/* end of file, or the terminal is gone */
		wr_running = 0;
	}
	else if(wr_readline_password_callback) {
		callback = wr_readline_password_callback;
		wr_readline_password_callback = NULL;

		(*callback)(wi_string_with_cstring(line));

		memset_s(line, strlen(line), 0, strlen(line));
	}
	else if(strlen(line) > 0) {
		add_history(line);

		wr_parse_command(wi_string_with_cstring(line), true);
	}
	
	free(line);
	
	/* readline displays a new, empty line after this */
	wi_terminal_move(wr_terminal, wi_make_point(0, wi_terminal_size(wr_terminal).height - 2));
	wi_terminal_clear_line(wr_terminal);
}



static void wr_readline_redisplay(void) {
	if(wr_readline_password_callback) {
		wi_terminal_move_printf(wr_terminal, wi_make_point(0, wi_terminal_size(wr_terminal).height - 2), WI_STR("Password: "));
	} else {
		rl_redisplay();
	}
}



static int wr_readline_char_is_quoted(char *text, int index) {
	int		i;

	for(i = 0; i <= index; i++) {
		if(text[i] == '\\') {
			i++;

			if(i >= index)
				return 1;
		}
	}

	return 0;
}



static int wr_readline_redraw(int count, int key) {
	wr_terminal_redraw();
	
	return 0;
}



static int wr_readline_next(int count, int key) {
	wr_windows_show_next();

	return 0;
}



static int wr_readline_previous(int count, int key) {
	wr_windows_show_previous();

	return 0;
}



static int wr_readline_pageup(int count, int key) {
	wr_buffer_pageup(wr_current_window->buffer);
	wr_window_update_status(wr_current_window);
	wr_terminal_redraw();
	
	return 0;
}



static int wr_readline_pagedown(int count, int key) {
	wr_buffer_pagedown(wr_current_window->buffer);
	wr_window_update_status(wr_current_window);
	wr_terminal_redraw();
	
	return 0;
}



static int wr_readline_home(int count, int key) {
	wr_buffer_home(wr_current_window->buffer);
	wr_window_update_status(wr_current_window);
	wr_terminal_redraw();
	
	return 0;
}



static int wr_readline_end(int count, int key) {
	wr_buffer_end(wr_current_window->buffer);
	wr_window_update_status(wr_current_window);
	wr_terminal_redraw();
	
	return 0;
}



static char ** wr_readline_completion_function(const char *text, int start, int end) {
	char			**matches = NULL;
#ifdef HAVE_RL_COMPLETION_MATCHES
	wr_completer_t	completer;
#endif
	wi_uinteger_t	i;
	wi_boolean_t	add;
	
	rl_attempted_completion_over = 1;
	
	if(wr_readline_password_callback)
		return NULL;

#ifdef HAVE_RL_COMPLETION_MATCHES
	completer = wr_command_completer(wi_string_with_cstring(rl_line_buffer));

	switch(completer) {
		case WR_COMPLETER_COMMAND:
			rl_filename_completion_desired = 0;
			rl_filename_quoting_desired = 0;
			rl_completion_append_character = ' ';

			matches = rl_completion_matches(text, wr_readline_command_generator);
			break;

		case WR_COMPLETER_NICKNAME:
			if(rl_line_buffer[0] == '/' || start != 0) {
				rl_filename_completion_desired = 1;
				rl_filename_quoting_desired = 1;
				rl_completion_append_character = ' ';
			} else {
				rl_filename_completion_desired = 0;
				rl_filename_quoting_desired = 0;
				rl_completion_append_character = ':';
			}

			matches = rl_completion_matches(text, wr_readline_nickname_generator);
			break;

		case WR_COMPLETER_FILENAME:
			if(wr_connected) {
				rl_filename_completion_desired = 1;
				rl_filename_quoting_desired = 1;
				rl_completion_append_character = '\0';

				wr_files_completing_directory = false;

				matches = rl_completion_matches(text, wr_readline_filename_generator);
			}
			break;

		case WR_COMPLETER_LOCAL_FILENAME:
			rl_filename_completion_desired = 1;
			rl_filename_quoting_desired = 1;
			rl_completion_append_character = '\0';

			matches = rl_completion_matches(text, rl_filename_completion_function);
			break;

		case WR_COMPLETER_DIRECTORY:
			if(wr_connected) {
				rl_filename_completion_desired = 1;
				rl_filename_quoting_desired = 1;
				rl_completion_append_character = '/';

				wr_files_completing_directory = true;

				matches = rl_completion_matches(text, wr_readline_filename_generator);
			}
			break;

		case WR_COMPLETER_BOOKMARK:
			rl_filename_completion_desired = 1;
			rl_filename_quoting_desired = 1;
			rl_completion_append_character = ' ';

			matches = rl_completion_matches(text, wr_readline_bookmark_generator);
			break;

		case WR_COMPLETER_IGNORE:
			rl_completion_append_character = ' ';

			matches = rl_completion_matches(text, wr_readline_ignore_generator);
			break;

		case WR_COMPLETER_NONE:
			break;
	}
#endif

	if(matches && text[0] != '/' && start == 0) {
		add = true;
		i = 0;
		
		while(matches[i + 1]) {
			if(strlen(matches[i]) != strlen(matches[i + 1])) {
				add = false;

				break;
			}

			i++;
		}

		if(add)
			rl_pending_input = ' ';
	}

	return matches;
}



#if HAVE_DECL_RL_COMPLETION_DISPLAY_MATCHES_HOOK
static void wr_readline_completion_display_matches(char **matches, int num_matches, int max_length) {
	wi_mutable_string_t		*string;
	wi_size_t				size;
	int						i;

	wr_printf_prefix(WI_STR("Possible matches:"));
	
	size		= wi_terminal_size(wr_terminal);
	string		= wi_mutable_string();
	max_length	= WI_MIN(max_length, (int) size.width);
	
	for(i = 1; i <= num_matches; i++) {
		wi_mutable_string_append_format(string, WI_STR("   %s%*s"),
			matches[i],
			WI_MAX(max_length - (int) strlen(matches[i]), 0) + 1,
			" ");

		if((int) wr_text_width(string) >= (int) size.width - max_length - max_length) {
			wr_printf(WI_STR("%@"), string);
			
			wi_mutable_string_set_string(string, WI_STR(""));
		}
	}
	
	if(wi_string_length(string) > 0)
		wr_printf(WI_STR("%@"), string);
}
#endif



static char * wr_readline_filename_quoting_function(char *text, int match_type, char *quote_pointer) {
	wi_mutable_string_t		*string;
	const char				*p;
	char					quote;

	string	= wi_mutable_string();
	quote	= quote_pointer ? *quote_pointer : '\0';
	
	/* readline skips a quote at the beginning, because there is one before the text already */
	if(quote && *text == quote)
		wi_mutable_string_append_bytes(string, &quote, 1);

	for(p = text; *p; p++) {
		if(quote && *p == quote) {
			/* the quote ends, is followed by a literal quote, and begins again */
			wi_mutable_string_append_format(string, WI_STR("%c\\%c%c"), quote, quote, quote);
		} else {
			if(!quote && strchr(WR_READLINE_QUOTED, *p))
				wi_mutable_string_append_cstring(string, "\\");
			
			wi_mutable_string_append_bytes(string, p, 1);
		}
	}

	return strdup(wi_string_cstring(string));
}



static char * wr_readline_filename_dequoting_function(char *text, int quote_char) {
	char	*value;
	int		i, bytes;

	bytes = strlen(text) + 1;
	value = wi_malloc(bytes);

	for(i = 0; *text && i < bytes; i++) {
		if(*text == '\\' && *(text + 1))
			text++;

		value[i] = *text++;
	}

	value[i] = '\0';

	return value;
}
