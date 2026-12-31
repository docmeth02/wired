/* $Id$ */

/*
 *  Copyright (c) 2004-2007 Axel Andersson
 *  Copyright (c) 2026 docmeth02 et al.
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

#include <curses.h>
#include <term.h>
#include <errno.h>
#include <limits.h>
#include <poll.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>
#include <wchar.h>
#include <wctype.h>
#include <histedit.h>
#include <openssl/crypto.h>

#if defined(HAVE_UTIL_H)
#include <util.h>
#elif defined(HAVE_PTY_H)
#include <pty.h>
#endif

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
#define WR_READLINE_QUOTED				" \t\n\v\f\r\\\"'" WR_FILES_WILDCARDS

/* not valid as a character, see wr_readline_getc() */
#define WR_READLINE_BYTE				0xDC00

/* the terminal of libedit, which displays a character in up to 8 columns */
#define WR_READLINE_ROWS				64
#define WR_READLINE_COLUMNS				65535
#define WR_READLINE_CHARACTER_COLUMNS	8

#define WR_READLINE_MAX_LENGTH			30000
#define WR_READLINE_HISTORY_SIZE		10000
#define WR_READLINE_PASSWORD_LENGTH		1024

/* in milliseconds, after the escape key by itself, and after more of a sequence */
#define WR_READLINE_ESCAPE_TIMEOUT		50
#define WR_READLINE_SEQUENCE_TIMEOUT	1000
#define WR_READLINE_SEQUENCE_LENGTH		32

/* how often a paste is offered to libedit, which may take the key for the second one of a combination */
#define WR_READLINE_PASTE_ATTEMPTS		3

#define WR_READLINE_PASTE_ON			"\033[?2004h"
#define WR_READLINE_PASTE_OFF			"\033[?2004l"


/* key sequences and internal functions get characters that no key sends, as libedit can only bind keys below 0x100 */
enum _wr_readline_key_character {
	WR_READLINE_KEY_END_OF_FILE			= 0x04,
	
	WR_READLINE_KEY_PAGE_UP				= 0x80,
	WR_READLINE_KEY_PAGE_DOWN,
	WR_READLINE_KEY_HOME,
	WR_READLINE_KEY_END,
	WR_READLINE_KEY_UP,
	WR_READLINE_KEY_DOWN,
	WR_READLINE_KEY_LEFT,
	WR_READLINE_KEY_RIGHT,
	WR_READLINE_KEY_WORD_LEFT,
	WR_READLINE_KEY_WORD_RIGHT,
	WR_READLINE_KEY_DELETE,
	WR_READLINE_KEY_LINE_START,
	WR_READLINE_KEY_LINE_END,
	WR_READLINE_KEY_PASTE,
	WR_READLINE_KEY_PASTE_END,
	WR_READLINE_KEY_PREVIOUS_CHARACTER,
	WR_READLINE_KEY_NEXT_CHARACTER,
	WR_READLINE_KEY_DELETE_CHARACTER
};

struct _wr_readline_key {
	const char							*sequence;
	wchar_t								character;
	const wchar_t						*function;
};
typedef struct _wr_readline_key			wr_readline_key_t;

struct _wr_readline_binding {
	wchar_t								character;
	const wchar_t						*function;
	wi_boolean_t						commands;
};
typedef struct _wr_readline_binding		wr_readline_binding_t;

typedef unsigned char					wr_readline_func_t(EditLine *, wint_t);

struct _wr_readline_function {
	const wchar_t						*name;
	wr_readline_func_t					*function;
};
typedef struct _wr_readline_function	wr_readline_function_t;

enum _wr_readline_input {
	WR_READLINE_CHARACTER,
	WR_READLINE_SKIP,
	WR_READLINE_INCOMPLETE
};
typedef enum _wr_readline_input			wr_readline_input_t;


static void							wr_terminal_update_size(void);
static void							wr_terminal_draw(void);

static void								wr_readline_read_settings(void);

static void								wr_readline_bind(wchar_t, const wchar_t *, wi_boolean_t);

static int								wr_readline_getc(EditLine *, wchar_t *);
static wi_boolean_t						wr_readline_read_character(wchar_t *);
static wr_readline_input_t				wr_readline_decode(const char *, wi_uinteger_t, wchar_t *, wi_uinteger_t *);
static wi_boolean_t						wr_readline_wait_for_rest(wi_uinteger_t);
static wi_boolean_t						wr_readline_read_paste(void);
static void								wr_readline_clear_paste(void);
static wi_boolean_t						wr_readline_edit_password(wchar_t);
static void								wr_readline_add_to_password(const wchar_t *, wi_uinteger_t);
static wchar_t							wr_readline_character_for_byte(char);
static wi_boolean_t						wr_readline_character_is_byte(wchar_t);
static wi_string_t *					wr_readline_string(const wchar_t *, wi_uinteger_t);
static wchar_t *						wr_readline_characters(wi_string_t *);

static void								wr_readline_redisplay(void);
static wi_uinteger_t					wr_readline_display_width(const wchar_t *, wi_uinteger_t, wi_uinteger_t);
static wi_uinteger_t					wr_readline_display_character(wchar_t, wi_mutable_string_t *);

static unsigned char					wr_readline_redraw(EditLine *, wint_t);
static unsigned char					wr_readline_next(EditLine *, wint_t);
static unsigned char					wr_readline_previous(EditLine *, wint_t);
static unsigned char					wr_readline_scroll(EditLine *, wint_t);
static unsigned char					wr_readline_paste(EditLine *, wint_t);
static wi_boolean_t						wr_readline_character_is_combining(wchar_t);
static wi_uinteger_t					wr_readline_previous_length(const LineInfoW *);
static wi_uinteger_t					wr_readline_next_length(const LineInfoW *);
static void								wr_readline_push(EditLine *, wchar_t, wi_uinteger_t);
static unsigned char					wr_readline_left(EditLine *, wint_t);
static unsigned char					wr_readline_right(EditLine *, wint_t);
static unsigned char					wr_readline_backspace(EditLine *, wint_t);
static unsigned char					wr_readline_delete(EditLine *, wint_t);
static unsigned char					wr_readline_delete_word(EditLine *, wint_t);

static unsigned char					wr_readline_complete(EditLine *, wint_t);
static wi_string_t *					wr_readline_word_to_complete(const LineInfoW *, wi_boolean_t, wi_uinteger_t *, char *);
static wi_array_t *						wr_readline_matches(wr_completer_t, wi_string_t *);
static wi_string_t *					wr_readline_common_prefix(wi_array_t *, wi_string_t *);
static wi_string_t *					wr_readline_quoted_string(wi_string_t *, char);
static void								wr_readline_print_matches(wi_array_t *);
static void								wr_readline_beep(void);


wi_terminal_t						*wr_terminal;

static wr_readline_password_func_t	*wr_readline_password_callback;

static EditLine						*wr_editline;
static HistoryW						*wr_history;

/* the modes of the terminal before wire started, and while the user can type */
static struct termios				wr_terminal_termios;
static struct termios				wr_readline_termios;

static wi_boolean_t					wr_readline_editing;
static wi_boolean_t					wr_readline_pasting;

static wchar_t						wr_readline_password[WR_READLINE_PASSWORD_LENGTH];
static wi_uinteger_t				wr_readline_password_length;

/* a paste that is not in the line yet */
static wchar_t						wr_readline_pasted[WR_READLINE_MAX_LENGTH + 1];
static wi_uinteger_t				wr_readline_pasted_length, wr_readline_paste_attempts;

static char							wr_readline_input[4096];
static wi_uinteger_t				wr_readline_input_offset, wr_readline_input_length;

static const wr_readline_function_t	wr_readline_functions[] = {
	{ L"wire-redraw",				wr_readline_redraw },
	{ L"wire-next-window",			wr_readline_next },
	{ L"wire-previous-window",		wr_readline_previous },
	{ L"wire-scroll",				wr_readline_scroll },
	{ L"wire-paste",				wr_readline_paste },
	{ L"wire-left",					wr_readline_left },
	{ L"wire-right",				wr_readline_right },
	{ L"wire-backspace",			wr_readline_backspace },
	{ L"wire-delete",				wr_readline_delete },
	{ L"wire-delete-word",			wr_readline_delete_word },
	{ L"wire-complete",				wr_readline_complete },
};

static const wr_readline_key_t		wr_readline_keys[] = {
	{ "\033[5~",		WR_READLINE_KEY_PAGE_UP,				L"wire-scroll" },
	{ "\033[6~",		WR_READLINE_KEY_PAGE_DOWN,				L"wire-scroll" },
	{ "\033[1~",		WR_READLINE_KEY_HOME,					L"wire-scroll" },
	{ "\033[4~",		WR_READLINE_KEY_END,					L"wire-scroll" },
	{ "\033[A",			WR_READLINE_KEY_UP,						NULL },
	{ "\033OA",			WR_READLINE_KEY_UP,						NULL },
	{ "\033[B",			WR_READLINE_KEY_DOWN,					NULL },
	{ "\033OB",			WR_READLINE_KEY_DOWN,					NULL },
	{ "\033[D",			WR_READLINE_KEY_LEFT,					L"wire-left" },
	{ "\033OD",			WR_READLINE_KEY_LEFT,					L"wire-left" },
	{ "\033[C",			WR_READLINE_KEY_RIGHT,					L"wire-right" },
	{ "\033OC",			WR_READLINE_KEY_RIGHT,					L"wire-right" },
	{ "\033[1;5D",		WR_READLINE_KEY_WORD_LEFT,				L"ed-prev-word" },
	{ "\033[1;3D",		WR_READLINE_KEY_WORD_LEFT,				L"ed-prev-word" },
	{ "\033[1;5C",		WR_READLINE_KEY_WORD_RIGHT,				L"em-next-word" },
	{ "\033[1;3C",		WR_READLINE_KEY_WORD_RIGHT,				L"em-next-word" },
	{ "\033[3~",		WR_READLINE_KEY_DELETE,					L"wire-delete" },
	{ "\033[H",			WR_READLINE_KEY_LINE_START,				L"ed-move-to-beg" },
	{ "\033OH",			WR_READLINE_KEY_LINE_START,				L"ed-move-to-beg" },
	{ "\033[F",			WR_READLINE_KEY_LINE_END,				L"ed-move-to-end" },
	{ "\033OF",			WR_READLINE_KEY_LINE_END,				L"ed-move-to-end" },
	{ "\033[200~",		WR_READLINE_KEY_PASTE,					L"wire-paste" },
	{ "\033[201~",		WR_READLINE_KEY_PASTE_END,				NULL },
};

static const wr_readline_binding_t	wr_readline_default_bindings[] = {
	{ 'R' & 0x1F,		L"em-inc-search-prev",		false },
	{ 'U' & 0x1F,		L"vi-kill-line-prev",		false },
	{ 'W' & 0x1F,		L"wire-delete-word",		false },
};

/* the last column tells if the key is the same in the command mode of vi */
static const wr_readline_binding_t	wr_readline_bindings[] = {
	{ 'B' & 0x1F,		L"wire-left",				false },
	{ 'F' & 0x1F,		L"wire-right",				false },
	{ 'H' & 0x1F,		L"wire-backspace",			false },
	{ 0x7F,				L"wire-backspace",			false },
	{ 'D' & 0x1F,		L"wire-delete",				true },
	{ 'I' & 0x1F,		L"wire-complete",			false },
	{ 'L' & 0x1F,		L"wire-redraw",				true },
	{ 'N' & 0x1F,		L"wire-next-window",		true },
	{ 'P' & 0x1F,		L"wire-previous-window",	true },
	
	{ WR_READLINE_KEY_PREVIOUS_CHARACTER,	L"ed-prev-char",		true },
	{ WR_READLINE_KEY_NEXT_CHARACTER,		L"ed-next-char",		true },
	{ WR_READLINE_KEY_DELETE_CHARACTER,		L"ed-delete-next-char",	true },
	
	/* a letter, but libedit takes it for the key of a function that the terminal has disabled */
	{ 0xFF,									L"ed-insert",			false },
};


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
	wr_readline_redisplay();
}



#pragma mark -

/*
	libedit only edits the line. It would wrap long ones over the rest of the screen,
	and fails if they don't fit on it. So it gets a terminal of its own that is wide
	enough, and wire displays the line and handles the user's terminal.
*/

void wr_readline_init(void) {
	const wr_readline_key_t		*key;
	const wr_readline_binding_t	*binding;
	HistEventW					event;
	struct winsize				size = { .ws_row = WR_READLINE_ROWS, .ws_col = WR_READLINE_COLUMNS };
	FILE						*terminal, *null;
	wi_uinteger_t				i;
	int							master, slave;
	
	tcgetattr(STDIN_FILENO, &wr_terminal_termios);
	
	terminal	= (openpty(&master, &slave, NULL, &wr_terminal_termios, &size) == 0) ? fdopen(slave, "r+") : NULL;
	null		= fopen("/dev/null", "w");
	wr_editline	= (terminal && null) ? el_init("wire", terminal, terminal, terminal) : NULL;
	wr_history	= history_winit();
	
	if(!wr_editline || !wr_history) {
		wr_terminal_close();
		fprintf(stderr, "wire: could not initialize the line editor\n");
		
		exit(1);
	}
	
	fcntl(master, F_SETFD, FD_CLOEXEC);
	fcntl(slave, F_SETFD, FD_CLOEXEC);
	
	el_wset(wr_editline, EL_SETFP, 1, null);
	el_wset(wr_editline, EL_SETFP, 2, null);
	
	history_w(wr_history, &event, H_SETSIZE, WR_READLINE_HISTORY_SIZE);
	el_wset(wr_editline, EL_HIST, history_w, wr_history);
	
	for(i = 0; i < WI_ARRAY_SIZE(wr_readline_functions); i++)
		el_wset(wr_editline, EL_ADDFN, wr_readline_functions[i].name, L"wire", wr_readline_functions[i].function);
	
	el_wset(wr_editline, EL_EDITOR, L"emacs");
	
	for(i = 0; i < WI_ARRAY_SIZE(wr_readline_default_bindings); i++) {
		binding = &wr_readline_default_bindings[i];
		wr_readline_bind(binding->character, binding->function, binding->commands);
	}
	
	wr_readline_read_settings();
	
	/* what wire depends on has to come after the settings */
	el_wset(wr_editline, EL_EDITMODE, 1);
	el_wset(wr_editline, EL_GETCFN, wr_readline_getc);
	
	for(i = 0; i < WI_ARRAY_SIZE(wr_readline_keys); i++) {
		key = &wr_readline_keys[i];
		
		if(key->function)
			wr_readline_bind(key->character, key->function, true);
	}
	
	for(i = 0; i < WI_ARRAY_SIZE(wr_readline_bindings); i++) {
		binding = &wr_readline_bindings[i];
		wr_readline_bind(binding->character, binding->function, binding->commands);
	}
	
	/* keys arrive at once and unchanged, but those for signals and flow control keep their meaning */
	wr_readline_termios = wr_terminal_termios;
	wr_readline_termios.c_iflag &= ~(ICRNL | INLCR | IGNCR);
	wr_readline_termios.c_lflag &= ~(ECHO | ICANON);
	wr_readline_termios.c_cc[VLNEXT] = _POSIX_VDISABLE;
#ifdef VDSUSP
	wr_readline_termios.c_cc[VDSUSP] = _POSIX_VDISABLE;
#endif
	wr_readline_termios.c_cc[VDISCARD] = _POSIX_VDISABLE;
	wr_readline_termios.c_cc[VMIN] = 1;
	wr_readline_termios.c_cc[VTIME] = 0;
	
	wr_readline_resume();
}



void wr_readline_close(void) {
	wi_terminal_printf(wr_terminal, WI_STR(WR_READLINE_PASTE_OFF));
	
	tcsetattr(STDIN_FILENO, TCSADRAIN, &wr_terminal_termios);
}



static void wr_readline_bind(wchar_t character, const wchar_t *function, wi_boolean_t commands) {
	const wchar_t	key[] = { character, 0 };
	
	el_wset(wr_editline, EL_BIND, key, function, NULL);
	
	/* the command mode of vi has a table of its own */
	if(commands)
		el_wset(wr_editline, EL_BIND, L"-a", key, function, NULL);
}



/* like el_source(3), which reads beyond the end of the lines and then ignores some */
static void wr_readline_read_settings(void) {
	wi_file_t		*file;
	wi_string_t		*string;
	TokenizerW		*tokenizer;
	const wchar_t	**argv;
	wchar_t			*line;
	int				argc;
	
	file = wi_file_for_reading(wi_string_by_appending_path_component(wr_files_home_path(), WI_STR(".editrc")));
	
	if(!file)
		return;
	
	tokenizer = tok_winit(NULL);
	
	while((string = wi_file_read_line(file))) {
		line = wr_readline_characters(wi_string_by_deleting_surrounding_whitespace(string));
		
		if(*line && *line != '#') {
			if(tok_wstr(tokenizer, line, &argc, &argv) == 0 && argc > 0)
				el_wparse(wr_editline, argc, argv);
			
			tok_wreset(tokenizer);
		}
		
		wi_free(line);
	}
	
	tok_wend(tokenizer);
}



/* also after wire was suspended, as the shell changes the terminal */
void wr_readline_resume(void) {
	tcsetattr(STDIN_FILENO, TCSADRAIN, &wr_readline_termios);
	
	wi_terminal_printf(wr_terminal, WI_STR(WR_READLINE_PASTE_ON));
}



#pragma mark -

/* lets the user edit a line, during which everything else goes on, and handles it */
void wr_readline_read_line(void) {
	wr_readline_password_func_t		*callback;
	HistEventW						event;
	const wchar_t					*line;
	wi_string_t						*string;
	int								count;
	
	wr_readline_editing = true;
	line = el_wgets(wr_editline, &count);
	wr_readline_editing = false;
	
	if(!line || count <= 0) {
		/* end of file, or the terminal is gone */
		wr_running = 0;
		
		return;
	}
	
	string = wr_readline_string(line, (line[count - 1] == '\n' || line[count - 1] == '\r') ? count - 1 : count);
	
	/* an empty line is displayed during the command */
	wr_readline_redisplay();
	
	if(wr_readline_password_callback) {
		callback = wr_readline_password_callback;
		wr_readline_password_callback = NULL;
		
		string = wr_readline_string(wr_readline_password, wr_readline_password_length);
		wr_readline_password_length = 0;
		
		/* everything before the offset has been used, including the password */
		OPENSSL_cleanse(wr_readline_password, sizeof(wr_readline_password));
		OPENSSL_cleanse(wr_readline_input, wr_readline_input_offset);
		
		(*callback)(string);
	}
	else if(wi_string_length(string) > 0) {
		history_w(wr_history, &event, H_ENTER, line);
		
		wr_parse_command(string, true);
	}
}



void wr_readline_ask_password(wr_readline_password_func_t *callback) {
	wr_readline_password_callback = callback;
	
	wr_terminal_reset_location();
}



#pragma mark -

/*
	libedit gets its input here. Bytes that are not valid in the character set of the
	locale become characters from WR_READLINE_BYTE up, which wr_readline_string() turns
	into the same bytes again, for users of /charset. Key sequences become a single
	character, so that the escape key works by itself. The text of a paste, which must
	not be taken for keys, waits in wr_readline_pasted for the key of the paste. A
	password never gets to libedit, which would keep deleted text.
*/

static int wr_readline_getc(EditLine *editline, wchar_t *character) {
	const LineInfoW	*info;
	wi_uinteger_t	count;
	
	info	= el_wline(editline);
	count	= info->lastchar - info->buffer;
	
	/* libedit reads beyond a row that typing has filled, unless it displays everything again */
	if(count * WR_READLINE_CHARACTER_COLUMNS >= WR_READLINE_COLUMNS)
		el_wset(editline, EL_REFRESH);
	
	while(true) {
		if(wr_readline_pasted_length > 0) {
			if(wr_readline_paste_attempts < WR_READLINE_PASTE_ATTEMPTS) {
				wr_readline_paste_attempts++;
				*character = WR_READLINE_KEY_PASTE;
				
				return 1;
			}
			
			wr_readline_clear_paste();
			wr_readline_beep();
		}
		
		if(!wr_readline_read_character(character))
			return 0;
		
		if(*character == WR_READLINE_KEY_PASTE) {
			if(!wr_readline_read_paste())
				return 0;
			
			if(wr_readline_password_callback) {
				wr_readline_add_to_password(wr_readline_pasted, wr_readline_pasted_length);
				wr_readline_clear_paste();
			}
		}
		else if(wr_readline_password_callback) {
			if(*character == WR_READLINE_KEY_END_OF_FILE && wr_readline_password_length == 0)
				return 0;
			
			if(wr_readline_edit_password(*character))
				return 1;
		}
		else if(count >= WR_READLINE_MAX_LENGTH && !iswcntrl(*character)) {
			wr_readline_beep();
		}
		else {
			return 1;
		}
	}
}



/* returns false at the end of the input */
static wi_boolean_t wr_readline_read_character(wchar_t *character) {
	const char		*input;
	wi_uinteger_t	length;
	ssize_t			bytes;
	
	while(wr_running) {
		input	= wr_readline_input + wr_readline_input_offset;
		length	= wr_readline_input_length - wr_readline_input_offset;
		
		switch(wr_readline_decode(input, length, character, &length)) {
			case WR_READLINE_CHARACTER:
				wr_readline_input_offset += length;
				
				return true;
			
			case WR_READLINE_SKIP:
				wr_readline_input_offset += length;
				
				continue;
			
			case WR_READLINE_INCOMPLETE:
				break;
		}
		
		memmove(wr_readline_input, input, length);
		wr_readline_input_length = length;
		wr_readline_input_offset = 0;
		
		if(length == 0 || wr_readline_pasting) {
			wr_readline_redisplay();
			wr_runloop_run_until_input();
			
			if(!wr_running)
				break;
		}
		else if(!wr_readline_wait_for_rest(length)) {
			*character = wr_readline_character_for_byte(wr_readline_input[0]);
			wr_readline_input_offset = 1;
			
			return true;
		}
		
		bytes = read(STDIN_FILENO, wr_readline_input + length, sizeof(wr_readline_input) - length);
		
		if(bytes == 0 || (bytes < 0 && errno != EINTR && errno != EAGAIN))
			break;
		
		if(bytes > 0)
			wr_readline_input_length += bytes;
	}
	
	return false;
}



static wr_readline_input_t wr_readline_decode(const char *input, wi_uinteger_t available, wchar_t *character, wi_uinteger_t *length) {
	const wr_readline_key_t		*key;
	mbstate_t					state;
	wi_uinteger_t				i, key_length;
	size_t						size;
	
	*length = available;
	
	if(available == 0)
		return WR_READLINE_INCOMPLETE;
	
	if(input[0] == '\033') {
		for(i = 0; i < WI_ARRAY_SIZE(wr_readline_keys); i++) {
			key			= &wr_readline_keys[i];
			key_length	= strlen(key->sequence);
			
			/* a paste contains nothing but text */
			if(wr_readline_pasting && key->character != WR_READLINE_KEY_PASTE_END)
				continue;
			
			if(strncmp(input, key->sequence, WI_MIN(available, key_length)) == 0) {
				if(available < key_length)
					return WR_READLINE_INCOMPLETE;
				
				/* libedit has these keys itself, and users can bind the sequences in ~/.editrc */
				if((key->character == WR_READLINE_KEY_UP || key->character == WR_READLINE_KEY_DOWN) &&
				   !wr_readline_password_callback) {
					*character	= '\033';
					*length		= 1;
					
					return WR_READLINE_CHARACTER;
				}
				
				*character	= key->character;
				*length		= key_length;
				
				return WR_READLINE_CHARACTER;
			}
		}
		
		/* the sequences of all other keys mean nothing, and must not end up in the line */
		if(!wr_readline_pasting && available > 1 && (input[1] == '[' || input[1] == 'O')) {
			for(i = 2; i < available && i < WR_READLINE_SEQUENCE_LENGTH && input[i] >= 0x20 && input[i] < 0x40; i++)
				;
			
			if(i == available)
				return WR_READLINE_INCOMPLETE;
			
			if(input[i] >= 0x40 && input[i] < 0x7F) {
				*length = i + 1;
				
				return WR_READLINE_SKIP;
			}
		}
	}
	
	memset(&state, 0, sizeof(state));
	size = mbrtowc(character, input, available, &state);
	
	if(size == (size_t) -2)
		return WR_READLINE_INCOMPLETE;
	
	if(size == (size_t) -1) {
		*character	= wr_readline_character_for_byte(input[0]);
		*length		= 1;
	} else {
		*length		= (size == 0) ? 1 : size;
	}
	
	/* stand for keys, but no key sends them */
	if(*character >= 0x80 && *character < 0xA0)
		return WR_READLINE_SKIP;
	
	return WR_READLINE_CHARACTER;
}



/* the rest of a key sequence or character follows at once, but not always together with its start */
static wi_boolean_t wr_readline_wait_for_rest(wi_uinteger_t length) {
	struct pollfd		pfd;
	wi_time_interval_t	deadline, interval;
	int					result;
	
	pfd.fd		= STDIN_FILENO;
	pfd.events	= POLLIN;
	
	interval	= ((length > 1) ? WR_READLINE_SEQUENCE_TIMEOUT : WR_READLINE_ESCAPE_TIMEOUT) / 1000.0;
	deadline	= wi_monotonic_time_interval() + interval;
	
	do {
		result		= poll(&pfd, 1, interval * 1000.0);
		interval	= deadline - wi_monotonic_time_interval();
	} while(result < 0 && errno == EINTR && interval > 0.0 && wr_running);
	
	return (result > 0);
}



#pragma mark -

/* returns false at the end of the input */
static wi_boolean_t wr_readline_read_paste(void) {
	wchar_t			character, previous = 0;
	wi_boolean_t	result;
	
	wr_readline_pasting = true;
	
	while((result = wr_readline_read_character(&character)) && character != WR_READLINE_KEY_PASTE_END) {
		/* the terminal may translate both characters of a line break */
		if(character == '\r' || character == '\n') {
			if((previous == '\r' || previous == '\n') && previous != character) {
				previous = 0;
				
				continue;
			}
			
			previous = character;
			character = '\n';
		} else {
			previous = character;
		}
		
		if(character != 0 && wr_readline_pasted_length < WR_READLINE_MAX_LENGTH)
			wr_readline_pasted[wr_readline_pasted_length++] = character;
	}
	
	wr_readline_pasting = false;
	
	return result;
}



static void wr_readline_clear_paste(void) {
	OPENSSL_cleanse(wr_readline_pasted, wr_readline_pasted_length * sizeof(wchar_t));
	
	wr_readline_pasted_length	= 0;
	wr_readline_paste_attempts	= 0;
}



/* returns true if the key is for libedit, whose line stays empty */
static wi_boolean_t wr_readline_edit_password(wchar_t character) {
	switch(character) {
		case '\r':
		case '\n':
		case 'L' & 0x1F:
		case 'N' & 0x1F:
		case 'P' & 0x1F:
		case WR_READLINE_KEY_PAGE_UP:
		case WR_READLINE_KEY_PAGE_DOWN:
		case WR_READLINE_KEY_HOME:
		case WR_READLINE_KEY_END:
			return true;
		
		case 'H' & 0x1F:
		case 0x7F:
			while(wr_readline_password_length > 0) {
				if(!wr_readline_character_is_combining(wr_readline_password[--wr_readline_password_length]))
					break;
			}
			break;
		
		case 'U' & 0x1F:
		case 'W' & 0x1F:
			wr_readline_password_length = 0;
			break;
		
		case '\033':
			/* a combination with the meta key */
			if(wr_readline_input_offset < wr_readline_input_length && wr_readline_input[wr_readline_input_offset] != '\033')
				wr_readline_read_character(&character);
			break;
		
		default:
			if(!iswcntrl(character))
				wr_readline_add_to_password(&character, 1);
			break;
	}
	
	return false;
}



static void wr_readline_add_to_password(const wchar_t *characters, wi_uinteger_t count) {
	if(count > WR_READLINE_PASSWORD_LENGTH - wr_readline_password_length) {
		wr_readline_beep();
		
		return;
	}
	
	wmemcpy(wr_readline_password + wr_readline_password_length, characters, count);
	wr_readline_password_length += count;
}



#pragma mark -

static wchar_t wr_readline_character_for_byte(char byte) {
	return ((unsigned char) byte < 0x80) ? byte : WR_READLINE_BYTE + (unsigned char) byte;
}



static wi_boolean_t wr_readline_character_is_byte(wchar_t character) {
	return (character >= WR_READLINE_BYTE + 0x80 && character <= WR_READLINE_BYTE + 0xFF);
}



static wi_string_t * wr_readline_string(const wchar_t *characters, wi_uinteger_t count) {
	wi_mutable_string_t		*string;
	mbstate_t				state;
	wi_uinteger_t			i;
	size_t					size;
	char					buffer[MB_LEN_MAX];
	
	string = wi_mutable_string();
	
	for(i = 0; i < count; i++) {
		/* a key, which libedit inserts after Control-V */
		if(characters[i] >= 0x80 && characters[i] < 0xA0)
			continue;
		
		if(wr_readline_character_is_byte(characters[i])) {
			buffer[0]	= characters[i] - WR_READLINE_BYTE;
			size		= 1;
		} else {
			memset(&state, 0, sizeof(state));
			size = wcrtomb(buffer, characters[i], &state);
		}
		
		/* the character set of the locale may not have it */
		if(size == (size_t) -1) {
			buffer[0]	= '?';
			size		= 1;
		}
		
		wi_mutable_string_append_bytes(string, buffer, size);
	}
	
	return string;
}



/* the caller has to free the result */
static wchar_t * wr_readline_characters(wi_string_t *string) {
	const char		*cstring;
	wchar_t			*characters;
	mbstate_t		state;
	wi_uinteger_t	i, length, count = 0;
	size_t			size;
	
	cstring		= wi_string_cstring(string);
	length		= wi_string_length(string);
	characters	= wi_malloc((length + 1) * sizeof(wchar_t));
	
	for(i = 0; i < length; i += size) {
		memset(&state, 0, sizeof(state));
		size = mbrtowc(&characters[count], cstring + i, length - i, &state);
		
		if(size == 0 || size == (size_t) -1 || size == (size_t) -2) {
			characters[count] = wr_readline_character_for_byte(cstring[i]);
			size = 1;
		}
		
		count++;
	}
	
	return characters;
}



#pragma mark -

/* displays the part of the line around the cursor, and everything that is not text in a harmless form */
static void wr_readline_redisplay(void) {
	static wi_uinteger_t	start;
	wi_mutable_string_t		*string;
	const LineInfoW			*info;
	wi_point_t				point;
	wi_uinteger_t			i, cursor, count, width, before, total, next;
	
	point = wi_make_point(0, wi_terminal_size(wr_terminal).height - 2);
	
	if(wr_readline_password_callback) {
		wi_terminal_move_printf(wr_terminal, point, WI_STR("Password: "));
		wi_terminal_clear_line(wr_terminal);
		
		return;
	}
	
	if(!wr_readline_editing) {
		wi_terminal_move(wr_terminal, point);
		wi_terminal_clear_line(wr_terminal);
		
		return;
	}
	
	info	= el_wline(wr_editline);
	cursor	= info->cursor - info->buffer;
	count	= info->lastchar - info->buffer;
	
	/* writing into the last column could wrap */
	width	= wi_terminal_size(wr_terminal).width - 1;
	next	= (cursor < count) ? cursor + 1 : cursor;
	total	= wr_readline_display_width(info->buffer, 0, count);
	
	if(total <= width) {
		start = 0;
	}
	else if(start > cursor || wr_readline_display_width(info->buffer, start, next) > width) {
		for(start = cursor, before = 0; start > 0; start--) {
			before += wr_readline_display_character(info->buffer[start - 1], NULL);
			
			if(before > width * 2 / 3)
				break;
		}
	}
	
	string = wi_mutable_string();
	
	for(i = start, total = 0; i < count; i++) {
		total += wr_readline_display_character(info->buffer[i], NULL);
		
		if(total > width)
			break;
		
		/* the character it belongs to is not displayed */
		if(total > 0)
			wr_readline_display_character(info->buffer[i], string);
	}
	
	wi_terminal_move_printf(wr_terminal, point, WI_STR("%@"), string);
	wi_terminal_clear_line(wr_terminal);
	
	point.x = wr_readline_display_width(info->buffer, start, cursor);
	wi_terminal_move(wr_terminal, point);
}



static wi_uinteger_t wr_readline_display_width(const wchar_t *characters, wi_uinteger_t from, wi_uinteger_t to) {
	wi_uinteger_t	width = 0;
	
	for(; from < to; from++)
		width += wr_readline_display_character(characters[from], NULL);
	
	return width;
}



/* returns the width in columns */
static wi_uinteger_t wr_readline_display_character(wchar_t character, wi_mutable_string_t *string) {
	int		width;
	
	if(character < 0x20 || character == 0x7F) {
		if(string)
			wi_mutable_string_append_format(string, WI_STR("^%c"), character ^ 0x40);
		
		return 2;
	}
	
	width = wr_readline_character_is_byte(character) ? 1 : wcwidth(character);
	
	if(width < 0 || wr_text_is_control(character) ||
	   (character >= WR_READLINE_BYTE + 0x80 && character < WR_READLINE_BYTE + 0xA0)) {
		character = WR_TEXT_REPLACEMENT_CHARACTER;
		width = 1;
	}
	
	if(string)
		wi_mutable_string_append_string(string, wr_readline_string(&character, 1));
	
	return width;
}



#pragma mark -

static unsigned char wr_readline_redraw(EditLine *editline, wint_t key) {
	wr_terminal_redraw();
	
	return CC_NORM;
}



static unsigned char wr_readline_next(EditLine *editline, wint_t key) {
	wr_windows_show_next();

	return CC_NORM;
}



static unsigned char wr_readline_previous(EditLine *editline, wint_t key) {
	wr_windows_show_previous();

	return CC_NORM;
}



static unsigned char wr_readline_scroll(EditLine *editline, wint_t key) {
	switch(key) {
		case WR_READLINE_KEY_PAGE_UP:
			wr_buffer_pageup(wr_current_window->buffer);
			break;
		
		case WR_READLINE_KEY_PAGE_DOWN:
			wr_buffer_pagedown(wr_current_window->buffer);
			break;
		
		case WR_READLINE_KEY_HOME:
			wr_buffer_home(wr_current_window->buffer);
			break;
		
		case WR_READLINE_KEY_END:
			wr_buffer_end(wr_current_window->buffer);
			break;
	}
	
	wr_window_update_status(wr_current_window);
	wr_terminal_redraw();
	
	return CC_NORM;
}



/* line breaks in the text don't end the line */
static unsigned char wr_readline_paste(EditLine *editline, wint_t key) {
	const LineInfoW	*info;
	wi_uinteger_t	count;
	
	info = el_wline(editline);
	
	/* the key itself after Control-V */
	if(info->cursor > info->buffer && info->cursor[-1] == WR_READLINE_KEY_PASTE) {
		el_deletestr(editline, 1);
		info = el_wline(editline);
	}
	
	count = WR_READLINE_MAX_LENGTH - WI_MIN(info->lastchar - info->buffer, WR_READLINE_MAX_LENGTH);
	
	if(count < wr_readline_pasted_length)
		wr_readline_pasted[count] = 0;
	
	el_winsertstr(editline, wr_readline_pasted);
	wr_readline_clear_paste();
	
	return CC_REFRESH;
}



/* accents and the like belong to the character before them */
static wi_boolean_t wr_readline_character_is_combining(wchar_t character) {
	return (character >= 0x80 && !wr_readline_character_is_byte(character) && wcwidth(character) == 0);
}



static wi_uinteger_t wr_readline_previous_length(const LineInfoW *info) {
	const wchar_t	*p = info->cursor;
	
	while(p > info->buffer && wr_readline_character_is_combining(*--p))
		;
	
	return info->cursor - p;
}



static wi_uinteger_t wr_readline_next_length(const LineInfoW *info) {
	const wchar_t	*p = info->cursor;
	
	if(p < info->lastchar)
		p++;
	
	while(p < info->lastchar && wr_readline_character_is_combining(*p))
		p++;
	
	return p - info->cursor;
}



/* only libedit's own functions can move the cursor */
static void wr_readline_push(EditLine *editline, wchar_t key, wi_uinteger_t count) {
	wchar_t			*keys;
	
	if(count > 0) {
		keys = wi_malloc((count + 1) * sizeof(wchar_t));
		wmemset(keys, key, count);
		el_wpush(editline, keys);
		wi_free(keys);
	}
}



static unsigned char wr_readline_left(EditLine *editline, wint_t key) {
	wr_readline_push(editline, WR_READLINE_KEY_PREVIOUS_CHARACTER, wr_readline_previous_length(el_wline(editline)));
	
	return CC_NORM;
}



static unsigned char wr_readline_right(EditLine *editline, wint_t key) {
	wr_readline_push(editline, WR_READLINE_KEY_NEXT_CHARACTER, wr_readline_next_length(el_wline(editline)));
	
	return CC_NORM;
}



static unsigned char wr_readline_backspace(EditLine *editline, wint_t key) {
	el_deletestr(editline, wr_readline_previous_length(el_wline(editline)));
	
	return CC_REFRESH;
}



static unsigned char wr_readline_delete(EditLine *editline, wint_t key) {
	const LineInfoW		*info;
	
	info = el_wline(editline);
	
	if(key == WR_READLINE_KEY_END_OF_FILE && info->lastchar == info->buffer)
		return CC_EOF;
	
	wr_readline_push(editline, WR_READLINE_KEY_DELETE_CHARACTER, wr_readline_next_length(info));
	
	return CC_NORM;
}



/* unlike libedit's own function, this one only stops at spaces */
static unsigned char wr_readline_delete_word(EditLine *editline, wint_t key) {
	const LineInfoW		*info;
	const wchar_t		*p;
	
	info	= el_wline(editline);
	p		= info->cursor;
	
	while(p > info->buffer && iswspace(*(p - 1)))
		p--;
	
	while(p > info->buffer && !iswspace(*(p - 1)))
		p--;
	
	el_deletestr(editline, info->cursor - p);
	
	return CC_REFRESH;
}



#pragma mark -

/* pressing the key twice displays the matches if there are several */
static unsigned char wr_readline_complete(EditLine *editline, wint_t key) {
	static wi_string_t		*last_line;
	const LineInfoW			*info;
	wi_array_t				*matches;
	wi_string_t				*line, *before, *word;
	wi_mutable_string_t		*insertion;
	wchar_t					*characters;
	wr_completer_t			completer;
	wi_uinteger_t			start, count, length;
	wi_boolean_t			quoting;
	char					quote;
	
	if(wr_readline_password_callback)
		return CC_NORM;
	
	info		= el_wline(editline);
	line		= wr_readline_string(info->buffer, info->lastchar - info->buffer);
	before		= wr_readline_string(info->buffer, info->cursor - info->buffer);
	quoting		= wi_string_has_prefix(line, WI_STR("/"));
	completer	= wr_command_completer(line);
	word		= wr_readline_word_to_complete(info, quoting, &start, &quote);
	matches		= wr_readline_matches(completer, word);
	count		= wi_array_count(matches);
	
	if(count == 0) {
		wr_readline_beep();
		
		return CC_NORM;
	}
	
	insertion	= wi_mutable_string();
	word		= (count == 1) ? WI_ARRAY(matches, 0) : wr_readline_common_prefix(matches, word);
	
	wi_mutable_string_append_string(insertion, quoting ? wr_readline_quoted_string(word, quote) : word);
	
	/* the name of a folder ends with a slash, and can be continued */
	if(count == 1 && !wi_string_has_suffix(word, WI_STR("/"))) {
		if(quoting && quote)
			wi_mutable_string_append_bytes(insertion, &quote, 1);
		
		if(!quoting && start == 0)
			wi_mutable_string_append_cstring(insertion, ":");
		
		wi_mutable_string_append_cstring(insertion, " ");
	}
	
	/* the listing of the files may have taken a while, but the user could not type */
	info = el_wline(editline);
	characters = wr_readline_characters(insertion);
	length = (info->cursor - info->buffer) - start;
	
	if((info->lastchar - info->buffer) - length + wcslen(characters) > WR_READLINE_MAX_LENGTH) {
		wi_free(characters);
		wr_readline_beep();
		
		return CC_NORM;
	}
	
	el_deletestr(editline, length);
	el_winsertstr(editline, characters);
	wi_free(characters);
	
	if(count > 1) {
		if(wi_is_equal(before, last_line))
			wr_readline_print_matches(matches);
		else
			wr_readline_beep();
	}
	
	info = el_wline(editline);
	wi_release(last_line);
	last_line = wi_retain(wr_readline_string(info->buffer, info->cursor - info->buffer));
	
	return CC_REFRESH;
}



/* the word before the cursor without its quotes, separated like in wi_array_init_with_argument_string() */
static wi_string_t * wr_readline_word_to_complete(const LineInfoW *info, wi_boolean_t quoting, wi_uinteger_t *start, char *quote) {
	wi_mutable_string_t		*word;
	const wchar_t			*p;
	
	word	= wi_mutable_string();
	*start	= 0;
	*quote	= '\0';
	
	for(p = info->buffer; p < info->cursor; p++) {
		if(quoting && *quote) {
			if(*p == *quote) {
				*quote = '\0';
				
				continue;
			}
		}
		else if(iswspace(*p)) {
			wi_mutable_string_set_string(word, WI_STR(""));
			*start = p - info->buffer + 1;
			
			continue;
		}
		else if(quoting && (*p == '"' || *p == '\'')) {
			*quote = *p;
			
			continue;
		}
		else if(quoting && *p == '\\') {
			if(++p == info->cursor)
				break;
		}
		
		wi_mutable_string_append_string(word, wr_readline_string(p, 1));
	}
	
	return word;
}



static wi_array_t * wr_readline_matches(wr_completer_t completer, wi_string_t *word) {
	wi_mutable_array_t	*matches;
	wi_array_t			*array = NULL;
	wi_uinteger_t		i;
	
	switch(completer) {
		case WR_COMPLETER_COMMAND:
			array = wr_command_completions(word);
			break;

		case WR_COMPLETER_NICKNAME:
			array = wr_user_completions(word);
			break;

		case WR_COMPLETER_FILENAME:
		case WR_COMPLETER_DIRECTORY:
			if(wr_connected)
				array = wr_file_completions(word, (completer == WR_COMPLETER_DIRECTORY));
			break;

		case WR_COMPLETER_LOCAL_FILENAME:
			array = wr_local_file_completions(word);
			break;

		case WR_COMPLETER_BOOKMARK:
			array = wr_bookmark_completions(word);
			break;

		case WR_COMPLETER_IGNORE:
			array = wr_ignore_completions(word);
			break;

		case WR_COMPLETER_NONE:
			break;
	}
	
	if(!array)
		return wi_array();
	
	matches = wi_autorelease(wi_mutable_copy(array));
	wi_mutable_array_sort(matches, wi_string_compare);
	
	for(i = 1; i < wi_array_count(matches); i++) {
		if(wi_is_equal(WI_ARRAY(matches, i), WI_ARRAY(matches, i - 1)))
			wi_mutable_array_remove_data_at_index(matches, i--);
	}
	
	return matches;
}



/* what the user typed stays if the matches have less in common, as they may differ in case */
static wi_string_t * wr_readline_common_prefix(wi_array_t *matches, wi_string_t *word) {
	wi_enumerator_t		*enumerator;
	wi_string_t			*match, *prefix;
	wchar_t				*first, *other;
	wi_uinteger_t		i, count;
	
	first		= wr_readline_characters(WI_ARRAY(matches, 0));
	count		= wcslen(first);
	enumerator	= wi_array_data_enumerator(matches);
	
	while((match = wi_enumerator_next_data(enumerator))) {
		other = wr_readline_characters(match);
		
		for(i = 0; i < count && first[i] == other[i]; i++)
			;
		
		count = i;
		wi_free(other);
	}
	
	prefix = wr_readline_string(first, count);
	wi_free(first);
	
	return (wi_string_length(prefix) >= wi_string_length(word)) ? prefix : word;
}



static wi_string_t * wr_readline_quoted_string(wi_string_t *string, char quote) {
	wi_mutable_string_t		*result;
	const char				*p;
	
	result = wi_mutable_string();
	
	if(quote)
		wi_mutable_string_append_bytes(result, &quote, 1);
	
	for(p = wi_string_cstring(string); *p; p++) {
		if(quote && *p == quote) {
			/* the quote ends, is followed by a literal quote, and begins again */
			wi_mutable_string_append_format(result, WI_STR("%c\\%c%c"), quote, quote, quote);
		} else {
			if(!quote && strchr(WR_READLINE_QUOTED, *p))
				wi_mutable_string_append_cstring(result, "\\");
			
			wi_mutable_string_append_bytes(result, p, 1);
		}
	}
	
	return result;
}



static void wr_readline_print_matches(wi_array_t *matches) {
	wi_enumerator_t			*enumerator;
	wi_mutable_string_t		*string;
	wi_string_t				*match;
	wi_uinteger_t			width, match_width, max_width = 0;
	
	wr_printf_prefix(WI_STR("Possible matches:"));
	
	width		= wi_terminal_size(wr_terminal).width;
	string		= wi_mutable_string();
	enumerator	= wi_array_data_enumerator(matches);
	
	while((match = wi_enumerator_next_data(enumerator)))
		max_width = WI_MAX(max_width, wr_text_width(match));
	
	max_width	= WI_MIN(max_width, width);
	enumerator	= wi_array_data_enumerator(matches);
	
	while((match = wi_enumerator_next_data(enumerator))) {
		match_width = wr_text_width(match);
		
		wi_mutable_string_append_format(string, WI_STR("   %@%*s"),
			match,
			(int) (max_width > match_width ? max_width - match_width : 0) + 1,
			" ");
		
		if(wr_text_width(string) + max_width + max_width >= width) {
			wr_printf(WI_STR("%@"), string);
			
			wi_mutable_string_set_string(string, WI_STR(""));
		}
	}
	
	if(wi_string_length(string) > 0)
		wr_printf(WI_STR("%@"), string);
}



static void wr_readline_beep(void) {
	wi_terminal_printf(wr_terminal, WI_STR("\a"));
}
