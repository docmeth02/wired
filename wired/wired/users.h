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

#ifndef WD_USERS_H
#define WD_USERS_H 1

#include <wired/wired.h>

#include "accounts.h"


enum _wd_user_state {
	WD_USER_CONNECTED					= 0,
	WD_USER_SAID_HELLO,
	WD_USER_GAVE_USER,
	WD_USER_LOGGED_IN,
	WD_USER_ACCOUNT_DELETED,
	WD_USER_DISCONNECTED
};
typedef enum _wd_user_state				wd_user_state_t;


typedef uint32_t						wd_uid_t;
typedef uint32_t						wd_icon_t;

/* What a session may receive beyond the messages of Wired 1.1. The capabilities that were granted, and whether anything
   was negotiated at all, never change. */
enum _wd_features {
	WD_FEATURE_EXTENDED					= (1 << 0),
	WD_FEATURE_ADDRESSES				= (1 << 1),
	WD_FEATURE_TRANSFERS				= (1 << 2),
	WD_FEATURE_ENTRIES					= (1 << 3),
	WD_FEATURE_CHANGE					= (1 << 4),
	WD_FEATURE_STYLE					= (1 << 5),
	WD_FEATURE_RIGHTS					= (1 << 6),
	WD_FEATURE_ACCOUNT					= (1 << 7),
	WD_FEATURE_PAGE						= (1 << 8),
	WD_FEATURE_BOARDS					= (1 << 9),
	
	/* version 2 of the changes: replies in the public chat, and reactions */
	WD_FEATURE_REPLIES					= (1 << 10),
	
	WD_FEATURE_PROFILE					= (1 << 11),
	WD_FEATURE_FILES					= (1 << 12),
	WD_FEATURE_APPLICATIONS				= (1 << 13),
	WD_FEATURE_PICTURES					= (1 << 14),
	
	/* can reach all files, which depends on the account */
	WD_FEATURE_ALL_FILES				= (1 << 15),
	
	WD_FEATURE_SETTINGS					= (1 << 16),
	WD_FEATURE_MONITOR					= (1 << 17),
	WD_FEATURE_EVENTS					= (1 << 18)
};
typedef uint32_t						wd_features_t;


typedef struct _wd_user					wd_user_t;


void									wd_users_init(void);
void									wd_users_schedule(void);

void									wd_users_add_user(wd_user_t *);
void									wd_users_remove_user(wd_user_t *);
void									wd_users_remove_all_users(void);
wi_array_t *							wd_users_all_users(void);
wi_boolean_t							wd_users_member_is_logged_in(wi_string_t *);
wd_user_t *								wd_users_user_with_uid(wd_uid_t);
void									wd_users_set_user_for_thread(wd_user_t *);
void									wd_users_unset_user_for_thread(void);
wd_user_t *								wd_users_user_for_thread(void);

wd_user_t *								wd_user_with_socket(wi_socket_t *);

void									wd_user_broadcast_status(wd_user_t *);
void									wd_user_publish_status(wd_user_t *);

wi_boolean_t							wd_user_start_output(wd_user_t *);
void									wd_user_finish_output(wd_user_t *);
void									wd_user_write(wd_user_t *, wi_string_t *, wi_boolean_t);
void									wd_user_wait_for_output(wd_user_t *);
void									wd_user_wait_for_recipients(wd_user_t *);
wi_boolean_t							wd_user_output_is_closed(wd_user_t *);

void									wd_user_set_state(wd_user_t *, wd_user_state_t);
wd_user_state_t							wd_user_state(wd_user_t *);
void									wd_user_set_icon(wd_user_t *, wd_icon_t);
wd_icon_t								wd_user_icon(wd_user_t *);
wi_boolean_t							wd_user_begin_negotiation(wd_user_t *);
void									wd_user_set_extension(wd_user_t *, wi_string_t *, wd_features_t);
wi_string_t *							wd_user_extension(wd_user_t *);
wd_features_t							wd_user_features(wd_user_t *);
void									wd_user_set_idle(wd_user_t *, wi_boolean_t);
wi_boolean_t							wd_user_is_idle(wd_user_t *);
void									wd_user_begin_session(wd_user_t *, wd_account_t *, wi_boolean_t);
void									wd_user_set_account(wd_user_t *, wd_account_t *);
wd_account_t *							wd_user_account(wd_user_t *);
wi_string_t *							wd_user_identity(wd_user_t *);
wi_string_t *							wd_user_session(wd_user_t *);
void									wd_user_set_first_entry(wd_user_t *, uint64_t);
uint64_t								wd_user_first_entry(wd_user_t *);
void									wd_user_set_lacks_latest_entries(wd_user_t *, wi_boolean_t);
wi_boolean_t							wd_user_lacks_latest_entries(wd_user_t *);
void									wd_user_set_board_access(wd_user_t *, uint64_t, uint32_t);
uint32_t								wd_user_board_access(wd_user_t *, uint64_t);
wi_boolean_t							wd_user_is_member(wd_user_t *);
wi_boolean_t							wd_user_is_admin(wd_user_t *);
wd_rights_t								wd_user_rights(wd_user_t *);
wi_string_t *							wd_user_sender(wd_user_t *);
uint32_t								wd_user_check_style(wd_user_t *, wi_string_t *, wi_string_t *);
void									wd_user_set_nick(wd_user_t *, wi_string_t *);
wi_string_t	*							wd_user_nick(wd_user_t *);
void									wd_user_set_login(wd_user_t *, wi_string_t *);
wi_string_t	*							wd_user_login(wd_user_t *);
void									wd_user_set_version(wd_user_t *, wi_string_t *);
wi_string_t	*							wd_user_version(wd_user_t *);
wi_string_t	*							wd_user_human_readable_version(wd_user_t *);
void									wd_user_set_status(wd_user_t *, wi_string_t *);
wi_string_t	*							wd_user_status(wd_user_t *);
void									wd_user_set_image(wd_user_t *, wi_string_t *);
wi_string_t	*							wd_user_image(wd_user_t *);
void									wd_user_restart_idle_time(wd_user_t *);
wi_time_interval_t						wd_user_idle_duration(wd_user_t *);
wi_time_interval_t						wd_user_idle_time(wd_user_t *);
void									wd_user_clear_downloads(wd_user_t *);
void									wd_user_increase_downloads(wd_user_t *);
void									wd_user_decrease_downloads(wd_user_t *);
wi_uinteger_t							wd_user_downloads(wd_user_t *);
void									wd_user_clear_uploads(wd_user_t *);
void									wd_user_increase_uploads(wd_user_t *);
void									wd_user_decrease_uploads(wd_user_t *);
wi_uinteger_t							wd_user_uploads(wd_user_t *);

wi_socket_t *							wd_user_socket(wd_user_t *);
wi_string_t *							wd_user_cipher_name(wd_user_t *);
wi_uinteger_t							wd_user_cipher_bits(wd_user_t *);
wd_uid_t								wd_user_uid(wd_user_t *);
wi_string_t *							wd_user_identifier(wd_user_t *);
void									wd_user_restart_login_time(wd_user_t *);
wi_time_interval_t						wd_user_login_duration(wd_user_t *);
wi_time_interval_t						wd_user_login_time(wd_user_t *);
wi_string_t	*							wd_user_ip(wd_user_t *);
wi_string_t	*							wd_user_host(wd_user_t *);
wi_mutable_array_t *					wd_user_transfers_queue(wd_user_t *);

#endif /* WD_USERS_H */
