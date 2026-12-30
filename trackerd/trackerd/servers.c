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

#include <math.h>
#include <string.h>
#include <wired/wired.h>

#include "connections.h"
#include "main.h"
#include "servers.h"
#include "settings.h"
#include "storage.h"
#include "tracker.h"

#define WT_SERVER_MAGIC					"WTSV"
#define WT_SERVER_VERSION				1
#define WT_SERVER_HEADER_SIZE			8

#define WT_SERVER_KEY_SIZE				41
#define WT_SERVER_IP_SIZE				41
#define WT_SERVER_FIELD_SIZE			256
#define WT_SERVER_CATEGORY_SIZE			WT_SERVER_FIELD_SIZE
#define WT_SERVER_NAME_SIZE			WT_SERVER_FIELD_SIZE
#define WT_SERVER_URL_SIZE			WT_SERVER_FIELD_SIZE
#define WT_SERVER_DESCRIPTION_SIZE		WT_SERVER_FIELD_SIZE

#define WT_SERVER_MAX_DATAGRAMS			1000

#define WT_SERVERS_UPDATE_INTERVAL		60.0

/* a server registers again each hour, which nobody can prevent with forged updates */
#define WT_SERVERS_REGISTER_INTERVAL	3600.0


struct _wt_server_packed {
	char								key[WT_SERVER_KEY_SIZE];
	wi_time_interval_t					update_time;
	wi_time_interval_t					register_time;

	char								ip[WT_SERVER_IP_SIZE];
	uint32_t							port;

	char								category[WT_SERVER_CATEGORY_SIZE];
	char								url[WT_SERVER_URL_SIZE];
	char								name[WT_SERVER_NAME_SIZE];
	uint32_t							users;
	uint32_t							bandwidth;
	wi_boolean_t						guest;
	wi_boolean_t						download;
	uint32_t							files;
	wi_file_offset_t					size;
	char								description[WT_SERVER_DESCRIPTION_SIZE];
};
typedef struct _wt_server_packed		wt_server_packed_t;


static void								wt_server_dealloc(wi_runtime_instance_t *);

static void								wt_servers_read_file(void);
static void								wt_servers_write_file(void);
static void								wt_servers_changed(void);
static void								wt_servers_add_server(wt_server_t *);
static void								wt_servers_remove_server(wt_server_t *);
static void								wt_update_servers(wi_timer_t *);

static wt_server_t *					wt_server_init_with_packed(wt_server_t *, wt_server_packed_t *);
static wi_string_t *					wt_server_copy_packed_string(const char *, size_t);
static wt_server_packed_t				wt_server_packed(wt_server_t *);
static wi_time_interval_t				wt_server_age(wt_server_t *);
static wi_time_interval_t				wt_server_date_with_time(wi_time_interval_t);
static wi_time_interval_t				wt_server_time_with_date(wi_time_interval_t);


static wi_timer_t						*wt_servers_timer;

static wi_mutable_dictionary_t			*wt_servers;

static wi_boolean_t						wt_servers_have_read_file;

/* updates that are not in the file yet; it is not worth writing for each of them */
static wi_boolean_t						wt_servers_need_saving;

static wi_runtime_id_t					wt_server_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				wt_server_runtime_class = {
	"wt_server_t",
	wt_server_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wt_servers_init(void) {
	wt_server_runtime_id = wi_runtime_register_class(&wt_server_runtime_class);

	wt_servers = wi_dictionary_init(wi_mutable_dictionary_alloc());
	
	wt_servers_timer = wi_timer_init_with_function(wi_timer_alloc(),
												   wt_update_servers,
												   WT_SERVERS_UPDATE_INTERVAL,
												   true);
}



void wt_servers_apply_settings(void) {
	if(!wt_servers_have_read_file) {
		wt_servers_read_file();
		
		wt_servers_have_read_file = true;
	}
}



void wt_servers_schedule(void) {
	wi_timer_schedule(wt_servers_timer);
}



void wt_servers_save(void) {
	wi_dictionary_wrlock(wt_servers);
	
	if(wt_servers_need_saving)
		wt_servers_write_file();
	
	wi_dictionary_unlock(wt_servers);
}



static void wt_servers_read_file(void) {
	wi_data_t				*data;
	const char				*bytes;
	wt_server_packed_t		server_packed;
	wt_server_t				*server;
	wi_time_interval_t		age;
	wi_uinteger_t			offset, count = 0;
	uint32_t				version;
	
	if(wd_storage_is_missing(wt_settings->servers))
		return;
	
	data = wi_data_with_contents_of_file(wt_settings->servers);

	if(!data) {
		wi_log_error(WI_STR("Could not open %@: %m"), wt_settings->servers);

		return;
	}
	
	bytes = wi_data_bytes(data);

	if(wi_data_length(data) < WT_SERVER_HEADER_SIZE || memcmp(bytes, WT_SERVER_MAGIC, 4) != 0) {
		wi_log_warn(WI_STR("Could not read %@: %s"), wt_settings->servers, "Not a server file");

		return;
	}
	
	memcpy(&version, bytes + 4, sizeof(version));

	if(version != WT_SERVER_VERSION) {
		wi_log_warn(WI_STR("Could not read %@: %s"), wt_settings->servers, "Wrong version");

		return;
	}

	wi_log_info(WI_STR("Reading %@"), wt_settings->servers);
	
	wi_dictionary_wrlock(wt_servers);

	for(offset = WT_SERVER_HEADER_SIZE;
		offset + sizeof(server_packed) <= wi_data_length(data) && count < wt_settings->totalservers;
		offset += sizeof(server_packed)) {
		memcpy(&server_packed, bytes + offset, sizeof(server_packed));
		
		server = wi_autorelease(wt_server_init_with_packed(wt_server_alloc(), &server_packed));
		age = wt_server_age(server);

		if(age >= 0.0 && age < wt_settings->minupdatetime && wi_string_length(server->key) > 0) {
			wt_servers_add_server(server);
			
			count++;
		}
	}
	
	wi_dictionary_unlock(wt_servers);

	if(count > 0) {
		wi_log_info(WI_STR("Loaded %u %s from %@"),
			count,
			count == 1
				? "server"
				: "servers",
			wt_settings->servers);
	}
}



/* Must be called with the servers locked, so that an older list never replaces a newer one */
static void wt_servers_write_file(void) {
	wi_enumerator_t			*enumerator;
	wi_mutable_data_t		*data;
	wt_server_t				*server;
	wt_server_packed_t		server_packed;
	uint32_t				version = WT_SERVER_VERSION;
	
	data = wi_mutable_data();
	wi_mutable_data_append_bytes(data, WT_SERVER_MAGIC, 4);
	wi_mutable_data_append_bytes(data, &version, sizeof(version));
	
	enumerator = wi_dictionary_data_enumerator(wt_servers);
	
	while((server = wi_enumerator_next_data(enumerator))) {
		server_packed = wt_server_packed(server);
		wi_mutable_data_append_bytes(data, &server_packed, sizeof(server_packed));
	}
	
	/* the keys let anyone update the servers */
	if(wd_storage_write_bytes(wt_settings->servers, wi_data_bytes(data), wi_data_length(data), 0600))
		wt_servers_need_saving = false;
}



/* Must be called with the servers locked */
static void wt_servers_changed(void) {
	wi_lock_lock(wt_status_lock);
	wt_write_status(true);
	wi_lock_unlock(wt_status_lock);
	
	wt_servers_write_file();
}



static void wt_update_servers(wi_timer_t *timer) {
	wi_enumerator_t		*enumerator;
	wt_server_t			*server;
	wi_time_interval_t	age;
	wi_boolean_t		changed = false;

	wi_dictionary_wrlock(wt_servers);
	
	enumerator = wi_array_data_enumerator(wi_dictionary_all_values(wt_servers));
	
	while((server = wi_enumerator_next_data(enumerator))) {
		age = wt_server_age(server);
		
		/* its updates may have been among those that were not read */
		if(age <= WT_SERVERS_REGISTER_INTERVAL + wt_settings->minupdatetime &&
		   wi_monotonic_time_interval() - server->missed_time <= wt_settings->minupdatetime)
			continue;
		
		if(age > wt_settings->minupdatetime) {
			wi_log_warn(WI_STR("Deleting \"%@\" with URL %@: Last update %.0f seconds ago considered too slow"),
				server->name, server->url, age);

			wt_servers_remove_server(server);
			
			changed = true;
		}
	}
	
	if(changed)
		wt_servers_changed();

	wi_dictionary_unlock(wt_servers);
	
	wt_servers_save();
}



#pragma mark -

/* Must be called with the servers locked */
static void wt_servers_add_server(wt_server_t *server) {
	wi_mutable_dictionary_set_data_for_key(wt_servers, server, server->key);
	
	wi_lock_lock(wt_status_lock);
	wt_current_servers++;
	wt_current_users += server->users;
	wt_current_files += server->files;
	wt_current_size += server->size;
	wi_lock_unlock(wt_status_lock);
}



/* Must be called with the servers locked */
static void wt_servers_remove_server(wt_server_t *server) {
	wi_lock_lock(wt_status_lock);
	wt_current_servers--;
	wt_current_users -= server->users;
	wt_current_files -= server->files;
	wt_current_size -= server->size;
	wi_lock_unlock(wt_status_lock);
	
	wi_mutable_dictionary_remove_data_for_key(wt_servers, server->key);
}



/* Adds the server, or replaces the one that is registered with the same address and port. With several addresses, a
   server may come from another one than before, but still has the same URL. Without a URL of its own it has another one
   then. If a client can only have one server, the same port is enough to recognize it. */
wt_servers_result_t wt_servers_register_server(wt_server_t *server) {
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*old_servers;
	wt_server_t				*other_server;
	wi_uinteger_t			client_count = 0;
	wi_boolean_t			is_same_client, is_same_address, replaces_own = false;
	wt_servers_result_t		result = WT_SERVERS_REGISTERED;
	
	old_servers = wi_mutable_array();
	
	wi_dictionary_wrlock(wt_servers);
	
	enumerator = wi_dictionary_data_enumerator(wt_servers);
	
	while((other_server = wi_enumerator_next_data(enumerator))) {
		is_same_client	= wi_is_equal(other_server->client, server->client);
		is_same_address	= wt_settings->allowmultiple ? wi_is_equal(other_server->ip, server->ip) : is_same_client;
		
		if((is_same_address && other_server->port == server->port) ||
		   ((is_same_client || server->verified) && wi_is_equal(other_server->url, server->url))) {
			wi_mutable_array_add_data(old_servers, other_server);
			
			if(is_same_client)
				replaces_own = true;
		}
		
		if(is_same_client)
			client_count++;
	}
	
	/* one that replaces a server of another client is a new one for its own */
	if(!replaces_own && client_count > 0 && !wt_settings->allowmultiple)
		result = WT_SERVERS_ADDRESS_REGISTERED;
	else if((!replaces_own && client_count >= wt_settings->clientservers) ||
			(wi_array_count(old_servers) == 0 && wi_dictionary_count(wt_servers) >= wt_settings->totalservers))
		result = WT_SERVERS_FULL;
	
	if(result == WT_SERVERS_REGISTERED) {
		enumerator = wi_array_data_enumerator(old_servers);
		
		while((other_server = wi_enumerator_next_data(enumerator)))
			wt_servers_remove_server(other_server);
		
		wt_servers_add_server(server);
		wt_servers_changed();
	}
	
	wi_dictionary_unlock(wt_servers);
	
	return result;
}



/* The arguments are those of UPDATE: <key> <users> <guest> <download> <files> <size> */
void wt_servers_update_server(wi_string_t *client, wi_array_t *arguments, wi_string_t *digest) {
	wt_server_t			*server;
	wi_time_interval_t	interval;
	
	interval = wi_monotonic_time_interval();
	
	wi_dictionary_wrlock(wt_servers);
	
	server = wi_autorelease(wi_retain(wi_dictionary_data_for_key(wt_servers, WI_ARRAY(arguments, 0))));
	
	/* someone who repeats a recorded update must not get the server deleted for updating too quickly */
	if(!server || !wi_is_equal(server->client, client) || wi_set_contains_data(server->datagrams, digest))
		goto end;
	
	if(interval - server->update_time < wt_settings->maxupdatetime) {
		wi_log_warn(WI_STR("Deleting \"%@\" with URL %@: Last update %.0f seconds ago considered too quick"),
			server->name, server->url, interval - server->update_time);
		
		wt_servers_remove_server(server);
		wt_servers_changed();
		
		goto end;
	}
	
	/* a server registers again each hour and then gets a new key, so this is only reached by abuse */
	if(wi_set_count(server->datagrams) >= WT_SERVER_MAX_DATAGRAMS)
		goto end;
	
	wi_mutable_set_add_data(server->datagrams, digest);
	
	wt_servers_remove_server(server);
	server->users		= wi_string_uint32(WI_ARRAY(arguments, 1));
	server->guest		= wi_string_bool(WI_ARRAY(arguments, 2));
	server->download	= wi_string_bool(WI_ARRAY(arguments, 3));
	server->files		= wi_string_uint32(WI_ARRAY(arguments, 4));
	server->size		= wi_string_uint64(WI_ARRAY(arguments, 5));
	server->update_time	= interval;
	wt_servers_add_server(server);
	
	wt_servers_need_saving = true;

	wi_lock_lock(wt_status_lock);
	wt_write_status(false);
	wi_lock_unlock(wt_status_lock);

end:
	wi_dictionary_unlock(wt_servers);
}



/* Too many datagrams came from there to read all of them */
void wt_servers_miss_updates_from_client(wi_string_t *client) {
	wi_enumerator_t		*enumerator;
	wt_server_t			*server;
	
	wi_dictionary_wrlock(wt_servers);
	
	enumerator = wi_dictionary_data_enumerator(wt_servers);
	
	while((server = wi_enumerator_next_data(enumerator))) {
		if(wi_is_equal(server->client, client))
			server->missed_time = wi_monotonic_time_interval();
	}
	
	wi_dictionary_unlock(wt_servers);
}



wi_boolean_t wt_servers_client_is_registered(wi_string_t *client) {
	wi_enumerator_t		*enumerator;
	wt_server_t			*server;
	wi_boolean_t		result = false;
	
	wi_dictionary_rdlock(wt_servers);
	
	enumerator = wi_dictionary_data_enumerator(wt_servers);
	
	while((server = wi_enumerator_next_data(enumerator))) {
		if(wi_is_equal(server->client, client)) {
			result = true;

			break;
		}
	}
	
	wi_dictionary_unlock(wt_servers);
	
	return result;
}



#pragma mark -

void wt_servers_reply_server_list(void) {
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*replies;
	wi_string_t				*reply;
	wt_server_t				*server;
	
	replies = wi_mutable_array();
	
	wi_dictionary_rdlock(wt_servers);
	
	enumerator = wi_dictionary_data_enumerator(wt_servers);
	
	while((server = wi_enumerator_next_data(enumerator))) {
		wi_mutable_array_add_data(replies, wi_string_with_format(WI_STR("%@%c%@%c%@%c%u%c%u%c%u%c%u%c%u%c%llu%c%@"),
			server->category,		WT_FIELD_SEPARATOR,
			server->url,			WT_FIELD_SEPARATOR,
			server->name,			WT_FIELD_SEPARATOR,
			server->users,			WT_FIELD_SEPARATOR,
			server->bandwidth,		WT_FIELD_SEPARATOR,
			server->guest,			WT_FIELD_SEPARATOR,
			server->download,		WT_FIELD_SEPARATOR,
			server->files,			WT_FIELD_SEPARATOR,
			server->size,			WT_FIELD_SEPARATOR,
			server->description));
	}
	
	wi_dictionary_unlock(wt_servers);
	
	/* sent without the lock, because the client may read slowly */
	enumerator = wi_array_data_enumerator(replies);
	
	while((reply = wi_enumerator_next_data(enumerator)))
		wt_reply(720, WI_STR("%@"), reply);

	wt_reply(721, WI_STR("Done"));
}



wi_boolean_t wt_servers_category_is_valid(wi_string_t *category) {
	wi_file_t		*file;
	wi_string_t		*string;
	wi_boolean_t	result = false;

	if(wi_string_length(category) == 0)
		return true;

	file = wi_file_for_reading(wt_settings->categories);
	
	if(!file) {
		wi_log_error(WI_STR("Could not open %@: %m"), wt_settings->categories);
		
		return true;
	}
	
	while((string = wi_file_read_config_line(file))) {
		if(wi_is_equal(category, string)) {
			result = true;
			
			break;
		}
	}

	return result;
}



#pragma mark -

wt_server_t * wt_server_alloc(void) {
	return wi_runtime_create_instance(wt_server_runtime_id, sizeof(wt_server_t));
}



wt_server_t * wt_server_init(wt_server_t *server) {
	server->update_time	= -INFINITY;
	server->missed_time	= -INFINITY;
	server->datagrams	= wi_set_init(wi_mutable_set_alloc());
	
	return server;
}



static wt_server_t * wt_server_init_with_packed(wt_server_t *server, wt_server_packed_t *server_packed) {
	server = wt_server_init(server);
	
	server->key				= wt_server_copy_packed_string(server_packed->key, sizeof(server_packed->key));
	server->update_time		= wt_server_time_with_date(server_packed->update_time);
	server->register_time	= wt_server_time_with_date(server_packed->register_time);

	server->ip				= wt_server_copy_packed_string(server_packed->ip, sizeof(server_packed->ip));
	server->client			= wi_retain(wd_connections_client_for_ip(server->ip));
	server->port			= server_packed->port;

	server->category		= wt_server_copy_packed_string(server_packed->category, sizeof(server_packed->category));
	server->url				= wt_server_copy_packed_string(server_packed->url, sizeof(server_packed->url));
	server->name			= wt_server_copy_packed_string(server_packed->name, sizeof(server_packed->name));
	server->users			= server_packed->users;
	server->bandwidth		= server_packed->bandwidth;
	server->guest			= (server_packed->guest != 0);
	server->download		= (server_packed->download != 0);
	server->files			= server_packed->files;
	server->size			= server_packed->size;
	server->description		= wt_server_copy_packed_string(server_packed->description, sizeof(server_packed->description));
	
	return server;
}



/* The file may be damaged, so the end of the string can be missing */
static wi_string_t * wt_server_copy_packed_string(const char *bytes, size_t size) {
	return wi_string_init_with_bytes(wi_string_alloc(), bytes, strnlen(bytes, size - 1));
}



static void wt_server_dealloc(wi_runtime_instance_t *instance) {
	wt_server_t		*server = instance;
	
	wi_release(server->key);
	wi_release(server->ip);
	wi_release(server->client);
	wi_release(server->category);
	wi_release(server->url);
	wi_release(server->name);
	wi_release(server->description);
	wi_release(server->datagrams);
}



/* Seconds since the server was last heard of */
static wi_time_interval_t wt_server_age(wt_server_t *server) {
	return wi_monotonic_time_interval() - (isfinite(server->update_time) ? server->update_time : server->register_time);
}



/* For the file, as the other clock may start again with the computer. There, 0 stands for never. */
static wi_time_interval_t wt_server_date_with_time(wi_time_interval_t time) {
	return isfinite(time) ? wi_time_interval() - (wi_monotonic_time_interval() - time) : 0.0;
}



static wi_time_interval_t wt_server_time_with_date(wi_time_interval_t date) {
	return (date > 0.0) ? wi_monotonic_time_interval() - (wi_time_interval() - date) : -INFINITY;
}



#pragma mark -

/* Shortens a text to what the servers file can hold and removes control characters */
wi_string_t * wt_server_field(wi_string_t *string) {
	const char		*bytes = wi_string_cstring(string);
	wi_uinteger_t	length;
	
	if(wi_string_length(string) < WT_SERVER_FIELD_SIZE)
		return wd_storage_printable_string(string);
	
	/* don't leave a part of a UTF-8 character, which has up to 4 bytes */
	length = WT_SERVER_FIELD_SIZE - 1;
	
	while(length > WT_SERVER_FIELD_SIZE - 4 && (bytes[length] & 0xC0) == 0x80)
		length--;
	
	return wd_storage_printable_string(wi_string_with_bytes(bytes, length));
}



wi_boolean_t wt_server_url_is_valid(wi_string_t *string) {
	wi_url_t		*url;
	
	url = wi_autorelease(wi_url_init_with_string(wi_url_alloc(), string));
	
	return (wi_is_equal(string, wt_server_field(string)) &&
			wi_url_is_valid(url) &&
			wi_string_length(wi_url_host(url)) > 0 &&
			wi_url_port(url) <= UINT16_MAX &&
			wi_is_equal(wi_url_scheme(url), WI_STR("wired")));
}



#pragma mark -

static wt_server_packed_t wt_server_packed(wt_server_t *server) {
	wt_server_packed_t	server_packed;

	memset(&server_packed, 0, sizeof(server_packed));

	wi_strlcpy(server_packed.key, wi_string_cstring(server->key), sizeof(server_packed.key));
	server_packed.update_time	= wt_server_date_with_time(server->update_time);
	server_packed.register_time	= wt_server_date_with_time(server->register_time);

	wi_strlcpy(server_packed.ip, wi_string_cstring(server->ip), sizeof(server_packed.ip));
	server_packed.port			= server->port;

	wi_strlcpy(server_packed.category, wi_string_cstring(server->category), sizeof(server_packed.category));
	wi_strlcpy(server_packed.url, wi_string_cstring(server->url), sizeof(server_packed.url));
	wi_strlcpy(server_packed.name, wi_string_cstring(server->name), sizeof(server_packed.name));
	server_packed.users			= server->users;
	server_packed.bandwidth		= server->bandwidth;
	server_packed.guest			= server->guest;
	server_packed.download		= server->download;
	server_packed.files			= server->files;
	server_packed.size			= server->size;
	wi_strlcpy(server_packed.description, wi_string_cstring(server->description), sizeof(server_packed.description));

	return server_packed;
}
