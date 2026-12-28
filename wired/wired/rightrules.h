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

#ifndef WD_RIGHTRULES_H
#define WD_RIGHTRULES_H 1

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* What an account may do beyond Wired 1.1, whose privileges have fixed positions. Rights have names, and are derived from
   the privileges as long as they are not set. Wired Classic Server.app uses this file as well, so it must not depend on
   libwired. */

enum _wd_rights {
	WD_RIGHT_INVITE						= (1 << 0),
	WD_RIGHT_APPROVE_ACCOUNTS			= (1 << 1),
	WD_RIGHT_CHANGE_PASSWORD			= (1 << 2),
	WD_RIGHT_PAGE_SYSOP					= (1 << 3),
	WD_RIGHT_ANSWER_PAGES				= (1 << 4),
	WD_RIGHT_READ_HISTORY				= (1 << 5),
	WD_RIGHT_READ_LATEST				= (1 << 6),
	WD_RIGHT_STYLE_TEXT					= (1 << 7),
	WD_RIGHT_MODERATE					= (1 << 8),
	WD_RIGHT_READ_BOARDS				= (1 << 9),
	WD_RIGHT_START_TOPICS				= (1 << 10),
	WD_RIGHT_WRITE_REPLIES				= (1 << 11),
	WD_RIGHT_MANAGE_BOARDS				= (1 << 12),
	WD_RIGHT_REACT						= (1 << 13),
	WD_RIGHT_EDIT_PROFILE				= (1 << 14),
	WD_RIGHT_READ_CONNECTS				= (1 << 15),
	WD_RIGHT_SEND_PICTURES				= (1 << 16),
	WD_RIGHT_HIDE_ACTIVITY				= (1 << 17),
	WD_RIGHT_CHANGE_SETTINGS			= (1 << 18),
	WD_RIGHT_READ_EVENTS				= (1 << 19)
};

/* Nobody can do more with these, so whoever edits accounts can give them without having them */
#define WD_RIGHTS_WITHOUT_POWER		WD_RIGHT_HIDE_ACTIVITY

/* Guests never have these, even if they are set */
#define WD_RIGHTS_OF_MEMBERS		(WD_RIGHT_CHANGE_SETTINGS | WD_RIGHT_READ_EVENTS)

/* what gives a right that is not set */
enum _wd_right_source {
	WD_RIGHT_FROM_NOBODY,
	WD_RIGHT_FROM_EVERYBODY,
	WD_RIGHT_FROM_MEMBERS,
	WD_RIGHT_FROM_CLEAR_NEWS,
	WD_RIGHT_FROM_CREATE_ACCOUNTS,
	WD_RIGHT_FROM_EDIT_ACCOUNTS,
	WD_RIGHT_FROM_KICK_OR_BAN_USERS,
	
	/* both of these privileges together */
	WD_RIGHT_FROM_EDIT_ACCOUNTS_AND_ELEVATE_PRIVILEGES
};
typedef enum _wd_right_source		wd_right_source_t;

struct _wd_right_rule {
	const char						*name;
	uint32_t						right;
	wd_right_source_t				source;
};
typedef struct _wd_right_rule		wd_right_rule_t;

struct _wd_right_privileges {
	bool							clear_news;
	bool							create_accounts;
	bool							edit_accounts;
	bool							elevate_privileges;
	bool							kick_users;
	bool							ban_users;
};
typedef struct _wd_right_privileges	wd_right_privileges_t;

enum _wd_right_setting {
	WD_RIGHT_MALFORMED				= -2,
	WD_RIGHT_DERIVED				= -1,
	WD_RIGHT_DENIED					= 0,
	WD_RIGHT_GIVEN					= 1
};
typedef enum _wd_right_setting		wd_right_setting_t;

/* a part of the settings, which are separated by spaces */
struct _wd_right_item {
	const char						*string;
	size_t							length;
	
	/* of the name, with which the string begins */
	size_t							name_length;
	
	wd_right_setting_t				setting;
};
typedef struct _wd_right_item		wd_right_item_t;


#define WD_RIGHT_RULES_COUNT		20

extern const wd_right_rule_t		wd_right_rules[WD_RIGHT_RULES_COUNT];


bool								wd_right_is_derived(const wd_right_rule_t *, const wd_right_privileges_t *, bool);

bool								wd_right_read_item(const char **, wd_right_item_t *);
bool								wd_right_item_has_name(const wd_right_item_t *, const char *, size_t);
wd_right_setting_t					wd_right_setting(const char *, const char *);
char *								wd_right_settings_by_setting(const char *, const char *, wd_right_setting_t);

#endif /* WD_RIGHTRULES_H */
