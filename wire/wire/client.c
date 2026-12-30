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
#include <langinfo.h>
#include <string.h>
#include <wired/wired.h>

#include "client.h"
#include "commands.h"
#include "files.h"
#include "ignores.h"
#include "main.h"
#include "server.h"
#include "terminal.h"
#include "transfers.h"
#include "trust.h"
#include "users.h"
#include "version.h"
#include "windows.h"

struct _wr_message {
	uint32_t						message;
	wi_uinteger_t					fields;			/* minimum number, handlers check for the others */

	void							(*action)(wi_array_t *);
};
typedef struct _wr_message			wr_message_t;


static wi_boolean_t					wr_needs_conversion(void);

static wi_boolean_t					wr_send_string(wi_string_t *);

static void							wr_add_listed_file(wi_mutable_array_t *, wi_array_t *);
static void							wr_print_limit(wi_boolean_t *, wi_string_t *);

static wi_socket_t *				wr_connect_to_addresses(wi_string_t *, wi_array_t *, wi_uinteger_t);

static void							wr_runloop_server_callback(wi_socket_t *);

static void							wr_parse_message(wi_string_t *);
static void							wr_parse_error(uint32_t);

static void							wr_msg_200(wi_array_t *);
static void							wr_msg_201(wi_array_t *);
static void							wr_msg_202(wi_array_t *);
static void							wr_msg_300(wi_array_t *);
static void							wr_msg_301(wi_array_t *);
static void							wr_msg_302(wi_array_t *);
static void							wr_msg_303(wi_array_t *);
static void							wr_msg_304(wi_array_t *);
static void							wr_msg_305(wi_array_t *);
static void							wr_msg_306(wi_array_t *);
static void							wr_msg_307(wi_array_t *);
static void							wr_msg_308(wi_array_t *);
static void							wr_msg_309(wi_array_t *);
static void							wr_msg_310(wi_array_t *);
static void							wr_msg_311(wi_array_t *);
static void							wr_msg_320(wi_array_t *);
static void							wr_msg_321(wi_array_t *);
static void							wr_msg_322(wi_array_t *);
static void							wr_msg_330(wi_array_t *);
static void							wr_msg_331(wi_array_t *);
static void							wr_msg_332(wi_array_t *);
static void							wr_msg_341(wi_array_t *);
static void							wr_msg_400(wi_array_t *);
static void							wr_msg_401(wi_array_t *);
static void							wr_msg_402(wi_array_t *);
static void							wr_msg_410(wi_array_t *);
static void							wr_msg_411(wi_array_t *);
static void							wr_msg_420(wi_array_t *);
static void							wr_msg_421(wi_array_t *);

static const wr_message_t			wr_messages[] = {
	{ 200, 7, wr_msg_200 },
	{ 201, 0, wr_msg_201 },
	{ 202, 0, wr_msg_202 },
	{ 300, 3, wr_msg_300 },
	{ 301, 3, wr_msg_301 },
	{ 302, 8, wr_msg_302 },
	{ 303, 2, wr_msg_303 },
	{ 304, 5, wr_msg_304 },
	{ 305, 2, wr_msg_305 },
	{ 306, 3, wr_msg_306 },
	{ 307, 3, wr_msg_307 },
	{ 308, 15, wr_msg_308 },
	{ 309, 2, wr_msg_309 },
	{ 310, 8, wr_msg_310 },
	{ 311, 1, wr_msg_311 },
	{ 320, 3, wr_msg_320 },
	{ 321, 0, wr_msg_321 },
	{ 322, 3, wr_msg_322 },
	{ 330, 1, wr_msg_330 },
	{ 331, 2, wr_msg_331 },
	{ 332, 2, wr_msg_332 },
	{ 340, 0, NULL },
	{ 341, 6, wr_msg_341 },
	{ 400, 3, wr_msg_400 },
	{ 401, 2, wr_msg_401 },
	{ 402, 6, wr_msg_402 },
	{ 410, 3, wr_msg_410 },
	{ 411, 2, wr_msg_411 },
	{ 420, 3, wr_msg_420 },
	{ 421, 0, wr_msg_421 },
	{ 602, 0, NULL },
};


wi_string_encoding_t				*wr_client_string_encoding;
wi_string_encoding_t				*wr_server_string_encoding;

wi_string_t							*wr_host;
wi_uinteger_t						wr_port;

wr_server_t							*wr_server;

wi_string_t							*wr_nick;
wi_string_t							*wr_status;
wi_string_t							*wr_icon;
wi_string_t							*wr_login;
wi_string_t							*wr_password;

wi_string_t							*wr_icon_path;
wi_string_t							*wr_timestamp_format;

static const char					wr_default_icon[] =
	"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"
	"Vy/xW31D+jfvNtPdS+ASBQAAAABJRU5ErkJggg==";

wi_socket_tls_t						*wr_socket_tls;
wi_socket_t							*wr_socket;
wi_address_t						*wr_address;
wi_string_t							*wr_fingerprint;

static wi_mutable_string_t			*wr_receive_buffer;

uint64_t							wr_received_bytes;
uint64_t							wr_transferred_bytes;

wi_integer_t						wr_news_count;
wi_integer_t						wr_news_limit;

/* the requests that follow the PINGs without a reply, the one that the server is replying to, and the last one sent */
static wi_mutable_array_t			*wr_requests;
static wr_request_t					wr_request;
static wr_request_t					wr_sent_request;

/* what the server has sent of the listing for wr_request */
static wi_uinteger_t				wr_listing_size;

/* what the user has been told about on this connection */
static wi_boolean_t					wr_users_limited;
static wi_boolean_t					wr_messages_limited;
static wi_boolean_t					wr_invitations_limited;
static wi_time_interval_t			wr_ping_time;

wi_boolean_t						wr_connected;
wi_boolean_t						wr_logged_in;


void wr_client_init(void) {
	wr_socket_tls = wi_socket_tls_init_with_type(wi_socket_tls_alloc(), WI_SOCKET_TLS_CLIENT);
	
	if(!wr_socket_tls)
		wi_log_error(WI_STR("Could not create TLS context: %m"));
	
	wr_server_string_encoding = wi_string_encoding_init_with_charset(
		wi_string_encoding_alloc(),
		WI_STR("UTF-8"),
		WI_STRING_ENCODING_IGNORE | WI_STRING_ENCODING_TRANSLITERATE);
	
	if(!wr_set_charset(wi_string_with_cstring(nl_langinfo(CODESET))))
		wr_set_charset(WI_STR("UTF-8"));
	
	wr_receive_buffer = wi_string_init(wi_mutable_string_alloc());
	wr_requests = wi_array_init(wi_mutable_array_alloc());
	
	wr_nick = wi_retain(wi_user_name());
	wr_icon = wi_string_init_with_cstring(wi_string_alloc(), wr_default_icon);
}



#pragma mark -

wi_boolean_t wr_set_charset(wi_string_t *charset) {
	wi_string_encoding_t	*encoding;
	wi_integer_t			options;
	
	if(wr_client_string_encoding && wi_is_equal(charset, wi_string_encoding_charset(wr_client_string_encoding)))
		return true;
	
	options = WI_STRING_ENCODING_IGNORE | WI_STRING_ENCODING_TRANSLITERATE;
	encoding = wi_string_encoding_init_with_charset(wi_string_encoding_alloc(),
													charset,
													options);
	
	if(!encoding)
		return false;

	wi_release(wr_client_string_encoding);
	wr_client_string_encoding = encoding;
	
	wr_printf_prefix(WI_STR("Using character set %@"), charset);
	
	return true;
}



wi_string_t * wr_string_by_converting_to_client(wi_string_t *string) {
	if(!wr_needs_conversion())
		return string;
	
	return wi_string_by_converting_encoding(string, wr_server_string_encoding, wr_client_string_encoding);
}



wi_string_t * wr_string_by_converting_from_client(wi_string_t *string) {
	if(!wr_needs_conversion())
		return string;
	
	return wi_string_by_converting_encoding(string, wr_client_string_encoding, wr_server_string_encoding);
}



/* converting between equal character sets would drop invalid characters, which file names may contain */
static wi_boolean_t wr_needs_conversion(void) {
	return (wr_client_string_encoding &&
			!wi_is_equal(wi_string_encoding_charset(wr_client_string_encoding), wi_string_encoding_charset(wr_server_string_encoding)));
}



#pragma mark -

void wr_connect(wi_string_t *hostname, wi_uinteger_t port, wi_string_t *login, wi_string_t *password) {
	wi_array_t			*addresses;
	wi_socket_t			*socket;
	wi_string_t			*fingerprint;
	
	if(wr_connected)
		wr_disconnect();
	
	wr_printf_prefix(WI_STR("Connecting to %@..."), hostname);
	
	if(port == 0)
		port = WR_CONTROL_PORT;
	
	addresses = wi_host_connect_addresses(wi_host_with_string(hostname));
	
	if(!addresses) {
		wr_printf_prefix(WI_STR("Could not resolve \"%@\": %m"),
			hostname);
		
		return;
	}
	
	socket = wr_connect_to_addresses(hostname, addresses, port);
	
	if(!socket)
		return;
	
	fingerprint = wi_socket_certificate_fingerprint(socket);
	
	/* nothing is sent to the server before this check */
	if(!wr_trust_check(hostname, port, fingerprint)) {
		wi_socket_close(socket);
		
		return;
	}

	wr_printf_prefix(WI_STR("Connected using %@/%@/%lu bits, logging in..."),
		wi_socket_cipher_version(socket),
		wi_socket_cipher_name(socket),
		wi_socket_cipher_bits(socket));

	wr_files_reset_cwd(hostname, port);
	
	wr_connected	= true;
	wr_host			= wi_retain(hostname);
	wr_port			= port;
	wr_login		= wi_retain(login);
	wr_password		= wi_retain(password);
	wr_socket		= wi_retain(socket);
	wr_address		= wi_retain(wi_socket_address(socket));
	wr_fingerprint	= wi_retain(fingerprint);
	
	wi_socket_set_direction(wr_socket, WI_SOCKET_READ);
	wr_runloop_add_socket(wr_socket, wr_runloop_server_callback);
	wr_send_command(WI_STR("HELLO"));
}



static wi_socket_t * wr_connect_to_addresses(wi_string_t *hostname, wi_array_t *addresses, wi_uinteger_t port) {
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*sockets;
	wi_address_t			*address;
	wi_socket_t				*socket;
	
	sockets = wi_mutable_array();
	enumerator = wi_array_data_enumerator(addresses);
	
	while((address = wi_enumerator_next_data(enumerator))) {
		wi_address_set_port(address, port);
		
		wr_printf_prefix(WI_STR("Trying %@ at port %lu..."), wi_address_string(address), port);
		
		socket = wi_socket_with_address(address, WI_SOCKET_TCP);
		
		if(!socket) {
			wr_printf_prefix(WI_STR("Could not open a socket to %@: %m"), wi_address_string(address));
			
			continue;
		}
		
		wi_socket_set_interactive(socket, true);
		wi_mutable_array_add_data(sockets, socket);
	}
	
	if(wi_array_count(sockets) == 0)
		return NULL;
	
	socket = wi_socket_connect_multiple(sockets, 10.0);
	
	if(!socket || !wi_socket_connect_tls(socket, wr_socket_tls, 10.0)) {
		wr_printf_prefix(WI_STR("Could not connect to %@: %m"), hostname);
		
		return NULL;
	}
	
	return socket;
}



void wr_disconnect(void) {
	if(!wr_connected)
		return;
	
	wr_transfers_clear();

	wr_runloop_remove_socket(wr_socket);
	wi_socket_close(wr_socket);

	wr_connected = false;
	wr_logged_in = false;
	
	wr_wprintf_prefix(wr_console_window, WI_STR("Connection to %@ closed"),
		wr_host);
	
	wi_release(wr_socket);
	wi_release(wr_address);
	wi_release(wr_fingerprint);
	wi_release(wr_server);
	wi_release(wr_host);
	wi_release(wr_login);
	wi_release(wr_password);
	
	wr_socket		= NULL;
	wr_address		= NULL;
	wr_fingerprint	= NULL;
	wr_server		= NULL;
	wr_host			= NULL;
	wr_login		= NULL;
	wr_password		= NULL;
	
	wi_mutable_string_set_string(wr_receive_buffer, WI_STR(""));
	wi_mutable_array_remove_all_data(wr_requests);
	wr_request = WR_REQUEST_NONE;
	wr_sent_request = WR_REQUEST_NONE;
	
	wr_users_limited = false;
	wr_messages_limited = false;
	wr_invitations_limited = false;

	wr_windows_clear();
	wr_chats_clear();
	wr_files_clear();
	wr_users_clear();
	
	wr_terminal_redraw();
}



#pragma mark -

static void wr_runloop_server_callback(wi_socket_t *socket) {
	wi_string_t		*string;
	const char		*start, *end;
	char			buffer[8192];
	wi_integer_t	bytes;
	
	/* don't wait for the rest of an incomplete message or TLS record, more will be read when it arrives */
	bytes = wi_socket_read_buffer(socket, 0.1, buffer, sizeof(buffer));
	
	if(bytes < 0 && wi_error_domain() == WI_ERROR_DOMAIN_ERRNO && wi_error_code() == ETIMEDOUT)
		return;
	
	if(bytes <= 0) {
		if(bytes < 0)
			wr_printf_prefix(WI_STR("Could not read from server: %m"));

		wr_disconnect();
		
		return;
	}
	
	wr_received_bytes += bytes;
	
	wi_mutable_string_append_bytes(wr_receive_buffer, buffer, bytes);
	
	while(wr_connected) {
		start	= wi_string_cstring(wr_receive_buffer);
		end		= memchr(start, WR_MESSAGE_SEPARATOR, wi_string_length(wr_receive_buffer));
		
		if(!end)
			break;
		
		string = wi_string_substring_to_index(wr_receive_buffer, end - start);
		wi_mutable_string_delete_characters_to_index(wr_receive_buffer, end - start + 1);
		
		wr_parse_message(string);
	}
	
	if(wr_connected && wi_string_length(wr_receive_buffer) > WR_MESSAGE_MAX_SIZE) {
		wr_printf_prefix(WI_STR("The server sent a message that is too long"));
		
		wr_disconnect();
	}
}



#pragma mark -

static void wr_parse_message(wi_string_t *buffer) {
	const wr_message_t	*entry = NULL;
	wi_array_t			*arguments;
	uint32_t			message;
	wi_uinteger_t		i;
	wi_boolean_t		awaited;
	
	wi_parse_wired_message(wr_string_by_converting_to_client(buffer), &message, &arguments);
	
	awaited = (wr_request == wr_files_request);
	
	if(message >= 500 && message < 600) {
		wr_parse_error(message);
	} else {
		for(i = 0; i < WI_ARRAY_SIZE(wr_messages); i++) {
			if(wr_messages[i].message == message)
				entry = &wr_messages[i];
		}
		
		if(!entry) {
			wr_printf_prefix(WI_STR("Unknown message from server: %u %@"),
				message, wi_array_components_joined_by_string(arguments, WI_STR(" ")));
		}
		else if(wi_array_count(arguments) < entry->fields || (!wr_server && message != 200)) {
			wr_printf_prefix(WI_STR("Invalid message from server: %u"), message);
		}
		else if(entry->action) {
			(*entry->action)(arguments);
		}
	}
	
	if(awaited)
		wr_runloop_received_message(message);
}



static void wr_parse_error(uint32_t message) {
	wi_string_t		*string;
	
	switch(message) {
		case 510:
			string = WI_STR("Login failed, wrong login or password");
			break;

		case 511:
			string = WI_STR("Login failed, host is banned");
			break;

		case 512:
			string = WI_STR("Client not found");
			break;

		case 513:
			string = WI_STR("Account not found");
			break;

		case 514:
			string = WI_STR("Account already exists");
			break;

		case 515:
			string = WI_STR("User cannot be disconnected");
			break;

		case 516:
			string = WI_STR("Permission denied");
			break;

		case 520:
			string = WI_STR("File or directory not found");
			break;

		case 521:
			string = WI_STR("File or directory already exists");
			break;

		case 522:
			string = WI_STR("Checksum mismatch");
			break;

		case 523:
			string = WI_STR("Queue limit exceeded");
			break;

		default:
			string = wi_string_with_format(WI_STR("Command failed (%u)"), message);
			break;
	}
	
	/* folders that already exist are no problem when uploading into them */
	if(message == 521 && wr_request == WR_REQUEST_FOLDERS)
		return;
	
	wr_printf_prefix(WI_STR("%@: %@"), wr_last_command ? wr_last_command : WI_STR("server"), string);
	
	if(message == 510 || message == 511)
		wr_disconnect();
	else if(message == 500 && wr_request == WR_REQUEST_NONE)
		wr_transfers_queued_failed();
	else
		wr_transfers_request_failed(wr_request);
}



wr_request_t wr_request_number(void) {
	static wr_request_t		number = WR_REQUEST_NUMBERED;
	
	return number++;
}



/* the request is what the commands after this one are for */
void wr_send_ping(wr_request_t request) {
	if(request == WR_REQUEST_PING)
		wr_ping_time = wi_monotonic_time_interval();
	
	wi_mutable_array_add_data(wr_requests, wi_number_with_integer(request));
	wr_sent_request = (request == WR_REQUEST_PING) ? WR_REQUEST_NONE : request;
	
	wr_send_string(WI_STR("PING"));
}



wi_boolean_t wr_send_command(wi_string_t *fmt, ...) {
	wi_string_t		*string;
	wi_boolean_t	result, request;
	va_list			ap;

	va_start(ap, fmt);
	string = wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	va_end(ap);
	
	/* the server reports a queued file that it can't open with an error at any time */
	request = (wr_sent_request == WR_REQUEST_NONE && wr_transfers_queued_transfer());
	
	if(request)
		wr_send_ping(WR_REQUEST_COMMAND);
	
	result = wr_send_string(string);
	
	if(request)
		wr_send_ping(WR_REQUEST_NONE);
	
	wi_release(string);

	return result;
}



static wi_boolean_t wr_send_string(wi_string_t *string) {
	/* the connection may have been lost while the command was waiting for a file listing */
	if(!wr_connected || !wr_send_command_on_socket(wr_socket, WI_STR("%@"), string))
		return false;
	
	wr_transferred_bytes += wi_string_length(string);
	
	return true;
}



wi_boolean_t wr_send_command_on_socket(wi_socket_t *socket, wi_string_t *fmt, ...) {
	wi_string_t		*string;
	wi_integer_t	result;
	va_list			ap;

	va_start(ap, fmt);
	string = wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	va_end(ap);
	
	result = wi_socket_write_format(socket, 15.0, WI_STR("%@%c"), wr_string_by_converting_from_client(string), WR_MESSAGE_SEPARATOR);

	if(result <= 0)
		wr_printf_prefix(WI_STR("Could not write to server: %m"));
	
	wi_release(string);

	return (result > 0);
}



#pragma mark -

/* dates from the server may be missing or invalid */

wi_string_t * wr_string_for_date(wi_date_t *date) {
	if(!date)
		return WI_STR("unknown");
	
	return wi_date_string_with_format(date, WI_STR("%a %b %e %T %Y"));
}



wi_string_t * wr_string_for_interval_since_date(wi_date_t *date) {
	wi_time_interval_t	interval;
	
	if(!date)
		return WI_STR("unknown");
	
	interval = wi_date_time_interval_since_now(date);
	
	return wi_string_with_format(WI_STR("%@, since %@"),
		wi_time_interval_string(WI_MAX(interval, 0.0)), wr_string_for_date(date));
}



#pragma mark -

static void wr_msg_200(wi_array_t *arguments) {
	wi_string_t		*password;
	double			protocol;
	wi_boolean_t	login;
	
	login = !wr_server;
	protocol = wi_string_double(wr_protocol_version_string);
	
	wi_release(wr_server);
	wr_server = wr_server_init(wr_server_alloc());
	wr_server->version = wi_retain(WI_ARRAY(arguments, 0));
	wr_server->protocol = wi_string_double(WI_ARRAY(arguments, 1));
	wr_server->name = wi_retain(WI_ARRAY(arguments, 2));
	wr_server->description = wi_retain(WI_ARRAY(arguments, 3));
	wr_server->startdate = wi_date_init_with_rfc3339_string(wi_date_alloc(), WI_ARRAY(arguments, 4));
	wr_server->files = wi_string_uint32(WI_ARRAY(arguments, 5));
	wr_server->size = wi_string_uint64(WI_ARRAY(arguments, 6));

	wr_draw_divider();
	
	if(login) {
		if(wr_server->protocol > protocol) {
			wr_wprintf_prefix(wr_console_window, WI_STR("Server protocol version %.1f may not be fully compatible with client protocol version %.1f"),
				wr_server->protocol, protocol);
		}

		wr_send_command(WI_STR("CLIENT %#@"), wr_client_version_string);
		wr_send_command(WI_STR("NICK %#@"), wr_nick);
		wr_send_command(WI_STR("STATUS %#@"), wr_status);
		wr_send_command(WI_STR("ICON %u%c%#@"), 0, WR_FIELD_SEPARATOR, wr_icon);
		wr_send_command(WI_STR("USER %#@"), wr_login ? wr_login : WI_STR("guest"));
		
		if(wr_password && wi_string_length(wr_password) > 0)
			password = wi_string_sha1(wr_password);
		else
			password = NULL;

		wr_send_command(WI_STR("PASS %#@"), password);
		
		wr_send_command(WI_STR("WHO %u"), 1);

	}
}



static void wr_msg_201(wi_array_t *arguments) {
	wr_logged_in = true;
	
	wr_wprintf_prefix(wr_console_window, WI_STR("Logged in, welcome to %@"), wr_server->name);
}



static void wr_msg_202(wi_array_t *arguments) {
	wr_request_t	request;
	
	if(wi_array_count(wr_requests) == 0)
		return;
	
	/* the server has skipped the last request if the transfer is still waiting */
	wr_transfers_request_ignored(wr_request);
	
	request = wi_number_integer(wi_array_first_data(wr_requests));
	wi_mutable_array_remove_data_at_index(wr_requests, 0);
	
	if(request == WR_REQUEST_PING) {
		wr_wprintf_prefix(wr_console_window, WI_STR("Ping reply after %.2fms"),
			(wi_monotonic_time_interval() - wr_ping_time) * 1000.0);
		
		request = WR_REQUEST_NONE;
	}
	
	/* earlier listings have been displayed by now */
	if(wr_files_is_request(request))
		wr_files_clear();
	
	wr_request = request;
	wr_listing_size = 0;
}



static void wr_msg_300(wi_array_t *arguments) {
	wr_chat_t	*chat;
	wr_user_t	*user;
	wr_cid_t	cid;
	wr_uid_t	uid;

	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	uid = wi_string_uint32(WI_ARRAY(arguments, 1));

	chat = wr_chats_chat_with_cid(cid);
	user = chat ? wr_chat_user_with_uid(chat, uid) : NULL;
	
	if(user && !wr_is_ignored(wr_user_nick(user)))
		wr_wprint_say(wr_windows_window_with_chat(chat), wr_user_nick(user), WI_ARRAY(arguments, 2));
}



static void wr_msg_301(wi_array_t *arguments) {
	wr_chat_t	*chat;
	wr_user_t	*user;
	wr_cid_t	cid;
	wr_uid_t	uid;

	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	uid = wi_string_uint32(WI_ARRAY(arguments, 1));

	chat = wr_chats_chat_with_cid(cid);
	user = chat ? wr_chat_user_with_uid(chat, uid) : NULL;
	
	if(user && !wr_is_ignored(wr_user_nick(user)))
		wr_wprint_me(wr_windows_window_with_chat(chat), wr_user_nick(user), WI_ARRAY(arguments, 2));
}



static void wr_print_limit(wi_boolean_t *printed, wi_string_t *string) {
	if(!*printed)
		wr_wprintf_prefix(wr_console_window, WI_STR("%@"), string);
	
	*printed = true;
}



static void wr_msg_302(wi_array_t *arguments) {
	wr_chat_t		*chat;
	wr_user_t		*user;
	wr_cid_t		cid;
	wi_boolean_t	added;
	
	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	chat = wr_chats_chat_with_cid(cid);
	
	if(!chat)
		return;

	user = wr_user_init_with_arguments(wr_user_alloc(), arguments);
	added = wr_chat_add_user(chat, user);
	wi_release(user);
	
	if(!added) {
		wr_print_limit(&wr_users_limited, WI_STR("The user list is full, ignoring more users"));
		
		return;
	}

	wr_draw_divider();
	wr_wprintf_prefix(wr_windows_window_with_chat(chat), WI_STR("%@ has joined"),
		wr_user_nick(user));
}



static void wr_msg_303(wi_array_t *arguments) {
	wr_chat_t	*chat;
	wr_user_t	*user;
	wr_cid_t	cid;
	wr_uid_t	uid;

	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	uid = wi_string_uint32(WI_ARRAY(arguments, 1));

	chat = wr_chats_chat_with_cid(cid);
	user = chat ? wr_chat_user_with_uid(chat, uid) : NULL;

	if(user) {
		wr_wprintf_prefix(wr_windows_window_with_chat(chat), WI_STR("%@ has left"),
			wr_user_nick(user));
		
		wr_chat_remove_user(chat, user);
		wr_draw_divider();
	}
}



static void wr_msg_304(wi_array_t *arguments) {
	wi_string_t		*nick;
	wr_user_t		*user;
	wr_uid_t		uid;

	uid = wi_string_uint32(WI_ARRAY(arguments, 0));
	user = wr_chat_user_with_uid(wr_public_chat, uid);

	if(user) {
		nick = WI_ARRAY(arguments, 4);
		
		if(!wi_is_equal(wr_user_nick(user), nick)) {
			wr_wprintf_prefix(wr_console_window, WI_STR("%@ is now known as %@"),
				wr_user_nick(user), nick);

			wr_user_set_nick(user, nick);
		}

		wr_user_set_idle(user, wi_string_bool(WI_ARRAY(arguments, 1)));
		wr_user_set_admin(user, wi_string_bool(WI_ARRAY(arguments, 2)));
		
		if(wi_array_count(arguments) > 5)
			wr_user_set_status(user, WI_ARRAY(arguments, 5));
	}
}



static void wr_msg_305(wi_array_t *arguments) {
	wr_user_t		*user;
	wr_window_t		*window;
	wr_uid_t		uid;

	uid = wi_string_uint32(WI_ARRAY(arguments, 0));
	user = wr_chat_user_with_uid(wr_public_chat, uid);

	if(user && !wr_is_ignored(wr_user_nick(user))) {
		window = wr_windows_window_with_user(user);
		
		if(!window) {
			if(wr_windows_count(wr_window_is_user) >= WR_WINDOWS_MAX_COUNT) {
				wr_print_limit(&wr_messages_limited, WI_STR("Too many message windows, ignoring messages from other users"));
				
				return;
			}
			
			window = wr_window_init_with_user(wr_window_alloc(), user);
			wr_windows_add_window(window);
			wi_release(window);
		}
		
		wr_wprint_msg(window, wr_user_nick(user), WI_ARRAY(arguments, 1));
		wr_reply_uid = wr_user_id(user);
	}
}



static void wr_msg_306(wi_array_t *arguments) {
	wi_string_t		*message;
	wr_user_t		*killer, *victim;
	wr_uid_t		killer_uid, victim_uid;

	victim_uid = wi_string_uint32(WI_ARRAY(arguments, 0));
	killer_uid = wi_string_uint32(WI_ARRAY(arguments, 1));
	message = WI_ARRAY(arguments, 2);

	victim = wr_chat_user_with_uid(wr_public_chat, victim_uid);
	killer = wr_chat_user_with_uid(wr_public_chat, killer_uid);

	if(killer && victim) {
		if(wi_string_length(message) > 0) {
			wr_wprintf_prefix(wr_console_window, WI_STR("%@ was kicked by %@: %@"),
				wr_user_nick(victim), wr_user_nick(killer), message);
		} else {
			wr_wprintf_prefix(wr_console_window, WI_STR("%@ was kicked by %@"),
				wr_user_nick(victim), wr_user_nick(killer));
		}
	}

	if(victim) {
		wr_chat_remove_user(wr_public_chat, victim);
		wr_draw_divider();
	}
}



static void wr_msg_307(wi_array_t *arguments) {
	wi_string_t		*message;
	wr_user_t		*killer, *victim;
	wr_uid_t		killer_uid, victim_uid;

	victim_uid = wi_string_uint32(WI_ARRAY(arguments, 0));
	killer_uid = wi_string_uint32(WI_ARRAY(arguments, 1));
	message = WI_ARRAY(arguments, 2);

	victim = wr_chat_user_with_uid(wr_public_chat, victim_uid);
	killer = wr_chat_user_with_uid(wr_public_chat, killer_uid);

	if(killer && victim) {
		if(wi_string_length(message) > 0) {
			wr_wprintf_prefix(wr_console_window, WI_STR("%@ was banned by %@: %@"),
				wr_user_nick(victim), wr_user_nick(killer), message);
		} else {
			wr_wprintf_prefix(wr_console_window, WI_STR("%@ was banned by %@"),
				wr_user_nick(victim), wr_user_nick(killer));
		}
	}

	if(victim) {
		wr_chat_remove_user(wr_public_chat, victim);
		wr_draw_divider();
	}
}



static void wr_msg_308(wi_array_t *arguments) {
	wi_enumerator_t		*enumerator;
	wi_array_t			*array, *transfers;
	wi_string_t			*string, *name, *transferred, *size, *speed;
	wi_uinteger_t		n;
	wi_boolean_t		first;
	
	wr_printf_prefix(WI_STR("User info:"));

	wr_printf_block(WI_STR("Nick:        %@"), WI_ARRAY(arguments, 4));

	if(wi_array_count(arguments) > 15)
		wr_printf_block(WI_STR("Status:      %@"), WI_ARRAY(arguments, 15));

	wr_printf_block(WI_STR("Login:       %@"), WI_ARRAY(arguments, 5));
	wr_printf_block(WI_STR("ID:          %@"), WI_ARRAY(arguments, 0));
	wr_printf_block(WI_STR("Address:     %@"), WI_ARRAY(arguments, 6));
	wr_printf_block(WI_STR("Host:        %@"), WI_ARRAY(arguments, 7));
	wr_printf_block(WI_STR("Client:      %@"), WI_ARRAY(arguments, 8));
	wr_printf_block(WI_STR("Cipher:      %@/%@ bits"), WI_ARRAY(arguments, 9), WI_ARRAY(arguments, 10));

	wr_printf_block(WI_STR("Login Time:  %@"),
		wr_string_for_interval_since_date(wi_date_with_rfc3339_string(WI_ARRAY(arguments, 11))));

	wr_printf_block(WI_STR("Idle Time:   %@"),
		wr_string_for_interval_since_date(wi_date_with_rfc3339_string(WI_ARRAY(arguments, 12))));
	
	for(n = WR_TRANSFER_DOWNLOAD; n <= WR_TRANSFER_UPLOAD; n++) {
		string		= WI_ARRAY(arguments, (n == WR_TRANSFER_DOWNLOAD) ? 13 : 14);
		transfers	= wi_string_components_separated_by_string(string, WI_STR(WR_GROUP_SEPARATOR_STR));
		enumerator	= wi_array_data_enumerator(transfers);
		first		= true;
		
		while((string = wi_enumerator_next_data(enumerator))) {
			array	= wi_string_components_separated_by_string(string, WI_STR(WR_RECORD_SEPARATOR_STR));
			
			if(wi_array_count(array) == 4) {
				name		= wi_string_last_path_component(WI_ARRAY(array, 0));
				transferred	= wr_files_string_for_size(wi_string_uint64(WI_ARRAY(array, 1)));
				size		= wr_files_string_for_size(wi_string_uint64(WI_ARRAY(array, 2)));
				speed		= wr_files_string_for_size(wi_string_uint32(WI_ARRAY(array, 3)));
				
				if(first) {
					if(n == WR_TRANSFER_DOWNLOAD) {
						wr_printf_block(WI_STR("Downloads:   %@, %@ of %@, %@/s"),
							name, transferred, size, speed);
					} else {
						wr_printf_block(WI_STR("Uploads:     %@, %@ of %@, %@/s"),
							name, transferred, size, speed);
					}
				} else {
					wr_printf_block(WI_STR("             %@, %@ of %@, %@/s"),
						name, transferred, size, speed);
				}
			}
			
			first = false;
		}
	}
}



static void wr_msg_309(wi_array_t *arguments) {
	wr_user_t	*user;
	wr_uid_t	uid;
	
	uid = wi_string_uint32(WI_ARRAY(arguments, 0));
	user = wr_chat_user_with_uid(wr_public_chat, uid);

	if(user && !wr_is_ignored(wr_user_nick(user))) {
		wr_wprintf_prefix(wr_console_window, WI_STR("Broadcast message from %@:"),
			wr_user_nick(user));
		wr_wprintf_block(wr_console_window, WI_STR("%@"),
			WI_ARRAY(arguments, 1));
	}
}



static void wr_msg_310(wi_array_t *arguments) {
	wr_chat_t	*chat;
	wr_user_t	*user;
	wr_cid_t	cid;

	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	chat = wr_chats_chat_with_cid(cid);
	
	if(!chat)
		return;

	user = wr_user_init_with_arguments(wr_user_alloc(), arguments);
	
	if(!wr_chat_add_user(chat, user))
		wr_print_limit(&wr_users_limited, WI_STR("The user list is full, ignoring more users"));
	
	wi_release(user);
}



static void wr_msg_311(wi_array_t *arguments) {
	wr_chat_t	*chat;
	wr_cid_t	cid;

	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	chat = wr_chats_chat_with_cid(cid);
	
	if(!chat)
		return;

	wr_draw_divider();
	wr_print_users(wr_windows_window_with_chat(chat));
}



static void wr_msg_320(wi_array_t *arguments) {
	if(wr_news_count >= 0) {
		wr_news_count++;

		if(wr_news_limit > 0 && wr_news_count > wr_news_limit) {
			wr_printf_prefix(WI_STR("news: Displayed %ld %@, use /news -ALL to see more"),
				wr_news_limit,
				wr_news_limit == 1
					? WI_STR("post")
					: WI_STR("posts"));

			wr_news_count = -1;
		} else {
			wr_printf_prefix(WI_STR("From %@ (%@):"), WI_ARRAY(arguments, 0),
				wr_string_for_date(wi_date_with_rfc3339_string(WI_ARRAY(arguments, 1))));
			wr_printf_block(WI_STR("%@"), WI_ARRAY(arguments, 2));
		}
	}
}



static void wr_msg_321(wi_array_t *arguments) {
	wr_news_count = 0;
}



static void wr_msg_322(wi_array_t *arguments) {
	wr_wprintf_prefix(wr_console_window, WI_STR("News from %@:"), WI_ARRAY(arguments, 0));
	wr_wprintf_block(wr_console_window, WI_STR("%@"), WI_ARRAY(arguments, 2));
}



static void wr_msg_330(wi_array_t *arguments) {
	wr_cid_t		cid;
	
	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	
	if(cid == 0 || wr_chats_chat_with_cid(cid))
		return;
	
	if(!wr_private_chat) {
		/* its window has been closed already */
		wr_send_command(WI_STR("LEAVE %u"), cid);
	} else {
		wr_chat_set_id(wr_private_chat, cid);
		wr_chats_add_chat(wr_private_chat);

		wr_send_command(WI_STR("WHO %u"), cid);
		
		if(wr_private_chat_invite_uid > 0) {
			wr_send_command(WI_STR("INVITE %lu%c%u"),
				wr_private_chat_invite_uid,		WR_FIELD_SEPARATOR,
				cid);
		}
		
		wi_release(wr_private_chat);
		wr_private_chat = NULL;
		
		wr_private_chat_invite_uid = 0;
	}
}



static void wr_msg_331(wi_array_t *arguments) {
	wr_window_t	*window;
	wr_chat_t	*chat;
	wr_user_t	*user;
	wr_cid_t	cid;
	wr_uid_t	uid;

	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	uid = wi_string_uint32(WI_ARRAY(arguments, 1));

	user = wr_chat_user_with_uid(wr_public_chat, uid);

	if(user && cid > 0 && !wr_chats_chat_with_cid(cid)) {
		if(wr_windows_count(wr_window_is_private_chat) >= WR_WINDOWS_MAX_COUNT) {
			wr_print_limit(&wr_invitations_limited, WI_STR("Too many private chats, ignoring invitations"));
			
			return;
		}
		
		wr_send_command(WI_STR("JOIN %u"), cid);
		wr_send_command(WI_STR("WHO %u"), cid);
	
		chat = wr_chat_init_private_chat(wr_chat_alloc());
		wr_chat_set_id(chat, cid);
		wr_chats_add_chat(chat);
		wi_release(chat);

		window = wr_window_init_with_chat(wr_window_alloc(), chat);
		wr_windows_add_window(window);
		wr_windows_show_window(window);
		wi_release(window);
	}
}



static void wr_msg_332(wi_array_t *arguments) {
	wr_chat_t	*chat;
	wr_user_t	*user;
	wr_cid_t	cid;
	wr_uid_t	uid;

	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	uid = wi_string_uint32(WI_ARRAY(arguments, 1));

	chat = wr_chats_chat_with_cid(cid);
	user = wr_chat_user_with_uid(wr_public_chat, uid);
	
	if(user && chat) {
		wr_wprintf_prefix(wr_windows_window_with_chat(chat), WI_STR("%@ has declined invitation"),
			wr_user_nick(user));
	}
}



static void wr_msg_341(wi_array_t *arguments) {
	wr_chat_t		*chat;
	wr_window_t		*window;
	wr_cid_t		cid;

	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	chat = wr_chats_chat_with_cid(cid);
	
	if(chat) {
		window = wr_windows_window_with_chat(chat);

		if(window && wr_window_is_chat(window)) {
			wi_release(window->topic.nick);
			window->topic.nick = wi_retain(WI_ARRAY(arguments, 1));
			
			wi_release(window->topic.date);
			window->topic.date = wi_retain(wr_string_for_date(wi_date_with_rfc3339_string(WI_ARRAY(arguments, 4))));

			wi_release(window->topic.topic);
			window->topic.topic = wi_retain(WI_ARRAY(arguments, 5));
			
			wr_draw_header();
			wr_print_topic(window);
		}
	}
}



static void wr_msg_400(wi_array_t *arguments) {
	wr_transfer_t		*transfer;

	transfer = wr_transfers_transfer_with_remote_path(WI_ARRAY(arguments, 0));

	if(!transfer || !transfer->file || transfer->state == WR_TRANSFER_RUNNING)
		return;
	
	wr_transfer_open(transfer, wi_string_uint64(WI_ARRAY(arguments, 1)), WI_ARRAY(arguments, 2));
}



static void wr_msg_401(wi_array_t *arguments) {
	wr_transfer_t	*transfer;

	transfer = wr_transfers_transfer_with_remote_path(WI_ARRAY(arguments, 0));

	if(transfer && transfer->file && transfer->state != WR_TRANSFER_RUNNING) {
		transfer->state = WR_TRANSFER_QUEUED;
		transfer->queue = wi_string_uint32(WI_ARRAY(arguments, 1));
	}
}



static void wr_msg_402(wi_array_t *arguments) {
	wi_string_t			*path, *kind, *string;
	wr_file_t			*file;
	wr_transfer_t		*transfer;
	wi_file_offset_t	size;
	wr_file_type_t		type;

	path = WI_ARRAY(arguments, 0);
	type = wi_string_uint32(WI_ARRAY(arguments, 1));
	size = wi_string_uint64(WI_ARRAY(arguments, 2));

	transfer = wr_transfers_transfer_with_request(wr_request);
	
	/* also the reply to /stat, unless a transfer is waiting for it */
	if(!transfer || transfer->type != WR_TRANSFER_DOWNLOAD || transfer->file ||
	   transfer != wr_transfers_transfer_with_remote_path(path)) {
		wr_printf_prefix(WI_STR("File info for %@:"), wi_string_last_path_component(path));
		
		wr_printf_block(WI_STR("Path:      %@"), path);

		switch(type) {
			case WR_FILE_FILE:
				kind = WI_STR("File");
				break;

			case WR_FILE_DIRECTORY:
				kind = WI_STR("Folder");
				break;

			case WR_FILE_UPLOADS:
				kind = WI_STR("Uploads Folder");
				break;

			case WR_FILE_DROPBOX:
				kind = WI_STR("Drop Box Folder");
				break;
			
			default:
				kind = WI_STR("Unknown");
				break;
		}

		wr_printf_block(WI_STR("Kind:      %@"), kind);
		
		if(type == WR_FILE_FILE)
			string = wr_files_string_for_size(size);
		else
			string = wr_files_string_for_count(size);
		
		wr_printf_block(WI_STR("Size:      %@"), string);

		wr_printf_block(WI_STR("Created:   %@"), wr_string_for_date(wi_date_with_rfc3339_string(WI_ARRAY(arguments, 3))));
		wr_printf_block(WI_STR("Modified:  %@"), wr_string_for_date(wi_date_with_rfc3339_string(WI_ARRAY(arguments, 4))));
		if(type == WR_FILE_FILE)
			wr_printf_block(WI_STR("Checksum:  %@"), WI_ARRAY(arguments, 5));

		if(wi_array_count(arguments) > 6)
			wr_printf_block(WI_STR("Comment:   %@"), WI_ARRAY(arguments, 6));
	}
	else if(type == WR_FILE_FILE) {
		wi_release(transfer->checksum);
		transfer->checksum = wi_retain(WI_ARRAY(arguments, 5));
		
		if(!transfer->recursive) {
			file = wr_file_init_with_arguments(wr_file_alloc(), arguments);
			wr_transfer_download_add_file(transfer, file);
			wi_release(file);
		}
		
		wr_transfer_request(transfer);
	}
	else if(!transfer->recursive) {
		transfer->recursive = true;
		
		wr_transfer_send_request(transfer, wi_string_with_format(WI_STR("LISTRECURSIVE %#@"), transfer->master_path));
	}
}



static void wr_msg_410(wi_array_t *arguments) {
	wr_transfer_t	*transfer;
	
	transfer = wr_transfers_transfer_with_request(wr_request);
	
	if(transfer && transfer->recursive && !transfer->listed)
		wr_add_listed_file(transfer->listing, arguments);
	else if(wr_files_is_request(wr_request))
		wr_add_listed_file(wr_files, arguments);
}



/* an incomplete listing would make commands work on the wrong files, so that the connection ends with it */
static void wr_add_listed_file(wi_mutable_array_t *files, wi_array_t *arguments) {
	wr_file_t		*file;
	
	wr_listing_size += wi_string_length(WI_ARRAY(arguments, 0)) + WR_LISTING_FILE_SIZE;
	
	if(wr_listing_size > WR_LISTING_MAX_SIZE) {
		wr_printf_prefix(WI_STR("The server sent a file listing that is too long"));
		
		wr_disconnect();
		
		return;
	}
	
	file = wr_file_init_with_arguments(wr_file_alloc(), arguments);
	wi_mutable_array_add_data(files, file);
	wi_release(file);
}



static void wr_msg_411(wi_array_t *arguments) {
	wr_transfer_t		*transfer;
	wi_file_offset_t	free;

	transfer = wr_transfers_transfer_with_request(wr_request);
	
	if(transfer) {
		if(transfer->recursive && !transfer->listed)
			wr_transfer_add_listing(transfer);
	}
	else if(wr_request == WR_REQUEST_LISTING) {
		free = wi_string_uint64(WI_ARRAY(arguments, 1));

		wr_printf_prefix(WI_STR("Listing of %@ (%@ available):"), WI_ARRAY(arguments, 0), wr_files_string_for_size(free));

		if(wi_array_count(wr_files) == 0)
			wr_printf_block(WI_STR("(empty)"));
		else
			wr_print_files();
		
		wr_files_clear();
	}
}



static void wr_msg_420(wi_array_t *arguments) {
	if(wr_request == WR_REQUEST_LISTING)
		wr_add_listed_file(wr_files, arguments);
}



static void wr_msg_421(wi_array_t *arguments) {
	if(wr_request != WR_REQUEST_LISTING)
		return;
	
	wr_printf_prefix(WI_STR("Search results:"));

	if(wi_array_count(wr_files) == 0)
		wr_printf_block(WI_STR("(none)"));
	else
		wr_print_files();
	
	wr_files_clear();
}
