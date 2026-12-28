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

#include <stdlib.h>
#include <string.h>

#include "rightrules.h"

const wd_right_rule_t				wd_right_rules[WD_RIGHT_RULES_COUNT] = {
	{ "invite",				WD_RIGHT_INVITE,			WD_RIGHT_FROM_CREATE_ACCOUNTS },
	{ "approve-accounts",	WD_RIGHT_APPROVE_ACCOUNTS,	WD_RIGHT_FROM_CREATE_ACCOUNTS },
	{ "change-password",	WD_RIGHT_CHANGE_PASSWORD,	WD_RIGHT_FROM_EVERYBODY },
	{ "page-sysop",			WD_RIGHT_PAGE_SYSOP,		WD_RIGHT_FROM_EVERYBODY },
	{ "answer-pages",		WD_RIGHT_ANSWER_PAGES,		WD_RIGHT_FROM_KICK_OR_BAN_USERS },
	{ "read-history",		WD_RIGHT_READ_HISTORY,		WD_RIGHT_FROM_MEMBERS },
	{ "read-latest",		WD_RIGHT_READ_LATEST,		WD_RIGHT_FROM_EVERYBODY },
	{ "style-text",			WD_RIGHT_STYLE_TEXT,		WD_RIGHT_FROM_EVERYBODY },
	{ "moderate",			WD_RIGHT_MODERATE,			WD_RIGHT_FROM_CLEAR_NEWS },
	{ "react",				WD_RIGHT_REACT,				WD_RIGHT_FROM_EVERYBODY },
	{ "edit-profile",		WD_RIGHT_EDIT_PROFILE,		WD_RIGHT_FROM_EVERYBODY },
	{ "read-connects",		WD_RIGHT_READ_CONNECTS,		WD_RIGHT_FROM_MEMBERS },
	{ "read-boards",		WD_RIGHT_READ_BOARDS,		WD_RIGHT_FROM_EVERYBODY },
	{ "start-topics",		WD_RIGHT_START_TOPICS,		WD_RIGHT_FROM_MEMBERS },
	{ "write-replies",		WD_RIGHT_WRITE_REPLIES,		WD_RIGHT_FROM_MEMBERS },
	{ "manage-boards",		WD_RIGHT_MANAGE_BOARDS,		WD_RIGHT_FROM_EDIT_ACCOUNTS },
	{ "send-pictures",		WD_RIGHT_SEND_PICTURES,		WD_RIGHT_FROM_MEMBERS },
	{ "hide-activity",		WD_RIGHT_HIDE_ACTIVITY,		WD_RIGHT_FROM_NOBODY },
	{ "change-settings",	WD_RIGHT_CHANGE_SETTINGS,	WD_RIGHT_FROM_EDIT_ACCOUNTS_AND_ELEVATE_PRIVILEGES },
	{ "read-events",		WD_RIGHT_READ_EVENTS,		WD_RIGHT_FROM_EDIT_ACCOUNTS_AND_ELEVATE_PRIVILEGES }
};


bool wd_right_is_derived(const wd_right_rule_t *rule, const wd_right_privileges_t *privileges, bool member) {
	switch(rule->source) {
		case WD_RIGHT_FROM_NOBODY:				return false;
		case WD_RIGHT_FROM_EVERYBODY:			return true;
		case WD_RIGHT_FROM_MEMBERS:				return member;
		case WD_RIGHT_FROM_CLEAR_NEWS:			return privileges->clear_news;
		case WD_RIGHT_FROM_CREATE_ACCOUNTS:		return privileges->create_accounts;
		case WD_RIGHT_FROM_EDIT_ACCOUNTS:		return privileges->edit_accounts;
		case WD_RIGHT_FROM_KICK_OR_BAN_USERS:	return (privileges->kick_users || privileges->ban_users);
		
		case WD_RIGHT_FROM_EDIT_ACCOUNTS_AND_ELEVATE_PRIVILEGES:
			return (member && privileges->edit_accounts && privileges->elevate_privileges);
	}
	
	return false;
}



/* Reads "name=0", "name=1" or "name=", and moves the string behind it. What is malformed is left to newer versions.
   Returns false at the end. */
bool wd_right_read_item(const char **string, wd_right_item_t *item) {
	const char		*value;
	
	*string += strspn(*string, " ");
	
	item->string		= *string;
	item->length		= strcspn(*string, " ");
	item->name_length	= strspn(*string, "abcdefghijklmnopqrstuvwxyz0123456789-");
	item->setting		= WD_RIGHT_MALFORMED;
	
	value = *string + item->name_length;
	
	if(item->name_length > 0 && *value == '=') {
		if(item->length == item->name_length + 1)
			item->setting = WD_RIGHT_DERIVED;
		else if(item->length == item->name_length + 2 && (value[1] == '0' || value[1] == '1'))
			item->setting = (value[1] == '1') ? WD_RIGHT_GIVEN : WD_RIGHT_DENIED;
	}
	
	*string += item->length;
	
	return (item->length > 0);
}



bool wd_right_item_has_name(const wd_right_item_t *item, const char *name, size_t length) {
	return (item->setting != WD_RIGHT_MALFORMED && item->name_length == length && memcmp(item->string, name, length) == 0);
}



/* If there are several, the first one counts */
wd_right_setting_t wd_right_setting(const char *settings, const char *name) {
	wd_right_item_t		item;
	size_t				length = strlen(name);
	
	while(wd_right_read_item(&settings, &item)) {
		if(item.setting >= WD_RIGHT_DENIED && wd_right_item_has_name(&item, name, length))
			return item.setting;
	}
	
	return WD_RIGHT_DERIVED;
}



/* Keeps all others, also those that are unknown. The caller frees the result, which is NULL without memory. */
char * wd_right_settings_by_setting(const char *settings, const char *name, wd_right_setting_t setting) {
	wd_right_item_t		item;
	size_t				length = strlen(name);
	char				*result, *p;
	
	result = p = malloc(strlen(settings) + length + sizeof(" =1"));
	
	if(!result)
		return NULL;
	
	while(wd_right_read_item(&settings, &item)) {
		if(!wd_right_item_has_name(&item, name, length)) {
			if(p > result)
				*p++ = ' ';
			
			memcpy(p, item.string, item.length);
			p += item.length;
		}
	}
	
	if(setting >= WD_RIGHT_DENIED) {
		if(p > result)
			*p++ = ' ';
		
		memcpy(p, name, length);
		p += length;
		*p++ = '=';
		*p++ = (setting == WD_RIGHT_GIVEN) ? '1' : '0';
	}
	
	*p = '\0';
	
	return result;
}
