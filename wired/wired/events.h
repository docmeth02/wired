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

#ifndef WD_EVENTS_H
#define WD_EVENTS_H 1

#include <wired/wired.h>

#include "store.h"
#include "users.h"

/* What somebody did to the server or to others. It never records who was there, or a text that somebody has written. */

#define WD_EVENTS_LIMIT				50
#define WD_EVENTS_MAX_LIMIT			200
#define WD_EVENTS_SEARCH_LIMIT		200

#define WD_EVENTS_TEXT_LIMIT		1000

/* no file can have a longer path, but a comment can be set for one that does not exist */
#define WD_EVENTS_PATH_LIMIT		4096


void							wd_events_init(void);
void							wd_events_schedule(void);
void							wd_events_apply_settings(void);
void							wd_events_update(void);

wd_store_event_t *				wd_events_event(const char *, wd_user_t *);
void							wd_events_set_user(wd_store_event_t *, wi_string_t *, wi_string_t *);
void							wd_events_set_ip(wd_store_event_t *, wi_string_t *);
void							wd_events_set_subject(wd_store_event_t *, wi_string_t *);
void							wd_events_set_text(wd_store_event_t *, wi_string_t *);
void							wd_events_set_values(wd_store_event_t *, wi_string_t *, wi_string_t *);
void							wd_events_set_paths(wd_store_event_t *, wd_user_t *, wi_string_t *, wi_string_t *);

void							wd_events_add(wd_store_event_t *);
void							wd_events_add_failed_login(wi_string_t *, wi_string_t *);
void							wd_events_add_registration(wi_string_t *, wi_string_t *, uint64_t);
void							wd_events_add_deleted_entry(wi_string_t *, wi_string_t *, uint64_t, wi_string_t *);
void							wd_events_add_upload(wd_user_t *, wi_string_t *, wi_file_offset_t, wi_boolean_t);
void							wd_events_add_with_user(const char *, wi_string_t *);
void							wd_events_add_with_subject(const char *, wi_string_t *);
void							wd_events_add_with_board(const char *, uint64_t, wi_string_t *);
void							wd_events_add_with_code(const char *, uint64_t);
void							wd_events_add_with_paths(const char *, wi_string_t *, wi_string_t *);

uint32_t						wd_events_reply(uint64_t, uint64_t, wi_uinteger_t, wi_boolean_t, wi_string_t *, wi_string_t *, wi_string_t *, wi_boolean_t *);

#endif /* WD_EVENTS_H */
