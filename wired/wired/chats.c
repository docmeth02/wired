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

#include <stdlib.h>
#include <openssl/rand.h>
#include <wired/wired.h>

#include "chats.h"
#include "messages.h"
#include "server.h"
#include "text.h"

#define WD_PUBLIC_CID				1

/* that a user can be in at the same time */
#define WD_CHATS_MAX_PRIVATE_CHATS		16


struct _wd_chat {
	wi_runtime_base_t				base;
	
	wd_cid_t						cid;
	wd_topic_t						*topic;
	wi_mutable_array_t				*users;
	
	wi_recursive_lock_t				*lock;
};


struct _wd_topic {
	wi_runtime_base_t				base;
	
	wi_string_t						*topic;
	
	/* its formatting, or NULL */
	wi_string_t						*style;

	wi_date_t						*date;

	wi_string_t						*nick;
	wi_string_t						*login;
	wi_string_t						*ip;
	wi_boolean_t					member;
	
	/* of its entry; 0 if it was not stored, as in private chats */
	uint64_t						number;
	wi_string_t						*identity;
};


static wd_chat_t *					wd_chat_alloc(void);
static wd_chat_t *					wd_chat_init(wd_chat_t *);
static wd_chat_t *					wd_chat_init_public_chat(wd_chat_t *);
static wd_chat_t *					wd_chat_init_private_chat(wd_chat_t *);
static void							wd_chat_dealloc(wi_runtime_instance_t *);
static wi_string_t *				wd_chat_description(wi_runtime_instance_t *);

static wd_topic_t *					wd_topic_alloc(void);
static void							wd_topic_dealloc(wi_runtime_instance_t *);

static wd_cid_t						wd_chat_random_cid(void);

static wd_message_t *				wd_chat_user_message(wd_chat_t *, uint32_t, wd_user_t *);
static wd_message_t *				wd_chat_topic_message(wd_chat_t *, wd_topic_t *);


wd_chat_t							*wd_public_chat;

static wi_mutable_dictionary_t		*wd_chats;

static wi_runtime_id_t				wd_chat_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wd_chat_runtime_class = {
	"wd_chat_t",
	wd_chat_dealloc,
	NULL,
	NULL,
	wd_chat_description,
	NULL
};

static wi_runtime_id_t				wd_topic_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wd_topic_runtime_class = {
	"wd_topic_t",
	wd_topic_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_chats_init(void) {
	wd_chat_runtime_id = wi_runtime_register_class(&wd_chat_runtime_class);
	wd_topic_runtime_id = wi_runtime_register_class(&wd_topic_runtime_class);

	wd_chats = wi_dictionary_init(wi_mutable_dictionary_alloc());

	wd_public_chat = wd_chat_init_public_chat(wd_chat_alloc());
	wd_chats_add_chat(wd_public_chat);
}



#pragma mark -

void wd_chats_add_chat(wd_chat_t *chat) {
	wi_dictionary_wrlock(wd_chats);
	wi_mutable_dictionary_set_data_for_key(wd_chats, chat, wi_number_with_int32(chat->cid));
	wi_dictionary_unlock(wd_chats);
}



wd_chat_t * wd_chats_chat_with_cid(wd_cid_t cid) {
	wd_chat_t		*chat;
	
	wi_dictionary_rdlock(wd_chats);
	chat = wi_autorelease(wi_retain(wi_dictionary_data_for_key(wd_chats, wi_number_with_int32(cid))));
	wi_dictionary_unlock(wd_chats);
	
	return chat;
}



void wd_chats_remove_user(wd_user_t *user) {
	wi_enumerator_t	*enumerator;
	wd_chat_t		*chat;
	void			*key;
	wi_boolean_t	empty;

	wi_dictionary_wrlock(wd_chats);
	
	enumerator = wi_array_data_enumerator(wi_dictionary_all_keys(wd_chats));
	
	while((key = wi_enumerator_next_data(enumerator))) {
		chat = wi_dictionary_data_for_key(wd_chats, key);
		
		wi_array_wrlock(chat->users);
		wi_mutable_array_remove_data(chat->users, user);
		empty = (wi_array_count(chat->users) == 0);
		wi_array_unlock(chat->users);

		if(chat != wd_public_chat && empty)
			wi_mutable_dictionary_remove_data_for_key(wd_chats, key);
	}
	
	wi_dictionary_unlock(wd_chats);
}



wi_boolean_t wd_chats_user_may_enter_private_chat(wd_user_t *user) {
	wi_enumerator_t	*enumerator;
	wd_chat_t		*chat;
	wi_uinteger_t	count = 0;
	
	wi_dictionary_rdlock(wd_chats);
	
	enumerator = wi_dictionary_data_enumerator(wd_chats);
	
	while((chat = wi_enumerator_next_data(enumerator))) {
		if(chat != wd_public_chat && wd_chat_contains_user(chat, user))
			count++;
	}
	
	wi_dictionary_unlock(wd_chats);
	
	return (count < WD_CHATS_MAX_PRIVATE_CHATS);
}



#pragma mark -

wd_chat_t * wd_chat_private_chat(void) {
	return wi_autorelease(wd_chat_init_private_chat(wd_chat_alloc()));
}



#pragma mark -

static wd_chat_t * wd_chat_alloc(void) {
	return wi_runtime_create_instance(wd_chat_runtime_id, sizeof(wd_chat_t));
}



static wd_chat_t * wd_chat_init(wd_chat_t *chat) {
	chat->users		= wi_array_init(wi_mutable_array_alloc());
	chat->lock		= wi_recursive_lock_init(wi_recursive_lock_alloc());
	
	return chat;
}



static wd_chat_t * wd_chat_init_public_chat(wd_chat_t *chat) {
	chat = wd_chat_init(chat);
	
	chat->cid = WD_PUBLIC_CID;
	
	return chat;
}



static wd_chat_t * wd_chat_init_private_chat(wd_chat_t *chat) {
	chat = wd_chat_init(chat);
	
	chat->cid = wd_chat_random_cid();
	
	return chat;
}



static void wd_chat_dealloc(wi_runtime_instance_t *instance) {
	wd_chat_t		*chat = instance;

	wi_release(chat->users);
	wi_release(chat->topic);
	wi_release(chat->lock);
}



static wi_string_t * wd_chat_description(wi_runtime_instance_t *instance) {
	wd_chat_t		*chat = instance;

	return wi_string_with_format(WI_STR("<%@ %p>{cid = %u, users = %@}"),
		wi_runtime_class_name(chat),
		chat,
		chat->cid,
		chat->users);
}



#pragma mark -

static wd_cid_t wd_chat_random_cid(void) {
	wd_cid_t	cid;

	/* knowing the id is enough to join a chat, so it must be hard to guess */
	do {
		if(RAND_bytes((unsigned char *) &cid, sizeof(cid)) != 1)
			wi_log_fatal(WI_STR("Could not create random bytes"));
		
		/* older clients read the id as a signed number */
		cid &= INT32_MAX;
	} while(cid <= WD_PUBLIC_CID || wd_chats_chat_with_cid(cid));
	
	return cid;
}



#pragma mark -

wi_boolean_t wd_chat_contains_user(wd_chat_t *chat, wd_user_t *user) {
	wi_boolean_t	contains;

	wi_array_rdlock(chat->users);
	contains = wi_array_contains_data(chat->users, user);
	wi_array_unlock(chat->users);

	return contains;
}



/* In one step: otherwise two users could both be announced before either is added, and miss each other, or a new one could
   get an old topic after the latest one */
void wd_chat_add_user_and_broadcast(wd_chat_t *chat, wd_user_t *user) {
	wd_topic_t		*topic;
	
	wd_server_lock_publishing();
	
	wd_publish_message(chat, wd_chat_user_message(chat, 302, user));
	
	wi_array_wrlock(chat->users);
	wi_mutable_array_add_data(chat->users, user);
	wi_array_unlock(chat->users);
	
	topic = wd_chat_topic(chat);
	
	if(topic)
		wd_sreply_message(user, wd_chat_topic_message(chat, topic));
	
	wd_server_unlock_publishing();
}



void wd_chat_remove_user(wd_chat_t *chat, wd_user_t *user) {
	wi_boolean_t	empty;
	
	wi_array_wrlock(chat->users);
	wi_mutable_array_remove_data(chat->users, user);
	empty = (wi_array_count(chat->users) == 0);
	wi_array_unlock(chat->users);

	if(chat != wd_public_chat && empty) {
		wi_dictionary_wrlock(wd_chats);
		wi_mutable_dictionary_remove_data_for_key(wd_chats, wi_number_with_int32(chat->cid));
		wi_dictionary_unlock(wd_chats);
	}
}



#pragma mark -

void wd_chat_reply_user_list(wd_chat_t *chat) {
	wi_enumerator_t	*enumerator;
	wi_array_t		*users;
	wd_user_t		*user;
	
	/* A user who is just joining was announced already and must not be missing */
	wd_server_lock_publishing();
	wi_array_rdlock(chat->users);
	users = wi_autorelease(wi_copy(chat->users));
	wi_array_unlock(chat->users);
	wd_server_unlock_publishing();
	
	enumerator = wi_array_data_enumerator(users);
	
	while((user = wi_enumerator_next_data(enumerator))) {
		if(wd_user_state(user) == WD_USER_LOGGED_IN)
			wd_reply_message(wd_chat_user_message(chat, 310, user));
	}
	
	wd_reply(311, WI_STR("%u"), chat->cid);
}



static wd_message_t * wd_chat_user_message(wd_chat_t *chat, uint32_t number, wd_user_t *user) {
	wd_message_t	*message;
	
	message = wd_message_with_number(number);
	wd_message_add_field(message, WI_STR("%u"), chat->cid);
	wd_message_add_field(message, WI_STR("%u"), wd_user_uid(user));
	wd_message_add_field(message, WI_STR("%u"), wd_user_is_idle(user));
	wd_message_add_field(message, WI_STR("%u"), wd_user_is_admin(user));
	wd_message_add_field(message, WI_STR("%u"), wd_user_icon(user));
	wd_message_add_line(message, wd_user_nick(user), WD_TEXT_NAME_LIMIT);
	wd_message_add_line(message, wd_user_login(user), WD_TEXT_NAME_LIMIT);
	wd_message_add_address(message, wd_user_ip(user));
	wd_message_add_address(message, wd_user_host(user));
	wd_message_add_line(message, wd_user_status(user), WD_TEXT_NAME_LIMIT);
	wd_message_add_image(message, wd_user_image(user));
	wd_message_add_attribute(message, WD_FEATURE_EXTENDED, WI_STR("member=%u"), wd_user_is_member(user));
	wd_message_add_attribute(message, WD_FEATURE_EXTENDED, WI_STR("extended=%u"),
		(wd_user_features(user) & WD_FEATURE_EXTENDED) != 0);
	
	return message;
}



static wd_message_t * wd_chat_topic_message(wd_chat_t *chat, wd_topic_t *topic) {
	wd_message_t	*message;
	wi_string_t		*date;
	
	date	= wi_date_rfc3339_string(topic->date);
	message = wd_message_with_number(341);
	wd_message_add_field(message, WI_STR("%u"), chat->cid);
	wd_message_add_line(message, topic->nick, WD_TEXT_NAME_LIMIT);
	wd_message_add_line(message, topic->login, WD_TEXT_NAME_LIMIT);
	wd_message_add_address(message, topic->ip);
	wd_message_add_string(message, date);
	wd_message_add_line(message, topic->topic, WD_TEXT_LIMIT);
	wd_message_add_style(message, topic->style);
	
	if(topic->number > 0)
		wd_message_add_attribute(message, WD_FEATURE_ENTRIES, WI_STR("id=%llu"), topic->number);
	
	wd_message_add_attribute(message, WD_FEATURE_ENTRIES, WI_STR("time=%@"), date);
	wd_message_add_attribute(message, WD_FEATURE_ENTRIES, WI_STR("member=%u"), topic->member);
	
	return message;
}



void wd_chat_broadcast_user_leave(wd_chat_t *chat, wd_user_t *user) {
	wd_broadcast(chat, 303, WI_STR("%u%c%u"),
				 chat->cid,		WD_FIELD_SEPARATOR,
				 wd_user_uid(user));
}



#pragma mark -

/* Must be called with the publishing lock held */
void wd_chat_publish_topic(wd_chat_t *chat, wd_topic_t *topic) {
	wi_recursive_lock_lock(chat->lock);
	wi_retain(topic);
	wi_release(chat->topic);
	chat->topic = topic;
	wi_recursive_lock_unlock(chat->lock);
	
	wd_publish_message(chat, wd_chat_topic_message(chat, topic));
}



wd_topic_t * wd_chat_topic(wd_chat_t *chat) {
	wd_topic_t		*topic;
	
	wi_recursive_lock_lock(chat->lock);
	topic = wi_autorelease(wi_retain(chat->topic));
	wi_recursive_lock_unlock(chat->lock);
	
	return topic;
}



#pragma mark -

wd_cid_t wd_chat_cid(wd_chat_t *chat) {
	return chat->cid;
}



wi_array_t * wd_chat_users(wd_chat_t *chat) {
	return chat->users;
}



#pragma mark -

/* What the user of this thread has sent. Only the public chat has entries. */
wd_topic_t * wd_topic_with_string(wi_string_t *string, wi_string_t *style, wd_store_entry_t *entry) {
	wd_user_t	*user = wd_users_user_for_thread();
	wd_topic_t	*topic;
	
	topic			= wd_topic_alloc();
	topic->topic	= wi_retain(string);
	topic->style	= wi_retain(style);
	topic->date		= wi_date_init_with_time_interval(wi_date_alloc(), entry ? entry->time : wi_time_interval());
	topic->nick		= wi_copy(wd_user_nick(user));
	topic->login	= wi_copy(wd_user_login(user));
	topic->ip		= wi_copy(wd_user_ip(user));
	topic->member	= wd_user_is_member(user);
	
	if(entry) {
		topic->number	= entry->number;
		topic->identity	= wi_retain(entry->identity);
	}
	
	return wi_autorelease(topic);
}



wd_topic_t * wd_topic_with_entry(wd_store_entry_t *entry) {
	wd_topic_t	*topic;
	
	topic			= wd_topic_alloc();
	topic->topic	= wi_retain(entry->text);
	topic->style	= wi_retain(entry->style);
	topic->date		= wi_date_init_with_time_interval(wi_date_alloc(), entry->time);
	topic->nick		= wi_retain(entry->nick);
	topic->login	= wi_retain(entry->login);
	topic->ip		= wi_retain(entry->address);
	topic->member	= entry->member;
	topic->number	= entry->number;
	topic->identity	= wi_retain(entry->identity);
	
	return wi_autorelease(topic);
}



uint64_t wd_topic_number(wd_topic_t *topic) {
	return topic->number;
}



wi_string_t * wd_topic_identity(wd_topic_t *topic) {
	return topic->identity;
}



static wd_topic_t * wd_topic_alloc(void) {
	return wi_runtime_create_instance(wd_topic_runtime_id, sizeof(wd_topic_t));
}



static void wd_topic_dealloc(wi_runtime_instance_t *instance) {
	wd_topic_t		*topic = instance;
	
	wi_release(topic->topic);
	wi_release(topic->style);
	wi_release(topic->date);
	wi_release(topic->nick);
	wi_release(topic->login);
	wi_release(topic->ip);
	wi_release(topic->identity);
}
