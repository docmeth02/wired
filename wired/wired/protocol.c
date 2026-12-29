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

#include <stdlib.h>
#include <string.h>
#include <wired/wired.h>

#include "protocol.h"

/* This file is also part of the tests, so it must not depend on other parts of wired */

#define WD_PROTOCOL_FIELD_SEPARATOR		'\34'


struct _wd_protocol_message {
	uint32_t							number;
	wi_uinteger_t						fields;
	
	/* names of files, or posts that somebody has written into the news file, can contain separators */
	wi_boolean_t						open;
};
typedef struct _wd_protocol_message		wd_protocol_message_t;


static int								wd_protocol_compare_messages(const void *, const void *);


/* All messages of Wired 1.1. This table is complete: what is new belongs to extended sessions, and never comes here. */
static const wd_protocol_message_t		wd_protocol_plain_messages[] = {
	{ 200,	7,	false },
	{ 201,	1,	false },
	{ 202,	1,	false },
	{ 203,	1,	false },
	{ 300,	3,	false },
	{ 301,	3,	false },
	{ 302,	11,	false },
	{ 303,	2,	false },
	{ 304,	6,	false },
	{ 305,	2,	false },
	{ 306,	3,	false },
	{ 307,	3,	false },
	{ 308,	17,	false },
	{ 309,	2,	false },
	{ 310,	11,	false },
	{ 311,	1,	false },
	{ 320,	3,	true },
	{ 321,	1,	false },
	{ 322,	3,	false },
	{ 330,	1,	false },
	{ 331,	2,	false },
	{ 332,	2,	false },
	{ 340,	2,	false },
	{ 341,	6,	false },
	{ 400,	3,	false },
	{ 401,	2,	false },
	{ 402,	7,	false },
	{ 410,	5,	true },
	{ 411,	2,	false },
	{ 420,	5,	true },
	{ 421,	1,	false },
	{ 500,	1,	false },
	{ 501,	1,	false },
	{ 503,	1,	false },
	{ 510,	1,	false },
	{ 511,	1,	false },
	{ 512,	1,	false },
	{ 513,	1,	false },
	{ 514,	1,	false },
	{ 515,	1,	false },
	{ 516,	1,	false },
	{ 520,	1,	false },
	{ 521,	1,	false },
	{ 522,	1,	false },
	{ 523,	1,	false },
	{ 600,	26,	false },
	{ 601,	24,	false },
	{ 602,	23,	false },
	{ 610,	1,	false },
	{ 611,	1,	false },
	{ 620,	1,	false },
	{ 621,	1,	false },
};


/* Whether a client of Wired 1.1 knows this message, and all of its fields */
wi_boolean_t wd_protocol_message_is_plain(uint32_t number, wi_string_t *message) {
	const wd_protocol_message_t		*plain_message;
	wd_protocol_message_t			key;
	const char						*p, *end;
	wi_uinteger_t					fields = 1;
	
	key.number		= number;
	plain_message	= bsearch(&key, wd_protocol_plain_messages, WI_ARRAY_SIZE(wd_protocol_plain_messages),
							  sizeof(wd_protocol_message_t), wd_protocol_compare_messages);
	
	if(!plain_message)
		return false;
	
	/* old posts may have fewer fields */
	if(plain_message->open)
		return true;
	
	p	= wi_string_cstring(message);
	end	= p + wi_string_length(message);
	
	while((p = memchr(p, WD_PROTOCOL_FIELD_SEPARATOR, end - p))) {
		fields++;
		p++;
	}
	
	return (fields == plain_message->fields);
}



static int wd_protocol_compare_messages(const void *a, const void *b) {
	return (int) ((const wd_protocol_message_t *) a)->number - (int) ((const wd_protocol_message_t *) b)->number;
}
