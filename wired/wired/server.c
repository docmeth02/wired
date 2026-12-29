/* $Id$ */

/*
 *  Copyright (c) 2003-2007 Axel Andersson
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

#ifdef HAVE_DNSSERVICEREGISTER
#include <dns_sd.h>
#elif defined(_WIN32)
#include <windns.h>
#endif

#include <sys/types.h>
#include <errno.h>
#include <netinet/in.h>
#include <stdarg.h>
#include <wired/wired.h>

#include "accounts.h"
#include "banlist.h"
#include "certificate.h"
#include "commands.h"
#include "connections.h"
#include "files.h"
#include "history.h"
#include "main.h"
#include "messages.h"
#include "pictures.h"
#include "server.h"
#include "settings.h"
#include "storage.h"
#include "trackers.h"
#include "transfers.h"
#include "version.h"

#define WD_TRANSFER_MESSAGE_TIMEOUT		5.0


static void							wd_server_set_legacy_tls(wi_boolean_t);
static void							wd_server_load_certificate(void);
static void							wd_server_create_temporary_certificate(void);
static wi_boolean_t					wd_server_set_certificate(void);
static void							wd_server_set_banner(wi_string_t *);

#ifdef HAVE_DNSSERVICEREGISTER
static void							wd_server_register_dnssd(void);
static void							wd_server_register_dnssd_reply(DNSServiceRef, DNSServiceFlags, DNSServiceErrorType, const char *, const char *, const char *, void *);
#elif defined(_WIN32)
static void							wd_server_register_dnssd(void);
static void CALLBACK				wd_server_register_dnssd_reply(DWORD, void *, PDNS_SERVICE_INSTANCE);
#endif

static void							wd_control_listen_thread(wi_runtime_instance_t *);
static void							wd_control_accept_thread(wi_runtime_instance_t *);
static void							wd_transfer_listen_thread(wi_runtime_instance_t *);
static void							wd_transfer_accept_thread(wi_runtime_instance_t *);
static wi_string_t *				wd_transfer_read_message(wd_input_t *, wi_string_t *);

static void							wd_server_publish_message(wd_chat_t *, wd_message_t *, wd_features_t, wd_features_t, uint64_t);
static void							wd_server_write_message(wd_user_t *, wd_message_t *, wi_boolean_t);


static wi_mutable_array_t			*wd_control_sockets;
static wi_mutable_array_t			*wd_transfer_sockets;

static wi_socket_tls_t				*wd_control_socket_tls;
static wi_socket_tls_t				*wd_transfer_socket_tls;

static wd_certificate_t				wd_certificate;

static wi_lock_t					*wd_banner_lock;
static wi_string_t					*wd_banner;

/* held while a message is given to its receivers, together with the change that it announces. Everybody gets the messages
   in the same order then. Never held while waiting for a client, a password or a file other than the database. */
static wi_lock_t					*wd_publishing_lock;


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
	
	if(wd_settings->zeroconf) {
#if defined(HAVE_DNSSERVICEREGISTER) || defined(_WIN32)
		wd_server_register_dnssd();
#else
		wi_log_warn(WI_STR("Ignoring \"zeroconf\", which is not supported on this system"));
#endif
	}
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
	if(wd_settings->ciphers_changed && wd_settings->controlcipher) {
		if(!wi_socket_tls_set_ciphers(wd_control_socket_tls, wd_settings->controlcipher)) {
			wi_log_error(WI_STR("Could not set TLS cipher list \"%@\", using the default: %m"),
				wd_settings->controlcipher);
		}
	}

	if(wd_settings->ciphers_changed && wd_settings->transfercipher) {
		if(!wi_socket_tls_set_ciphers(wd_transfer_socket_tls, wd_settings->transfercipher)) {
			wi_log_error(WI_STR("Could not set TLS cipher list \"%@\", using the default: %m"),
				wd_settings->transfercipher);
	   }
	}

	if(wd_settings->legacytls_changed)
		wd_server_set_legacy_tls(wd_settings->legacytls);

	/* load SSL certificate */
	if(!wd_certificate.x509)
		wd_server_load_certificate();
}



static void wd_server_set_legacy_tls(wi_boolean_t legacy) {
	if(!wi_socket_tls_set_legacy(wd_control_socket_tls, legacy) ||
	   !wi_socket_tls_set_legacy(wd_transfer_socket_tls, legacy)) {
		wi_log_error(WI_STR("Could not change the TLS versions: %m"));
		
		return;
	}
	
	if(legacy) {
		wi_log_warn(WI_STR("\"legacy tls\" is on: The outdated TLS 1.0 and 1.1 are accepted. The original clients don't check the certificate, so somebody between client and server can steal logins, also those of administrators, and whoever has one of these controls the server. Use it only for people who can't use a newer client, and not as an administrator"));
	}
}



static void wd_server_load_certificate(void) {
	if(!wd_test_config && wd_storage_is_missing(wd_settings->certificate)) {
		wd_certificate_create(&wd_certificate);
		wd_certificate_store(&wd_certificate, wd_settings->certificate, wd_settings->user, wd_settings->group);
	}
	else if(!wd_certificate_load(&wd_certificate, wd_settings->certificate)) {
		wd_server_create_temporary_certificate();
	}
	
	if(wd_server_set_certificate())
		return;
	
	wi_log_error(WI_STR("Could not use certificate in %@: %m"), wd_settings->certificate);
	wd_server_create_temporary_certificate();
	
	if(!wd_server_set_certificate())
		wi_log_fatal(WI_STR("Could not set TLS certificate: %m"));
}



static void wd_server_create_temporary_certificate(void) {
	wd_certificate_create(&wd_certificate);
	
	wi_log_warn(WI_STR("Using a temporary %u-bit RSA key and self-signed certificate for %@ until the next restart"),
		wi_rsa_bits(wd_certificate.key), wi_process_hostname(wi_process()));
}



static wi_boolean_t wd_server_set_certificate(void) {
	return (wi_socket_tls_set_certificate(wd_control_socket_tls, wd_certificate.x509, wd_certificate.key) &&
			wi_socket_tls_set_certificate(wd_transfer_socket_tls, wd_certificate.x509, wd_certificate.key));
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



/* Returns the address if the server listens on it, or else another one of the same kind on which it does */
wi_address_t * wd_server_reachable_address(wi_address_t *address) {
	wi_enumerator_t		*enumerator;
	wi_socket_t			*socket;
	wi_address_t		*other_address, *result = NULL;
	wi_string_t			*ip, *wildcard_ip, *other_ip;
	
	ip			= wi_address_string(address);
	wildcard_ip	= wi_address_string(wi_address_wildcard_for_family(wi_address_family(address)));
	enumerator	= wi_array_data_enumerator(wd_control_sockets);
	
	while((socket = wi_enumerator_next_data(enumerator))) {
		other_address	= wi_socket_address(socket);
		other_ip		= wi_address_string(other_address);
		
		if(wi_is_equal(other_ip, ip) || wi_is_equal(other_ip, wildcard_ip))
			return address;
		
		if(!result && wi_address_family(other_address) == wi_address_family(address) &&
		   wd_connections_ip_is_loopback(other_ip) == wd_connections_ip_is_loopback(ip))
			result = other_address;
	}
	
	return result;
}



void wd_server_send_server_info(wi_boolean_t broadcast) {
	wi_string_t			*string, *start_date;
	wi_uinteger_t		count;
	wi_file_offset_t	size;
	
	wd_files_get_totals(&count, &size);
	
	start_date = wi_date_rfc3339_string(wd_start_date);
	string = wi_string_with_format(WI_STR("%#@%c%#@%c%#@%c%#@%c%#@%c%u%c%llu"),
		wd_server_version_string,		WD_FIELD_SEPARATOR,
		wd_protocol_version_string,		WD_FIELD_SEPARATOR,
		wd_settings->name,				WD_FIELD_SEPARATOR,
		wd_settings->description,		WD_FIELD_SEPARATOR,
		start_date,						WD_FIELD_SEPARATOR,
		count,							WD_FIELD_SEPARATOR,
		size);
	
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
	wd_publishing_lock		= wi_lock_init(wi_lock_alloc());
	
	if(!wd_control_socket_tls || !wd_transfer_socket_tls)
		wi_log_fatal(WI_STR("Could not create TLS context: %m"));
}



#pragma mark -

#ifdef HAVE_DNSSERVICEREGISTER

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

#elif defined(_WIN32)

/* It ends with the program. */

static void wd_server_register_dnssd(void) {
	static DNS_SERVICE_REGISTER_REQUEST		request;
	static DNS_SERVICE_CANCEL				cancel;
	wchar_t									name[64 + 32], host[256 + 8];
	wi_string_t								*string = wd_settings->name;
	DWORD									length = 256;
	DNS_STATUS								status = DNS_ERROR_INVALID_NAME;
	
	/* a dot would end this part of the name, and there is no way to say that it doesn't: this is U+2024, which looks the same */
	string = wi_string_by_replacing_string_with_string(string, WI_STR("."), WI_STR("\342\200\244"), 0);
	
	/* it has 63 bytes at most, without half a character at the end */
	while(wi_string_length(string) > 63 ||
		  (wi_string_length(string) > 0 && !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, wi_string_cstring(string), -1, name, 64)))
		string = wi_string_substring_to_index(string, wi_string_length(string) - 1);
	
	if(wi_string_length(string) > 0 && GetComputerNameExW(ComputerNameDnsHostname, host, &length)) {
		wcscat(name, L"." WD_DNSSD_NAME L".local");
		wcscat(host, L".local");
		
		request.Version							= DNS_QUERY_REQUEST_VERSION1;
		request.pServiceInstance				= DnsServiceConstructInstance(name, host, NULL, NULL, wd_settings->port, 0, 0, 0, NULL, NULL);
		request.pRegisterCompletionCallback		= wd_server_register_dnssd_reply;
		
		if(request.pServiceInstance)
			status = DnsServiceRegister(&request, &cancel);
	}
	
	if(status != DNS_REQUEST_PENDING)
		wi_log_warn(WI_STR("Could not register for DNS service discovery: %d"), (int) status);
}



static void CALLBACK wd_server_register_dnssd_reply(DWORD status, void *context, PDNS_SERVICE_INSTANCE instance) {
	wi_pool_t		*pool;
	
	/* this thread is one of the system */
	wi_thread_enter_thread();
	pool = wi_pool_init(wi_pool_alloc());
	
	wi_log_info(WI_STR("DNS service discovery reply: %d"), (int) status);
	
	wi_release(pool);
	wi_thread_exit_thread();
	
	if(instance)
		DnsServiceFreeInstance(instance);
}

#endif



#pragma mark -

static void wd_control_listen_thread(wi_runtime_instance_t *argument) {
	wd_connections_accept(wd_control_sockets, wd_control_accept_thread, &wd_running);
}



static void wd_transfer_listen_thread(wi_runtime_instance_t *argument) {
	wd_connections_accept(wd_transfer_sockets, wd_transfer_accept_thread, &wd_running);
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
	wd_users_unset_user_for_thread();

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
	wd_input_t			*input;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	ip = wi_address_string(wi_socket_address(socket));
	
	if(!wi_socket_accept_tls(socket, wd_transfer_socket_tls, wd_settings->logintimeout)) {
		wi_log_error(WI_STR("Could not accept a connection for %@: %m"), ip);
		
		goto end;
	}
	
	if(!wi_socket_set_timeout(socket, 30.0))
		wi_log_warn(WI_STR("Could not set timeout for %@: %m"), ip);
	
	input = wd_input_with_socket(socket);
	string = wd_transfer_read_message(input, ip);
	
	if(!string)
		goto end;
	
	wi_parse_wired_command(string, &command, &arguments);
	
	if(wi_is_equal(command, WI_STR("TRANSFER")) && wi_array_count(arguments) >= 1) {
		transfer = wd_transfers_claim_transfer(WI_ARRAY(arguments, 0), socket);
		
		if(!transfer)
			transfer = wd_pictures_claim_transfer(WI_ARRAY(arguments, 0), socket);
		
		if(transfer) {
			wd_connections_establish_ip(ip);
			wd_users_set_user_for_thread(transfer->user);
			
			if(transfer->picture > 0)
				wd_pictures_transfer(transfer, input);
			else
				wd_transfer_loop(transfer, input);
			
			wd_users_unset_user_for_thread();
		} else {
			wi_log_warn(WI_STR("Refused transfer connection from %@: No such transfer"), ip);
		}
	}

end:
	wi_socket_close(socket);
	
	wd_connections_remove_ip(ip);

	wi_release(pool);
}



static wi_string_t * wd_transfer_read_message(wd_input_t *input, wi_string_t *ip) {
	wi_string_t			*string = NULL;
	wi_time_interval_t	deadline;
	
	deadline = wi_monotonic_time_interval() + WD_TRANSFER_MESSAGE_TIMEOUT;
	
	while(!string) {
		if(wi_monotonic_time_interval() > deadline) {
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

/* May wait until the user has read earlier replies, so don't call this with a lock held. An error is the result of a
   tagged command instead. */
void wd_reply(uint32_t n, wi_string_t *fmt, ...) {
	wd_message_t	*message;
	va_list			ap;
	
	if(n >= 500 && n < 600 && wd_command_fail(n))
		return;
	
	message = wd_message_with_number(n);
	
	va_start(ap, fmt);
	wd_message_add_string(message, wi_string_with_format_and_arguments(fmt, ap));
	va_end(ap);
	
	wd_reply_message(message);
}



void wd_reply_message(wd_message_t *message) {
	wd_server_write_message(wd_users_user_for_thread(), message, true);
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
	wd_message_t	*message;
	va_list			ap;
	
	message = wd_message_with_number(n);
	
	va_start(ap, fmt);
	wd_message_add_string(message, wi_string_with_format_and_arguments(fmt, ap));
	va_end(ap);
	
	wd_sreply_message(user, message);
}



void wd_sreply_message(wd_user_t *user, wd_message_t *message) {
	wd_server_write_message(user, message, false);
}



void wd_broadcast(wd_chat_t *chat, uint32_t n, wi_string_t *fmt, ...) {
	wd_message_t	*message;
	va_list			ap;
	
	message = wd_message_with_number(n);
	
	va_start(ap, fmt);
	wd_message_add_string(message, wi_string_with_format_and_arguments(fmt, ap));
	va_end(ap);
	
	wd_broadcast_message(chat, message);
}



void wd_broadcast_message(wd_chat_t *chat, wd_message_t *message) {
	wd_server_lock_publishing();
	wd_publish_message(chat, message);
	wd_server_unlock_publishing();
}



void wd_server_lock_publishing(void) {
	wi_lock_lock(wd_publishing_lock);
}



void wd_server_unlock_publishing(void) {
	wi_lock_unlock(wd_publishing_lock);
}



/* Must be called with the publishing lock held */
void wd_publish_message(wd_chat_t *chat, wd_message_t *message) {
	wd_server_publish_message(chat, message, 0, 0, 0);
}



/* About a change of what was said in the public chat. Only for clients with the feature, and unless the number is 0, only for
   users who can read this entry. Must be called with the publishing lock held. */
void wd_publish_entry_message(wd_message_t *message, wd_features_t feature, uint64_t number) {
	wd_server_publish_message(wd_public_chat, message, feature, 0, number);
}



/* About a new post in the news, while a board is linked to them: whoever knows boards gets an entry instead. Must be called
   with the publishing lock held. */
void wd_publish_news_message(wd_message_t *message) {
	wd_server_publish_message(wd_public_chat, message, 0, WD_FEATURE_BOARDS, 0);
}



static void wd_server_publish_message(wd_chat_t *chat, wd_message_t *message, wd_features_t needed_features, wd_features_t excluded_features, uint64_t number) {
	wi_enumerator_t	*enumerator;
	wi_array_t		*users;
	wd_user_t		*user;
	wd_features_t	features;
	
	users = wd_chat_users(chat);
	
	wi_array_rdlock(users);

	enumerator = wi_array_data_enumerator(users);
	
	while((user = wi_enumerator_next_data(enumerator))) {
		if(wd_user_state(user) != WD_USER_LOGGED_IN)
			continue;
		
		features = wd_user_features(user);
		
		if((features & needed_features) != needed_features || (features & excluded_features) ||
		   (number > 0 && !wd_history_user_can_read_entry(user, number)))
			continue;
		
		wd_server_write_message(user, message, false);
	}
	
	wi_array_unlock(users);
}



static void wd_server_write_message(wd_user_t *user, wd_message_t *message, wi_boolean_t wait) {
	wi_string_t		*string;
	
	string = wd_message_string_for_user(message, user);
	
	if(string)
		wd_user_write(user, string, wait);
}
