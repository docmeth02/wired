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

#include <stdarg.h>
#include <string.h>
#include <wired/wired.h>

#include "certificate.h"
#include "clients.h"
#include "commands.h"
#include "connections.h"
#include "main.h"
#include "tracker.h"
#include "servers.h"
#include "settings.h"
#include "storage.h"

#define WT_TRACKER_TIMEOUT				30.0

/* a server rarely sends an update, but there may be many servers at one address */
#define WT_TRACKER_DATAGRAMS_PER_SECOND	50


static void							wt_tracker_set_legacy_tls(wi_boolean_t);
static void							wt_tracker_load_certificate(void);
static void							wt_tracker_create_temporary_certificate(void);
static wi_boolean_t					wt_tracker_set_certificate(void);

static void							wt_listen_thread(wi_runtime_instance_t *);
static void							wt_accept_thread(wi_runtime_instance_t *);
static void							wt_receive_thread(wi_runtime_instance_t *);
static void							wt_tracker_receive_datagram(wi_data_t *, wi_string_t *);
static wi_boolean_t					wt_tracker_allow_datagram_from_client(wi_string_t *);


static wi_mutable_array_t			*wt_tcp_sockets;
static wi_mutable_array_t			*wt_udp_sockets;

/* only used by the receive thread */
static wi_mutable_dictionary_t		*wt_datagram_counts;
static wi_time_interval_t			wt_datagram_counts_time;

static wi_socket_tls_t				*wt_socket_tls;

static wd_certificate_t				wt_certificate;


void wt_tracker_init(void) {
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*addresses;
	wi_array_t				*array;
	wi_address_t			*address;
	wi_socket_t				*tcp_socket, *udp_socket;
	wi_string_t				*ip, *string;
	wi_address_family_t		family;

	wt_tcp_sockets	= wi_array_init(wi_mutable_array_alloc());
	wt_udp_sockets	= wi_array_init(wi_mutable_array_alloc());
	addresses		= wi_array_init(wi_mutable_array_alloc());

	if(wi_array_count(wt_settings->address) > 0) {
		/* listen on configured addresses */
		wi_array_rdlock(wt_settings->address);
		
		enumerator = wi_array_data_enumerator(wt_settings->address);
		
		while((string = wi_enumerator_next_data(enumerator))) {
			array = wi_host_addresses(wi_host_with_string(string));

			if(array)
				wi_mutable_array_add_data_from_array(addresses, array);
			else
				wi_log_error(WI_STR("Could not resolve \"%@\": %m"), string);
		}
		
		wi_array_unlock(wt_settings->address);
	} else {
		/* add wildcard addresses */
		wi_mutable_array_add_data(addresses, wi_address_wildcard_for_family(WI_ADDRESS_IPV4));
		wi_mutable_array_add_data(addresses, wi_address_wildcard_for_family(WI_ADDRESS_IPV6));
	}
	
	enumerator = wi_array_data_enumerator(addresses);
	
	while((address = wi_enumerator_next_data(enumerator))) {
		ip			= wi_address_string(address);
		family		= wi_address_family(address);
		
		/* force address family? */
		if(wt_address_family != WI_ADDRESS_NULL && family != wt_address_family)
			continue;
		
		/* create sockets */
		wi_address_set_port(address, wt_settings->port);

		tcp_socket = wi_autorelease(wi_socket_init_with_address(wi_socket_alloc(), address, WI_SOCKET_TCP));
		udp_socket = wi_autorelease(wi_socket_init_with_address(wi_socket_alloc(), address, WI_SOCKET_UDP));
		
		if(!tcp_socket || !udp_socket) {
			wi_log_warn(WI_STR("Could not create socket for %@: %m"), ip);
			
			continue;
		}
		
		wi_socket_set_interactive(tcp_socket, true);
		
		/* listen on sockets */
		if(!wi_socket_listen(tcp_socket)) {
			wi_log_warn(WI_STR("Could not listen on %@ port %u: %m"),
				ip, wi_address_port(wi_socket_address(tcp_socket)));

			continue;
		}
		
		if(!wi_socket_listen(udp_socket)) {
			wi_log_warn(WI_STR("Could not listen on %@ port %u: %m"),
				ip, wi_address_port(wi_socket_address(udp_socket)));

			continue;
		}
		
		/* add to list of sockets */
		wi_mutable_array_add_data(wt_tcp_sockets, tcp_socket);
		wi_mutable_array_add_data(wt_udp_sockets, udp_socket);
		
		wi_log_info(WI_STR("Listening on %@ port %d"),
			ip, wt_settings->port);
	}

	if(wi_array_count(wt_tcp_sockets) == 0 || wi_array_count(wt_udp_sockets) == 0)
		wi_log_fatal(WI_STR("No addresses available for listening"));
	
	wi_release(addresses);
}



void wt_tracker_create_threads(void) {
	/* spawn the tracker threads */
	if(!wi_thread_create_thread(wt_listen_thread, NULL) ||
	   !wi_thread_create_thread(wt_receive_thread, NULL))
		wi_log_fatal(WI_STR("Could not create a thread: %m"));
}



void wt_tracker_apply_settings(void) {
	/* set SSL cipher list */
	if(wt_settings->cipher) {
		if(!wi_socket_tls_set_ciphers(wt_socket_tls, wt_settings->cipher)) {
			wi_log_error(WI_STR("Could not set TLS cipher list \"%@\", using the default: %m"),
				wt_settings->cipher);
		}
	}

	if(wt_settings->legacytls_changed)
		wt_tracker_set_legacy_tls(wt_settings->legacytls);

	/* load SSL certificate */
	if(!wt_certificate.x509)
		wt_tracker_load_certificate();
}



static void wt_tracker_set_legacy_tls(wi_boolean_t legacy) {
	if(!wi_socket_tls_set_legacy(wt_socket_tls, legacy)) {
		wi_log_error(WI_STR("Could not change the TLS versions: %m"));
		
		return;
	}
	
	if(legacy) {
		wi_log_warn(WI_STR("\"legacy tls\" is on: The outdated TLS 1.0 and 1.1 are accepted. The original programs don't check the certificate, so somebody between client and tracker can change the list of servers, lead people to another server and steal their logins there, also those of administrators. Use it only for people who can't use a newer client"));
	}
}



static void wt_tracker_load_certificate(void) {
	if(!wt_test_config && wd_storage_is_missing(wt_settings->certificate)) {
		wd_certificate_create(&wt_certificate);
		wd_certificate_store(&wt_certificate, wt_settings->certificate, wt_settings->user, wt_settings->group);
	}
	else if(!wd_certificate_load(&wt_certificate, wt_settings->certificate)) {
		wt_tracker_create_temporary_certificate();
	}
	
	if(wt_tracker_set_certificate())
		return;
	
	wi_log_error(WI_STR("Could not use certificate in %@: %m"), wt_settings->certificate);
	wt_tracker_create_temporary_certificate();
	
	if(!wt_tracker_set_certificate())
		wi_log_fatal(WI_STR("Could not set TLS certificate: %m"));
}



static void wt_tracker_create_temporary_certificate(void) {
	wd_certificate_create(&wt_certificate);
	
	wi_log_warn(WI_STR("Using a temporary %u-bit RSA key and self-signed certificate for %@ until the next restart"),
		wi_rsa_bits(wt_certificate.key), wi_process_hostname(wi_process()));
}



static wi_boolean_t wt_tracker_set_certificate(void) {
	return wi_socket_tls_set_certificate(wt_socket_tls, wt_certificate.x509, wt_certificate.key);
}



#pragma mark -

void wt_ssl_init(void) {
	wt_socket_tls = wi_socket_tls_init_with_type(wi_socket_tls_alloc(), WI_SOCKET_TLS_SERVER);
	
	if(!wt_socket_tls)
		wi_log_fatal(WI_STR("Could not create TLS context: %m"));
}



#pragma mark -

static void wt_listen_thread(wi_runtime_instance_t *arg) {
	wd_connections_accept(wt_tcp_sockets, wt_accept_thread, &wt_running);
}



static void wt_accept_thread(wi_runtime_instance_t *argument) {
	wi_pool_t			*pool;
	wi_socket_t			*socket = argument;
	wi_string_t			*ip;
	wt_client_t			*client;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	ip = wi_address_string(wi_socket_address(socket));
	
	if(!wi_socket_accept_tls(socket, wt_socket_tls, WT_TRACKER_TIMEOUT)) {
		wi_log_error(WI_STR("Could not accept a TLS connection for %@: %m"), ip);
		
		goto end;
	}
	
	wi_socket_set_direction(socket, WI_SOCKET_READ);

	if(wi_socket_is_legacy(socket))
		wi_log_info(WI_STR("Connect from %@ over the outdated %@"), ip, wi_socket_cipher_version(socket));
	else
		wi_log_info(WI_STR("Connect from %@"), ip);
	
	client = wi_autorelease(wt_client_init_with_socket(wt_client_alloc(), socket));
	
	wt_client_set(client);

	wt_command_loop_for_client(client);
	
	wt_client_unset();

end:
	wi_socket_close(socket);
	
	wd_connections_remove_ip(ip);
	
	wi_release(pool);
}



static void wt_receive_thread(wi_runtime_instance_t *arg) {
	wi_pool_t			*pool;
	wi_address_t		*address;
	wi_string_t			*ip;
	char				buffer[WI_SOCKET_BUFFER_SIZE];
	wi_integer_t		bytes;

	pool = wi_pool_init(wi_pool_alloc());
	
	wt_datagram_counts = wi_dictionary_init(wi_mutable_dictionary_alloc());

	while(wt_running) {
		wi_pool_drain(pool);
		
		bytes = wi_socket_recvfrom_multiple(wt_udp_sockets, buffer, sizeof(buffer), &address);
		
		if(!address) {
			wi_log_error(WI_STR("Could not receive data: %m"));
			
			/* don't occupy the processor if the error persists */
			wi_thread_sleep(0.1);

			continue;
		}
		
		ip = wi_address_string(address);

		if(bytes < 0)
			wi_log_error(WI_STR("Could not receive data from %@: %m"), ip);
		else
			wt_tracker_receive_datagram(wi_data_with_bytes(buffer, bytes), wd_connections_client_for_ip(ip));
	}
	
	wi_release(pool);
}



/* Anyone can send datagrams with any source address, so they never get an answer, and only those that can come
   from a registered server are decrypted, which is costly, or logged */
static void wt_tracker_receive_datagram(wi_data_t *datagram, wi_string_t *client) {
	wi_data_t		*data;
	wi_string_t		*command;
	wi_array_t		*arguments;
	
	if(wi_data_length(datagram) != wi_rsa_bits(wt_certificate.key) / 8 ||
	   !wt_servers_client_is_registered(client) ||
	   !wt_tracker_allow_datagram_from_client(client))
		return;
	
	data = wi_rsa_decrypt(wt_certificate.key, datagram);
	
	/* the same rule for NUL bytes as for connections, except that no server sends any */
	if(!data || memchr(wi_data_bytes(data), '\0', wi_data_length(data)))
		return;
	
	wi_parse_wired_command(wi_string_with_data(data), &command, &arguments);
	
	if(!wi_is_equal(command, WI_STR("UPDATE")) || wi_array_count(arguments) < 6)
		return;
	
	wt_servers_update_server(client, arguments, wi_data_sha1(datagram));
}



/* Keeps one client from occupying the thread that all updates go through. The counts can't become many, as they
   last for a second and only exist for those with registered servers. */
static wi_boolean_t wt_tracker_allow_datagram_from_client(wi_string_t *client) {
	wi_time_interval_t	interval;
	wi_number_t			*number;
	wi_integer_t		count;
	
	interval = wi_time_interval();
	
	/* also if the clock was set back */
	if(interval - wt_datagram_counts_time >= 1.0 || interval < wt_datagram_counts_time) {
		wi_mutable_dictionary_remove_all_data(wt_datagram_counts);
		wt_datagram_counts_time = interval;
	}
	
	number = wi_dictionary_data_for_key(wt_datagram_counts, client);
	count = number ? wi_number_integer(number) : 0;
	
	if(count > WT_TRACKER_DATAGRAMS_PER_SECOND)
		return false;
	
	/* someone may forge them to have the genuine updates ignored */
	if(count == WT_TRACKER_DATAGRAMS_PER_SECOND)
		wt_servers_miss_updates_from_client(client);
	
	wi_mutable_dictionary_set_data_for_key(wt_datagram_counts, wi_number_with_integer(count + 1), client);
	
	return (count < WT_TRACKER_DATAGRAMS_PER_SECOND);
}



#pragma mark -

void wt_reply(uint32_t n, wi_string_t *fmt, ...) {
	wt_client_t		*client = wt_client();
	wi_string_t		*string;
	va_list			ap;

	va_start(ap, fmt);
	string = wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	va_end(ap);
	
	if(wi_socket_write_format(client->socket, WT_TRACKER_TIMEOUT, WI_STR("%u %@%c"), n, string, WT_MESSAGE_SEPARATOR) <= 0)
		client->state = WT_CLIENT_STATE_DISCONNECTED;
	
	wi_release(string);
}
