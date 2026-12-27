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

#ifndef WD_BOARDS_H
#define WD_BOARDS_H 1

#include <wired/wired.h>

#include "accounts.h"
#include "messages.h"
#include "store.h"
#include "users.h"

/* Boards, their topics and the replies to them. All who may know something about a board have to be able to read it; to all
   others it is as if it did not exist. Functions for a command return 0 or the number of the error. */

#define WD_BOARDS_NAME_LIMIT			100
#define WD_BOARDS_ABOUT_LIMIT			1000
#define WD_BOARDS_TITLE_LIMIT			200
#define WD_BOARDS_ACCESS_LIMIT			32768
#define WD_BOARDS_MAX_POSITION			999999999


/* What a command changes. A string that is NULL and a number of WD_BOARDS_UNCHANGED stay as they are. */
struct _wd_boards_changes {
	wi_string_t							*name;
	wi_string_t							*about;
	wi_string_t							*access;
	int									closed;
	int									bulletin;
	int									news;
	int									position;
};
typedef struct _wd_boards_changes		wd_boards_changes_t;

#define WD_BOARDS_UNCHANGED				-1

extern const wd_boards_changes_t		wd_boards_no_changes;


void									wd_boards_init(void);
void									wd_boards_schedule(void);
wi_boolean_t							wd_boards_load(void);
void									wd_boards_forget_account(wd_store_type_t, wi_string_t *);
void									wd_boards_update(void);

void									wd_boards_update_public(void);
wi_boolean_t							wd_boards_board_is_restricted(uint64_t);
wi_boolean_t							wd_boards_user_can_read(wd_user_t *, uint64_t);

void									wd_boards_begin_session(wd_user_t *);
void									wd_boards_change_session(wd_user_t *);
wi_boolean_t							wd_boards_compare_members(const wd_member_t *, const wd_member_t *, const wd_member_t *, wi_boolean_t *);

uint32_t								wd_boards_reply_boards(void);
uint32_t								wd_boards_create(wd_boards_changes_t *, uint64_t *);
uint32_t								wd_boards_edit(uint64_t, wd_boards_changes_t *);
uint32_t								wd_boards_delete(uint64_t);

uint32_t								wd_boards_start_topic(uint64_t, wi_string_t *, wi_string_t *, wi_array_t *, wi_string_t *, uint64_t *);
uint32_t								wd_boards_reply(uint64_t, uint64_t, wi_string_t *, wi_string_t *, wi_array_t *, uint64_t *);
uint32_t								wd_boards_reply_topics(uint64_t, wi_boolean_t, uint64_t, uint64_t, wi_uinteger_t, wi_boolean_t, wi_boolean_t *);
uint32_t								wd_boards_reply_entries(uint64_t, uint64_t, uint64_t, wi_uinteger_t, wi_boolean_t, wi_boolean_t *);
wi_boolean_t							wd_boards_edit_entry(uint64_t, wi_string_t *, wi_string_t *, wi_string_t *, uint32_t *);
wi_boolean_t							wd_boards_delete_entry(uint64_t, wi_boolean_t, uint32_t *);
wi_boolean_t							wd_boards_delete_entries_of_account(wi_string_t *, wi_mutable_array_t *);
uint32_t								wd_boards_check_entry(uint64_t, uint64_t *);
void									wd_boards_publish_entry_message(uint64_t, wd_message_t *, wd_features_t);
void									wd_boards_publish_out_of_date(uint64_t, wd_features_t);

uint32_t								wd_boards_set_board_marker(uint64_t, uint64_t);
uint32_t								wd_boards_set_topic_marker(uint64_t, uint64_t);
uint32_t								wd_boards_reply_markers(void);

wd_store_post_t *						wd_boards_post_from_user(wi_string_t *, wi_string_t *);
uint64_t								wd_boards_news_board(void);
wd_store_result_t						wd_boards_add_news_board(wi_array_t *, wi_array_t *);
void									wd_boards_publish_news_posts(wi_array_t *);

#endif /* WD_BOARDS_H */
