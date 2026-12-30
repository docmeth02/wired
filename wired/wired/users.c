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

#include <sys/types.h>
#include <sys/socket.h>
#include <stdlib.h>
#include <string.h>
#include <netinet/in.h>
#include <wired/wired.h>

#include "chats.h"
#include "files.h"
#include "identities.h"
#include "messages.h"
#include "pictures.h"
#include "profiles.h"
#include "rights.h"
#include "server.h"
#include "settings.h"
#include "storage.h"
#include "style.h"
#include "transfers.h"
#include "users.h"

#define WD_USERS_THREAD_KEY				"wd_user_t"

#define WD_USERS_TIMER_INTERVAL			60.0

/* Bytes that may wait for a user who reads too slowly. Its own replies wait at the first limit, others who write to it
   are slowed down at the second one, and the user is disconnected at the last. */
#define WD_USER_OUTPUT_REPLY_LIMIT		1048576
#define WD_USER_OUTPUT_SLOW_LIMIT		2097152
#define WD_USER_OUTPUT_LIMIT			4194304
#define WD_USER_OUTPUT_SLOW_DELAY		1.0
#define WD_USER_OUTPUT_TIMEOUT			30.0
#define WD_USER_OUTPUT_FINISH_TIMEOUT	5.0

#define WD_USER_SET_VALUE(user, dst, src)				\
	WI_STMT_START										\
		wi_recursive_lock_lock((user)->user_lock);		\
		(dst) = (src);									\
		wi_recursive_lock_unlock((user)->user_lock);	\
	WI_STMT_END

#define WD_USER_SET_INSTANCE(user, dst, src)			\
	WI_STMT_START										\
		wi_recursive_lock_lock((user)->user_lock);		\
		wi_retain((src));								\
		wi_release((dst));								\
		(dst) = (src);									\
		wi_recursive_lock_unlock((user)->user_lock);	\
	WI_STMT_END

#define WD_USER_RETURN_VALUE(user, src)					\
	WI_STMT_START										\
		typeof(src)		_value;							\
														\
		wi_recursive_lock_lock((user)->user_lock);		\
		_value = (src);									\
		wi_recursive_lock_unlock((user)->user_lock);	\
														\
		return _value;									\
	WI_STMT_END

#define WD_USER_RETURN_INSTANCE(user, src)				\
	WI_STMT_START										\
		typeof(src)		_instance;						\
														\
		wi_recursive_lock_lock((user)->user_lock);		\
		_instance = wi_autorelease(wi_retain((src)));	\
		wi_recursive_lock_unlock((user)->user_lock);	\
														\
		return _instance;								\
	WI_STMT_END



struct _wd_user {
	wi_runtime_base_t					base;
	
	wi_recursive_lock_t					*user_lock;
	
	wi_socket_t							*socket;
	wi_string_t							*cipher_name;
	wi_uinteger_t						cipher_bits;
	
	wi_condition_lock_t					*output_lock;
	wi_mutable_array_t					*output;
	wi_uinteger_t						output_size;
	wi_boolean_t						output_closed;
	_Atomic wi_boolean_t				recipient_is_slow;
	
	wd_uid_t							uid;
	wd_user_state_t						state;
	wd_icon_t							icon;
	wi_boolean_t						idle;
	wi_boolean_t						admin;
	wi_boolean_t						member;
	
	/* only used by the thread of the user */
	wi_boolean_t						negotiated;
	
	wi_string_t							*extension;
	wd_features_t						features;
	
	wd_account_t						*account;
	wi_string_t							*identity;
	wd_rights_t							rights;
	
	/* tells the entries of this guest from those of others, and the first entry that exists for this user */
	wi_string_t							*session;
	uint64_t							first_entry;
	wi_boolean_t						lacks_latest_entries;
	
	/* what this user was told about the boards, by number */
	wi_mutable_dictionary_t				*board_access;

	wi_string_t							*nick;
	wi_string_t							*login;
	wi_string_t							*ip;
	wi_string_t							*host;
	wi_string_t							*version;
	wi_string_t							*human_readable_version;
	wi_string_t							*status;
	
	wi_string_t							*image;
	
	wi_time_interval_t					login_time;
	wi_time_interval_t					login_start;
	wi_time_interval_t					idle_start;
	
	wi_mutable_array_t					*transfers_queue;
	wi_uinteger_t						downloads;
	wi_uinteger_t						uploads;
};


enum _wd_user_output_state {
	WD_USER_OUTPUT_IDLE					= 0,
	WD_USER_OUTPUT_PENDING,
	WD_USER_OUTPUT_FINISHED
};


static void								wd_users_update_idle(wi_timer_t *);

static wi_boolean_t						wd_users_get_human_readable_version(wi_string_t *, wi_string_t **, wi_string_t **, wi_string_t **, wi_string_t **, wi_string_t **);
static wi_boolean_t						wd_users_scan_version(wi_string_t *, wi_uinteger_t *, wi_string_t *, wi_string_t **);

static wd_user_t *						wd_user_alloc(void);
static wd_user_t *						wd_user_init_with_socket(wd_user_t *, wi_socket_t *);
static void								wd_user_dealloc(wi_runtime_instance_t *);
static wi_string_t *					wd_user_description(wi_runtime_instance_t *);

static wd_uid_t							wd_user_next_uid(void);

static void								wd_user_output_thread(wi_runtime_instance_t *);
static wi_boolean_t						wd_user_write_messages(wd_user_t *, wi_array_t *);


static wi_timer_t						*wd_users_timer;

static wd_uid_t							wd_users_current_uid;
static wi_lock_t						*wd_users_uid_lock;

wi_dictionary_t							*wd_users;

static wi_runtime_id_t					wd_user_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				wd_user_runtime_class = {
	"wd_user_t",
	wd_user_dealloc,
	NULL,
	NULL,
	wd_user_description,
	NULL
};


void wd_users_init(void) {
	wd_user_runtime_id = wi_runtime_register_class(&wd_user_runtime_class);

	wd_users = wi_dictionary_init(wi_mutable_dictionary_alloc());
	
	wd_users_uid_lock = wi_lock_init(wi_lock_alloc());
		
	wd_users_timer = wi_timer_init_with_function(wi_timer_alloc(),
												 wd_users_update_idle,
												 WD_USERS_TIMER_INTERVAL,
												 true);
}



void wd_users_schedule(void) {
	wi_timer_schedule(wd_users_timer);
}



static void wd_users_update_idle(wi_timer_t *timer) {
	wi_enumerator_t		*enumerator;
	wd_user_t			*user;

	enumerator = wi_array_data_enumerator(wd_users_all_users());
	
	while((user = wi_enumerator_next_data(enumerator))) {
		if(wd_user_state(user) == WD_USER_LOGGED_IN && !wd_user_is_idle(user) &&
		   wd_user_idle_duration(user) > wd_settings->idletime) {
			wd_user_set_idle(user, true);
			wd_user_broadcast_status(user);
		}
	}
}



#pragma mark -

void wd_users_add_user(wd_user_t *user) {
	wi_dictionary_wrlock(wd_users);
	wi_mutable_dictionary_set_data_for_key(wd_users, user, wi_number_with_int32(wd_user_uid(user)));
	wi_dictionary_unlock(wd_users);
}



void wd_users_remove_user(wd_user_t *user) {
	wd_profiles_end_session(user);
	wd_chats_remove_user(user);
	wd_transfers_remove_user(user);
	wd_pictures_remove_user(user);
	
	wi_dictionary_wrlock(wd_users);
	wi_mutable_dictionary_remove_data_for_key(wd_users, wi_number_with_int32(wd_user_uid(user)));
	wi_dictionary_unlock(wd_users);
}



void wd_users_remove_all_users(void) {
	wi_enumerator_t		*enumerator;
	wd_user_t			*user;
	
	enumerator = wi_array_data_enumerator(wd_users_all_users());
	
	while((user = wi_enumerator_next_data(enumerator)))
		wd_users_remove_user(user);
}



/* A copy, so that the caller can take its time with each user */
wi_array_t * wd_users_all_users(void) {
	wi_array_t		*users;
	
	wi_dictionary_rdlock(wd_users);
	users = wi_dictionary_all_values(wd_users);
	wi_dictionary_unlock(wd_users);
	
	return users;
}



/* Whether somebody is logged in as a member with it. Without a copy, as this is asked for many accounts. */
wi_boolean_t wd_users_member_is_logged_in(wi_string_t *login) {
	wi_enumerator_t		*enumerator;
	wd_user_t			*user;
	wi_boolean_t		result = false;
	
	wi_dictionary_rdlock(wd_users);
	
	enumerator = wi_dictionary_data_enumerator(wd_users);
	
	while(!result && (user = wi_enumerator_next_data(enumerator)))
		result = (wd_user_state(user) == WD_USER_LOGGED_IN && wd_user_is_member(user) && wi_is_equal(wd_user_login(user), login));
	
	wi_dictionary_unlock(wd_users);
	
	return result;
}



/* Users who have not logged in don't exist for others */
wd_user_t * wd_users_user_with_uid(wd_uid_t uid) {
	wd_user_t     *user;

	wi_dictionary_rdlock(wd_users);
	user = wi_autorelease(wi_retain(wi_dictionary_data_for_key(wd_users, wi_number_with_int32(uid))));
	wi_dictionary_unlock(wd_users);
	
	return (user && wd_user_state(user) == WD_USER_LOGGED_IN) ? user : NULL;
}



void wd_users_set_user_for_thread(wd_user_t *user) {
	wi_mutable_dictionary_set_data_for_key(wi_thread_dictionary(), user, WI_STR(WD_USERS_THREAD_KEY));
}



/* Must be called at the end of the thread: Closing the socket of the last reference needs the error object of
   libwired, which the thread frees along with everything that is still set */
void wd_users_unset_user_for_thread(void) {
	wi_mutable_dictionary_remove_data_for_key(wi_thread_dictionary(), WI_STR(WD_USERS_THREAD_KEY));
}



wd_user_t * wd_users_user_for_thread(void) {
	return wi_dictionary_data_for_key(wi_thread_dictionary(), WI_STR(WD_USERS_THREAD_KEY));
}



/* Splits "<application>/<version> (<system>; <version>; <processor>)" */
static wi_boolean_t wd_users_get_human_readable_version(wi_string_t *version, wi_string_t **application_name, wi_string_t **application_version, wi_string_t **os_name, wi_string_t **os_version, wi_string_t **arch) {
	wi_uinteger_t	location = 0;
	
	return (wd_users_scan_version(version, &location, WI_STR("/"), application_name) &&
			wd_users_scan_version(version, &location, WI_STR(" ("), application_version) &&
			wd_users_scan_version(version, &location, WI_STR("; "), os_name) &&
			wd_users_scan_version(version, &location, WI_STR("; "), os_version) &&
			wd_users_scan_version(version, &location, WI_STR(")"), arch));
}



/* Returns the part up to the separator and moves the location behind it */
static wi_boolean_t wd_users_scan_version(wi_string_t *version, wi_uinteger_t *location, wi_string_t *separator, wi_string_t **part) {
	wi_range_t		range;
	wi_uinteger_t	index;
	
	range = wi_make_range(*location, wi_string_length(version) - *location);
	index = wi_string_index_of_string_in_range(version, separator, 0, range);
	
	if(index == WI_NOT_FOUND)
		return false;
	
	*part = wi_string_substring_with_range(version, wi_make_range(*location, index - *location));
	*location = index + wi_string_length(separator);
	
	return true;
}



#pragma mark -

wd_user_t * wd_user_with_socket(wi_socket_t *socket) {
	return wi_autorelease(wd_user_init_with_socket(wd_user_alloc(), socket));
}



#pragma mark -

static wd_user_t * wd_user_alloc(void) {
	return wi_runtime_create_instance(wd_user_runtime_id, sizeof(wd_user_t));
}



static wd_user_t * wd_user_init_with_socket(wd_user_t *user, wi_socket_t *socket) {
	wi_address_t	*address;

	user->uid				= wd_user_next_uid();
	user->socket			= wi_retain(socket);
	user->state				= WD_USER_CONNECTED;
	
	address					= wi_socket_address(socket);
	user->ip				= wi_retain(wi_address_string(address));
	user->host				= wi_retain(wi_address_hostname(address));
	
	/* finding the hostname may have taken a while */
	user->login_time		= wi_time_interval();
	user->login_start		= wi_monotonic_time_interval();
	user->idle_start		= user->login_start;
	
	user->user_lock			= wi_recursive_lock_init(wi_recursive_lock_alloc());
	user->session			= wi_retain(wd_identity_random());
	user->board_access		= wi_dictionary_init(wi_mutable_dictionary_alloc());
	
	user->cipher_name		= wi_retain(wi_socket_cipher_name(socket));
	user->cipher_bits		= wi_socket_cipher_bits(socket);
	
	user->output_lock		= wi_condition_lock_init_with_condition(wi_condition_lock_alloc(), WD_USER_OUTPUT_IDLE);
	user->output			= wi_array_init(wi_mutable_array_alloc());
	
	user->transfers_queue	= wi_array_init(wi_mutable_array_alloc());

	return user;
}



static void wd_user_dealloc(wi_runtime_instance_t *instance) {
	wd_user_t		*user = instance;
	
	wi_release(user->user_lock);
	wi_release(user->output_lock);
	wi_release(user->output);

	wi_release(user->socket);
	wi_release(user->cipher_name);
	
	wi_release(user->extension);
	wi_release(user->account);
	wi_release(user->identity);
	wi_release(user->session);
	wi_release(user->board_access);
	
	wi_release(user->nick);
	wi_release(user->login);
	wi_release(user->ip);
	wi_release(user->host);
	wi_release(user->version);
	wi_release(user->human_readable_version);
	wi_release(user->status);
	wi_release(user->image);

	wi_release(user->transfers_queue);
}



static wi_string_t * wd_user_description(wi_runtime_instance_t *instance) {
	wd_user_t		*user = instance;
	
	return wi_string_with_format(WI_STR("<%@ %p>{nick = %@, login = %@, ip = %@}"),
		wi_runtime_class_name(user),
		user,
		user->nick,
		user->login,
		user->ip);
}



#pragma mark -

static wd_uid_t wd_user_next_uid(void) {
	wd_uid_t	uid;
	
	wi_lock_lock(wd_users_uid_lock);
	
	uid = ++wd_users_current_uid;

	wi_lock_unlock(wd_users_uid_lock);

	return uid;
}



#pragma mark -

void wd_user_broadcast_status(wd_user_t *user) {
	wd_server_lock_publishing();
	wd_user_publish_status(user);
	wd_server_unlock_publishing();
}



/* Must be called with the publishing lock held */
void wd_user_publish_status(wd_user_t *user) {
	wd_message_t	*message;
	
	message = wd_message_with_number(304);
	wd_message_add_field(message, WI_STR("%u"), wd_user_uid(user));
	wd_message_add_field(message, WI_STR("%u"), wd_user_is_idle(user));
	wd_message_add_field(message, WI_STR("%u"), wd_user_is_admin(user));
	wd_message_add_field(message, WI_STR("%u"), wd_user_icon(user));
	wd_message_add_field(message, WI_STR("%#@"), wd_user_nick(user));
	wd_message_add_field(message, WI_STR("%#@"), wd_user_status(user));
	
	wd_publish_message(wd_public_chat, message);
}



#pragma mark -

wi_boolean_t wd_user_start_output(wd_user_t *user) {
	return wi_thread_create_thread(wd_user_output_thread, user);
}



void wd_user_finish_output(wd_user_t *user) {
	wi_condition_lock_lock(user->output_lock);
	
	if(!user->output_closed) {
		user->output_closed = true;
		wi_condition_lock_unlock_with_condition(user->output_lock, WD_USER_OUTPUT_PENDING);
	} else {
		wi_condition_lock_unlock(user->output_lock);
	}
	
	if(!wi_condition_lock_lock_when_condition(user->output_lock, WD_USER_OUTPUT_FINISHED, WD_USER_OUTPUT_FINISH_TIMEOUT)) {
		shutdown(wi_socket_descriptor(user->socket), SHUT_RDWR);
		wi_condition_lock_lock_when_condition(user->output_lock, WD_USER_OUTPUT_FINISHED, 0.0);
	}
	
	wi_condition_lock_unlock(user->output_lock);
}



/* A user who does not read must not stop others: either the caller waits for its own user, or the user is disconnected */
void wd_user_write(wd_user_t *user, wi_string_t *string, wi_boolean_t wait) {
	wd_user_t		*sender;
	wi_boolean_t	slow;
	
	if(wait)
		wd_user_wait_for_output(user);
	
	wi_condition_lock_lock(user->output_lock);
	
	slow = (!wait && !user->output_closed && user->output_size > WD_USER_OUTPUT_SLOW_LIMIT);
	
	if(user->output_closed) {
		wi_condition_lock_unlock(user->output_lock);
	} else {
		if(user->output_size > WD_USER_OUTPUT_LIMIT) {
			wi_log_warn(WI_STR("Disconnecting %@: Too many messages waiting to be read"), wd_user_ip(user));
			
			/* the threads of the user notice this and end the session */
			shutdown(wi_socket_descriptor(user->socket), SHUT_RDWR);
			
			user->output_closed = true;
		} else {
			wi_mutable_array_add_data(user->output, string);
			user->output_size += wi_string_length(string);
		}
		
		wi_condition_lock_unlock_with_condition(user->output_lock, WD_USER_OUTPUT_PENDING);
	}
	
	if(slow) {
		sender = wd_users_user_for_thread();
		
		if(sender && sender != user)
			sender->recipient_is_slow = true;
	}
}



/* Until enough was read to go on with an answer. Must be called without locks by the thread of the user. */
void wd_user_wait_for_output(wd_user_t *user) {
	wi_condition_lock_lock(user->output_lock);
	
	while(!user->output_closed && user->output_size > WD_USER_OUTPUT_REPLY_LIMIT) {
		wi_condition_lock_unlock(user->output_lock);
		wi_thread_sleep(0.01);
		wi_condition_lock_lock(user->output_lock);
	}
	
	wi_condition_lock_unlock(user->output_lock);
}



/* Whoever floods others has to wait, and not until they have read everything, as they may never do that. Must be
   called without locks. */
void wd_user_wait_for_recipients(wd_user_t *user) {
	if(user->recipient_is_slow) {
		wi_thread_sleep(WD_USER_OUTPUT_SLOW_DELAY);
		
		user->recipient_is_slow = false;
	}
}



/* There is no point in long work for a user who is gone */
wi_boolean_t wd_user_output_is_closed(wd_user_t *user) {
	wi_boolean_t	closed;
	
	wi_condition_lock_lock(user->output_lock);
	closed = user->output_closed;
	wi_condition_lock_unlock(user->output_lock);
	
	return closed;
}



static void wd_user_output_thread(wi_runtime_instance_t *argument) {
	wi_pool_t		*pool;
	wd_user_t		*user = argument;
	wi_array_t		*messages;
	wi_boolean_t	running = true;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	while(running) {
		wi_condition_lock_lock_when_condition(user->output_lock, WD_USER_OUTPUT_PENDING, 0.0);
		messages		= user->output;
		user->output	= wi_array_init(wi_mutable_array_alloc());
		running			= !user->output_closed;
		wi_condition_lock_unlock_with_condition(user->output_lock, WD_USER_OUTPUT_IDLE);
		
		if(!wd_user_write_messages(user, messages))
			running = false;
		
		wi_release(messages);
		wi_pool_drain(pool);
	}
	
	wi_condition_lock_lock(user->output_lock);
	user->output_closed = true;
	wi_mutable_array_remove_all_data(user->output);
	wi_condition_lock_unlock_with_condition(user->output_lock, WD_USER_OUTPUT_FINISHED);
	
	wi_release(pool);
}



static wi_boolean_t wd_user_write_messages(wd_user_t *user, wi_array_t *messages) {
	wi_string_t		*message;
	wi_uinteger_t	i, count;
	
	count = wi_array_count(messages);
	
	for(i = 0; i < count; i++) {
		message = WI_ARRAY(messages, i);
		
		if(wi_socket_write_buffer(user->socket, WD_USER_OUTPUT_TIMEOUT, wi_string_cstring(message), wi_string_length(message)) <= 0)
			return false;
		
		wi_condition_lock_lock(user->output_lock);
		user->output_size -= wi_string_length(message);
		wi_condition_lock_unlock(user->output_lock);
	}
	
	return true;
}



#pragma mark -

void wd_user_set_state(wd_user_t *user, wd_user_state_t state) {
	WD_USER_SET_VALUE(user, user->state, state);
}



wd_user_state_t wd_user_state(wd_user_t *user) {
	WD_USER_RETURN_VALUE(user, user->state);
}



void wd_user_set_icon(wd_user_t *user, wd_icon_t icon) {
	WD_USER_SET_VALUE(user, user->icon, icon);
}



wd_icon_t wd_user_icon(wd_user_t *user) {
	WD_USER_RETURN_VALUE(user, user->icon);
}



/* Returns false if there was one before */
wi_boolean_t wd_user_begin_negotiation(wd_user_t *user) {
	if(user->negotiated)
		return false;
	
	user->negotiated = true;
	
	return true;
}



/* From now on, the session is an extended one */
void wd_user_set_extension(wd_user_t *user, wi_string_t *extension, wd_features_t features) {
	wi_recursive_lock_lock(user->user_lock);
	wi_retain(extension);
	wi_release(user->extension);
	user->extension	= extension;
	user->features	= features;
	wi_recursive_lock_unlock(user->user_lock);
}



wi_string_t * wd_user_extension(wd_user_t *user) {
	WD_USER_RETURN_INSTANCE(user, user->extension);
}



wd_features_t wd_user_features(wd_user_t *user) {
	wd_features_t	features;
	
	wi_recursive_lock_lock(user->user_lock);
	
	features = user->features;
	
	if(wd_settings->showaddresses || (user->account && user->account->get_user_info))
		features |= WD_FEATURE_ADDRESSES;
	
	if(user->account && (!user->account->files || wi_is_equal(wd_files_canonical_path(user->account->files), WI_STR("/"))))
		features |= WD_FEATURE_ALL_FILES;
	
	wi_recursive_lock_unlock(user->user_lock);
	
	return features;
}



void wd_user_set_idle(wd_user_t *user, wi_boolean_t idle) {
	WD_USER_SET_VALUE(user, user->idle, idle);
}



wi_boolean_t wd_user_is_idle(wd_user_t *user) {
	WD_USER_RETURN_VALUE(user, user->idle);
}



/* The login was successful. Whose account it is, and whether that is one person, stays the same until the end of the
   session, also if the account changes. */
void wd_user_begin_session(wd_user_t *user, wd_account_t *account, wi_boolean_t member) {
	wi_recursive_lock_lock(user->user_lock);
	user->member	= member;
	user->state		= WD_USER_LOGGED_IN;
	wd_user_set_account(user, account);
	wi_recursive_lock_unlock(user->user_lock);
}



/* The privileges and rights are those of the group, if there is one */
void wd_user_set_account(wd_user_t *user, wd_account_t *account) {
	wi_recursive_lock_lock(user->user_lock);
	wi_retain(account);
	wi_release(user->account);
	user->account	= account;
	user->admin		= (account->kick_users || account->ban_users);
	user->rights	= wd_rights_for_account(account, user->member);
	
	/* a file that could not be written has none; then it comes later */
	if(!user->identity)
		user->identity = wi_retain(account->identity);
	
	wi_recursive_lock_unlock(user->user_lock);
}



/* NULL before the login */
wd_account_t * wd_user_account(wd_user_t *user) {
	WD_USER_RETURN_INSTANCE(user, user->account);
}



wi_string_t * wd_user_identity(wd_user_t *user) {
	WD_USER_RETURN_INSTANCE(user, user->identity);
}



/* Random, and never the same again */
wi_string_t * wd_user_session(wd_user_t *user) {
	return user->session;
}



/* See history.c */
void wd_user_set_first_entry(wd_user_t *user, uint64_t first_entry) {
	WD_USER_SET_VALUE(user, user->first_entry, first_entry);
}



uint64_t wd_user_first_entry(wd_user_t *user) {
	WD_USER_RETURN_VALUE(user, user->first_entry);
}



/* Whether the user may read some that were there before, which could not be found out yet */
void wd_user_set_lacks_latest_entries(wd_user_t *user, wi_boolean_t lacks_latest_entries) {
	WD_USER_SET_VALUE(user, user->lacks_latest_entries, lacks_latest_entries);
}



wi_boolean_t wd_user_lacks_latest_entries(wd_user_t *user) {
	WD_USER_RETURN_VALUE(user, user->lacks_latest_entries);
}



/* See boards.c, whose lock this needs. 0 if the user can't read the board, or was not told. */
void wd_user_set_board_access(wd_user_t *user, uint64_t board, uint32_t access) {
	if(access)
		wi_mutable_dictionary_set_data_for_key(user->board_access, wi_number_with_int64(access), wi_number_with_int64(board));
	else
		wi_mutable_dictionary_remove_data_for_key(user->board_access, wi_number_with_int64(board));
}



uint32_t wd_user_board_access(wd_user_t *user, uint64_t board) {
	wi_number_t		*access;
	
	access = wi_dictionary_data_for_key(user->board_access, wi_number_with_int64(board));
	
	return access ? wi_number_int64(access) : 0;
}



/* Whether the user of the account is one person, as others see it */
wi_boolean_t wd_user_is_member(wd_user_t *user) {
	WD_USER_RETURN_VALUE(user, user->member);
}



wi_boolean_t wd_user_is_admin(wd_user_t *user) {
	WD_USER_RETURN_VALUE(user, user->admin);
}



/* See rights.h */
wd_rights_t wd_user_rights(wd_user_t *user) {
	WD_USER_RETURN_VALUE(user, user->rights);
}



/* What is counted for the user: the identity of a member, or the address of a guest and before the login */
wi_string_t * wd_user_sender(wd_user_t *user) {
	wi_string_t		*identity = NULL;
	
	if(wd_user_is_member(user))
		identity = wd_user_identity(user);
	
	return identity ? identity : wd_connections_client_for_ip(wd_user_ip(user));
}



/* Returns 0, or the number of the error if the user may not send the text with this formatting, which can be NULL. Must be
   called with the publishing lock held. */
uint32_t wd_user_check_style(wd_user_t *user, wi_string_t *style, wi_string_t *text) {
	if(!style)
		return 0;
	
	if(!(wd_user_rights(user) & WD_RIGHT_STYLE_TEXT))
		return 516;
	
	return wd_style_is_valid(style, text) ? 0 : 542;
}



void wd_user_set_nick(wd_user_t *user, wi_string_t *nick) {
	nick = wd_storage_printable_string(nick);
	
	WD_USER_SET_INSTANCE(user, user->nick, nick);
}



wi_string_t * wd_user_nick(wd_user_t *user) {
	WD_USER_RETURN_INSTANCE(user, user->nick);
}



void wd_user_set_login(wd_user_t *user, wi_string_t *login) {
	login = wd_storage_printable_string(login);
	
	WD_USER_SET_INSTANCE(user, user->login, login);
}



wi_string_t * wd_user_login(wd_user_t *user) {
	WD_USER_RETURN_INSTANCE(user, user->login);
}



void wd_user_set_version(wd_user_t *user, wi_string_t *version) {
	wi_string_t		*human_readable_version, *application_name, *application_version, *os_name, *os_version, *arch;
	
	version = wd_storage_printable_string(version);
	
	WD_USER_SET_INSTANCE(user, user->version, version);
	
	if(wd_users_get_human_readable_version(version, &application_name, &application_version, &os_name, &os_version, &arch)) {
		human_readable_version = wi_string_with_format(WI_STR("%@ %@ on %@ %@ (%@)"), application_name, application_version, os_name, os_version, arch);
		
		WD_USER_SET_INSTANCE(user, user->human_readable_version, human_readable_version);
	}
}



wi_string_t * wd_user_version(wd_user_t *user) {
	WD_USER_RETURN_INSTANCE(user, user->version);
}



wi_string_t * wd_user_human_readable_version(wd_user_t *user) {
	WD_USER_RETURN_INSTANCE(user, user->human_readable_version);
}



void wd_user_set_status(wd_user_t *user, wi_string_t *status) {
	WD_USER_SET_INSTANCE(user, user->status, status);
}



wi_string_t * wd_user_status(wd_user_t *user) {
	WD_USER_RETURN_INSTANCE(user, user->status);
}



void wd_user_set_image(wd_user_t *user, wi_string_t *image) {
	WD_USER_SET_INSTANCE(user, user->image, image);
}


wi_string_t * wd_user_image(wd_user_t *user) {
	WD_USER_RETURN_INSTANCE(user, user->image);
}



void wd_user_restart_idle_time(wd_user_t *user) {
	WD_USER_SET_VALUE(user, user->idle_start, wi_monotonic_time_interval());
}



/* How long the user has done nothing, whatever happens to the clock */
wi_time_interval_t wd_user_idle_duration(wd_user_t *user) {
	WD_USER_RETURN_VALUE(user, wi_monotonic_time_interval() - user->idle_start);
}



/* Since when, by the clock as it is set now */
wi_time_interval_t wd_user_idle_time(wd_user_t *user) {
	return wi_time_interval() - wd_user_idle_duration(user);
}



void wd_user_clear_downloads(wd_user_t *user) {
	WD_USER_SET_VALUE(user, user->downloads, 0);
}



void wd_user_increase_downloads(wd_user_t *user) {
	WD_USER_SET_VALUE(user, user->downloads, user->downloads + 1);
}



void wd_user_decrease_downloads(wd_user_t *user) {
	WD_USER_SET_VALUE(user, user->downloads, user->downloads - 1);
}



wi_uinteger_t wd_user_downloads(wd_user_t *user) {
	WD_USER_RETURN_VALUE(user, user->downloads);
}



void wd_user_clear_uploads(wd_user_t *user) {
	WD_USER_SET_VALUE(user, user->uploads, 0);
}



void wd_user_increase_uploads(wd_user_t *user) {
	WD_USER_SET_VALUE(user, user->uploads, user->uploads + 1);
}



void wd_user_decrease_uploads(wd_user_t *user) {
	WD_USER_SET_VALUE(user, user->uploads, user->uploads - 1);
}



wi_uinteger_t wd_user_uploads(wd_user_t *user) {
	WD_USER_RETURN_VALUE(user, user->uploads);
}



#pragma mark -

wi_socket_t * wd_user_socket(wd_user_t *user) {
	return user->socket;
}



wi_string_t * wd_user_cipher_name(wd_user_t *user) {
	return user->cipher_name;
}



wi_uinteger_t wd_user_cipher_bits(wd_user_t *user) {
	return user->cipher_bits;
}



wd_uid_t wd_user_uid(wd_user_t *user) {
	return user->uid;
}



wi_string_t * wd_user_identifier(wd_user_t *user) {
	wi_string_t		*identifier;
	
	wi_recursive_lock_lock(user->user_lock);
	identifier = wi_string_with_format(WI_STR("%@/%@/%@"), user->nick, user->login, user->ip);
	wi_recursive_lock_unlock(user->user_lock);
	
	return identifier;
}



/* Somebody who has registered has as much time for the login as others. Only the thread of the user reads it before that. */
void wd_user_restart_login_time(wd_user_t *user) {
	user->login_time	= wi_time_interval();
	user->login_start	= wi_monotonic_time_interval();
}



/* How long the user has been here, whatever happens to the clock */
wi_time_interval_t wd_user_login_duration(wd_user_t *user) {
	return wi_monotonic_time_interval() - user->login_start;
}



wi_time_interval_t wd_user_login_time(wd_user_t *user) {
	return user->login_time;
}



wi_string_t * wd_user_ip(wd_user_t *user) {
	return user->ip;
}



wi_string_t * wd_user_host(wd_user_t *user) {
	return user->host;
}



wi_mutable_array_t * wd_user_transfers_queue(wd_user_t *user) {
	return user->transfers_queue;
}
