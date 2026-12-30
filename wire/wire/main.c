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

#include <errno.h>
#include <fcntl.h>
#include <locale.h>
#include <langinfo.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>
#include <openssl/ssl.h>
#include <histedit.h>
#include <wired/wired.h>

#include "buffers.h"
#include "chats.h"
#include "client.h"
#include "commands.h"
#include "files.h"
#include "ignores.h"
#include "main.h"
#include "terminal.h"
#include "transfers.h"
#include "trust.h"
#include "users.h"
#include "version.h"
#include "windows.h"

static void							wr_cleanup(void);
static void							wr_usage(void);
static void							wr_version(void);

static void							wr_locale_init(void);

static void							wr_signals_init(void);
static void							wr_signals_set_handler(int, void (*)(int));
static void							wr_sig_redraw(int);
static void							wr_sig_quit(int);
static void							wr_sig_crash(int);
static wi_boolean_t					wr_is_interrupted(void);

static void							wr_log_callback(wi_log_level_t, wi_string_t *);

static void							wr_runloop(wi_array_t *, wi_time_interval_t);
static void							wr_runloop_stdin_callback(wi_socket_t *);
static void							wr_runloop_signal_callback(wi_socket_t *);


static wi_mutable_array_t			*wr_runloop_sockets;
static wi_socket_t					*wr_runloop_signal_socket;
static wi_pool_t					*wr_runloop_pool;
static wi_boolean_t					wr_runloop_input;
static uint32_t						wr_runloop_awaited_message;
static wi_boolean_t					wr_runloop_received;

static int							wr_signal_pipe[2];
static volatile sig_atomic_t		wr_signal_redraw;
static volatile sig_atomic_t		wr_signal_resume;
static struct termios				wr_signal_termios;

volatile sig_atomic_t				wr_running = 1;

wi_boolean_t						wr_debug;
wi_date_t							*wr_start_date;


int main(int argc, const char **argv) {
	wi_pool_t			*pool;
	wi_string_t			*path;
	wi_file_t			*file;	
	int					ch;

	/* init libwired */
	wi_initialize();
	wi_load(argc, argv);
	
	pool = wi_pool_init(wi_pool_alloc());
	
	/* init core systems */
	wr_version_init();
	wr_start_date = wi_date_init(wi_date_alloc());
	
	/* parse command line switches */
	while((ch = getopt(argc, (char * const *) argv, "DhVv")) != -1) {
		switch(ch) {
			case 'D':
				wr_debug = true;

				wi_log_level = WI_LOG_DEBUG;
				wi_log_file = true;
				wi_log_path = WI_STR("wire.out");
				break;

			case 'V':
			case 'v':
				wr_version();
				break;

			case '?':
			case 'h':
			default:
				wr_usage();
				break;
		}
	}

	argc -= optind;
	argv += optind;

	if(!isatty(STDIN_FILENO) || !isatty(STDOUT_FILENO)) {
		fprintf(stderr, "wire: standard input and output must be a terminal\n");
		
		return 1;
	}
	
	/* keep options of commands from writing over the screen */
	opterr = 0;

	/* open log */
	wi_log_open();
	
	/* create ~/.wire */
	wi_fs_create_directory(wr_files_wire_path(), 0700);
	
	/* init subsystems */
	wr_locale_init();
	wr_signals_init();
	wi_socket_interrupt_callback = wr_is_interrupted;
	
	if(!wr_terminal_init()) {
		fprintf(stderr, "wire: this type of terminal is not supported, check the TERM variable\n");
		
		return 1;
	}
	
	wr_runloop_init();
	wr_readline_init();
	wr_chats_init();
	wr_buffers_init();
	wr_windows_init();
	
	if(!wr_debug)
		wi_log_callback = wr_log_callback;

	wr_client_init();
	wr_users_init();
	wr_ignores_init();
	wr_files_init();
	wr_transfers_init();
	wr_servers_init();
	
	/* open default settings */
	path = wi_string_by_appending_path_component(wr_files_wire_path(), WI_STR(WR_WIRE_CONFIG));
	file = wi_file_for_reading(path);

	if(file)
		wr_parse_file(file);
	else
		wr_printf_prefix(WI_STR("%@: %m"), path);

	/* read specified bookmark */
	if(*argv && wr_running) {
		path = wi_string_by_appending_path_component(wr_files_wire_path(), wi_string_with_cstring(*argv));
		file = wi_file_for_reading(path);

		if(file)
			wr_parse_file(file);
		else
			wr_printf_prefix(WI_STR("%@: %m"), path);
	}
	
	/* clean up pool after startup */
	wi_pool_drain(pool);
	
	/* enter event loop */
	wr_runloop_run();
	
	/* clean up */
	wr_cleanup();
	wi_release(pool);
	
	return 0;
}



static void wr_cleanup(void) {
	if(wr_connected)
		wr_disconnect();

	wr_readline_close();
	wr_terminal_close();
}



static void wr_usage(void) {
	fprintf(stderr,
"Usage: wire [-Dhv] [bookmark]\n\
\n\
Options:\n\
    -D             enable debug mode\n\
    -h             display this message\n\
    -v             display version information\n\
\n\
If specified, ~/.wire/<bookmark> is loaded on startup.\n\
\n\
By Axel Andersson <%s>\n", WR_BUGREPORT);

	exit(2);
}



static void wr_version(void) {
	fprintf(stderr, "Wire %s, protocol %s, %s, libedit %d.%d\n",
		wi_string_cstring(wr_version_string),
		wi_string_cstring(wr_protocol_version_string),
		SSLeay_version(SSLEAY_VERSION),
		LIBEDIT_MAJOR, LIBEDIT_MINOR);

	exit(2);
}



#pragma mark -

static void wr_locale_init(void) {
	setlocale(LC_CTYPE, "");
	
	/* without a locale in the environment, libedit and wcwidth(3) would only know ASCII */
	if(strcmp(nl_langinfo(CODESET), "US-ASCII") == 0 || strcmp(nl_langinfo(CODESET), "ANSI_X3.4-1968") == 0) {
		if(!setlocale(LC_CTYPE, "UTF-8"))
			setlocale(LC_CTYPE, "C.UTF-8");
	}
}



#pragma mark -

static void wr_signals_init(void) {
	int			i;
	
	if(pipe(wr_signal_pipe) < 0) {
		perror("wire: pipe");
		
		exit(1);
	}
	
	for(i = 0; i < 2; i++) {
		fcntl(wr_signal_pipe[i], F_SETFL, O_NONBLOCK);
		fcntl(wr_signal_pipe[i], F_SETFD, FD_CLOEXEC);
	}
	
	tcgetattr(STDIN_FILENO, &wr_signal_termios);
	
	signal(SIGPIPE, SIG_IGN);
	
	wr_signals_set_handler(SIGWINCH, wr_sig_redraw);
	wr_signals_set_handler(SIGCONT, wr_sig_redraw);
	wr_signals_set_handler(SIGINT, wr_sig_quit);
	wr_signals_set_handler(SIGTERM, wr_sig_quit);
	wr_signals_set_handler(SIGQUIT, wr_sig_quit);
	wr_signals_set_handler(SIGHUP, wr_sig_quit);
	wr_signals_set_handler(SIGILL, wr_sig_crash);
	wr_signals_set_handler(SIGBUS, wr_sig_crash);
	wr_signals_set_handler(SIGSEGV, wr_sig_crash);
	wr_signals_set_handler(SIGABRT, wr_sig_crash);
}



static void wr_signals_set_handler(int signum, void (*handler)(int)) {
	struct sigaction	action;
	
	memset(&action, 0, sizeof(action));
	action.sa_handler = handler;
	action.sa_flags = SA_RESTART;
	sigemptyset(&action.sa_mask);
	
	sigaction(signum, &action, NULL);
}



/* the handlers only set a flag and wake up the run loop, which does the work */

static void wr_sig_redraw(int sigraised) {
	int			error = errno;
	
	wr_signal_redraw = 1;
	
	if(sigraised == SIGCONT)
		wr_signal_resume = 1;
	
	(void) write(wr_signal_pipe[1], "", 1);
	
	errno = error;
}



static void wr_sig_quit(int sigraised) {
	int			error = errno;
	
	wr_running = 0;
	
	(void) write(wr_signal_pipe[1], "", 1);
	
	errno = error;
}



/* ends connection attempts */
static wi_boolean_t wr_is_interrupted(void) {
	return !wr_running;
}



/* restores the terminal with async-signal-safe functions only, then crashes again without a handler */
static void wr_sig_crash(int sigraised) {
	static const char	reset[] = "\033[r\033[0m\033[?2004l\033[999;1H\n";
	
	tcsetattr(STDIN_FILENO, TCSANOW, &wr_signal_termios);
	
	(void) write(STDOUT_FILENO, reset, sizeof(reset) - 1);
	
	signal(sigraised, SIG_DFL);
	raise(sigraised);
}



#pragma mark -

static void wr_log_callback(wi_log_level_t level, wi_string_t *string) {
	wr_printf_prefix(WI_STR("%@"), string);
}



#pragma mark -

wi_array_t * wr_bookmark_completions(wi_string_t *text) {
	wi_enumerator_t		*enumerator;
	wi_mutable_array_t	*array;
	wi_array_t			*bookmarks;
	wi_string_t			*bookmark;
	
	array		= wi_mutable_array();
	bookmarks	= wi_fs_directory_contents_at_path(wr_files_wire_path());
	
	if(!bookmarks)
		return array;
	
	enumerator = wi_array_data_enumerator(bookmarks);
	
	while((bookmark = wi_enumerator_next_data(enumerator))) {
		if(!wi_is_equal(bookmark, WI_STR(WR_TRUST_FILE)) &&
		   wi_string_index_of_string(bookmark, text, WI_STRING_SMART_CASE_INSENSITIVE) == 0)
			wi_mutable_array_add_data(array, bookmark);
	}
	
	return array;
}



#pragma mark -

void wr_runloop_init(void) {
	wi_socket_t			*socket;
	
	wr_runloop_sockets = wi_array_init(wi_mutable_array_alloc());
	
	wr_runloop_signal_socket = wi_socket_init_with_descriptor(wi_socket_alloc(), wr_signal_pipe[0]);
	wi_socket_set_direction(wr_runloop_signal_socket, WI_SOCKET_READ);
	wr_runloop_add_socket(wr_runloop_signal_socket, wr_runloop_signal_callback);

	socket = wi_socket_init_with_descriptor(wi_socket_alloc(), STDIN_FILENO);
	wi_socket_set_direction(socket, WI_SOCKET_READ);
	wr_runloop_add_socket(socket, wr_runloop_stdin_callback);
	wi_release(socket);
}



void wr_runloop_add_socket(wi_socket_t *socket, wr_runloop_callback_func_t *callback) {
	wi_socket_set_data(socket, callback);
	wi_mutable_array_add_data(wr_runloop_sockets, socket);
}



void wr_runloop_remove_socket(wi_socket_t *socket) {
	wi_mutable_array_remove_data(wr_runloop_sockets, socket);
}



void wr_runloop_run(void) {
	wr_runloop_pool = wi_pool_init(wi_pool_alloc());
	
	while(wr_running) {
		wr_readline_read_line();
		
		wi_pool_drain(wr_runloop_pool);
	}
	
	wi_release(wr_runloop_pool);
}



/* handles everything else while the user does not type; nothing that is autoreleased survives this */
void wr_runloop_run_until_input(void) {
	static wi_time_interval_t	ping_interval;
	wi_time_interval_t			interval;
	
	if(ping_interval == 0.0)
		ping_interval = wi_monotonic_time_interval();
	
	wr_runloop_input = false;
	
	while(wr_running && !wr_runloop_input) {
		wr_runloop(wr_runloop_sockets, 5.0);
		
		wr_transfers_stop_stalled();
		
		interval = wi_monotonic_time_interval();
		
		if(wr_connected && interval - ping_interval > 60.0) {
			wr_send_ping(WR_REQUEST_NONE);
			
			ping_interval = interval;
		}
		
		wi_pool_drain(wr_runloop_pool);
	}
}



/* waits for a reply from the server while the user can't type, for at most the given time; returns false if an
   error or nothing arrived instead */
wi_boolean_t wr_runloop_run_for_message(uint32_t message, wi_time_interval_t timeout) {
	wi_array_t				*array;
	wi_time_interval_t		deadline, interval;
	
	if(!wr_connected)
		return false;
	
	array		= wi_array_init_with_data(wi_array_alloc(), wr_runloop_signal_socket, wr_socket, NULL);
	deadline	= wi_monotonic_time_interval() + timeout;
	
	wr_runloop_awaited_message = message;
	wr_runloop_received = false;
	
	while(wr_running && wr_connected && wr_runloop_awaited_message != 0) {
		interval = deadline - wi_monotonic_time_interval();
		
		if(interval <= 0.0)
			break;
		
		wr_runloop(array, interval);
	}
	
	wr_runloop_awaited_message = 0;
	
	wi_release(array);
	
	return (wr_connected && wr_runloop_received);
}



/* a message of the request that wire waits for */
void wr_runloop_received_message(uint32_t message) {
	if(wr_runloop_awaited_message == 0)
		return;
	
	if(message == wr_runloop_awaited_message)
		wr_runloop_received = true;
	
	if(wr_runloop_received || (message >= 500 && message < 600))
		wr_runloop_awaited_message = 0;
}



#pragma mark -

static void wr_runloop(wi_array_t *array, wi_time_interval_t timeout) {
	wi_socket_t					*socket;
	wr_runloop_callback_func_t	*callback;
	
	socket = wi_socket_wait_multiple(array, timeout);
	
	if(socket) {
		callback = wi_socket_data(socket);
		
		(*callback)(socket);
	}
}



static void wr_runloop_stdin_callback(wi_socket_t *socket) {
	wr_runloop_input = true;
}



static void wr_runloop_signal_callback(wi_socket_t *socket) {
	char		buffer[64];
	
	while(read(wi_socket_descriptor(socket), buffer, sizeof(buffer)) > 0)
		;
	
	if(wr_signal_resume) {
		wr_signal_resume = 0;
		
		wr_readline_resume();
	}
	
	if(wr_signal_redraw) {
		wr_signal_redraw = 0;
		
		wr_terminal_resize();
	}
}
