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

#include <wired/wired.h>

#include "accounts.h"
#include "files.h"
#include "main.h"
#include "server.h"
#include "settings.h"
#include "trackers.h"
#include "version.h"

#define WD_TRACKERS_REGISTER_INTERVAL	3600.0
#define WD_TRACKERS_UPDATE_INTERVAL		60.0


struct _wd_tracker {
	wi_runtime_base_t					base;
	
	wi_lock_t							*register_lock;

	wi_boolean_t						active;

	wi_rsa_t							*public_key;
	wi_socket_tls_t						*tls;
	wi_socket_t							*socket;
	wi_address_t						*address;
	wi_address_t						*local_address;

	wi_array_t							*addresses;

	wi_string_t							*host;
	wi_uinteger_t						port;
	wi_string_t							*category;
	wi_string_t							*key;
};
typedef struct _wd_tracker				wd_tracker_t;


static wd_tracker_t *					wd_tracker_alloc(void);
static wd_tracker_t *					wd_tracker_init(wd_tracker_t *);
static void								wd_tracker_dealloc(wi_runtime_instance_t *);
static wi_string_t *					wd_tracker_description(wi_runtime_instance_t *);

static void								wd_trackers_register_with_timer(wi_timer_t *);
static void								wd_trackers_update_with_timer(wi_timer_t *);
static void								wd_trackers_register_thread(wi_runtime_instance_t *);
static void								wd_trackers_update(void);
static wi_array_t *						wd_trackers_all_trackers(void);

static void								wd_tracker_register(wd_tracker_t *);
static wi_boolean_t						wd_tracker_resolve(wd_tracker_t *);
static wi_boolean_t						wd_tracker_connect(wd_tracker_t *, wi_address_t *);
static wi_boolean_t						wd_tracker_connect_from(wd_tracker_t *, wi_address_t *, wi_address_t *);
static wi_string_t *					wd_tracker_url(wd_tracker_t *);
static void								wd_tracker_update(wd_tracker_t *);
static void								wd_tracker_send_update(wd_tracker_t *);

static wi_boolean_t						wd_tracker_read(wd_tracker_t *, uint32_t *, wi_array_t **);
static wi_boolean_t						wd_tracker_write(wd_tracker_t *, wi_string_t *, ...);


static wi_mutable_array_t				*wd_trackers;

static wi_timer_t						*wd_trackers_register_timer;
static wi_timer_t						*wd_trackers_update_timer;

static wi_runtime_id_t					wd_tracker_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				wd_tracker_runtime_class = {
	"wd_tracker_t",
	wd_tracker_dealloc,
	NULL,
	NULL,
	wd_tracker_description,
	NULL
};


void wd_trackers_init(void) {
	wd_tracker_runtime_id = wi_runtime_register_class(&wd_tracker_runtime_class);

	wd_trackers = wi_array_init(wi_mutable_array_alloc());

	wd_trackers_register_timer =
		wi_timer_init_with_function(wi_timer_alloc(),
									wd_trackers_register_with_timer,
									WD_TRACKERS_REGISTER_INTERVAL,
									true);
	
	wd_trackers_update_timer =
		wi_timer_init_with_function(wi_timer_alloc(),
									wd_trackers_update_with_timer,
									WD_TRACKERS_UPDATE_INTERVAL,
									true);
}



void wd_trackers_apply_settings(void) {
	wi_enumerator_t		*enumerator;
	wi_string_t			*string, *path;
	wi_url_t			*url;
	wd_tracker_t		*tracker;
	
	wi_array_wrlock(wd_trackers);
	wi_mutable_array_remove_all_data(wd_trackers);
	
	enumerator = wi_array_data_enumerator(wd_settings->tracker);
	
	while((string = wi_enumerator_next_data(enumerator))) {
		tracker	= wi_autorelease(wd_tracker_init(wd_tracker_alloc()));
		url		= wi_autorelease(wi_url_init_with_string(wi_url_alloc(), string));
		
		if(!wi_url_is_valid(url)) {
			wi_log_warn(WI_STR("Could not parse tracker URL \"%@\""),
				string);
			
			continue;
		}

		tracker->tls = wi_socket_tls_init_with_type(wi_socket_tls_alloc(), WI_SOCKET_TLS_CLIENT);
		
		if(!tracker->tls) {
			wi_log_warn(WI_STR("Could not create TLS context: %m"));
			
			continue;
		}

		if(wd_settings->controlcipher) {
			if(!wi_socket_tls_set_ciphers(tracker->tls, wd_settings->controlcipher)) {
				wi_log_error(WI_STR("Could not set TLS cipher list \"%@\", using the default: %m"),
					wd_settings->controlcipher);
			}
		}

		path = wi_url_path(url);

		if(!path || wi_string_length(path) == 0)
			path = WI_STR("/");

		tracker->host		= wi_retain(wi_url_host(url));
		tracker->port		= wi_url_port(url);
		tracker->category	= wi_retain(wi_string_substring_from_index(path, 1));

		if(tracker->port == 0)
			tracker->port = WD_TRACKER_PORT;

		wi_mutable_array_add_data(wd_trackers, tracker);
	}
	
	wi_array_unlock(wd_trackers);
}



void wd_trackers_schedule(void) {
	if(wd_settings->_register) {
		wi_timer_schedule(wd_trackers_register_timer);
		wi_timer_schedule(wd_trackers_update_timer);
	} else {
		wi_timer_invalidate(wd_trackers_register_timer);
		wi_timer_invalidate(wd_trackers_update_timer);
	}
}



#pragma mark -

static wd_tracker_t * wd_tracker_alloc(void) {
	return wi_runtime_create_instance(wd_tracker_runtime_id, sizeof(wd_tracker_t));
}



static wd_tracker_t * wd_tracker_init(wd_tracker_t *tracker) {
	tracker->register_lock = wi_lock_init(wi_lock_alloc());

	return tracker;
}



static void wd_tracker_dealloc(wi_runtime_instance_t *instance) {
	wd_tracker_t		*tracker = instance;

	wi_release(tracker->public_key);
	wi_release(tracker->tls);

	wi_release(tracker->local_address);
	wi_release(tracker->addresses);
	wi_release(tracker->host);
	wi_release(tracker->category);
	wi_release(tracker->key);

	wi_release(tracker->register_lock);
}



static wi_string_t * wd_tracker_description(wi_runtime_instance_t *instance) {
	wd_tracker_t		*tracker = instance;
	
	return wi_string_with_format(WI_STR("<%@ %p>{host = %@, category = %@, active = %d}"),
		wi_runtime_class_name(tracker),
		tracker,
		tracker->host,
		tracker->category,
		tracker->active);
}



#pragma mark -

static void wd_trackers_register_with_timer(wi_timer_t *timer) {
	wd_trackers_register(false);
}



void wd_trackers_register(wi_boolean_t update) {
	if(wi_array_count(wd_trackers_all_trackers()) > 0) {
		wi_log_info(WI_STR("Registering with trackers..."));

		if(!wi_thread_create_thread(wd_trackers_register_thread, wi_number_with_bool(update)))
			wi_log_error(WI_STR("Could not create a register thread: %m"));
	}
}



static void wd_trackers_register_thread(wi_runtime_instance_t *argument) {
	wi_pool_t			*pool;
	wi_enumerator_t		*enumerator;
	wi_number_t			*number = argument;
	wd_tracker_t		*tracker;
	wi_boolean_t		update;
	
	pool = wi_pool_init(wi_pool_alloc());
	update = wi_number_bool(number);
	
	enumerator = wi_array_data_enumerator(wd_trackers_all_trackers());
	
	while((tracker = wi_enumerator_next_data(enumerator))) {
		wd_tracker_register(tracker);
		
		if(update)
			wd_tracker_update(tracker);
	}
	
	if(update)
		wi_timer_reschedule(wd_trackers_update_timer, WD_TRACKERS_UPDATE_INTERVAL);
	
	wi_release(pool);
}



static void wd_trackers_update_with_timer(wi_timer_t *timer) {
	wd_trackers_update();
}



static void wd_trackers_update(void) {
	wi_enumerator_t		*enumerator;
	wd_tracker_t		*tracker;
	
	enumerator = wi_array_data_enumerator(wd_trackers_all_trackers());
	
	while((tracker = wi_enumerator_next_data(enumerator)))
		wd_tracker_update(tracker);
}



/* A copy, because talking to a tracker may take long and must not hold up a reload */
static wi_array_t * wd_trackers_all_trackers(void) {
	wi_array_t		*trackers;
	
	wi_array_rdlock(wd_trackers);
	trackers = wi_autorelease(wi_copy(wd_trackers));
	wi_array_unlock(wd_trackers);
	
	return trackers;
}



#pragma mark -

static void wd_tracker_register(wd_tracker_t *tracker) {
	wi_enumerator_t		*enumerator;
	wi_address_t		*address;
	wi_array_t			*arguments;
	wi_string_t			*ip, *string;
	uint32_t			message;
	
	if(!wi_lock_trylock(tracker->register_lock))
		return;

	if(!wd_tracker_resolve(tracker)) {
		wi_lock_unlock(tracker->register_lock);
		
		return;
	}

	enumerator = wi_array_data_enumerator(tracker->addresses);
	
	while((address = wi_enumerator_next_data(enumerator))) {
		tracker->active		= false;
		tracker->address	= NULL;
		ip					= wi_address_string(address);
		
		wi_log_info(WI_STR("Trying %@ for tracker %@..."),
			ip, tracker->host);
		
		if(!wd_tracker_connect(tracker, address))
			continue;
		
		if(!wi_socket_connect_tls(tracker->socket, tracker->tls, 30.0)) {
			wi_log_error(WI_STR("Could not connect to tracker %@: %m"),
				tracker->host);
			
			continue;
		}
		
		if(!wd_tracker_write(tracker, WI_STR("HELLO")))
			continue;
		
		if(!wd_tracker_read(tracker, &message, &arguments))
			continue;
		
		if(message != 200) {
			string = wi_array_components_joined_by_string(arguments, WI_STR(" "));
			wi_log_error(WI_STR("Could not register with tracker %@: Unexpected reply \"%u %@\""),
				tracker->host, message, string);
			
			continue;
		}
		
		if(!wd_tracker_write(tracker, WI_STR("CLIENT %#@"), wd_server_version_string))
			continue;
		
		if(!wd_tracker_write(tracker, WI_STR("REGISTER %#@%c%#@%c%#@%c%u%c%#@"),
							 tracker->category,			WD_FIELD_SEPARATOR,
							 wd_tracker_url(tracker),	WD_FIELD_SEPARATOR,
							 wd_settings->name,			WD_FIELD_SEPARATOR,
							 wd_settings->bandwidth,		WD_FIELD_SEPARATOR,
							 wd_settings->description))
			continue;
		
		
		if(!wd_tracker_read(tracker, &message, &arguments))
			continue;
		
		if(message != 700 || wi_array_count(arguments) < 1) {
			string = wi_array_components_joined_by_string(arguments, WI_STR(" "));
			wi_log_error(WI_STR("Could not register with tracker %@: Unexpected reply \"%u %@\""),
				tracker->host, message, string);
			
			/* the URL may belong to an address of the other kind */
			if(message == 531)
				continue;
			
			break;
		}
		
		wi_release(tracker->key);
		tracker->key = wi_retain(WI_ARRAY(arguments, 0));
		
		wi_release(tracker->public_key);
		tracker->public_key = wi_retain(wi_socket_ssl_public_key(tracker->socket));

		if(!tracker->public_key) {
			wi_log_error(WI_STR("Could not get public key from the tracker %@: %m"),
				tracker->host);
			
			break;
		}
		
		wi_log_info(WI_STR("Registered with the tracker %@"),
			tracker->host);
		
		tracker->active		= true;
		tracker->address	= address;
		
		break;
	}
	
	wi_lock_unlock(tracker->register_lock);
}



/* This can take long without a name server, so it must not happen in the thread that handles the signals. The previous
   addresses are kept if the name can't be resolved again. */
static wi_boolean_t wd_tracker_resolve(wd_tracker_t *tracker) {
	wi_enumerator_t		*enumerator;
	wi_array_t			*addresses;
	wi_address_t		*address;
	
	addresses = wi_host_addresses(wi_host_with_string(tracker->host));
	
	if(!addresses) {
		wi_log_warn(WI_STR("Could not resolve \"%@\": %m"), tracker->host);
		
		return (tracker->addresses != NULL);
	}
	
	enumerator = wi_array_data_enumerator(addresses);
	
	while((address = wi_enumerator_next_data(enumerator)))
		wi_address_set_port(address, tracker->port);
	
	tracker->active		= false;
	tracker->address	= NULL;
	
	wi_release(tracker->addresses);
	tracker->addresses = wi_retain(addresses);
	
	return true;
}



/* Without a URL, the tracker lists the address of this side of the connection, so the server has to listen on it */
static wi_boolean_t wd_tracker_connect(wd_tracker_t *tracker, wi_address_t *address) {
	wi_address_t		*local_address, *reachable_address;
	
	wi_release(tracker->local_address);
	tracker->local_address = NULL;
	
	if(!wd_tracker_connect_from(tracker, address, NULL))
		return false;
	
	if(wd_settings->url && wi_string_length(wd_settings->url) > 0)
		return true;
	
	local_address = wi_socket_local_address(tracker->socket);
	
	if(!local_address)
		return true;
	
	reachable_address = wd_server_reachable_address(local_address);
	
	if(reachable_address == local_address)
		return true;
	
	wi_socket_close(tracker->socket);
	
	if(!reachable_address) {
		wi_log_error(WI_STR("Could not register with tracker %@: The server does not listen on an address that %@ could list, set \"url\""),
			tracker->host, wi_address_string(address));
		
		return false;
	}
	
	tracker->local_address = wi_retain(reachable_address);
	
	return wd_tracker_connect_from(tracker, address, reachable_address);
}



static wi_boolean_t wd_tracker_connect_from(wd_tracker_t *tracker, wi_address_t *address, wi_address_t *local_address) {
	tracker->socket = wi_autorelease(wi_socket_init_with_address(wi_socket_alloc(), address, WI_SOCKET_TCP));
	
	if(!tracker->socket) {
		wi_log_error(WI_STR("Could not create socket for tracker %@: %m"),
			tracker->host);
		
		return false;
	}
	
	if((local_address && !wi_socket_bind(tracker->socket, local_address)) ||
	   !wi_socket_connect(tracker->socket, 30.0)) {
		wi_log_error(WI_STR("Could not connect to tracker %@: %m"),
			tracker->host);
		
		return false;
	}
	
	return true;
}



/* Without a setting, the address towards the tracker. The tracker replaces it if it knows this server by another one,
   as behind NAT, but only learns the port from here. */
static wi_string_t * wd_tracker_url(wd_tracker_t *tracker) {
	wi_mutable_url_t	*url;
	wi_address_t		*address;
	
	if(wd_settings->url && wi_string_length(wd_settings->url) > 0)
		return wd_settings->url;
	
	address = wi_socket_local_address(tracker->socket);
	
	if(!address)
		return NULL;
	
	url = wi_autorelease(wi_url_init(wi_mutable_url_alloc()));
	wi_mutable_url_set_scheme(url, WI_STR("wired"));
	wi_mutable_url_set_host(url, wi_address_string(address));
	
	if(wd_settings->port != WD_SERVER_PORT)
		wi_mutable_url_set_port(url, wd_settings->port);
	
	return wi_url_string(url);
}



static void wd_tracker_update(wd_tracker_t *tracker) {
	/* no update while the registration is being renewed */
	if(!wi_lock_trylock(tracker->register_lock))
		return;
	
	if(tracker->active)
		wd_tracker_send_update(tracker);
	
	wi_lock_unlock(tracker->register_lock);
}



static void wd_tracker_send_update(wd_tracker_t *tracker) {
	wd_account_t		*account;
	wi_socket_t			*socket;
	wi_data_t			*data;
	wi_string_t			*string;
	wi_integer_t		bytes;
	wi_uinteger_t		count;
	wi_file_offset_t	size;
	uint32_t			guest, download;
	
	wd_files_get_totals(&count, &size);
	
	account = wd_accounts_read_user_and_group(WI_STR("guest"));
	guest = (account != NULL);
	download = (account && account->download);
	
	socket = wi_autorelease(wi_socket_init_with_address(wi_socket_alloc(), tracker->address, WI_SOCKET_UDP));
	
	if(!socket) {
		wi_log_error(WI_STR("Could not create a socket for tracker %@: %m"),
			tracker->host);
		
		return;
	}
	
	/* the tracker only accepts updates from the address of the registration */
	if(tracker->local_address && !wi_socket_bind(socket, tracker->local_address)) {
		wi_log_error(WI_STR("Could not send message to tracker %@: %m"),
			tracker->host);
		
		return;
	}
	
	string = wi_string_with_format(WI_STR("UPDATE %#@%c%u%c%u%c%u%c%u%c%llu%c"),
								   tracker->key,			WD_FIELD_SEPARATOR,
								   wd_current_users,		WD_FIELD_SEPARATOR,
								   guest,					WD_FIELD_SEPARATOR,
								   download,				WD_FIELD_SEPARATOR,
								   count,					WD_FIELD_SEPARATOR,
								   size,					WD_MESSAGE_SEPARATOR);
	
	data = wi_rsa_encrypt(tracker->public_key, wi_string_data(string));
	
	if(!data) {
		wi_log_error(WI_STR("Could not encrypt message to tracker %@: %m"),
			tracker->host);
		
		return;
	}
	
	bytes = wi_socket_sendto_data(socket, data);
	
	if(bytes < 0) {
		wi_log_error(WI_STR("Could not send message to tracker %@: %m"),
			tracker->host);
		
		return;
	}
}



#pragma mark -

static wi_boolean_t wd_tracker_read(wd_tracker_t *tracker, uint32_t *message, wi_array_t **arguments) {
	wi_string_t		*string;

	*message	= 0;
	*arguments	= NULL;
	string		= wi_socket_read_to_string(tracker->socket, 30.0, WI_STR(WD_MESSAGE_SEPARATOR_STR));

	if(string && wi_string_length(string) > 0) {
		wi_parse_wired_message(string, message, arguments);
	} else {
		if(!string) {
			wi_log_error(WI_STR("Could not read from tracker %@: %m"),
				tracker->host);
		} else {
			wi_log_error(WI_STR("Could not read from tracker %@: %s"),
				tracker->host, "Connection closed");
		}
	}

	return (string && wi_string_length(string) > 0);
}



static wi_boolean_t wd_tracker_write(wd_tracker_t *tracker, wi_string_t *fmt, ...) {
	wi_string_t		*string;
	wi_integer_t	bytes;
	va_list			ap;

	va_start(ap, fmt);
	string = wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	va_end(ap);
	
	bytes = wi_socket_write_format(tracker->socket, 30.0, WI_STR("%@%c"), string, WD_MESSAGE_SEPARATOR);

	if(bytes <= 0) {
		wi_log_error(WI_STR("Could not write to tracker %@: %m"),
			tracker->host);
	}
	
	wi_release(string);

	return (bytes > 0);
}
