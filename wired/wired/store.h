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

#ifndef WD_STORE_H
#define WD_STORE_H 1

#include <wired/wired.h>

/* What the server keeps apart from the files of Wired 1.1. Every operation is a single step, and fails without having
   changed anything if the store can't be used at the moment. The server goes on then, with less. */

enum _wd_store_type {
	WD_STORE_USER						= 1,
	WD_STORE_GROUP						= 2
};
typedef enum _wd_store_type				wd_store_type_t;

enum _wd_store_state {
	WD_STORE_UNAVAILABLE				= 0,
	WD_STORE_UNKNOWN,
	WD_STORE_KNOWN,
	WD_STORE_DELETED
};
typedef enum _wd_store_state			wd_store_state_t;

struct _wd_store_account {
	wi_string_t							*identity;
	wi_string_t							*name;
	
	/* what this and later versions have added to the line, without the identity */
	wi_string_t							*fields;
};
typedef struct _wd_store_account		wd_store_account_t;

enum _wd_store_result {
	WD_STORE_FAILED						= 0,
	WD_STORE_DONE,
	WD_STORE_NOT_FOUND,
	
	/* the sender has no room left for so much */
	WD_STORE_NO_ROOM
};
typedef enum _wd_store_result			wd_store_result_t;

enum _wd_store_entry_type {
	WD_STORE_SAY						= 1,
	WD_STORE_ME							= 2,
	WD_STORE_TOPIC						= 3
};
typedef enum _wd_store_entry_type		wd_store_entry_type_t;

/* A line of the public chat, or a topic of it */
struct _wd_store_entry {
	wi_runtime_base_t					base;
	
	/* 0 if it was not stored */
	uint64_t							number;
	
	wd_store_entry_type_t				type;
	int64_t								time;
	wi_string_t							*nick;
	wi_string_t							*login;
	wi_string_t							*text;
	
	/* the formatting of the text, or NULL */
	wi_string_t							*style;
	
	wi_boolean_t						member;
	
	/* of the account, and of the connection if the account does not tell who the author is */
	wi_string_t							*identity;
	wi_string_t							*session;
	
	/* what the entries of a guest are counted for, and what users with the privilege see with a topic */
	wi_string_t							*address;
	
	/* 0 if it was not edited */
	int64_t								edited;
};
typedef struct _wd_store_entry			wd_store_entry_t;

/* An invitation that is not used up. The code itself is known only to those who have it. */
struct _wd_store_code {
	wi_runtime_base_t					base;
	
	uint64_t							number;
	wi_string_t							*hash;
	
	/* the identity of an account */
	wi_string_t							*creator;
	
	int64_t								created;
	int64_t								expires;
	wi_string_t							*note;
};
typedef struct _wd_store_code			wd_store_code_t;

/* A message to those who run the server */
struct _wd_store_page {
	wi_runtime_base_t					base;
	
	uint64_t							number;
	int64_t								time;
	
	/* an identity, or the address of a guest, only to count the pages */
	wi_string_t							*sender;
	
	wi_string_t							*nick;
	wi_string_t							*login;
	wi_string_t							*text;
	wi_boolean_t						member;
};
typedef struct _wd_store_page			wd_store_page_t;


void									wd_store_init(void);
void									wd_store_open(wi_string_t *);
void									wd_store_close(void);

wi_boolean_t							wd_store_is_available(void);
wi_string_t *							wd_store_identifier(void);
wi_string_t *							wd_store_last_identifier(void);

wd_store_state_t						wd_store_account_state(wd_store_type_t, wi_string_t *, wi_string_t **);
wi_boolean_t							wd_store_set_accounts(wd_store_type_t, const wd_store_account_t *, wi_uinteger_t);
wi_boolean_t							wd_store_delete_account(wd_store_type_t, wi_string_t *);
wi_boolean_t							wd_store_set_login_time(wi_string_t *);

void									wd_store_set_history_limits(int64_t, int64_t);
wd_store_entry_t *						wd_store_entry_with_type(wd_store_entry_type_t);
wd_store_result_t						wd_store_add_entry(wd_store_entry_t *);
wd_store_result_t						wd_store_edit_entry(wd_store_entry_t *);
wd_store_result_t						wd_store_delete_entry(uint64_t, wd_store_entry_t *);
wd_store_result_t						wd_store_delete_entries_of_account(wi_string_t *, wd_store_entry_t *);
wi_boolean_t							wd_store_expire_entries(void);

wd_store_entry_t *						wd_store_entry(uint64_t, wd_store_result_t *);
wd_store_entry_t *						wd_store_topic(wd_store_result_t *);
wi_array_t *							wd_store_entries(uint64_t, uint64_t, wi_uinteger_t, wi_boolean_t, wi_boolean_t *);
wi_boolean_t							wd_store_highest_number(uint64_t *);
wi_boolean_t							wd_store_number_of_latest(wi_uinteger_t, uint64_t *);

wd_store_result_t						wd_store_set_marker(wi_string_t *, wi_string_t *, uint64_t *);
wi_boolean_t							wd_store_marker(wi_string_t *, wi_string_t *, uint64_t *);
wi_boolean_t							wd_store_count_unread(wi_string_t *, uint64_t, uint64_t *);

wd_store_code_t *						wd_store_code(void);
wd_store_result_t						wd_store_add_code(wd_store_code_t *, wi_uinteger_t);
wi_array_t *							wd_store_codes(wi_string_t *);
wd_store_code_t *						wd_store_code_with_number(uint64_t, wd_store_result_t *);
wd_store_code_t *						wd_store_code_with_hash(wi_string_t *, wd_store_result_t *);
wd_store_result_t						wd_store_delete_code(uint64_t);
wd_store_result_t						wd_store_reserve_code(uint64_t, wi_string_t *);
wd_store_result_t						wd_store_release_code(wi_string_t *);
wi_boolean_t							wd_store_use_code(wi_string_t *, wi_string_t *);
wi_array_t *							wd_store_reservations(void);
wi_boolean_t							wd_store_expire_codes(void);
wi_string_t *							wd_store_inviter(wi_string_t *);
wd_store_result_t						wd_store_find_login_in_entries(wi_string_t *);

wd_store_page_t *						wd_store_page(void);
wd_store_result_t						wd_store_add_page(wd_store_page_t *, wi_uinteger_t, wi_uinteger_t);
wi_array_t *							wd_store_pages(void);
wd_store_result_t						wd_store_delete_page(uint64_t);

#endif /* WD_STORE_H */
