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

#ifndef WD_RATELIMITS_H
#define WD_RATELIMITS_H 1

#include <wired/wired.h>

#include "users.h"

/* commands that are counted together */
enum _wd_ratelimit {
	WD_RATELIMIT_ENTRIES				= 0,
	WD_RATELIMIT_CHANGES,
	WD_RATELIMIT_REACTIONS,
	WD_RATELIMIT_MARKERS,
	WD_RATELIMIT_REGISTRATIONS,
	WD_RATELIMIT_ALL_REGISTRATIONS,
	WD_RATELIMIT_PASSWORDS,
	WD_RATELIMIT_CODES,
	WD_RATELIMIT_PAGES,
	WD_RATELIMIT_WRITES,
	WD_RATELIMIT_ATTACHMENTS,
	
	/* counts kilobytes */
	WD_RATELIMIT_ATTACHED_SIZE,
	WD_RATELIMIT_PICTURES,
	WD_RATELIMIT_ADMINISTRATION,
	WD_RATELIMIT_SETTINGS
};
typedef enum _wd_ratelimit				wd_ratelimit_t;


void									wd_ratelimits_init(void);

wi_boolean_t							wd_ratelimits_count(wd_ratelimit_t, wd_user_t *, wi_uinteger_t *);
wi_boolean_t							wd_ratelimits_count_amount(wd_ratelimit_t, wd_user_t *, wi_uinteger_t, wi_uinteger_t *);
wi_boolean_t							wd_ratelimits_check(wd_ratelimit_t, wd_user_t *, wi_uinteger_t *);

#endif /* WD_RATELIMITS_H */
