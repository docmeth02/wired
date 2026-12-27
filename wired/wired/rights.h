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

#ifndef WD_RIGHTS_H
#define WD_RIGHTS_H 1

#include <wired/wired.h>

#include "accounts.h"

/* What an account may do beyond Wired 1.1, whose privileges have fixed positions. Rights have names, and are derived from
   the privileges as long as they are not set. */

enum _wd_rights {
	WD_RIGHT_INVITE						= (1 << 0),
	WD_RIGHT_APPROVE_ACCOUNTS			= (1 << 1),
	WD_RIGHT_CHANGE_PASSWORD			= (1 << 2),
	WD_RIGHT_PAGE_SYSOP					= (1 << 3),
	WD_RIGHT_ANSWER_PAGES				= (1 << 4),
	WD_RIGHT_READ_HISTORY				= (1 << 5),
	WD_RIGHT_READ_LATEST				= (1 << 6),
	WD_RIGHT_STYLE_TEXT					= (1 << 7),
	WD_RIGHT_EDIT_PROFILE				= (1 << 8),
	WD_RIGHT_READ_CONNECTS				= (1 << 9),
	WD_RIGHT_MANAGE_BOARDS				= (1 << 10),
	WD_RIGHT_MODERATE					= (1 << 11),
	WD_RIGHT_SEND_PICTURES				= (1 << 12),
	WD_RIGHT_REACT						= (1 << 13),
	WD_RIGHT_READ_BOARDS				= (1 << 14),
	WD_RIGHT_START_TOPICS				= (1 << 15),
	WD_RIGHT_WRITE_REPLIES				= (1 << 16)
};


wd_rights_t							wd_rights_for_account(wd_account_t *, wi_boolean_t);
wi_string_t *						wd_rights_names(wd_rights_t);

#endif /* WD_RIGHTS_H */
