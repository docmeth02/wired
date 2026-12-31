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

#include <stdio.h>
#include <wired/wired.h>

#include "buffers.h"
#include "client.h"
#include "terminal.h"
#include "text.h"
#include "transfers.h"
#include "users.h"
#include "windows.h"

static void							wr_window_dealloc(wi_runtime_instance_t *);

static wr_wid_t						wr_window_wid(void);

static int							wr_column_padding(wi_string_t *, wi_uinteger_t);


wi_mutable_array_t					*wr_windows;

wr_window_t							*wr_console_window;
wr_window_t							*wr_current_window;

static wi_runtime_id_t				wr_window_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wr_window_runtime_class = {
	"wr_window_t",
	wr_window_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wr_windows_init(void) {
	wr_window_runtime_id = wi_runtime_register_class(&wr_window_runtime_class);

	wr_windows = wi_array_init(wi_mutable_array_alloc());

	wr_console_window = wr_window_init_with_chat(wr_window_alloc(), wr_public_chat);
	wr_windows_add_window(wr_console_window);

	wr_windows_show_window(wr_console_window);

	wr_windows_set_timestamp_format(WI_STR("%H:%M"));
}



void wr_windows_rewrap(void) {
	wi_enumerator_t	*enumerator;
	wr_window_t		*window;
	
	enumerator = wi_array_data_enumerator(wr_windows);
	
	while((window = wi_enumerator_next_data(enumerator)))
		wr_buffer_rewrap(window->buffer);
}



void wr_windows_clear(void) {
	wr_window_t		*window;
	wi_uinteger_t	i, count;

	count = wi_array_count(wr_windows);
	
	for(i = 0; i < count; i++) {
		window = WI_ARRAY(wr_windows, i);
		
		if(window != wr_console_window) {
			wr_windows_close_window(window);
			
			i--;
			count--;
		}
	}
	
	wr_windows_show_window(wr_console_window);
}



#pragma mark -

void wr_windows_set_timestamp_format(wi_string_t *timestamp_format) {
	if(wi_is_equal(timestamp_format, wr_timestamp_format))
		return;
	
	wi_release(wr_timestamp_format);
	wr_timestamp_format = wi_retain(timestamp_format);

	wr_printf_prefix(WI_STR("Using timestamp format %@"), wr_timestamp_format);
}



#pragma mark -

void wr_windows_add_window(wr_window_t *window) {
	wi_mutable_array_add_data(wr_windows, window);

	if(wr_window_is_private_chat(window) || wr_window_is_user(window)) {
		if(wr_window_is_user(window))
			wr_wprintf_prefix(window, WI_STR("Opened new window for private messages with %@"), wr_user_nick(window->user));
		else
			wr_wprintf_prefix(window, WI_STR("Opened new window for private chat"));
		
		wr_wprintf_prefix(window, WI_STR("Use ctrl-N/ctrl-P to cycle windows, and /close to exit"));
	}
}



void wr_windows_close_window(wr_window_t *window) {
	wi_uinteger_t	index, previous_index;
	
	index = wi_array_index_of_data(wr_windows, window);
	
	if(index == 0)
		previous_index = wi_array_count(wr_windows) - 1;
	else
		previous_index = index - 1;
	
	wr_windows_show_window(WI_ARRAY(wr_windows, previous_index));
	
	wi_mutable_array_remove_data_at_index(wr_windows, index);
}



wr_window_t * wr_windows_window_with_chat(wr_chat_t *chat) {
	wi_enumerator_t	*enumerator;
	wr_window_t		*window;

	enumerator = wi_array_data_enumerator(wr_windows);
	
	while((window = wi_enumerator_next_data(enumerator))) {
		if(wr_window_is_chat(window) && wi_is_equal(window->chat, chat))
			return window;
	}
	
	return NULL;
}



wr_window_t * wr_windows_window_with_user(wr_user_t *user) {
	wi_enumerator_t	*enumerator;
	wr_window_t		*window;
	
	enumerator = wi_array_data_enumerator(wr_windows);
	
	while((window = wi_enumerator_next_data(enumerator))) {
		if(wr_window_is_user(window) && wi_is_equal(window->user, user))
			return window;
	}
	
	return NULL;
}



wi_uinteger_t wr_windows_count(wi_boolean_t (*function)(wr_window_t *)) {
	wi_enumerator_t	*enumerator;
	wr_window_t		*window;
	wi_uinteger_t	count = 0;
	
	enumerator = wi_array_data_enumerator(wr_windows);
	
	while((window = wi_enumerator_next_data(enumerator))) {
		if((*function)(window))
			count++;
	}
	
	return count;
}



void wr_windows_show_next(void) {
	wi_uinteger_t	index, next_index;
	
	index = wi_array_index_of_data(wr_windows, wr_current_window);
	
	if(index == wi_array_count(wr_windows) - 1)
		next_index = 0;
	else
		next_index = index + 1;
	
	if(index != next_index)
		wr_windows_show_window(WI_ARRAY(wr_windows, next_index));
}



void wr_windows_show_previous(void) {
	wi_uinteger_t	index, previous_index;
	
	index = wi_array_index_of_data(wr_windows, wr_current_window);
	
	if(index == 0)
		previous_index = wi_array_count(wr_windows) - 1;
	else
		previous_index = index - 1;
	
	if(index != previous_index)
		wr_windows_show_window(WI_ARRAY(wr_windows, previous_index));
}



void wr_windows_show_window(wr_window_t *window) {
	if(wr_current_window != window) {
		wr_current_window = window;
		wr_current_window->status = WR_WINDOW_STATUS_IDLE;
		
		wr_terminal_redraw();
	}
}



#pragma mark -

wi_boolean_t wr_window_is_chat(wr_window_t *window) {
	return (window->type == WR_WINDOW_TYPE_CHAT);
}



wi_boolean_t wr_window_is_public_chat(wr_window_t *window) {
	return (window->type == WR_WINDOW_TYPE_CHAT && wi_is_equal(window->chat, wr_public_chat));
}



wi_boolean_t wr_window_is_private_chat(wr_window_t *window) {
	return (window->type == WR_WINDOW_TYPE_CHAT && !wi_is_equal(window->chat, wr_public_chat));
}



wi_boolean_t wr_window_is_user(wr_window_t *window) {
	return (window->type == WR_WINDOW_TYPE_USER);
}



void wr_window_update_status(wr_window_t *window) {
	if(wr_buffer_current_row(window->buffer) == wr_buffer_rows(window->buffer))
		window->status = WR_WINDOW_STATUS_IDLE;
}



#pragma mark -

wr_window_t * wr_window_alloc(void) {
	return wi_runtime_create_instance(wr_window_runtime_id, sizeof(wr_window_t));
}



wr_window_t * wr_window_init(wr_window_t *window) {
	window->buffer		= wr_buffer_init(wr_buffer_alloc());
	window->wid			= wr_window_wid();
	window->status		= WR_WINDOW_STATUS_IDLE;
	
	return window;
}



wr_window_t * wr_window_init_with_chat(wr_window_t *window, wr_chat_t *chat) {
	window = wr_window_init(window);

	window->type		= WR_WINDOW_TYPE_CHAT;
	window->chat		= wi_retain(chat);
	
	return window;
}



wr_window_t * wr_window_init_with_user(wr_window_t *window, wr_user_t *user) {
	window = wr_window_init(window);
	
	window->type		= WR_WINDOW_TYPE_USER;
	window->user		= wi_retain(user);
	window->topic.topic	= wi_retain(wr_user_nick(user));
	
	return window;
}



static void wr_window_dealloc(wi_runtime_instance_t *instance) {
	wr_window_t		*window = instance;
	
	wi_release(window->chat);
	wi_release(window->user);

	wi_release(window->topic.nick);
	wi_release(window->topic.date);
	wi_release(window->topic.topic);

	wi_release(window->buffer);
}



#pragma mark -

static wr_wid_t wr_window_wid(void) {
	wr_window_t		*window;

	if(wi_array_count(wr_windows) > 0) {
		window = wi_array_last_data(wr_windows);
		
		return window->wid + 1;
	}

	return 1;
}



#pragma mark -

/*
	The functions that take a format neutralize control characters in the formatted
	string. Only wr_wprint() writes its string as it is, for colors; its callers have
	to pass everything that does not originate in wire through wr_text_printable().
*/

void wr_printf(wi_string_t *fmt, ...) {
	wi_string_t		*string;
	va_list			ap;

	va_start(ap, fmt);
	string = wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	va_end(ap);

	wr_wprint(wr_current_window, wr_text_printable(string));

	wi_release(string);
}



void wr_wprintf(wr_window_t *window, wi_string_t *fmt, ...) {
	wi_string_t		*string;
	va_list			ap;

	va_start(ap, fmt);
	string = wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	va_end(ap);

	wr_wprint(window, wr_text_printable(string));
	
	wi_release(string);
}



void wr_printf_prefix(wi_string_t *fmt, ...) {
	wi_string_t		*string;
	va_list			ap;

	va_start(ap, fmt);
	string = wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	va_end(ap);

	wr_wprintf_prefix(wr_current_window, WI_STR("%@"), string);

	wi_release(string);
}



void wr_wprintf_prefix(wr_window_t *window, wi_string_t *fmt, ...) {
	wi_string_t		*string;
	va_list			ap;

	va_start(ap, fmt);
	string = wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	va_end(ap);

	wr_wprint(window, wi_string_with_format(WI_STR("%s%s%s%@"),
		WR_PREFIX_COLOR,
		WR_PREFIX,
		WR_END_COLOR,
		wr_text_printable(string)));

	wi_release(string);
}



void wr_printf_block(wi_string_t *fmt, ...) {
	wi_string_t		*string;
	va_list			ap;

	va_start(ap, fmt);
	string = wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	va_end(ap);

	wr_wprintf_block(wr_current_window, WI_STR("%@"), string);
	
	wi_release(string);
}



void wr_wprintf_block(wr_window_t *window, wi_string_t *fmt, ...) {
	wi_string_t		*string;
	va_list			ap;

	va_start(ap, fmt);
	string = wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	va_end(ap);

	wr_wprintf(window, WI_STR("%s%@"), WR_INDENT, string);

	wi_release(string);
}



void wr_wprint(wr_window_t *window, wi_string_t *string) {
	wi_enumerator_t	*enumerator;
	wi_string_t		*timestamp, *line, *indent;
	wi_boolean_t	active, visible = true;

	active		= (window == wr_current_window);
	timestamp	= wi_date_string_with_format(wi_date(), wr_timestamp_format);
	indent		= WI_STR("");
	enumerator	= wi_array_data_enumerator(wi_string_components_separated_by_string(string, WI_STR("\n")));
	
	/* the indent shows that a line belongs to the message before it */
	while((line = wi_enumerator_next_data(enumerator))) {
		line = wi_string_by_appending_string(indent, line);
		
		if(wi_string_length(timestamp) > 0)
			line = wi_string_with_format(WI_STR("%@ %@"), timestamp, line);
		
		if(!wr_buffer_add_line(window->buffer, line, active))
			visible = false;
		
		indent = WI_STR(WR_INDENT);
	}

	if(visible)
		window->status = WR_WINDOW_STATUS_IDLE;
	else if(window->status < WR_WINDOW_STATUS_ACTION)
		window->status = WR_WINDOW_STATUS_ACTION;

	wr_draw_divider();
}



void wr_wprint_say(wr_window_t *window, wi_string_t *nick, wi_string_t *chat) {
	wi_string_t		*prefix;
	const char		*color;
	wi_uinteger_t	length;

	length = wi_string_length(wr_nick);

	if(length > 4)
		length = 4;

	prefix = wi_string_substring_to_index(wr_nick, length);
	
	if(wi_string_has_prefix(chat, prefix)) {
		color = WR_HIGHLIGHT_COLOR;
		
		if(window->status < WR_WINDOW_STATUS_HIGHLIGHT)
			window->status = WR_WINDOW_STATUS_HIGHLIGHT;
	} else {
		color = WR_NICK_COLOR;
		
		if(window->status < WR_WINDOW_STATUS_CHAT)
			window->status = WR_WINDOW_STATUS_CHAT;
	}
		
	wr_wprint(window, wi_string_with_format(WI_STR("%s<%s%s%@%s%s>%s %@"),
		WR_SAY_COLOR,
		WR_END_COLOR,
		color,
		wr_text_printable_line(nick),
		WR_END_COLOR,
		WR_SAY_COLOR,
		WR_END_COLOR,
		wr_text_printable(chat)));
}



void wr_wprint_me(wr_window_t *window, wi_string_t *nick, wi_string_t *chat) {
	wi_string_t		*prefix;
	const char		*color;
	wi_uinteger_t	length;

	length = wi_string_length(wr_nick);

	if(length > 4)
		length = 4;

	prefix = wi_string_substring_to_index(wr_nick, length);
	
	if(wi_string_has_prefix(chat, prefix)) {
		color = WR_HIGHLIGHT_COLOR;
		
		if(window->status < WR_WINDOW_STATUS_HIGHLIGHT)
			window->status = WR_WINDOW_STATUS_HIGHLIGHT; 
	} else {
		color = NULL;
		
		if(window->status < WR_WINDOW_STATUS_CHAT)
			window->status = WR_WINDOW_STATUS_CHAT;
	}

	wr_wprint(window, wi_string_with_format(WI_STR("%s*%s %s%@%s %@"),
		WR_ME_COLOR,
		WR_END_COLOR,
		color ? color : "",
		wr_text_printable_line(nick),
		color ? WR_END_COLOR : "",
		wr_text_printable(chat)));
}



void wr_wprint_msg(wr_window_t *window, wi_string_t *nick, wi_string_t *message) {
	if(window->status < WR_WINDOW_STATUS_HIGHLIGHT)
		window->status = WR_WINDOW_STATUS_HIGHLIGHT;
	
	wr_wprint(window, wi_string_with_format(WI_STR("%s<%s%s%@%s%s>%s %@"),
		WR_SAY_COLOR,
		WR_END_COLOR,
		WR_HIGHLIGHT_COLOR,
		wr_text_printable_line(nick),
		WR_END_COLOR,
		WR_SAY_COLOR,
		WR_END_COLOR,
		wr_text_printable(message)));
}



void wr_print_server_info(void) {
	wr_printf_prefix(WI_STR("Server info:"));

	wr_printf_block(WI_STR("Name:         %@"), wr_server->name);
	wr_printf_block(WI_STR("Description:  %@"), wr_server->description);

	wr_printf_block(WI_STR("Uptime:       %@"), wr_string_for_interval_since_date(wr_server->startdate));

	wr_printf_block(WI_STR("Files:        %@"), wr_files_string_for_count(wr_server->files));
	wr_printf_block(WI_STR("Size:         %@"), wr_files_string_for_size(wr_server->size));
	wr_printf_block(WI_STR("Version:      %@"), wr_server->version);
	wr_printf_block(WI_STR("Protocol:     %.1f"), wr_server->protocol);
	wr_printf_block(WI_STR("SSL Protocol: %@"), wi_socket_cipher_version(wr_socket));
	wr_printf_block(WI_STR("Cipher:       %@/%lu bits"),
		wi_socket_cipher_name(wr_socket),
		wi_socket_cipher_bits(wr_socket));
	wr_printf_block(WI_STR("Certificate:  %@/%lu bits, %@"),
		wi_socket_certificate_name(wr_socket),
		wi_socket_certificate_bits(wr_socket),
		wi_socket_certificate_hostname(wr_socket));
	wr_printf_block(WI_STR("Fingerprint:  %@"), wr_fingerprint);
}



void wr_print_topic(wr_window_t *window) {
	wr_wprintf_prefix(window, WI_STR("Topic: %#@"), window->topic.topic);
	
	if(window->topic.nick) {
		wr_wprintf_prefix(window, WI_STR("Topic set by %@ - %@"),
			window->topic.nick, window->topic.date);
	}
}



/* one long name must not make every other line as long */
static int wr_column_padding(wi_string_t *string, wi_uinteger_t max_length) {
	wi_uinteger_t	width;
	
	width		= wr_text_width(string);
	max_length	= WI_MIN(max_length, wi_terminal_size(wr_terminal).width);
	
	return (max_length > width ? max_length - width : 0) + 4;
}



void wr_print_users(wr_window_t *window) {
	wi_enumerator_t	*enumerator;
	wi_array_t		*users;
	wr_user_t       *user;
	wi_uinteger_t    max_length = 0;
	
	if(window->chat == wr_public_chat)
		wr_wprintf_prefix(window, WI_STR("Users currently online:"));
	else
		wr_wprintf_prefix(window, WI_STR("Users in chat:"));
	
	users = wr_chat_users(window->chat);
	enumerator = wi_array_data_enumerator(users);
	
	while((user = wi_enumerator_next_data(enumerator)))
		max_length = WI_MAX(max_length, wr_text_width(wr_text_printable_line(wr_user_nick(user))));

	enumerator = wi_array_data_enumerator(users);

	while((user = wi_enumerator_next_data(enumerator)))
		wr_print_user(window, user, max_length);
}



void wr_print_user(wr_window_t *window, wr_user_t *user, wi_uinteger_t max_length) {
	wi_string_t		*nick;
	const char		*color;

	if(wr_user_is_admin(user) && !wr_user_is_idle(user))
		color = WR_ADMIN_COLOR;
	else if(wr_user_is_admin(user))
		color = WR_ADMIN_IDLE_COLOR;
	else if(!wr_user_is_idle(user))
		color = WR_USER_COLOR;
	else
		color = WR_USER_IDLE_COLOR;

	nick = wr_text_printable_line(wr_user_nick(user));

	wr_wprint(window, wi_string_with_format(WI_STR("%s%s%@%s%*s%#@"),
		WR_INDENT,
		color,
		nick,
		WR_END_COLOR,
		wr_column_padding(nick, max_length),
		" ",
		wr_text_printable_line(wr_user_status(user))));
}



void wr_print_files(void) {
	wi_enumerator_t	*enumerator;
	wr_file_t       *file;
	wi_uinteger_t    max_length = 0;
	
	enumerator = wi_array_data_enumerator(wr_files);
	
	while((file = wi_enumerator_next_data(enumerator)))
		max_length = WI_MAX(max_length, wr_text_width(wr_text_printable_line(wr_file_name(file))));
	
	enumerator = wi_array_data_enumerator(wr_files);
	
	while((file = wi_enumerator_next_data(enumerator)))
		wr_print_file(file, false, max_length);
}



void wr_print_file(wr_file_t *file, wi_boolean_t path, wi_uinteger_t max_length) {
	wi_string_t		*name, *size;
	const char		*color;

	switch(wr_file_type(file)) {
		case WR_FILE_UPLOADS:
			color = WR_UPLOADS_COLOR;
			break;

		case WR_FILE_DROPBOX:
			color = WR_DROPBOX_COLOR;
			break;

		case WR_FILE_DIRECTORY:
			color = WR_DIRECTORY_COLOR;
			break;

		case WR_FILE_FILE:
		default:
			color = WR_FILE_COLOR;
			break;
	}

	if(wr_file_type(file) == WR_FILE_FILE)
		size = wr_files_string_for_size(wr_file_size(file));
	else
		size = wr_files_string_for_count(wr_file_size(file));
	
	name = wr_text_printable_line(path ? wr_file_path(file) : wr_file_name(file));

	wr_wprint(wr_current_window, wi_string_with_format(WI_STR("%s%s%@%s%@%*s%@"),
		WR_INDENT,
		color,
		name,
		WR_END_COLOR,
		wr_file_type(file) != WR_FILE_FILE
			? WI_STR("/")
			: WI_STR(" "),
		wr_column_padding(name, max_length),
		" ",
		size));
}



#pragma mark -

void wr_draw_header(void) {
	wi_string_t		*topic;
	
	topic = wr_text_printable_line(wr_current_window->topic.topic);
	
	wi_terminal_move_printf(wr_terminal, wi_make_point(0, 0), WI_STR("%s%@%s"),
		WR_INTERFACE_COLOR,
		wr_text_by_fitting_width(topic ? topic : WI_STR(""), WI_STR(""), wi_terminal_size(wr_terminal).width),
		WR_END_COLOR);
	
	wr_terminal_reset_location();
}



/* transfers beyond half of the screen are not displayed */
wi_uinteger_t wr_visible_transfers(void) {
	wi_uinteger_t	count;
	
	count = wr_transfers ? wi_array_count(wr_transfers) : 0;
	
	return WI_MIN(count, wi_terminal_size(wr_terminal).height / 2 - 2);
}



void wr_draw_transfers(wi_boolean_t force) {
	static wi_time_interval_t	update;
	wi_string_t					*string, *status;
	wr_transfer_t				*transfer;
	wi_time_interval_t			interval;
	double						speed;
	wi_uinteger_t				i, count;
	
	interval = wi_monotonic_time_interval();
	
	if(!force && interval - update < 1.0)
		return;
	
	update = interval;
	
	wr_terminal_update_scroll();
	
	count = wr_visible_transfers();
	
	for(i = 0; i < count; i++) {
		transfer = WI_ARRAY(wr_transfers, i);
		
		if(transfer->state == WR_TRANSFER_RUNNING && interval - transfer->start_time > 0.0) {
			speed = (double) (transfer->total_transferred - transfer->total_offset) / (interval - transfer->start_time);
			
			status = wi_string_with_format(WI_STR(" %@/%@, %@/s"),
				wr_files_string_for_size(transfer->total_transferred),
				wr_files_string_for_size(transfer->total_size),
				wr_files_string_for_size(speed < (double) UINT32_MAX ? (wi_file_offset_t) speed : UINT32_MAX));
		}
		else if(transfer->state == WR_TRANSFER_QUEUED) {
			status = wi_string_with_format(WI_STR(" queued at %u"),
				transfer->queue);
		}
		else {
			status = WI_STR(" waiting");
		}
		
		string = wi_string_with_format(WI_STR("%lu %3.0f%%  %@"),
			transfer->tid,
			transfer->total_size > 0
				? 100.0 * ((double) transfer->total_transferred / (double) transfer->total_size)
				: 0.0,
			wr_text_printable_line(transfer->name));
		
		wi_terminal_move_printf(wr_terminal, wi_make_point(0, i + 1), WI_STR("%@"),
			wr_text_by_fitting_width(string, status, wi_terminal_size(wr_terminal).width));
	}
	
	wr_terminal_reset_location();
}



void wr_draw_divider(void) {
	wi_enumerator_t			*enumerator;
	wi_mutable_string_t		*string, *action;
	wi_string_t				*position;
	wr_window_t				*window;
	wi_size_t				size;
	const char				*color;
	wi_uinteger_t			users, row, rows, height, windows;
	
	string = wi_mutable_string_with_format(WI_STR("%s%#@"), WR_PREFIX, wr_text_printable_line(wr_nick));
	
	if(wr_connected && wr_server) {
		users = wi_array_count(wr_chat_users(wr_console_window->chat));
		
		wi_mutable_string_append_format(string, WI_STR(" - %@ - %lu %@"),
										wr_text_printable_line(wr_server->name),
										users,
										users == 1
											? WI_STR("user")
											: WI_STR("users"));
	}
	
	action = wi_mutable_string();
	windows = 0;
	
	enumerator = wi_array_data_enumerator(wr_windows);
	
	while((window = wi_enumerator_next_data(enumerator))) {
		switch(window->status) {
			case WR_WINDOW_STATUS_ACTION:
				color = WR_INTERFACE_COLOR;
				break;

			case WR_WINDOW_STATUS_CHAT:
				color = WR_STATUS_COLOR;
				break;

			case WR_WINDOW_STATUS_HIGHLIGHT:
				color = WR_HIGHLIGHT_COLOR;
				break;
				
			default:
				color = NULL;
				break;
		}
		
		if(color) {
			if(windows > 0)
				wi_mutable_string_append_string(action, WI_STR(","));
			
			wi_mutable_string_append_format(action, WI_STR("%s%s%s%lu%s%s"),
				WR_END_COLOR,
				WR_INTERFACE_COLOR,
				color,
				window->wid,
				WR_END_COLOR,
				WR_INTERFACE_COLOR);
			
			windows++;
		}
	}

	if(windows > 0)
		wi_mutable_string_append_format(string, WI_STR(" [%@]"), action);
	
	row		= wr_buffer_current_row(wr_current_window->buffer);
	rows	= wr_buffer_rows(wr_current_window->buffer);
	height	= wi_terminal_scroll(wr_terminal).length;
	
	if(row == rows)
		position = WI_STR("");
	else if(row <= height)
		position = WI_STR("TOP");
	else
		position = wi_string_with_format(WI_STR("%.0f%%"), 100.0 * ((double) (row - height) / (double) rows));
	
	size = wi_terminal_size(wr_terminal);

	wi_terminal_move_printf(wr_terminal, wi_make_point(0, size.height - 3), WI_STR("%s%@%s"),
		WR_INTERFACE_COLOR,
		wr_text_by_fitting_width(string, position, size.width),
		WR_END_COLOR);
	
	wr_terminal_reset_location();
}
