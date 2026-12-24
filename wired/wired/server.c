/* $Id$ */

/*
 *  Copyright (c) 2003-2007 Axel Andersson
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

#ifdef HAVE_DNS_SD_H
#include <dns_sd.h>
#endif

#include <sys/types.h>
#include <errno.h>
#include <netinet/in.h>
#include <stdarg.h>
#include <wired/wired.h>

#include "accounts.h"
#include "banlist.h"
#include "commands.h"
#include "connections.h"
#include "files.h"
#include "main.h"
#include "server.h"
#include "settings.h"
#include "trackers.h"
#include "transfers.h"
#include "version.h"

#define WD_SERVER_KEY_BITS				2048

#define WD_TRANSFER_MESSAGE_TIMEOUT		5.0


static wi_boolean_t					wd_server_load_certificate(void);
static wi_boolean_t					wd_server_certificate_is_missing(void);
static void							wd_server_create_certificate(wi_boolean_t);
static wi_boolean_t					wd_server_set_certificate(void);
static void							wd_server_set_banner(wi_string_t *);

#ifdef HAVE_DNS_SD_H
static void							wd_server_register_dnssd(void);
static void							wd_server_register_dnssd_reply(DNSServiceRef, DNSServiceFlags, DNSServiceErrorType, const char *, const char *, const char *, void *);
#endif

static void							wd_control_listen_thread(wi_runtime_instance_t *);
static void							wd_control_accept_thread(wi_runtime_instance_t *);
static void							wd_transfer_listen_thread(wi_runtime_instance_t *);
static void							wd_transfer_accept_thread(wi_runtime_instance_t *);
static void							wd_server_accept_connections(wi_array_t *, wi_thread_func_t *);
static wi_string_t *				wd_transfer_read_message(wi_socket_t *);

static wi_string_t *				wd_server_message(uint32_t, wi_string_t *, va_list);


static wi_mutable_array_t			*wd_control_sockets;
static wi_mutable_array_t			*wd_transfer_sockets;

static wi_socket_tls_t				*wd_control_socket_tls;
static wi_socket_tls_t				*wd_transfer_socket_tls;

static wi_rsa_t						*wd_private_key;
static wi_x509_t					*wd_certificate;

static wi_lock_t					*wd_banner_lock;
static wi_string_t					*wd_banner;


void wd_server_init(void) {
	wi_enumerator_t			*enumerator;
	wi_array_t				*array, *addresses;
	wi_address_t			*address;
	wi_socket_t				*control_socket, *transfer_socket;
	wi_string_t				*ip, *string;
	wi_address_family_t		family;
	
	wd_control_sockets	= wi_array_init(wi_mutable_array_alloc());
	wd_transfer_sockets	= wi_array_init(wi_mutable_array_alloc());
	addresses			= wi_array_init(wi_mutable_array_alloc());

	if(wi_array_count(wd_settings->address) > 0) {
		/* listen on configured addresses */
		wi_array_rdlock(wd_settings->address);
		
		enumerator = wi_array_data_enumerator(wd_settings->address);
		
		while((string = wi_enumerator_next_data(enumerator))) {
			array = wi_host_addresses(wi_host_with_string(string));

			if(array)
				wi_mutable_array_add_data_from_array(addresses, array);
			else
				wi_log_error(WI_STR("Could not resolve \"%@\": %m"), string);
		}
		
		wi_array_unlock(wd_settings->address);
	} else {
		/* add wildcard addresses */
		wi_mutable_array_add_data(addresses, wi_address_wildcard_for_family(WI_ADDRESS_IPV6));
		wi_mutable_array_add_data(addresses, wi_address_wildcard_for_family(WI_ADDRESS_IPV4));
	}
	
	enumerator = wi_array_data_enumerator(addresses);
	
	while((address = wi_enumerator_next_data(enumerator))) {
		ip		= wi_address_string(address);
		family	= wi_address_family(address);

		/* force address family? */
		if(wd_address_family != WI_ADDRESS_NULL && family != wd_address_family)
			continue;
		
		/* create sockets */
		wi_address_set_port(address, wd_settings->port);
		control_socket = wi_autorelease(wi_socket_init_with_address(wi_socket_alloc(), address, WI_SOCKET_TCP));

		wi_address_set_port(address, wd_settings->port + 1);
		transfer_socket = wi_autorelease(wi_socket_init_with_address(wi_socket_alloc(), address, WI_SOCKET_TCP));
	
		if(!control_socket || !transfer_socket) {
			wi_log_warn(WI_STR("Could not create socket for %@: %m"), ip);
			
			continue;
		}

		/* listen on sockets */
		if(!wi_socket_listen(control_socket)) {
			wi_log_warn(WI_STR("Could not listen on %@ port %u: %m"),
				ip, wi_address_port(wi_socket_address(control_socket)));
			
			continue;
		}

		if(!wi_socket_listen(transfer_socket)) {
			wi_log_warn(WI_STR("Could not listen on %@ port %u: %m"),
				ip, wi_address_port(wi_socket_address(transfer_socket)));
			
			continue;
		}
		
		wi_socket_set_interactive(control_socket, true);
		wi_socket_set_interactive(transfer_socket, false);

		/* add to list of sockets */
		wi_mutable_array_add_data(wd_control_sockets, control_socket);
		wi_mutable_array_add_data(wd_transfer_sockets, transfer_socket);

		wi_log_info(WI_STR("Listening on %@ ports %d-%d"),
			ip, wd_settings->port, wd_settings->port + 1);
	}

	if(wi_array_count(wd_control_sockets) == 0 || wi_array_count(wd_transfer_sockets) == 0)
		wi_log_fatal(WI_STR("No addresses available for listening"));
	
	wi_release(addresses);
	
#ifdef HAVE_DNS_SD_H
	if(wd_settings->zeroconf)
		wd_server_register_dnssd();
#endif
}



void wd_server_create_threads(void) {
	if(!wi_thread_create_thread(wd_control_listen_thread, NULL) ||
	   !wi_thread_create_thread(wd_transfer_listen_thread, NULL))
		wi_log_fatal(WI_STR("Could not create a listen thread: %m"));
}



void wd_server_apply_settings(void) {
	wi_data_t		*data;

	/* reload banner */
	if(wd_settings->banner) {
		if(wd_settings->banner_changed) {
			data = wi_autorelease(wi_data_init_with_contents_of_file(wi_data_alloc(), wd_settings->banner));
			
			if(data)
				wd_server_set_banner(wi_data_base64(data));
			else
				wi_log_error(WI_STR("Could not open %@: %m"), wd_settings->banner);
		}
	} else {
		wd_server_set_banner(NULL);
	}

	/* reload server name/description */
	if(wd_settings->name_changed || wd_settings->description_changed)
		wd_server_send_server_info(true);

	/* set SSL cipher list */
	if(wd_settings->controlcipher) {
		if(!wi_socket_tls_set_ciphers(wd_control_socket_tls, wd_settings->controlcipher)) {
			wi_log_error(WI_STR("Could not set TLS cipher list \"%@\", using the default: %m"),
				wd_settings->controlcipher);
		}
	}

	if(wd_settings->transfercipher) {
		if(!wi_socket_tls_set_ciphers(wd_transfer_socket_tls, wd_settings->transfercipher)) {
			wi_log_error(WI_STR("Could not set TLS cipher list \"%@\", using the default: %m"),
				wd_settings->transfercipher);
	   }
	}

	/* load SSL certificate */
	if(!wd_certificate && !wd_server_load_certificate())
		wd_server_create_certificate(false);
}



/* A certificate that stays the same lets clients recognize the server */
static wi_boolean_t wd_server_certificate_is_missing(void) {
	wi_fs_stat_t	sb;
	
	return (!wi_fs_lstat_path(wd_settings->certificate, &sb) && wi_error_code() == ENOENT);
}



static wi_boolean_t wd_server_load_certificate(void) {
	if(!wd_test_config && wd_server_certificate_is_missing()) {
		wd_server_create_certificate(true);
		
		return true;
	}
	
	wd_private_key = wi_rsa_init_with_pem_file(wi_rsa_alloc(), wd_settings->certificate);
	
	if(!wd_private_key) {
		wi_log_warn(WI_STR("Could not read RSA key from %@: %m"), wd_settings->certificate);
		
		return false;
	}
	
	if(wi_rsa_bits(wd_private_key) < WD_SERVER_KEY_BITS) {
		wi_log_error(WI_STR("RSA key in %@ has only %u bits, which is too weak for TLS: Replace the file with a new key of at least %u bits and its certificate"),
			wd_settings->certificate, wi_rsa_bits(wd_private_key), WD_SERVER_KEY_BITS);
		
		return false;
	}
	
	wd_certificate = wi_x509_init_with_pem_file(wi_x509_alloc(), wd_settings->certificate);
	
	if(!wd_certificate) {
		wi_log_warn(WI_STR("Could not read certificate from %@: %m"), wd_settings->certificate);
		
		return false;
	}
	
	if(!wd_server_set_certificate()) {
		wi_log_error(WI_STR("Could not use certificate in %@: %m"), wd_settings->certificate);
		
		return false;
	}
	
	return true;
}



static void wd_server_create_certificate(wi_boolean_t store) {
	wi_string_t		*hostname;
	
	wi_release(wd_private_key);
	wi_release(wd_certificate);
	
	wd_certificate = NULL;
	wd_private_key = wi_rsa_init_with_bits(wi_rsa_alloc(), WD_SERVER_KEY_BITS);
	
	if(!wd_private_key)
		wi_log_fatal(WI_STR("Could not create RSA key: %m"));
	
	hostname = wi_process_hostname(wi_process());
	wd_certificate = wi_x509_init_with_common_name(wi_x509_alloc(), wd_private_key, hostname);
	
	if(!wd_certificate)
		wi_log_fatal(WI_STR("Could not create self-signed certificate: %m"));
	
	if(!wd_server_set_certificate())
		wi_log_fatal(WI_STR("Could not set TLS certificate: %m"));
	
	if(store) {
		if(wi_x509_write_to_pem_file(wd_certificate, wd_private_key, wd_settings->certificate, wd_settings->user, wd_settings->group)) {
			wi_log_info(WI_STR("Created a %u-bit RSA key and self-signed certificate for %@ in %@"),
				wi_rsa_bits(wd_private_key), hostname, wd_settings->certificate);
			
			return;
		}
		
		wi_log_error(WI_STR("Could not store a certificate in %@: %m"), wd_settings->certificate);
	}
	
	wi_log_warn(WI_STR("Using a temporary %u-bit RSA key and self-signed certificate for %@ until the next restart"),
		wi_rsa_bits(wd_private_key), hostname);
}



static wi_boolean_t wd_server_set_certificate(void) {
	return (wi_socket_tls_set_certificate(wd_control_socket_tls, wd_certificate, wd_private_key) &&
			wi_socket_tls_set_certificate(wd_transfer_socket_tls, wd_certificate, wd_private_key));
}



static void wd_server_set_banner(wi_string_t *banner) {
	wi_lock_lock(wd_banner_lock);
	wi_retain(banner);
	wi_release(wd_banner);
	wd_banner = banner;
	wi_lock_unlock(wd_banner_lock);
}



wi_string_t * wd_server_banner(void) {
	wi_string_t		*banner;
	
	wi_lock_lock(wd_banner_lock);
	banner = wi_autorelease(wi_retain(wd_banner));
	wi_lock_unlock(wd_banner_lock);
	
	return banner;
}



void wd_server_send_server_info(wi_boolean_t broadcast) {
	wi_string_t		*string, *start_date;
	
	start_date = wi_date_rfc3339_string(wd_start_date);
	string = wi_string_with_format(WI_STR("%#@%c%#@%c%#@%c%#@%c%#@%c%u%c%llu"),
		wd_server_version_string,		WD_FIELD_SEPARATOR,
		wd_protocol_version_string,		WD_FIELD_SEPARATOR,
		wd_settings->name,				WD_FIELD_SEPARATOR,
		wd_settings->description,		WD_FIELD_SEPARATOR,
		start_date,						WD_FIELD_SEPARATOR,
		wd_files_count,					WD_FIELD_SEPARATOR,
		wd_files_size);
	
	if(broadcast)
		wd_broadcast(wd_public_chat, 200, WI_STR("%#@"), string);
	else
		wd_reply(200, WI_STR("%#@"), string);
}




#pragma mark -

void wd_ssl_init(void) {
	wd_control_socket_tls	= wi_socket_tls_init_with_type(wi_socket_tls_alloc(), WI_SOCKET_TLS_SERVER);
	wd_transfer_socket_tls	= wi_socket_tls_init_with_type(wi_socket_tls_alloc(), WI_SOCKET_TLS_SERVER);
	wd_banner_lock			= wi_lock_init(wi_lock_alloc());
	
	if(!wd_control_socket_tls || !wd_transfer_socket_tls)
		wi_log_fatal(WI_STR("Could not create TLS context: %m"));
}



#pragma mark -

#ifdef HAVE_DNS_SD_H

static void wd_server_register_dnssd(void) {
	DNSServiceRef			service;
	DNSServiceErrorType		err;

	err = DNSServiceRegister(&service,
							 0,
#ifdef kDNSServiceInterfaceIndexAny
							 kDNSServiceInterfaceIndexAny,
#else
							 0,
#endif
							 wi_string_cstring(wd_settings->name),
							 WD_DNSSD_NAME,
							 NULL,
							 NULL,
							 htons(wd_settings->port),
							 0,
							 NULL,
							 wd_server_register_dnssd_reply,
							 NULL);
	
	if(err != kDNSServiceErr_NoError)
		wi_log_warn(WI_STR("Could not register for DNS service discovery: %d"), err);
}



static void wd_server_register_dnssd_reply(DNSServiceRef client, DNSServiceFlags flags, DNSServiceErrorType error, const char *name, const char *regtype, const char *domain, void *context) {
	wi_log_info(WI_STR("DNS service discovery reply for %s.%s%s: %d"), name, regtype, domain, error);
}

#endif



#pragma mark -

static void wd_control_listen_thread(wi_runtime_instance_t *argument) {
	wd_server_accept_connections(wd_control_sockets, wd_control_accept_thread);
}



static void wd_transfer_listen_thread(wi_runtime_instance_t *argument) {
	wd_server_accept_connections(wd_transfer_sockets, wd_transfer_accept_thread);
}



/* Whoever is over a limit is disconnected before the costly TLS handshake */
static void wd_server_accept_connections(wi_array_t *sockets, wi_thread_func_t *function) {
	wi_pool_t			*pool;
	wi_socket_t			*socket;
	wi_address_t		*address;
	wi_string_t			*ip;
	
	pool = wi_pool_init(wi_pool_alloc());

	while(wd_running) {
		wi_pool_drain(pool);

		socket = wi_socket_accept_multiple(sockets, 30.0, &address);

		if(!address) {
			wi_log_error(WI_STR("Could not accept a connection: %m"));
			
			/* don't occupy the processor while the system is out of descriptors */
			wi_thread_sleep(0.1);
			
			continue;
		}
		
		ip = wi_address_string(address);
		
		if(!socket) {
			wi_log_error(WI_STR("Could not accept a connection for %@: %m"), ip);
			
			continue;
		}
		
		if(!wd_connections_add_ip(ip)) {
			wi_socket_close(socket);
			
			continue;
		}
		
		if(!wi_thread_create_thread(function, socket)) {
			wi_log_error(WI_STR("Could not create a client thread for %@: %m"), ip);
			
			wd_connections_remove_ip(ip);
			wi_socket_close(socket);
		}
	}
	
	wi_release(pool);
}



static void wd_control_accept_thread(wi_runtime_instance_t *argument) {
	wi_pool_t			*pool;
	wi_socket_t			*socket = argument;
	wi_string_t			*ip;
	wd_user_t			*user;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	ip = wi_address_string(wi_socket_address(socket));
	
	if(!wi_socket_accept_tls(socket, wd_control_socket_tls, wd_settings->logintimeout)) {
		wi_log_error(WI_STR("Could not accept a TLS connection for %@: %m"), ip);
		
		goto end;
	}
	
	if(!wi_socket_set_timeout(socket, 30.0))
		wi_log_warn(WI_STR("Could not set timeout for %@: %m"), ip);
	
	wi_socket_set_direction(socket, WI_SOCKET_READ);

	wi_log_info(WI_STR("Connect from %@"), ip);
	
	user = wd_user_with_socket(socket);
	
	if(!wd_user_start_output(user)) {
		wi_log_error(WI_STR("Could not create an output thread for %@: %m"), ip);
		
		goto end;
	}

	wd_users_add_user(user);
	wd_users_set_user_for_thread(user);
	
	wd_command_loop_for_user(user);
	
	wd_user_finish_output(user);

end:
	wi_socket_close(socket);
	
	wd_connections_remove_ip(ip);
	
	wi_release(pool);
}



static void wd_transfer_accept_thread(wi_runtime_instance_t *argument) {
	wi_pool_t			*pool;
	wi_socket_t			*socket = argument;
	wi_array_t			*arguments;
	wi_string_t			*ip, *string, *command;
	wd_transfer_t		*transfer;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	ip = wi_address_string(wi_socket_address(socket));
	
	if(!wi_socket_accept_tls(socket, wd_transfer_socket_tls, wd_settings->logintimeout)) {
		wi_log_error(WI_STR("Could not accept a connection for %@: %m"), ip);
		
		goto end;
	}
	
	if(!wi_socket_set_timeout(socket, 30.0))
		wi_log_warn(WI_STR("Could not set timeout for %@: %m"), ip);
	
	string = wd_transfer_read_message(socket);
	
	if(!string)
		goto end;
	
	wi_parse_wired_command(string, &command, &arguments);
	
	if(wi_is_equal(command, WI_STR("TRANSFER")) && wi_array_count(arguments) >= 1) {
		transfer = wd_transfers_claim_transfer(WI_ARRAY(arguments, 0), socket);
		
		if(transfer) {
			wd_users_set_user_for_thread(transfer->user);
			wd_transfer_loop(transfer);
		} else {
			wi_log_warn(WI_STR("Refused transfer connection from %@: No such transfer"), ip);
		}
	}

end:
	wi_socket_close(socket);
	
	wd_connections_remove_ip(ip);

	wi_release(pool);
}



static wi_string_t * wd_transfer_read_message(wi_socket_t *socket) {
	wd_input_t			*input;
	wi_string_t			*ip, *string = NULL;
	wi_time_interval_t	deadline;
	
	ip = wi_address_string(wi_socket_address(socket));
	input = wd_input_with_socket(socket);
	deadline = wi_time_interval() + WD_TRANSFER_MESSAGE_TIMEOUT;
	
	while(!string) {
		if(wi_time_interval() > deadline) {
			wi_log_warn(WI_STR("Could not read from %@: Timed out"), ip);
			
			return NULL;
		}
		
		if(!wd_input_read_message(input, 1.0, &string)) {
			wi_log_warn(WI_STR("Could not read from %@: %@"), ip, wd_input_error(input));
			
			return NULL;
		}
	}
	
	return string;
}



#pragma mark -

static wi_string_t * wd_server_message(uint32_t n, wi_string_t *fmt, va_list ap) {
	wi_string_t		*string, *message;
	
	string = wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	message = wi_string_with_format(WI_STR("%u %@%c"), n, string, WD_MESSAGE_SEPARATOR);
	wi_release(string);
	
	return message;
}



/* May wait until the user has read earlier replies, so don't call this with a lock held */
void wd_reply(uint32_t n, wi_string_t *fmt, ...) {
	wi_string_t		*message;
	va_list			ap;
	
	va_start(ap, fmt);
	message = wd_server_message(n, fmt, ap);
	va_end(ap);
	
	wd_user_write(wd_users_user_for_thread(), message, true);
}



void wd_reply_error(void) {
	if(wi_error_domain() == WI_ERROR_DOMAIN_ERRNO)
		wd_reply_errno(wi_error_code());
	else
		wd_reply(500, WI_STR("Command Failed"));
}



void wd_reply_errno(int error) {
	switch(error) {
		case ENOENT:
			wd_reply(520, WI_STR("File or Directory Not Found"));
			break;

		case EEXIST:
			wd_reply(521, WI_STR("File or Directory Exists"));
			break;

		default:
			wd_reply(500, WI_STR("Command Failed"));
			break;
	}
}



void wd_sreply(wd_user_t *user, uint32_t n, wi_string_t *fmt, ...) {
	wi_string_t		*message;
	va_list			ap;
	
	va_start(ap, fmt);
	message = wd_server_message(n, fmt, ap);
	va_end(ap);
	
	wd_user_write(user, message, false);
}



void wd_broadcast(wd_chat_t *chat, uint32_t n, wi_string_t *fmt, ...) {
	wi_enumerator_t	*enumerator;
	wi_string_t		*message;
	wi_array_t		*users;
	wd_user_t		*user;
	va_list			ap;

	va_start(ap, fmt);
	message = wd_server_message(n, fmt, ap);
	va_end(ap);
	
	users = wd_chat_users(chat);
	
	wi_array_rdlock(users);

	enumerator = wi_array_data_enumerator(users);
	
	while((user = wi_enumerator_next_data(enumerator))) {
		if(wd_user_state(user) == WD_USER_LOGGED_IN)
			wd_user_write(user, message, false);
	}
	
	wi_array_unlock(users);
}
