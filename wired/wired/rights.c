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

#include <string.h>
#include <wired/wired.h>

#include "rights.h"


/* what gives a right that is not set */
enum _wd_rights_source {
	WD_RIGHTS_ALWAYS,
	WD_RIGHTS_MEMBERS,
	WD_RIGHTS_UPLOAD,
	WD_RIGHTS_CLEAR_NEWS,
	WD_RIGHTS_CREATE_ACCOUNTS,
	WD_RIGHTS_EDIT_ACCOUNTS,
	WD_RIGHTS_KICK_OR_BAN_USERS
};
typedef enum _wd_rights_source		wd_rights_source_t;

struct _wd_rights_rule {
	const char						*name;
	wd_rights_t						right;
	wd_rights_source_t				source;
};
typedef struct _wd_rights_rule		wd_rights_rule_t;


static wi_boolean_t					wd_rights_are_derived_from_source(wd_rights_source_t, wd_account_t *, wi_boolean_t);
static wi_boolean_t					wd_rights_get_setting(wi_string_t *, const char *, wi_boolean_t *);


static const wd_rights_rule_t		wd_rights_rules[] = {
	{ "invite",				WD_RIGHT_INVITE,			WD_RIGHTS_CREATE_ACCOUNTS },
	{ "approve-accounts",	WD_RIGHT_APPROVE_ACCOUNTS,	WD_RIGHTS_CREATE_ACCOUNTS },
	{ "change-password",	WD_RIGHT_CHANGE_PASSWORD,	WD_RIGHTS_ALWAYS },
	{ "page-sysop",			WD_RIGHT_PAGE_SYSOP,		WD_RIGHTS_ALWAYS },
	{ "answer-pages",		WD_RIGHT_ANSWER_PAGES,		WD_RIGHTS_KICK_OR_BAN_USERS },
	{ "read-history",		WD_RIGHT_READ_HISTORY,		WD_RIGHTS_MEMBERS },
	{ "read-latest",		WD_RIGHT_READ_LATEST,		WD_RIGHTS_ALWAYS },
	{ "style-text",			WD_RIGHT_STYLE_TEXT,		WD_RIGHTS_ALWAYS },
	{ "edit-profile",		WD_RIGHT_EDIT_PROFILE,		WD_RIGHTS_ALWAYS },
	{ "read-connects",		WD_RIGHT_READ_CONNECTS,		WD_RIGHTS_MEMBERS },
	{ "manage-boards",		WD_RIGHT_MANAGE_BOARDS,		WD_RIGHTS_EDIT_ACCOUNTS },
	{ "moderate",			WD_RIGHT_MODERATE,			WD_RIGHTS_CLEAR_NEWS },
	{ "send-pictures",		WD_RIGHT_SEND_PICTURES,		WD_RIGHTS_UPLOAD },
	{ "react",				WD_RIGHT_REACT,				WD_RIGHTS_ALWAYS },
	{ "read-boards",		WD_RIGHT_READ_BOARDS,		WD_RIGHTS_ALWAYS },
	{ "start-topics",		WD_RIGHT_START_TOPICS,		WD_RIGHTS_MEMBERS },
	{ "write-replies",		WD_RIGHT_WRITE_REPLIES,		WD_RIGHTS_MEMBERS },
};


/* Set and derived ones. For a session, the account is the one with the privileges and rights of its group, but its user
   is a member or a guest because of the own account. */
wd_rights_t wd_rights_for_account(wd_account_t *account, wi_boolean_t member) {
	const wd_rights_rule_t	*rule;
	wd_rights_t				rights = 0;
	wi_uinteger_t			i;
	wi_boolean_t			given;
	
	for(i = 0; i < WI_ARRAY_SIZE(wd_rights_rules); i++) {
		rule = &wd_rights_rules[i];
		
		if(!wd_rights_get_setting(account->rights, rule->name, &given))
			given = wd_rights_are_derived_from_source(rule->source, account, member);
		
		if(given)
			rights |= rule->right;
	}
	
	return rights;
}



/* With spaces between */
wi_string_t * wd_rights_names(wd_rights_t rights) {
	wi_mutable_array_t	*names;
	wi_uinteger_t		i;
	
	names = wi_mutable_array();
	
	for(i = 0; i < WI_ARRAY_SIZE(wd_rights_rules); i++) {
		if(rights & wd_rights_rules[i].right)
			wi_mutable_array_add_data(names, wi_string_with_cstring(wd_rights_rules[i].name));
	}
	
	return wi_array_components_joined_by_string(names, WI_STR(" "));
}



static wi_boolean_t wd_rights_are_derived_from_source(wd_rights_source_t source, wd_account_t *account, wi_boolean_t member) {
	switch(source) {
		case WD_RIGHTS_ALWAYS:				return true;
		case WD_RIGHTS_MEMBERS:				return member;
		case WD_RIGHTS_UPLOAD:				return account->upload;
		case WD_RIGHTS_CLEAR_NEWS:			return account->clear_news;
		case WD_RIGHTS_CREATE_ACCOUNTS:		return account->create_accounts;
		case WD_RIGHTS_EDIT_ACCOUNTS:		return account->edit_accounts;
		case WD_RIGHTS_KICK_OR_BAN_USERS:	return (account->kick_users || account->ban_users);
	}
	
	return false;
}



/* Finds "name=0" or "name=1" in a list with spaces between. Anything else is left to newer versions. */
static wi_boolean_t wd_rights_get_setting(wi_string_t *settings, const char *name, wi_boolean_t *given) {
	const char		*string;
	size_t			length, name_length = strlen(name);
	
	if(!settings)
		return false;
	
	for(string = wi_string_cstring(settings); *string; string += length + strspn(string + length, " ")) {
		length = strcspn(string, " ");
		
		if(length == name_length + 2 && strncmp(string, name, name_length) == 0 && string[name_length] == '=' &&
		   (string[name_length + 1] == '0' || string[name_length + 1] == '1')) {
			*given = (string[name_length + 1] == '1');
			
			return true;
		}
	}
	
	return false;
}
