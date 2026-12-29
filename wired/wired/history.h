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

#ifndef WD_HISTORY_H
#define WD_HISTORY_H 1

#include <wired/wired.h>

#include "store.h"
#include "users.h"

/* What clients of Wired 1.2 can do with the public chat after it was said: read, edit and delete it, and remember how far
   it was read. Functions for a command return 0 or the number of the error. */

/* the only conversation that has entries so far */
#define WD_HISTORY_CHAT					"c1"

/* entries before the login for those who may not read all, seconds in which own ones can be changed, and entries that a
   client can request at the same time */
#define WD_HISTORY_LATEST				25
#define WD_HISTORY_EDIT_TIME			900
#define WD_HISTORY_LIMIT				50
#define WD_HISTORY_MAX_LIMIT			200

/* the most lines of an entry, and of a message in a private chat */
#define WD_HISTORY_LINES				100


void									wd_history_init(void);
void									wd_history_schedule(void);
void									wd_history_apply_settings(void);
void									wd_history_update(void);

int64_t									wd_history_time(void);
int64_t									wd_history_edit_time(void);

void									wd_history_begin_session(wd_user_t *);
void									wd_history_change_session(wd_user_t *, wd_rights_t);
wi_boolean_t							wd_history_user_can_read_entry(wd_user_t *, uint64_t);

uint32_t								wd_history_check_entry(uint64_t);
uint32_t								wd_history_check_reply(uint64_t);
wd_store_entry_t *						wd_history_entry(wd_store_entry_type_t, wi_string_t *, wi_string_t *);

uint32_t								wd_history_reply_entries(uint64_t, uint64_t, wi_uinteger_t, wi_boolean_t, wi_boolean_t *);
uint32_t								wd_history_edit_entry(uint64_t, wi_string_t *, wi_string_t *);
uint32_t								wd_history_delete_entry(uint64_t);
wi_boolean_t							wd_history_delete_entries_of_account(wi_string_t *, wi_mutable_array_t *);
void									wd_history_publish_out_of_date(wd_features_t);
uint32_t								wd_history_set_marker(uint64_t);
uint32_t								wd_history_reply_markers(void);

#endif /* WD_HISTORY_H */
