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


void									wd_store_init(void);
void									wd_store_open(wi_string_t *);
void									wd_store_close(void);

wi_string_t *							wd_store_identifier(void);

wd_store_state_t						wd_store_account_state(wd_store_type_t, wi_string_t *, wi_string_t **);
wi_boolean_t							wd_store_set_accounts(wd_store_type_t, const wd_store_account_t *, wi_uinteger_t);
wi_boolean_t							wd_store_delete_account(wd_store_type_t, wi_string_t *);
wi_boolean_t							wd_store_set_login_time(wi_string_t *);

#endif /* WD_STORE_H */
