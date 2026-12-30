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

#include <string.h>
#include <time.h>
#include <wired/wired.h>

#include "accounts.h"
#include "boards.h"
#include "events.h"
#include "messages.h"
#include "news.h"
#include "reactions.h"
#include "rights.h"
#include "pictures.h"
#include "server.h"
#include "store.h"
#include "text.h"
#include "users.h"

#define WD_BOARDS_NEWS_NAME				"News"

/* between attempts for what has failed */
#define WD_BOARDS_TIMER_INTERVAL		60.0

/* attempts to change a board, if the news change before the link to them is removed or public files have to go first */
#define WD_BOARDS_MAX_ATTEMPTS			6

/* in place of an error: the file of the news is not what they are */
#define WD_BOARDS_NEWS_HAVE_CHANGED		1

/* the same: files that everybody can see have to go first */
#define WD_BOARDS_HAS_PUBLIC_FILES		2

/* entries at the same time that clients get one by one */
#define WD_BOARDS_MAX_ANNOUNCEMENTS		100


enum _wd_board_access {
	WD_BOARD_READ						= (1 << 0),
	WD_BOARD_START_TOPICS				= (1 << 1),
	WD_BOARD_REPLY						= (1 << 2),
	
	/* sees who else has access */
	WD_BOARD_MANAGE						= (1 << 3)
};
typedef uint32_t						wd_board_access_t;


/* What the store has, too. It is only changed together with it. */
struct _wd_board {
	wi_runtime_base_t					base;
	
	wd_store_board_t					*attributes;
	
	/* what was set, by type and identity */
	wi_mutable_dictionary_t				*grants;
	
	/* everybody can read it, so its pictures may be files as well */
	wi_boolean_t						is_public;
};
typedef struct _wd_board				wd_board_t;

/* What is the same in the messages about a board for all users */
struct _wd_board_state {
	wd_board_t							*board;
	
	wi_boolean_t						is_known;
	uint64_t							topics;
	uint64_t							last;
	
	/* only once somebody needs it */
	wi_string_t							*access;
};
typedef struct _wd_board_state			wd_board_state_t;


static void								wd_boards_update_with_timer(wi_timer_t *);

static void								wd_board_dealloc(wi_runtime_instance_t *);
static wd_board_t *						wd_boards_board_with_attributes(wd_store_board_t *);
static wd_board_t *						wd_boards_board_with_number(uint64_t);
static wi_integer_t						wd_boards_compare_boards(wi_runtime_instance_t *, wi_runtime_instance_t *);
static wi_string_t *					wd_boards_grant_key(wd_store_type_t, wi_string_t *);
static void								wd_boards_set_grants(wd_board_t *, wi_array_t *);
static void								wd_boards_set_all_grants(wi_array_t *);
static wd_board_access_t				wd_board_access_for_member(wd_board_t *, const wd_member_t *);
static wi_boolean_t						wd_board_allows(wd_store_value_t, wd_store_value_t, wi_boolean_t);
static wd_store_grant_t *				wd_board_grant(wd_board_t *, wd_store_type_t, wi_string_t *);
static wd_board_access_t				wd_board_access(wd_board_t *, wd_user_t *);
static wd_member_t						wd_boards_member(wd_user_t *);
static wi_boolean_t						wd_board_is_public(wd_board_t *, wi_data_t *);
static wi_boolean_t						wd_board_is_read_by_everybody(wd_board_t *, wi_data_t *);
static void								wd_boards_announce_board(wd_board_t *, wd_features_t);
static void								wd_boards_announce_board_to_user(wd_board_state_t *, wd_user_t *);
static void								wd_boards_sreply_removal(wd_user_t *, uint64_t);
static wd_message_t *					wd_boards_board_message(uint32_t, wd_board_state_t *, wd_user_t *, wd_board_access_t);
static wd_message_t *					wd_boards_list_message(wd_board_t *, wd_user_t *);
static wi_string_t *						wd_boards_name(uint64_t);
static uint32_t							wd_boards_reply_for_each_board(wd_message_t *(*)(wd_board_t *, wd_user_t *));
static uint32_t							wd_boards_find_board(uint64_t, wd_board_t **, wd_board_access_t *);
static uint32_t							wd_boards_find_post(uint64_t, wd_store_post_t **, wd_board_t **, wd_board_access_t *);
static uint32_t							wd_boards_find_topic(uint64_t, wd_store_post_t **, wd_board_t **, wd_board_access_t *);
static uint32_t							wd_boards_code_for_result(wd_store_result_t);
static wi_boolean_t						wd_boards_post_is_from_user(wd_store_post_t *, wd_user_t *);
static wi_array_t *						wd_boards_grants_with_string(wi_string_t *);
static wd_store_grant_t *				wd_boards_grant_with_string(wi_string_t *);
static wi_boolean_t						wd_boards_parse_value(wi_string_t *, wd_store_value_t *);
static wi_array_t *						wd_boards_identify_grants(wi_array_t *, uint32_t *);
static wi_string_t *					wd_boards_string_with_grants(wi_array_t *);
static wi_array_t *						wd_boards_merge_grants(wi_array_t *, wi_array_t *);
static uint32_t							wd_boards_change(uint64_t *, wd_boards_changes_t *);
static uint32_t							wd_boards_apply_changes(uint64_t *, wd_boards_changes_t *, wi_array_t *, uint32_t, wi_data_t *);
static wd_store_board_t *				wd_boards_attributes_by_changing(wd_store_board_t *, wd_boards_changes_t *);
static uint32_t							wd_boards_check_link(wd_board_t *, wi_data_t *, wi_array_t **, wi_array_t **);
static void								wd_boards_add_files(wd_store_post_t *, uint64_t);
static uint32_t							wd_boards_write(wd_store_post_t *, wd_board_t *);
static wi_string_t *					wd_boards_identity_of_reader(void);
static uint32_t							wd_boards_reply_posts(wi_array_t *, uint64_t);
static uint32_t							wd_boards_delete_topic(wd_store_post_t *, wd_board_t *);
static uint32_t							wd_boards_delete_post(wd_store_post_t *, wd_board_t *);
static void								wd_boards_publish(wd_board_t *, wd_message_t *, wd_features_t);
static wd_message_t *					wd_boards_post_message(uint32_t, wd_store_post_t *);
static wd_message_t *					wd_boards_new_post_message(wd_store_post_t *);
static wd_message_t *					wd_boards_removal_message(wd_store_post_t *);
static void								wd_boards_add_place(wd_message_t *, wd_store_post_t *);
static void								wd_boards_add_counts(wd_message_t *, wd_store_post_t *);
static uint32_t							wd_boards_set_marker(uint64_t, uint64_t, uint64_t);
static wd_message_t *					wd_boards_marker_list_message(wd_board_t *, wd_user_t *);
static wd_message_t *					wd_boards_marker_message(wi_string_t *, uint64_t, uint64_t);
static wd_board_t *						wd_boards_linked_board(void);


const wd_boards_changes_t				wd_boards_no_changes = {
	.closed		= WD_BOARDS_UNCHANGED,
	.bulletin	= WD_BOARDS_UNCHANGED,
	.news		= WD_BOARDS_UNCHANGED,
	.position	= WD_BOARDS_UNCHANGED
};

/* All of this needs the publishing lock. There is nothing before the store has worked for the first time. */
static wi_mutable_array_t				*wd_boards;
static wi_boolean_t						wd_boards_are_loaded;

/* whether the accounts could be read since then */
static wi_boolean_t						wd_boards_public_is_known;

static wi_timer_t						*wd_boards_timer;

static wi_runtime_id_t					wd_board_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				wd_board_runtime_class = {
	"wd_board_t",
	wd_board_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_boards_init(void) {
	wd_board_runtime_id	= wi_runtime_register_class(&wd_board_runtime_class);
	wd_boards			= wi_array_init(wi_mutable_array_alloc());
	wd_boards_timer		= wi_timer_init_with_function(wi_timer_alloc(),
													  wd_boards_update_with_timer,
													  WD_BOARDS_TIMER_INTERVAL,
													  true);
}



void wd_boards_schedule(void) {
	wi_timer_schedule(wd_boards_timer);
}



static void wd_boards_update_with_timer(wi_timer_t *timer) {
	wd_boards_update();
	wd_news_update();
	wd_accounts_finish_deletions();
}



/* From the store, unless this was done before. Returns false if nothing is known about the boards. */
wi_boolean_t wd_boards_load(void) {
	wi_enumerator_t			*enumerator;
	wi_array_t				*boards, *grants;
	wd_store_board_t		*attributes;
	wi_boolean_t			result;
	
	wd_server_lock_publishing();
	
	if(!wd_boards_are_loaded) {
		boards = wd_store_boards();
		grants = boards ? wd_store_grants(0) : NULL;
		
		if(grants) {
			enumerator = wi_array_data_enumerator(boards);
			
			while((attributes = wi_enumerator_next_data(enumerator)))
				wi_mutable_array_add_data(wd_boards, wd_boards_board_with_attributes(attributes));
			
			wi_mutable_array_sort(wd_boards, wd_boards_compare_boards);
			wd_boards_set_all_grants(grants);
			
			wd_boards_are_loaded = true;
		}
	}
	
	result = wd_boards_are_loaded;
	wd_server_unlock_publishing();
	
	return result;
}



/* Must be called with the publishing lock held */
static void wd_boards_set_all_grants(wi_array_t *grants) {
	wi_enumerator_t			*enumerator, *key_enumerator;
	wi_mutable_set_t		*used_keys = wi_mutable_set();
	wd_board_t				*board;
	wd_store_grant_t		*grant;
	wd_user_t				*user;
	wd_member_t				member;
	wi_string_t				*key;
	
	/* what the store has forgotten counts as long as somebody is logged in with it */
	enumerator = wi_array_data_enumerator(wd_users_all_users());
	
	while((user = wi_enumerator_next_data(enumerator))) {
		if(wd_user_state(user) != WD_USER_LOGGED_IN)
			continue;
		
		member = wd_boards_member(user);
		
		if(member.identity)
			wi_mutable_set_add_data(used_keys, wd_boards_grant_key(WD_STORE_USER, member.identity));
		
		if(member.group_identity)
			wi_mutable_set_add_data(used_keys, wd_boards_grant_key(WD_STORE_GROUP, member.group_identity));
	}
	
	enumerator = wi_array_data_enumerator(wd_boards);
	
	while((board = wi_enumerator_next_data(enumerator))) {
		key_enumerator = wi_array_data_enumerator(wi_dictionary_all_keys(board->grants));
		
		while((key = wi_enumerator_next_data(key_enumerator))) {
			if(!wi_set_contains_data(used_keys, key))
				wi_mutable_dictionary_remove_data_for_key(board->grants, key);
		}
	}
	
	enumerator = wi_array_data_enumerator(grants);
	
	while((grant = wi_enumerator_next_data(enumerator))) {
		board = wd_boards_board_with_number(grant->board);
		
		if(board)
			wd_boards_set_grants(board, wi_array_with_data(grant, NULL));
	}
}



/* What was set for an account or a group that was deleted never counts again, also if its line comes back */
void wd_boards_forget_account(wd_store_type_t type, wi_string_t *identity) {
	wi_enumerator_t		*enumerator;
	wd_board_t			*board;
	
	wd_server_lock_publishing();
	
	enumerator = wi_array_data_enumerator(wd_boards);
	
	while((board = wi_enumerator_next_data(enumerator)))
		wi_mutable_dictionary_remove_data_for_key(board->grants, wd_boards_grant_key(type, identity));
	
	wd_server_unlock_publishing();
}



/* Deletes what is left of boards, and tells sessions what they could not be told while the store failed. The store may have
   forgotten accounts that were missing for a long time. */
void wd_boards_update(void) {
	wi_enumerator_t		*enumerator;
	wi_array_t			*grants;
	wd_user_t			*user;
	
	if(!wd_boards_load())
		return;
	
	wd_store_delete_remains_of_boards();
	
	wd_server_lock_publishing();
	grants = wd_store_grants(0);
	
	if(grants)
		wd_boards_set_all_grants(grants);
	
	wd_server_unlock_publishing();
	
	enumerator = wi_array_data_enumerator(wd_users_all_users());
	
	while((user = wi_enumerator_next_data(enumerator))) {
		wd_server_lock_publishing();
		wd_boards_change_session(user);
		wd_server_unlock_publishing();
	}
	
	wd_boards_update_public();
}



#pragma mark -

/* After boards, accounts or groups have changed, or at the start. Nobody gets to know that a board is not public any more
   before its files are gone, unless they can't be deleted, which is tried again later. If the accounts can't be read,
   everything stays as it is. */
void wd_boards_update_public(void) {
	wi_enumerator_t		*enumerator;
	wi_mutable_array_t	*changed_boards, *restricted_boards;
	wi_data_t			*members;
	wi_number_t			*number;
	wd_board_t			*board;
	wi_boolean_t		is_public;
	wi_uinteger_t		i;
	
	changed_boards		= wi_mutable_array();
	restricted_boards	= wi_mutable_array();
	
	wd_accounts_begin_reading();
	members = wd_accounts_all_members();
	wd_server_lock_publishing();
	
	enumerator = wi_array_data_enumerator(wd_boards);
	
	if(members && wd_boards_are_loaded)
		wd_boards_public_is_known = true;
	
	while(members && (board = wi_enumerator_next_data(enumerator))) {
		is_public = wd_board_is_public(board, members);
		
		if(is_public != board->is_public) {
			number				= wi_number_with_int64(board->attributes->number);
			board->is_public	= is_public;
			
			wi_mutable_array_add_data(changed_boards, number);
			
			if(!is_public)
				wi_mutable_array_add_data(restricted_boards, number);
		}
	}
	
	wd_server_unlock_publishing();
	wd_accounts_end_reading();
	
	for(i = 0; i < wi_array_count(restricted_boards); i++)
		wd_pictures_remove_files_of_board(wi_number_int64(WI_ARRAY(restricted_boards, i)));
	
	wd_server_lock_publishing();
	
	for(i = 0; i < wi_array_count(changed_boards); i++) {
		board = wd_boards_board_with_number(wi_number_int64(WI_ARRAY(changed_boards, i)));
		
		if(board)
			wd_boards_announce_board(board, WD_FEATURE_PICTURES);
	}
	
	wd_server_unlock_publishing();
}



/* Whether it is certain that not everybody can read the board */
wi_boolean_t wd_boards_board_is_restricted(uint64_t number) {
	wd_board_t		*board;
	wi_boolean_t	is_restricted;
	
	wd_server_lock_publishing();
	
	board			= wd_boards_board_with_number(number);
	is_restricted	= (wd_boards_public_is_known && board && !board->is_public);
	
	wd_server_unlock_publishing();
	
	return is_restricted;
}



/* Must be called with the publishing lock held */
/* Must be called while nobody can publish */
static wi_string_t * wd_boards_name(uint64_t number) {
	wd_board_t		*board = wd_boards_board_with_number(number);
	
	return board ? wi_autorelease(wi_retain(board->attributes->name)) : NULL;
}



wi_boolean_t wd_boards_user_can_read(wd_user_t *user, uint64_t number) {
	wd_board_t		*board = wd_boards_board_with_number(number);
	
	return (board && wd_board_access(board, user));
}



#pragma mark -

static void wd_board_dealloc(wi_runtime_instance_t *instance) {
	wd_board_t		*board = instance;
	
	wi_release(board->attributes);
	wi_release(board->grants);
}



static wd_board_t * wd_boards_board_with_attributes(wd_store_board_t *attributes) {
	wd_board_t		*board;
	
	board				= wi_runtime_create_instance(wd_board_runtime_id, sizeof(wd_board_t));
	board->attributes	= wi_retain(attributes);
	board->grants		= wi_dictionary_init(wi_mutable_dictionary_alloc());
	board->is_public	= attributes->news;
	
	return wi_autorelease(board);
}



/* Must be called with the publishing lock held, as all that has to do with boards and does not take it itself */
static wd_board_t * wd_boards_board_with_number(uint64_t number) {
	wi_enumerator_t		*enumerator;
	wd_board_t			*board;
	
	enumerator = wi_array_data_enumerator(wd_boards);
	
	while((board = wi_enumerator_next_data(enumerator))) {
		if(board->attributes->number == number)
			return board;
	}
	
	return NULL;
}



/* The order in which they are listed */
static wi_integer_t wd_boards_compare_boards(wi_runtime_instance_t *instance1, wi_runtime_instance_t *instance2) {
	wd_store_board_t	*board1 = ((wd_board_t *) instance1)->attributes, *board2 = ((wd_board_t *) instance2)->attributes;
	
	if(board1->position != board2->position)
		return (board1->position < board2->position) ? -1 : 1;
	
	return (board1->number < board2->number) ? -1 : (board1->number > board2->number);
}



static wi_string_t * wd_boards_grant_key(wd_store_type_t type, wi_string_t *identity) {
	return wi_string_with_format(WI_STR("%u %@"), type, identity);
}



static void wd_boards_set_grants(wd_board_t *board, wi_array_t *grants) {
	wi_enumerator_t		*enumerator;
	wd_store_grant_t	*grant;
	wi_string_t			*key;
	
	enumerator = wi_array_data_enumerator(grants);
	
	while((grant = wi_enumerator_next_data(enumerator))) {
		key = wd_boards_grant_key(grant->type, grant->identity);
		
		if(grant->read == WD_STORE_UNSET && grant->topics == WD_STORE_UNSET && grant->replies == WD_STORE_UNSET)
			wi_mutable_dictionary_remove_data_for_key(board->grants, key);
		else
			wi_mutable_dictionary_set_data_for_key(board->grants, grant, key);
	}
}



#pragma mark -

/* As if the board were not linked to the news */
static wd_board_access_t wd_board_access_for_member(wd_board_t *board, const wd_member_t *member) {
	wd_store_grant_t	*user, *group;
	wd_rights_t			rights;
	wd_board_access_t	access = 0;
	
	if(member->rights & WD_RIGHT_MANAGE_BOARDS)
		return (WD_BOARD_READ | WD_BOARD_START_TOPICS | WD_BOARD_REPLY | WD_BOARD_MANAGE);
	
	user	= wd_board_grant(board, WD_STORE_USER, member->identity);
	group	= wd_board_grant(board, WD_STORE_GROUP, member->group_identity);
	rights	= board->attributes->closed ? 0 : member->rights;
	
	if(wd_board_allows(user ? user->read : WD_STORE_UNSET, group ? group->read : WD_STORE_UNSET, (rights & WD_RIGHT_READ_BOARDS) != 0))
		access |= WD_BOARD_READ;
	
	if(wd_board_allows(user ? user->topics : WD_STORE_UNSET, group ? group->topics : WD_STORE_UNSET, (rights & WD_RIGHT_START_TOPICS) != 0))
		access |= WD_BOARD_START_TOPICS;
	
	if(wd_board_allows(user ? user->replies : WD_STORE_UNSET, group ? group->replies : WD_STORE_UNSET, (rights & WD_RIGHT_WRITE_REPLIES) != 0))
		access |= WD_BOARD_REPLY;
	
	return access;
}



/* What was set for the account comes before what was set for its group, and this before the right */
static wi_boolean_t wd_board_allows(wd_store_value_t user, wd_store_value_t group, wi_boolean_t right) {
	if(user != WD_STORE_UNSET)
		return (user == WD_STORE_ALLOWED);
	
	if(group != WD_STORE_UNSET)
		return (group == WD_STORE_ALLOWED);
	
	return right;
}



/* Returns NULL if nothing was set */
static wd_store_grant_t * wd_board_grant(wd_board_t *board, wd_store_type_t type, wi_string_t *identity) {
	if(!identity || wi_dictionary_count(board->grants) == 0)
		return NULL;
	
	return wi_dictionary_data_for_key(board->grants, wd_boards_grant_key(type, identity));
}



/* What the session can do now. Without reading there is nothing else. */
static wd_board_access_t wd_board_access(wd_board_t *board, wd_user_t *user) {
	const wd_member_t	member = wd_boards_member(user);
	wd_board_access_t			access;
	
	access = wd_board_access_for_member(board, &member);
	
	/* everybody can request the news, and only the privilege decides about new ones */
	if(board->attributes->news) {
		access |= WD_BOARD_READ;
		
		if(wd_user_account(user)->post_news)
			access |= WD_BOARD_START_TOPICS;
		else
			access &= ~WD_BOARD_START_TOPICS;
	}
	
	return (access & WD_BOARD_READ) ? access : 0;
}



static wd_member_t wd_boards_member(wd_user_t *user) {
	return (wd_member_t) {
		.rights			= wd_user_rights(user),
		.identity		= wd_user_identity(user),
		.group_identity	= wd_user_account(user)->group_identity
	};
}



/* The members are those of wd_accounts_all_members() */
static wi_boolean_t wd_board_is_public(wd_board_t *board, wi_data_t *members) {
	return (board->attributes->news || wd_board_is_read_by_everybody(board, members));
}



static wi_boolean_t wd_board_is_read_by_everybody(wd_board_t *board, wi_data_t *members) {
	const wd_member_t	*member = wi_data_bytes(members);
	wi_uinteger_t		i, count = wi_data_length(members) / sizeof(*member);
	
	for(i = 0; i < count; i++) {
		if(!(wd_board_access_for_member(board, &member[i]) & WD_BOARD_READ))
			return false;
	}
	
	return true;
}



/* Whether there is no board on which the account could do something that the user can't. What it could do before, if this
   is known, is not new. Returns false if this can't be found out. */
wi_boolean_t wd_boards_compare_members(const wd_member_t *user, const wd_member_t *account, const wd_member_t *old_account, wi_boolean_t *covered) {
	wi_enumerator_t		*enumerator;
	wd_board_t			*board;
	wd_board_access_t	access, user_access, old_access;
	
	*covered = true;
	
	if(!wd_boards_load() || !wd_store_is_available())
		return false;
	
	wd_server_lock_publishing();
	
	enumerator = wi_array_data_enumerator(wd_boards);
	
	while(*covered && (board = wi_enumerator_next_data(enumerator))) {
		access		= wd_board_access_for_member(board, account);
		user_access	= wd_board_access_for_member(board, user);
		old_access	= old_account ? wd_board_access_for_member(board, old_account) : 0;
		
		/* replies to the news need no access to read them */
		if(board->attributes->news && (access & WD_BOARD_REPLY & ~user_access & ~old_access))
			*covered = false;
		
		if(!(access & WD_BOARD_READ))
			continue;
		
		if(!(user_access & WD_BOARD_READ))
			user_access = 0;
		
		if(!(old_access & WD_BOARD_READ))
			old_access = 0;
		
		if(access & ~user_access & ~old_access)
			*covered = false;
	}
	
	wd_server_unlock_publishing();
	
	return true;
}



#pragma mark -

/* Before a session begins */
void wd_boards_begin_session(wd_user_t *user) {
	wi_enumerator_t		*enumerator;
	wd_board_t			*board;
	
	if(!(wd_user_features(user) & WD_FEATURE_BOARDS))
		return;
	
	enumerator = wi_array_data_enumerator(wd_boards);
	
	while((board = wi_enumerator_next_data(enumerator)))
		wd_user_set_board_access(user, board->attributes->number, wd_board_access(board, user));
}



/* After the account of the user, the groups or the boards have changed */
void wd_boards_change_session(wd_user_t *user) {
	wi_enumerator_t		*enumerator;
	wd_board_t			*board;
	wd_board_state_t	state;
	
	if(!(wd_user_features(user) & WD_FEATURE_BOARDS) || wd_user_state(user) != WD_USER_LOGGED_IN)
		return;
	
	enumerator = wi_array_data_enumerator(wd_boards);
	
	while((board = wi_enumerator_next_data(enumerator))) {
		if(wd_board_access(board, user) != wd_user_board_access(user, board->attributes->number)) {
			state = (wd_board_state_t) { .board = board };
			wd_boards_announce_board_to_user(&state, user);
		}
	}
}



/* To all who can read it, and to all who no longer can, if they know this feature */
static void wd_boards_announce_board(wd_board_t *board, wd_features_t feature) {
	wi_enumerator_t		*enumerator;
	wd_user_t			*user;
	wd_board_state_t	state = { .board = board };
	
	feature		|= WD_FEATURE_BOARDS;
	enumerator	= wi_array_data_enumerator(wd_users_all_users());
	
	while((user = wi_enumerator_next_data(enumerator))) {
		if((wd_user_features(user) & feature) == feature && wd_user_state(user) == WD_USER_LOGGED_IN)
			wd_boards_announce_board_to_user(&state, user);
	}
}



/* If the store fails, the user gets to know about the access later, unless it is lost */
static void wd_boards_announce_board_to_user(wd_board_state_t *state, wd_user_t *user) {
	wd_message_t		*message;
	wd_board_access_t	access;
	uint64_t			number = state->board->attributes->number;
	
	access = wd_board_access(state->board, user);
	
	if(access) {
		message = wd_boards_board_message(361, state, user, access);
		
		if(message) {
			wd_user_set_board_access(user, number, access);
			wd_sreply_message(user, message);
		}
	}
	else if(wd_user_board_access(user, number)) {
		wd_user_set_board_access(user, number, 0);
		wd_boards_sreply_removal(user, number);
	}
}



static void wd_boards_sreply_removal(wd_user_t *user, uint64_t number) {
	wd_message_t	*message;
	
	message = wd_message_with_number(362);
	wd_message_add_field(message, WI_STR("%llu"), number);
	wd_sreply_message(user, message);
}



/* Returns NULL if the store fails */
static wd_message_t * wd_boards_board_message(uint32_t number, wd_board_state_t *state, wd_user_t *user, wd_board_access_t access) {
	wd_store_board_t	*board = state->board->attributes;
	wd_message_t		*message;
	wi_array_t			*grants;
	uint64_t			unread;
	
	if(!state->is_known) {
		if(!wd_store_board_counts(board->number, &state->topics, &state->last))
			return NULL;
		
		state->is_known = true;
	}
	
	message = wd_message_with_number(number);
	wd_message_add_field(message, WI_STR("%llu"), board->number);
	wd_message_add_string(message, board->name);
	
	if(wi_string_length(board->about) > 0)
		wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("about=%@"), board->about);
	
	if(board->bulletin)
		wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("bulletin=1"));
	
	if(board->news)
		wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("news=1"));
	
	if(state->board->is_public)
		wd_message_add_attribute(message, WD_FEATURE_PICTURES, WI_STR("public=1"));
	
	if(access & WD_BOARD_START_TOPICS)
		wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("write=1"));
	
	if(access & WD_BOARD_REPLY)
		wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("answer=1"));
	
	wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("position=%llu"), board->position);
	wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("topics=%llu"), state->topics);
	
	if(state->last > 0)
		wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("last=%llu"), state->last);
	
	if(wd_user_is_member(user) && wd_user_identity(user)) {
		if(!wd_store_count_unread_on_board(wd_user_identity(user), board->number, &unread))
			return NULL;
		
		wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("unread=%llu"), unread);
	}
	
	if(access & WD_BOARD_MANAGE) {
		if(!state->access) {
			grants = wd_store_grants(board->number);
			
			if(!grants)
				return NULL;
			
			state->access = wd_boards_string_with_grants(grants);
		}
		
		wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("closed=%u"), board->closed);
		wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("access=%@"), state->access);
	}
	
	return message;
}



#pragma mark -

uint32_t wd_boards_reply_boards(void) {
	return wd_boards_reply_for_each_board(wd_boards_list_message);
}



static wd_message_t * wd_boards_list_message(wd_board_t *board, wd_user_t *user) {
	wd_board_state_t	state = { .board = board };
	wd_message_t		*message;
	wd_board_access_t	access;
	
	access	= wd_board_access(board, user);
	message	= wd_boards_board_message(360, &state, user, access);
	
	/* so there is a message when this is no longer so, even if the user could not be told that it is */
	if(message)
		wd_user_set_board_access(user, board->attributes->number, access);
	
	return message;
}



/* For the user of this thread, and each board that it can read. Others need not wait for all of them, and yet each message
   is up to date where it appears among those about changes. */
static uint32_t wd_boards_reply_for_each_board(wd_message_t *(*function)(wd_board_t *, wd_user_t *)) {
	wd_user_t			*user = wd_users_user_for_thread();
	wi_enumerator_t		*enumerator;
	wi_mutable_array_t	*numbers;
	wi_number_t			*number;
	wd_message_t		*message;
	wd_board_t			*board;
	uint32_t			code = 0;
	
	if(!wd_store_is_available())
		return 500;
	
	numbers = wi_mutable_array();
	
	wd_server_lock_publishing();
	enumerator = wi_array_data_enumerator(wd_boards);
	
	while((board = wi_enumerator_next_data(enumerator)))
		wi_mutable_array_add_data(numbers, wi_number_with_int64(board->attributes->number));
	
	wd_server_unlock_publishing();
	
	enumerator = wi_array_data_enumerator(numbers);
	
	while(code == 0 && (number = wi_enumerator_next_data(enumerator))) {
		wd_user_wait_for_output(user);
		wd_server_lock_publishing();
		
		board = wd_boards_board_with_number(wi_number_int64(number));
		
		if(wd_user_state(user) != WD_USER_LOGGED_IN) {
			code = 516;
		}
		else if(board && wd_board_access(board, user)) {
			message = function(board, user);
			
			if(message)
				wd_sreply_message(user, message);
			else
				code = 500;
		}
		
		wd_server_unlock_publishing();
	}
	
	return code;
}



#pragma mark -

/* For the user of this thread, whose account may just have been deleted. The access is none of the others' business. */
static uint32_t wd_boards_find_board(uint64_t number, wd_board_t **board, wd_board_access_t *access) {
	wd_user_t		*user = wd_users_user_for_thread();
	
	if(wd_user_state(user) != WD_USER_LOGGED_IN)
		return 516;
	
	if(!wd_store_is_available())
		return 500;
	
	*board	= wd_boards_board_with_number(number);
	*access	= *board ? wd_board_access(*board, user) : 0;
	
	return *access ? 0 : 540;
}



/* An entry on a board that the user can read */
static uint32_t wd_boards_find_post(uint64_t number, wd_store_post_t **post, wd_board_t **board, wd_board_access_t *access) {
	wd_store_result_t	result;
	
	if(wd_user_state(wd_users_user_for_thread()) != WD_USER_LOGGED_IN)
		return 516;
	
	*post = wd_store_post(number, &result);
	
	if(!*post)
		return wd_boards_code_for_result(result);
	
	return wd_boards_find_board((*post)->board, board, access);
}



/* The same, but only the first one of a topic */
static uint32_t wd_boards_find_topic(uint64_t number, wd_store_post_t **post, wd_board_t **board, wd_board_access_t *access) {
	uint32_t		code;
	
	code = wd_boards_find_post(number, post, board, access);
	
	return (code == 0 && (*post)->reply > 0) ? 540 : code;
}



/* Whether the user of this thread can react to it. Must be called with the publishing lock held. */
uint32_t wd_boards_check_entry(uint64_t number, uint64_t *board_number) {
	wd_store_post_t		*post;
	wd_board_t			*board;
	wd_board_access_t	access;
	uint32_t			code;
	
	code = wd_boards_find_post(number, &post, &board, &access);
	
	if(code == 0 && post->deleted)
		code = 540;
	
	if(code == 0)
		*board_number = board->attributes->number;
	
	return code;
}



static uint32_t wd_boards_code_for_result(wd_store_result_t result) {
	return (result == WD_STORE_DONE) ? 0 : (result == WD_STORE_NOT_FOUND) ? 540 : 500;
}



/* As with entries of the chat, a session stands for an author whose account does not tell who it is */
static wi_boolean_t wd_boards_post_is_from_user(wd_store_post_t *post, wd_user_t *user) {
	if(post->session)
		return wi_is_equal(post->session, wd_user_session(user));
	
	return (post->identity && wd_user_is_member(user) && wi_is_equal(post->identity, wd_user_identity(user)));
}



#pragma mark -

/* Returns NULL if the attribute is malformed, or names something twice. The identities follow later. */
static wi_array_t * wd_boards_grants_with_string(wi_string_t *string) {
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*grants;
	wi_mutable_set_t		*keys;
	wi_string_t				*item, *key;
	wd_store_grant_t		*grant;
	
	grants	= wi_mutable_array();
	keys	= wi_mutable_set();
	
	if(wi_string_length(string) == 0)
		return grants;
	
	enumerator = wi_array_data_enumerator(wi_string_components_separated_by_string(string, WI_STR(WD_GROUP_SEPARATOR_STR)));
	
	while((item = wi_enumerator_next_data(enumerator))) {
		grant = wd_boards_grant_with_string(item);
		
		if(!grant)
			return NULL;
		
		key = wd_boards_grant_key(grant->type, grant->name);
		
		if(wi_set_contains_data(keys, key))
			return NULL;
		
		wi_mutable_set_add_data(keys, key);
		wi_mutable_array_add_data(grants, grant);
	}
	
	return grants;
}



static wd_store_grant_t * wd_boards_grant_with_string(wi_string_t *string) {
	wi_array_t			*parts;
	wd_store_grant_t	*grant;
	
	parts = wi_string_components_separated_by_string(string, WI_STR(WD_RECORD_SEPARATOR_STR));
	
	if(wi_array_count(parts) != 5 || wi_string_length(WI_ARRAY(parts, 1)) == 0 || wi_string_length(WI_ARRAY(parts, 1)) > WD_TEXT_NAME_LIMIT ||
	   !wd_text_is_valid(WI_ARRAY(parts, 1), false))
		return NULL;
	
	if(wi_is_equal(WI_ARRAY(parts, 0), WI_STR("user")))
		grant = wd_store_grant(WD_STORE_USER, NULL);
	else if(wi_is_equal(WI_ARRAY(parts, 0), WI_STR("group")))
		grant = wd_store_grant(WD_STORE_GROUP, NULL);
	else
		return NULL;
	
	grant->name = wi_retain(WI_ARRAY(parts, 1));
	
	if(!wd_boards_parse_value(WI_ARRAY(parts, 2), &grant->read) ||
	   !wd_boards_parse_value(WI_ARRAY(parts, 3), &grant->topics) ||
	   !wd_boards_parse_value(WI_ARRAY(parts, 4), &grant->replies))
		return NULL;
	
	return grant;
}



static wi_boolean_t wd_boards_parse_value(wi_string_t *string, wd_store_value_t *value) {
	if(wi_string_length(string) == 0)
		*value = WD_STORE_UNSET;
	else if(wi_is_equal(string, WI_STR("0")))
		*value = WD_STORE_DENIED;
	else if(wi_is_equal(string, WI_STR("1")))
		*value = WD_STORE_ALLOWED;
	else
		return false;
	
	return true;
}



/* Of the accounts and groups with these names. Those that don't exist are left out if there is nothing to set for them. Must
   be called between wd_accounts_begin_reading() and wd_accounts_end_reading(). */
static wi_array_t * wd_boards_identify_grants(wi_array_t *grants, uint32_t *code) {
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*known_grants;
	wi_dictionary_t			*users, *groups;
	wi_string_t				*identity;
	wd_store_grant_t		*grant;
	
	known_grants = wi_mutable_array();
	
	if(wi_array_count(grants) == 0)
		return known_grants;
	
	users	= wd_accounts_identities(WD_STORE_USER);
	groups	= wd_accounts_identities(WD_STORE_GROUP);
	
	if(!users || !groups) {
		*code = 500;
		
		return known_grants;
	}
	
	enumerator = wi_array_data_enumerator(grants);
	
	while((grant = wi_enumerator_next_data(enumerator))) {
		identity = wi_dictionary_data_for_key((grant->type == WD_STORE_USER) ? users : groups, grant->name);
		
		if(identity && wi_string_length(identity) == 0) {
			/* its file can't be written */
			*code = 500;
			
			break;
		}
		else if(identity) {
			grant->identity = wi_retain(identity);
			wi_mutable_array_add_data(known_grants, grant);
		}
		else if(grant->read != WD_STORE_UNSET || grant->topics != WD_STORE_UNSET || grant->replies != WD_STORE_UNSET) {
			*code = 513;
			
			break;
		}
	}
	
	return known_grants;
}



/* As it is sent, without those that are missing at the moment */
static wi_string_t * wd_boards_string_with_grants(wi_array_t *grants) {
	static const char		*values[] = { "", "0", "1" };
	wi_enumerator_t			*enumerator;
	wi_mutable_string_t		*string;
	wd_store_grant_t		*grant;
	
	string		= wi_mutable_string();
	enumerator	= wi_array_data_enumerator(grants);
	
	while((grant = wi_enumerator_next_data(enumerator))) {
		if(!grant->name || (grant->read == WD_STORE_UNSET && grant->topics == WD_STORE_UNSET && grant->replies == WD_STORE_UNSET))
			continue;
		
		wi_mutable_string_append_format(string, WI_STR("%s%s%c%@%c%s%c%s%c%s"),
			(wi_string_length(string) > 0) ? WD_GROUP_SEPARATOR_STR : "",
			(grant->type == WD_STORE_USER) ? "user" : "group",		WD_RECORD_SEPARATOR,
			wd_text_line(grant->name, WD_TEXT_NAME_LIMIT),			WD_RECORD_SEPARATOR,
			values[grant->read + 1],								WD_RECORD_SEPARATOR,
			values[grant->topics + 1],								WD_RECORD_SEPARATOR,
			values[grant->replies + 1]);
	}
	
	return string;
}



/* Those that are there with the changes */
static wi_array_t * wd_boards_merge_grants(wi_array_t *grants, wi_array_t *changes) {
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*merged_grants;
	wi_mutable_set_t		*keys;
	wd_store_grant_t		*grant;
	
	merged_grants	= wi_autorelease(wi_mutable_copy(changes));
	keys			= wi_mutable_set();
	enumerator		= wi_array_data_enumerator(changes);
	
	while((grant = wi_enumerator_next_data(enumerator)))
		wi_mutable_set_add_data(keys, wd_boards_grant_key(grant->type, grant->identity));
	
	enumerator = wi_array_data_enumerator(grants);
	
	while((grant = wi_enumerator_next_data(enumerator))) {
		if(!wi_set_contains_data(keys, wd_boards_grant_key(grant->type, grant->identity)))
			wi_mutable_array_add_data(merged_grants, grant);
	}
	
	return merged_grants;
}



#pragma mark -

uint32_t wd_boards_create(wd_boards_changes_t *changes, uint64_t *number) {
	*number = 0;
	
	return wd_boards_change(number, changes);
}



uint32_t wd_boards_edit(uint64_t number, wd_boards_changes_t *changes) {
	return (number > 0) ? wd_boards_change(&number, changes) : 540;
}



/* Creates a board if the number is 0. What accounts can do must not change before all sessions know about it. */
static uint32_t wd_boards_change(uint64_t *number, wd_boards_changes_t *changes) {
	wi_array_t			*grants;
	wi_data_t			*members;
	wi_string_t			*name = NULL;
	wi_uinteger_t		i;
	uint32_t			code, grants_code = 0;
	wi_boolean_t		links, is_new = (*number == 0), had_files = false;
	
	if(!(wd_user_rights(wd_users_user_for_thread()) & WD_RIGHT_MANAGE_BOARDS))
		return 516;
	
	if(changes->name && (wi_string_length(changes->name) == 0 || wi_string_length(changes->name) > WD_BOARDS_NAME_LIMIT ||
						 !wd_text_is_valid(changes->name, false)))
		return 542;
	
	grants = wd_boards_grants_with_string(changes->access ? changes->access : WI_STR(""));
	
	if(!grants)
		return 542;
	
	/* another program may just have added an account */
	if(wi_array_count(grants) > 0)
		wd_accounts_identify();
	
	wd_accounts_begin_reading();
	
	grants = wd_boards_identify_grants(grants, &grants_code);
	
	links		= (changes->news != WD_BOARDS_UNCHANGED);
	members		= (links || *number == 0 || changes->closed != WD_BOARDS_UNCHANGED || wi_array_count(grants) > 0) ? wd_accounts_all_members() : NULL;
	
	if(links)
		wd_news_begin_link();
	
	for(i = 0, code = WD_BOARDS_NEWS_HAVE_CHANGED;
		i < WD_BOARDS_MAX_ATTEMPTS && (code == WD_BOARDS_NEWS_HAVE_CHANGED || code == WD_BOARDS_HAS_PUBLIC_FILES); i++) {
		if(links)
			wd_news_prepare_link();
		
		wd_server_lock_publishing();
		code = wd_boards_apply_changes(number, changes, grants, grants_code, members);
		name = (code == 0) ? wd_boards_name(*number) : NULL;
		wd_server_unlock_publishing();
		
		if(code == WD_BOARDS_HAS_PUBLIC_FILES) {
			had_files = true;
			
			/* nobody shall take the board for closed as long as everybody can see its pictures */
			if(!wd_pictures_can_remove_files_of_board(*number) || !wd_pictures_remove_files_of_board(*number))
				code = 500;
		}
	}
	
	if(links)
		wd_news_end_link();
	
	if(code == WD_BOARDS_NEWS_HAVE_CHANGED || code == WD_BOARDS_HAS_PUBLIC_FILES)
		code = 500;
	
	wd_accounts_end_reading();
	
	/* it still is what it was */
	if(code != 0 && had_files)
		wd_boards_update_public();
	
	if(code == 0)
		wd_events_add_with_board(is_new ? "board-created" : "board-changed", *number, name);
	
	return code;
}



/* The code of the grants is the error that finding their accounts has caused. The members are all that exist, or NULL. */
static uint32_t wd_boards_apply_changes(uint64_t *number, wd_boards_changes_t *changes, wi_array_t *grants, uint32_t grants_code, wi_data_t *members) {
	wd_user_t			*user = wd_users_user_for_thread();
	wi_array_t			*old_grants, *posts, *keys;
	wd_board_t			*old_board = NULL, *board;
	wd_store_result_t	result;
	uint32_t			code;
	
	if(wd_user_state(user) != WD_USER_LOGGED_IN || !(wd_user_rights(user) & WD_RIGHT_MANAGE_BOARDS))
		return 516;
	
	if(!wd_store_is_available())
		return 500;
	
	if(*number > 0) {
		old_board = wd_boards_board_with_number(*number);
		
		if(!old_board)
			return 540;
	}
	
	if(grants_code != 0)
		return grants_code;
	
	old_grants = (*number > 0) ? wd_store_grants(*number) : wi_array();
	
	if(!old_grants)
		return 500;
	
	if(wi_array_count(grants) > 0 &&
	   wi_string_length(wd_boards_string_with_grants(wd_boards_merge_grants(old_grants, grants))) > WD_BOARDS_ACCESS_LIMIT)
		return 542;
	
	board = wd_boards_board_with_attributes(wd_boards_attributes_by_changing(old_board ? old_board->attributes : NULL, changes));
	wd_boards_set_grants(board, old_grants);
	wd_boards_set_grants(board, grants);
	
	/* without knowing the accounts, it is safer to take it for one that is not public */
	if(members)
		board->is_public = wd_board_is_public(board, members);
	else
		board->is_public = (old_board && old_board->is_public && wi_array_count(grants) == 0 &&
							changes->closed == WD_BOARDS_UNCHANGED && changes->news == WD_BOARDS_UNCHANGED);
	
	posts = keys = wi_array();
	
	if(board->attributes->news != (old_board && old_board->attributes->news)) {
		code = board->attributes->news ? wd_boards_check_link(board, members, &posts, &keys) : wd_news_file_is_complete() ? 0 : WD_BOARDS_NEWS_HAVE_CHANGED;
		
		if(code != 0)
			return code;
	}
	
	if(old_board && old_board->is_public && !board->is_public) {
		old_board->is_public = false;
		
		return WD_BOARDS_HAS_PUBLIC_FILES;
	}
	
	result = old_board
		? wd_store_change_board(board->attributes, grants, posts, keys)
		: wd_store_add_board(board->attributes, grants, posts, keys);
	
	if(result != WD_STORE_DONE)
		return wd_boards_code_for_result(result);
	
	if(old_board)
		wi_mutable_array_remove_data(wd_boards, old_board);
	
	wi_mutable_array_add_data(wd_boards, board);
	wi_mutable_array_sort(wd_boards, wd_boards_compare_boards);
	wd_boards_announce_board(board, 0);
	
	*number = board->attributes->number;
	
	return 0;
}



/* Those of a new board without the ones of another */
static wd_store_board_t * wd_boards_attributes_by_changing(wd_store_board_t *old_attributes, wd_boards_changes_t *changes) {
	wd_store_board_t	*attributes;
	wd_board_t			*last_board;
	
	attributes = wd_store_board();
	
	if(old_attributes) {
		attributes->number		= old_attributes->number;
		attributes->closed		= old_attributes->closed;
		attributes->bulletin	= old_attributes->bulletin;
		attributes->news		= old_attributes->news;
		attributes->position	= old_attributes->position;
	} else {
		last_board				= wi_array_last_data(wd_boards);
		attributes->position	= last_board ? WI_MIN(last_board->attributes->position + 1, WD_BOARDS_MAX_POSITION) : 1;
	}
	
	attributes->name	= wi_retain(changes->name ? changes->name : old_attributes->name);
	attributes->about	= wi_retain(changes->about ? changes->about : old_attributes ? old_attributes->about : WI_STR(""));
	
	if(changes->closed != WD_BOARDS_UNCHANGED)
		attributes->closed = changes->closed;
	
	if(changes->bulletin != WD_BOARDS_UNCHANGED)
		attributes->bulletin = changes->bulletin;
	
	if(changes->news != WD_BOARDS_UNCHANGED)
		attributes->news = changes->news;
	
	if(changes->position != WD_BOARDS_UNCHANGED)
		attributes->position = changes->position;
	
	return attributes;
}



/* Whether the board can be linked to the news, whose posts become its topics. If it has some already, the news must be empty,
   and nobody may see what could not be read before. */
static uint32_t wd_boards_check_link(wd_board_t *board, wi_data_t *members, wi_array_t **posts, wi_array_t **keys) {
	uint64_t		topics = 0, last;
	
	if(wd_boards_linked_board())
		return 516;
	
	if(!members || !wd_news_get_posts_for_link(posts, keys) ||
	   (board->attributes->number > 0 && !wd_store_board_counts(board->attributes->number, &topics, &last)))
		return 500;
	
	return (topics == 0 || (wi_array_count(*posts) == 0 && wd_board_is_read_by_everybody(board, members))) ? 0 : 516;
}



uint32_t wd_boards_delete(uint64_t number) {
	wi_enumerator_t		*enumerator;
	wd_user_t			*user = wd_users_user_for_thread(), *reader;
	wd_board_t			*board;
	wd_board_access_t	access;
	wi_string_t			*name = NULL;
	uint32_t			code;
	wi_boolean_t		is_public = false;
	
	if(!(wd_user_rights(user) & WD_RIGHT_MANAGE_BOARDS))
		return 516;
	
	wd_server_lock_publishing();
	
	code = wd_boards_find_board(number, &board, &access);
	
	if(!(wd_user_rights(user) & WD_RIGHT_MANAGE_BOARDS) || (code == 0 && board->attributes->news))
		code = 516;
	
	if(code == 0)
		code = wd_boards_code_for_result(wd_store_delete_board(number));
	
	if(code == 0) {
		is_public = board->is_public;
		name = wd_boards_name(number);
		wi_mutable_array_remove_data(wd_boards, board);
		enumerator = wi_array_data_enumerator(wd_users_all_users());
		
		while((reader = wi_enumerator_next_data(enumerator))) {
			if(wd_user_state(reader) == WD_USER_LOGGED_IN && wd_user_board_access(reader, number)) {
				wd_user_set_board_access(reader, number, 0);
				wd_boards_sreply_removal(reader, number);
			}
		}
	}
	
	wd_server_unlock_publishing();
	
	/* the entries are deleted later */
	if(is_public)
		wd_pictures_remove_files_of_board(number);
	
	if(code == 0)
		wd_events_add_with_board("board-deleted", number, name);
	
	return code;
}



#pragma mark -

uint32_t wd_boards_start_topic(uint64_t board_number, wi_string_t *text, wi_string_t *style, wi_array_t *pictures, wi_string_t *title, uint64_t *number) {
	wd_store_post_t		*post;
	wd_board_t			*board;
	wd_board_access_t	access;
	uint32_t			code;
	wi_boolean_t		news = false;
	
	post			= wd_boards_post_from_user(text, style);
	post->pictures	= wi_retain(pictures);
	post->title		= wi_retain(title);
	
	wd_boards_add_files(post, board_number);
	
	wd_server_lock_publishing();
	
	code = wd_boards_find_board(board_number, &board, &access);
	
	if(code == 0)
		code = (access & WD_BOARD_START_TOPICS) ? wd_boards_write(post, board) : 516;
	
	if(code == 0 && board->attributes->news) {
		wd_news_publish_post(post);
		news = true;
	}
	
	wd_server_unlock_publishing();
	
	if(news)
		wd_news_write_file();
	
	*number = post->number;
	
	return code;
}



/* Without an entry that it answers, it answers the first one */
uint32_t wd_boards_reply(uint64_t topic_number, uint64_t reply, wi_string_t *text, wi_string_t *style, wi_array_t *pictures, uint64_t *number) {
	wd_store_post_t		*post, *topic;
	wd_store_result_t	result;
	wd_board_t			*board;
	wd_board_access_t	access;
	uint32_t			code;
	
	post			= wd_boards_post_from_user(text, style);
	post->pictures	= wi_retain(pictures);
	
	topic = pictures ? wd_store_post(topic_number, &result) : NULL;
	
	if(topic)
		wd_boards_add_files(post, topic->board);
	
	wd_server_lock_publishing();
	
	code = wd_boards_find_topic(topic_number, &topic, &board, &access);
	
	if(code == 0) {
		post->topic	= topic_number;
		post->reply	= (reply > 0) ? reply : topic_number;
		code		= (access & WD_BOARD_REPLY) ? wd_boards_write(post, board) : 516;
	}
	
	wd_server_unlock_publishing();
	
	*number = post->number;
	
	return code;
}



/* What the user of this thread writes now */
wd_store_post_t * wd_boards_post_from_user(wi_string_t *text, wi_string_t *style) {
	wd_user_t			*user = wd_users_user_for_thread();
	wd_store_post_t		*post;
	
	post			= wd_store_new_post(0);
	post->nick		= wi_retain(wd_text_line(wd_user_nick(user), WD_TEXT_NAME_LIMIT));
	post->login		= wi_retain(wd_text_line(wd_user_login(user), WD_TEXT_NAME_LIMIT));
	post->text		= wi_retain(text);
	post->style		= wi_retain(style);
	post->member	= wd_user_is_member(user);
	post->identity	= wi_retain(wd_user_identity(user));
	
	if(!post->member || !post->identity)
		post->session = wi_retain(wd_user_session(user));
	
	return post;
}



/* Before the board is locked, as this can take long. Without the right to write there, nobody creates a file. */
static void wd_boards_add_files(wd_store_post_t *post, uint64_t number) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_board_t		*board;
	wi_boolean_t	result;
	
	if(!post->pictures)
		return;
	
	wd_server_lock_publishing();
	board	= wd_boards_board_with_number(number);
	result	= (board && board->is_public && (wd_board_access(board, user) & (WD_BOARD_START_TOPICS | WD_BOARD_REPLY)));
	wd_server_unlock_publishing();
	
	if(result)
		wd_pictures_add_files(post->pictures);
}



static uint32_t wd_boards_write(wd_store_post_t *post, wd_board_t *board) {
	uint32_t		code;
	
	code = wd_user_check_style(wd_users_user_for_thread(), post->style, post->text);
	
	if(code != 0)
		return code;
	
	/* it was public a moment ago */
	if(!board->is_public)
		wd_pictures_remove_files(post->pictures);
	
	post->board	= board->attributes->number;
	code		= wd_boards_code_for_result(wd_store_add_post(post));
	
	if(code == 0) {
		wd_pictures_were_stored(post->pictures);
		wd_boards_publish(board, wd_boards_new_post_message(post), 0);
	}
	
	return code;
}



#pragma mark -

uint32_t wd_boards_reply_topics(uint64_t number, wi_boolean_t by_last, uint64_t after, uint64_t before, wi_uinteger_t limit, wi_boolean_t from_start, wi_boolean_t *more) {
	wd_board_t			*board;
	wd_board_access_t	access;
	wi_array_t			*posts;
	uint32_t			code;
	
	wd_server_lock_publishing();
	code = wd_boards_find_board(number, &board, &access);
	wd_server_unlock_publishing();
	
	if(code != 0)
		return code;
	
	posts = wd_store_topics(number, wd_boards_identity_of_reader(), by_last, after, before, limit, from_start, more);
	
	return wd_boards_reply_posts(posts, number);
}



uint32_t wd_boards_reply_entries(uint64_t number, uint64_t after, uint64_t before, wi_uinteger_t limit, wi_boolean_t from_start, wi_boolean_t *more) {
	wd_store_post_t		*topic;
	wd_board_t			*board;
	wd_board_access_t	access;
	wi_array_t			*posts;
	uint32_t			code;
	
	wd_server_lock_publishing();
	code = wd_boards_find_topic(number, &topic, &board, &access);
	wd_server_unlock_publishing();
	
	if(code != 0)
		return code;
	
	posts = wd_store_posts_of_topic(number, wd_boards_identity_of_reader(), after, before, limit, from_start, more);
	
	return wd_boards_reply_posts(posts, topic->board);
}



/* Only members have unread entries */
static wi_string_t * wd_boards_identity_of_reader(void) {
	wd_user_t		*user = wd_users_user_for_thread();
	
	return wd_user_is_member(user) ? wd_user_identity(user) : NULL;
}



/* The access can be gone since the entries were read, also while the user is slow to receive them */
static uint32_t wd_boards_reply_posts(wi_array_t *posts, uint64_t number) {
	wd_user_t			*user = wd_users_user_for_thread();
	wi_enumerator_t		*enumerator;
	wd_store_post_t		*post;
	wd_board_t			*board;
	wd_board_access_t	access;
	wd_message_t		*message;
	uint32_t			code = 0;
	
	if(!posts)
		return 500;
	
	enumerator = wi_array_data_enumerator(posts);
	
	while(code == 0 && (post = wi_enumerator_next_data(enumerator))) {
		message = wd_boards_post_message(350, post);
		
		if(post->reply == 0) {
			if(wd_boards_identity_of_reader())
				wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("unread=%llu"), post->unread);
			
			if(post->replies > 0 && post->last_nick) {
				wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("last-nick=%@"), post->last_nick);
				wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("last-time=%@"), wi_time_interval_rfc3339_string(post->last_time));
			}
		}
		
		wd_user_wait_for_output(user);
		wd_server_lock_publishing();
		
		code = wd_boards_find_board(number, &board, &access);
		
		if(code == 0) {
			if(wd_reactions_add_to_message(message, post->number))
				wd_sreply_message(user, message);
			else
				code = 500;
		}
		
		wd_server_unlock_publishing();
	}
	
	return code;
}



/* Returns false if there is no such entry for the user. Without a title, it stays as it is. */
wi_boolean_t wd_boards_edit_entry(uint64_t number, wi_string_t *text, wi_string_t *style, wi_string_t *title, uint32_t *code) {
	wd_user_t			*user = wd_users_user_for_thread();
	wi_array_t			*pictures;
	wd_store_post_t		*post;
	wd_board_t			*board;
	wd_board_access_t	access;
	wi_boolean_t		news = false;
	
	wd_server_lock_publishing();
	
	*code = wd_boards_find_post(number, &post, &board, &access);
	
	if(*code != 0) {
		wd_server_unlock_publishing();
		
		return false;
	}
	
	if(post->deleted)
		*code = 540;
	else if(!wd_boards_post_is_from_user(post, user))
		*code = 516;
	else
		*code = wd_user_check_style(user, style, text);
	
	if(*code == 0) {
		pictures = wi_retain(wd_pictures_by_removing_deleted(post->pictures));
		wi_release(post->pictures);
		post->pictures = pictures;
		
		/* only pictures can do without a text */
		if(wi_string_length(text) == 0 && !pictures)
			*code = 542;
	}
	
	if(*code == 0) {
		wi_release(post->text);
		wi_release(post->style);
		post->text		= wi_retain(text);
		post->style		= wi_retain(style);
		post->edited	= time(NULL);
		
		if(title && post->reply == 0) {
			wi_release(post->title);
			post->title = (wi_string_length(title) > 0) ? wi_retain(title) : NULL;
		}
		
		*code = wd_boards_code_for_result(wd_store_edit_post(post));
	}
	
	if(*code == 0) {
		wd_boards_publish(board, wd_boards_post_message(353, post), WD_FEATURE_CHANGE);
		
		if(board->attributes->news && post->reply == 0) {
			wd_news_have_changed();
			news = true;
		}
	}
	
	wd_server_unlock_publishing();
	
	if(news)
		wd_news_write_file();
	
	return true;
}



/* The same, with all replies if the whole tree is to be deleted */
wi_boolean_t wd_boards_delete_entry(uint64_t number, wi_boolean_t tree, uint32_t *code) {
	wd_user_t			*user = wd_users_user_for_thread();
	wd_store_post_t		*post;
	wd_board_t			*board;
	wd_board_access_t	access;
	wi_string_t			*name;
	wi_boolean_t		news = false;
	
	wd_server_lock_publishing();
	
	*code = wd_boards_find_post(number, &post, &board, &access);
	
	if(*code != 0) {
		wd_server_unlock_publishing();
		
		return false;
	}
	
	if(tree ? (post->reply > 0) : post->deleted)
		*code = 540;
	else if(!(wd_user_rights(user) & WD_RIGHT_MODERATE) && (tree || !wd_boards_post_is_from_user(post, user)))
		*code = 516;
	else
		*code = tree ? wd_boards_delete_topic(post, board) : wd_boards_delete_post(post, board);
	
	name = wd_boards_name(post->board);
	
	if(*code == 0 && board->attributes->news && post->reply == 0) {
		wd_news_have_changed();
		news = true;
	}
	
	wd_server_unlock_publishing();
	
	if(news)
		wd_news_write_file();
	
	if(*code == 0 && (tree || !wd_boards_post_is_from_user(post, user)))
		wd_events_add_deleted_entry(post->login, post->nick, post->board, name);
	
	return true;
}



static uint32_t wd_boards_delete_topic(wd_store_post_t *post, wd_board_t *board) {
	wd_store_result_t	result;
	
	result = wd_store_delete_topic(post->number);
	
	if(result == WD_STORE_DONE)
		wd_boards_publish(board, wd_boards_removal_message(post), WD_FEATURE_CHANGE);
	
	return wd_boards_code_for_result(result);
}



static uint32_t wd_boards_delete_post(wd_store_post_t *post, wd_board_t *board) {
	wi_enumerator_t		*enumerator;
	wi_array_t			*posts;
	wd_store_post_t		*changed_post;
	wd_store_result_t	result;
	
	posts = wd_store_delete_post(post->number, &result);
	
	if(result == WD_STORE_DONE) {
		enumerator = wi_array_data_enumerator(posts);
		
		while((changed_post = wi_enumerator_next_data(enumerator))) {
			wd_boards_publish(board, changed_post->removed
				? wd_boards_removal_message(changed_post)
				: wd_boards_post_message(353, changed_post), WD_FEATURE_CHANGE);
		}
	}
	
	return wd_boards_code_for_result(result);
}



/* A part at a time, and announced at once for each board, which is then no longer among the others that have to be announced.
   Returns false if there may be some left. */
wi_boolean_t wd_boards_delete_entries_of_account(wi_string_t *identity, wi_mutable_array_t *reacted_boards) {
	wi_mutable_array_t	*changed_boards;
	wi_array_t			*numbers;
	wi_number_t			*number;
	wi_pool_t			*pool;
	wi_uinteger_t		i, count;
	wi_boolean_t		result;
	
	changed_boards	= wi_mutable_array();
	pool			= wi_pool_init(wi_pool_alloc());
	
	do {
		wd_server_lock_publishing();
		
		numbers	= wd_store_delete_posts_of_account(identity);
		result	= (numbers != NULL);
		count	= result ? wi_array_count(numbers) : 0;
		
		for(i = 0; i < count; i++) {
			number = WI_ARRAY(numbers, i);
			
			if(!wi_array_contains_data(changed_boards, number))
				wi_mutable_array_add_data(changed_boards, number);
			
			if((uint64_t) wi_number_int64(number) == wd_boards_news_board())
				wd_news_have_changed();
		}
		
		wd_server_unlock_publishing();
		
		wi_pool_drain(pool);
		
		if(count > 0)
			wi_thread_sleep(WD_STORE_PAUSE);
	} while(count > 0);
	
	wi_release(pool);
	
	wi_mutable_array_sort(changed_boards, wi_number_compare);
	
	wd_server_lock_publishing();
	
	for(i = 0; i < wi_array_count(changed_boards); i++) {
		number = WI_ARRAY(changed_boards, i);
		
		wd_boards_publish_out_of_date(wi_number_int64(number), WD_FEATURE_CHANGE);
		wi_mutable_array_remove_data(reacted_boards, number);
	}
	
	wd_server_unlock_publishing();
	
	wd_news_write_file();
	
	return result;
}



#pragma mark -

/* To all who can read the board, and know boards and this feature */
static void wd_boards_publish(wd_board_t *board, wd_message_t *message, wd_features_t feature) {
	wi_enumerator_t		*enumerator;
	wd_user_t			*user;
	
	feature		|= WD_FEATURE_BOARDS;
	enumerator	= wi_array_data_enumerator(wd_users_all_users());
	
	while((user = wi_enumerator_next_data(enumerator))) {
		if(wd_user_state(user) == WD_USER_LOGGED_IN && (wd_user_features(user) & feature) == feature && wd_board_access(board, user))
			wd_sreply_message(user, message);
	}
}



/* The same for a board that may be gone */
void wd_boards_publish_entry_message(uint64_t number, wd_message_t *message, wd_features_t feature) {
	wd_board_t		*board = wd_boards_board_with_number(number);
	
	if(board)
		wd_boards_publish(board, message, feature);
}



void wd_boards_publish_out_of_date(uint64_t number, wd_features_t feature) {
	wd_message_t	*message;
	
	message = wd_message_with_number(357);
	wd_message_add_field(message, WI_STR("b%llu"), number);
	wd_boards_publish_entry_message(number, message, feature);
}



/* Everybody gets the same, so what belongs to the account stays here */
static wd_message_t * wd_boards_post_message(uint32_t number, wd_store_post_t *post) {
	wd_message_t	*message;
	
	message = wd_message_with_number(number);
	wd_boards_add_place(message, post);
	wd_message_add_string(message, WI_STR("post"));
	wd_message_add_string(message, wi_time_interval_rfc3339_string(post->time));
	
	if(post->deleted) {
		wd_message_add_string(message, NULL);
		wd_message_add_string(message, NULL);
		wd_message_add_string(message, NULL);
	} else {
		wd_message_add_string(message, post->nick);
		wd_message_add_string(message, post->login);
		wd_message_add_string(message, post->text);
		wd_message_add_style(message, post->style);
		wd_pictures_add_to_message(message, post->pictures);
		
		if(post->identity || post->session)
			wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("member=%u"), post->member);
		
		if(post->title)
			wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("title=%@"), post->title);
		
		if(post->edited > 0)
			wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("edited=%@"), wi_time_interval_rfc3339_string(post->edited));
	}
	
	if(post->reply > 0)
		wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("reply=%llu"), post->reply);
	
	if(post->deleted)
		wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("deleted=1"));
	
	if(post->reply == 0 || (post->deleted && number == 353))
		wd_boards_add_counts(message, post);
	
	return message;
}



static wd_message_t * wd_boards_new_post_message(wd_store_post_t *post) {
	wd_message_t	*message;
	
	message = wd_boards_post_message(352, post);
	
	/* a client may not have the topic */
	if(post->reply > 0)
		wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("board=%llu"), post->board);
	
	return message;
}



static wd_message_t * wd_boards_removal_message(wd_store_post_t *post) {
	wd_message_t	*message;
	
	message = wd_message_with_number(354);
	wd_boards_add_place(message, post);
	
	if(post->reply > 0)
		wd_boards_add_counts(message, post);
	
	return message;
}



/* The conversation of the first entry is the board */
static void wd_boards_add_place(wd_message_t *message, wd_store_post_t *post) {
	if(post->reply == 0)
		wd_message_add_field(message, WI_STR("b%llu"), post->board);
	else
		wd_message_add_field(message, WI_STR("t%llu"), post->topic);
	
	wd_message_add_field(message, WI_STR("%llu"), post->number);
}



static void wd_boards_add_counts(wd_message_t *message, wd_store_post_t *post) {
	wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("replies=%llu"), post->replies);
	
	if(post->last > 0)
		wd_message_add_attribute(message, WD_FEATURE_BOARDS, WI_STR("last=%llu"), post->last);
}



#pragma mark -

uint32_t wd_boards_set_board_marker(uint64_t number, uint64_t entry) {
	return wd_boards_set_marker(number, 0, entry);
}



uint32_t wd_boards_set_topic_marker(uint64_t number, uint64_t entry) {
	return wd_boards_set_marker(0, number, entry);
}



static uint32_t wd_boards_set_marker(uint64_t board_number, uint64_t topic_number, uint64_t entry) {
	wi_enumerator_t		*enumerator;
	wd_user_t			*user = wd_users_user_for_thread(), *other_user;
	wi_string_t			*identity = wd_user_identity(user), *conversation;
	wd_store_post_t		*topic;
	wd_board_t			*board;
	wd_board_access_t	access;
	wd_message_t		*message;
	wd_store_result_t	result;
	uint64_t			unread;
	uint32_t			code;
	
	wd_server_lock_publishing();
	
	code = topic_number ? wd_boards_find_topic(topic_number, &topic, &board, &access) : wd_boards_find_board(board_number, &board, &access);
	
	if(code == 0 && !wd_user_is_member(user))
		code = 516;
	
	if(code == 0 && !identity)
		code = 500;
	
	if(code == 0) {
		result	= topic_number ? wd_store_set_topic_marker(identity, topic_number, &entry) : wd_store_set_board_marker(identity, board_number, &entry);
		code	= (result == WD_STORE_FAILED) ? 500 : 0;
		
		if(result == WD_STORE_DONE &&
		   (topic_number ? wd_store_count_unread_in_topic(identity, topic_number, &unread) : wd_store_count_unread_on_board(identity, board_number, &unread))) {
			conversation	= topic_number ? wi_string_with_format(WI_STR("t%llu"), topic_number) : wi_string_with_format(WI_STR("b%llu"), board_number);
			message			= wd_boards_marker_message(conversation, entry, unread);
			enumerator		= wi_array_data_enumerator(wd_users_all_users());
			
			while((other_user = wi_enumerator_next_data(enumerator))) {
				if(other_user != user && wd_user_state(other_user) == WD_USER_LOGGED_IN && (wd_user_features(other_user) & WD_FEATURE_BOARDS) &&
				   wd_user_is_member(other_user) && wi_is_equal(wd_user_identity(other_user), identity) && wd_board_access(board, other_user))
					wd_sreply_message(other_user, message);
			}
		}
	}
	
	wd_server_unlock_publishing();
	
	return code;
}



/* Of the boards; those of the topics are only announced when they change */
uint32_t wd_boards_reply_markers(void) {
	return wd_boards_reply_for_each_board(wd_boards_marker_list_message);
}



static wd_message_t * wd_boards_marker_list_message(wd_board_t *board, wd_user_t *user) {
	uint64_t		number = board->attributes->number, entry, unread;
	
	if(!wd_store_board_marker(wd_user_identity(user), number, &entry) || !wd_store_count_unread_on_board(wd_user_identity(user), number, &unread))
		return NULL;
	
	return wd_boards_marker_message(wi_string_with_format(WI_STR("b%llu"), number), entry, unread);
}



static wd_message_t * wd_boards_marker_message(wi_string_t *conversation, uint64_t entry, uint64_t unread) {
	wd_message_t	*message;
	
	message = wd_message_with_number(356);
	wd_message_add_string(message, conversation);
	wd_message_add_field(message, WI_STR("%llu"), entry);
	wd_message_add_field(message, WI_STR("%llu"), unread);
	
	return message;
}



#pragma mark -

static wd_board_t * wd_boards_linked_board(void) {
	wi_enumerator_t		*enumerator;
	wd_board_t			*board;
	
	enumerator = wi_array_data_enumerator(wd_boards);
	
	while((board = wi_enumerator_next_data(enumerator))) {
		if(board->attributes->news)
			return board;
	}
	
	return NULL;
}



/* Returns 0 if there is none. Must be called with the publishing lock held, as the following. */
uint64_t wd_boards_news_board(void) {
	wd_board_t		*board = wd_boards_linked_board();
	
	return board ? board->attributes->number : 0;
}



/* The first one of all, whose topics are the posts */
wd_store_result_t wd_boards_add_news_board(wi_array_t *posts, wi_array_t *keys) {
	wd_board_t				*board;
	wd_store_result_t		result;
	wd_boards_changes_t		changes = wd_boards_no_changes;
	
	changes.name	= WI_STR(WD_BOARDS_NEWS_NAME);
	changes.news	= true;
	board			= wd_boards_board_with_attributes(wd_boards_attributes_by_changing(NULL, &changes));
	result			= wd_store_add_board(board->attributes, wi_array(), posts, keys);
	
	if(result == WD_STORE_DONE) {
		wi_mutable_array_add_data(wd_boards, board);
		wi_mutable_array_sort(wd_boards, wd_boards_compare_boards);
		wd_boards_announce_board(board, 0);
	}
	
	return result;
}



/* Those that have come into the news in another way. If there are very many, clients are told to read the board again. */
void wd_boards_publish_news_posts(wi_array_t *posts) {
	wi_enumerator_t		*enumerator;
	wd_board_t			*board = wd_boards_linked_board();
	wd_store_post_t		*post;
	
	if(wi_array_count(posts) > WD_BOARDS_MAX_ANNOUNCEMENTS) {
		wd_boards_announce_board(board, 0);
		wd_boards_publish_out_of_date(board->attributes->number, WD_FEATURE_CHANGE);
		
		return;
	}
	
	enumerator = wi_array_data_enumerator(posts);
	
	while((post = wi_enumerator_next_data(enumerator)))
		wd_boards_publish(board, wd_boards_new_post_message(post), 0);
}
