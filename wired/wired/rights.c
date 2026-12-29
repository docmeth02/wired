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

#include "rights.h"


static const char *					wd_rights_cstring(wi_string_t *);
static wi_string_t *				wd_rights_settings_by_setting(wi_string_t *, const char *, wd_right_setting_t);
static wi_boolean_t					wd_rights_find_item(const char *, const wd_right_item_t *, wd_right_item_t *);
static wi_boolean_t					wd_rights_item_is_known(const wd_right_item_t *);


/* Set and derived ones. For a session, the account is the one with the privileges and rights of its group, but its user
   is a member or a guest because of the own account. */
wd_rights_t wd_rights_for_account(wd_account_t *account, wi_boolean_t member) {
	const wd_right_rule_t	*rule;
	wd_right_setting_t		setting;
	wd_rights_t				rights = 0;
	wi_uinteger_t			i;
	const wd_right_privileges_t privileges = {
		.clear_news			= account->clear_news,
		.create_accounts	= account->create_accounts,
		.edit_accounts		= account->edit_accounts,
		.elevate_privileges	= account->elevate_privileges,
		.kick_users			= account->kick_users,
		.ban_users			= account->ban_users
	};
	
	for(i = 0; i < WD_RIGHT_RULES_COUNT; i++) {
		rule	= &wd_right_rules[i];
		setting	= wd_right_setting(wd_rights_cstring(account->rights), rule->name);
		
		if(setting == WD_RIGHT_GIVEN || (setting == WD_RIGHT_DERIVED && wd_right_is_derived(rule, &privileges, member)))
			rights |= rule->right;
	}
	
	return member ? rights : (rights & ~WD_RIGHTS_OF_MEMBERS);
}



/* With spaces between */
wi_string_t * wd_rights_names(wd_rights_t rights) {
	wi_mutable_array_t	*names;
	wi_uinteger_t		i;
	
	names = wi_mutable_array();
	
	for(i = 0; i < WD_RIGHT_RULES_COUNT; i++) {
		if(rights & wd_right_rules[i].right)
			wi_mutable_array_add_data(names, wi_string_with_cstring(wd_right_rules[i].name));
	}
	
	return wi_array_components_joined_by_string(names, WI_STR(" "));
}



#pragma mark -

/* The settings are those of a line, or NULL if it has none */
static const char * wd_rights_cstring(wi_string_t *settings) {
	return settings ? wi_string_cstring(settings) : "";
}



/* Those that are not derived */
wd_rights_t wd_rights_set_in_settings(wi_string_t *settings) {
	wd_rights_t		rights = 0;
	wi_uinteger_t	i;
	
	for(i = 0; i < WD_RIGHT_RULES_COUNT; i++) {
		if(wd_right_setting(wd_rights_cstring(settings), wd_right_rules[i].name) != WD_RIGHT_DERIVED)
			rights |= wd_right_rules[i].right;
	}
	
	return rights;
}



/* Whether they give a right that this version doesn't know, and that the others don't give */
wi_boolean_t wd_rights_settings_exceed(wi_string_t *settings, wi_string_t *other_settings) {
	const char			*string = wd_rights_cstring(settings);
	wd_right_item_t		item, first_item, other_item;
	
	while(wd_right_read_item(&string, &item)) {
		if(item.setting != WD_RIGHT_GIVEN || wd_rights_item_is_known(&item))
			continue;
		
		/* the first one with the name counts */
		if(wd_rights_find_item(wd_rights_cstring(settings), &item, &first_item) && first_item.string == item.string &&
		   (!wd_rights_find_item(wd_rights_cstring(other_settings), &item, &other_item) || other_item.setting != WD_RIGHT_GIVEN))
			return true;
	}
	
	return false;
}



/* As clients get them */
wi_string_t * wd_rights_well_formed_settings(wi_string_t *settings) {
	wi_mutable_array_t	*items;
	const char			*string = wd_rights_cstring(settings);
	wd_right_item_t		item, first_item;
	
	items = wi_mutable_array();
	
	while(wd_right_read_item(&string, &item)) {
		if(item.setting >= WD_RIGHT_DENIED && wd_rights_find_item(wd_rights_cstring(settings), &item, &first_item) &&
		   first_item.string == item.string)
			wi_mutable_array_add_data(items, wi_string_with_bytes(item.string, item.length));
	}
	
	return wi_array_components_joined_by_string(items, WI_STR(" "));
}



/* The first one that is set and has the same name */
static wi_boolean_t wd_rights_find_item(const char *settings, const wd_right_item_t *item, wd_right_item_t *found_item) {
	while(wd_right_read_item(&settings, found_item)) {
		if(found_item->setting >= WD_RIGHT_DENIED && wd_right_item_has_name(found_item, item->string, item->name_length))
			return true;
	}
	
	return false;
}



static wi_boolean_t wd_rights_item_is_known(const wd_right_item_t *item) {
	wi_uinteger_t	i;
	
	for(i = 0; i < WD_RIGHT_RULES_COUNT; i++) {
		if(wd_right_item_has_name(item, wd_right_rules[i].name, strlen(wd_right_rules[i].name)))
			return true;
	}
	
	return false;
}



#pragma mark -

/* Of a command, in which each right appears once at most */
wi_boolean_t wd_rights_changes_are_valid(wi_string_t *changes) {
	const char			*string = wi_string_cstring(changes), *other_string;
	wd_right_item_t		item, other_item;
	
	if(wi_string_length(changes) == 0)
		return true;
	
	if(wi_string_length(changes) > WD_RIGHTS_MAX_LENGTH)
		return false;
	
	while(true) {
		/* between two of them is a single space */
		if(*string == ' ' || !wd_right_read_item(&string, &item) || item.setting == WD_RIGHT_MALFORMED)
			return false;
		
		for(other_string = wi_string_cstring(changes); wd_right_read_item(&other_string, &other_item) && other_item.string < item.string; ) {
			if(wd_right_item_has_name(&other_item, item.string, item.name_length))
				return false;
		}
		
		if(!*string)
			return true;
		
		string++;
	}
}



/* Only known ones can be changed. Returns NULL if nothing is set any more. */
wi_string_t * wd_rights_settings_by_changing(wi_string_t *settings, wi_string_t *changes) {
	const char			*string = wi_string_cstring(changes);
	wd_right_item_t		item;
	wi_uinteger_t		i;
	
	while(wd_right_read_item(&string, &item)) {
		for(i = 0; i < WD_RIGHT_RULES_COUNT; i++) {
			if(wd_right_item_has_name(&item, wd_right_rules[i].name, strlen(wd_right_rules[i].name)))
				settings = wd_rights_settings_by_setting(settings, wd_right_rules[i].name, item.setting);
		}
	}
	
	return settings;
}



wi_string_t * wd_rights_settings_by_denying(wi_string_t *settings, wd_rights_t rights) {
	wi_uinteger_t	i;
	
	for(i = 0; i < WD_RIGHT_RULES_COUNT; i++) {
		if(rights & wd_right_rules[i].right)
			settings = wd_rights_settings_by_setting(settings, wd_right_rules[i].name, WD_RIGHT_DENIED);
	}
	
	return settings;
}



static wi_string_t * wd_rights_settings_by_setting(wi_string_t *settings, const char *name, wd_right_setting_t setting) {
	char			*string;
	wi_string_t		*new_settings;
	
	string = wd_right_settings_by_setting(wd_rights_cstring(settings), name, setting);
	
	if(!string)
		wi_log_fatal(WI_STR("Could not allocate memory for the rights of an account"));
	
	new_settings = (*string != '\0') ? wi_string_with_cstring(string) : NULL;
	free(string);
	
	return new_settings;
}
