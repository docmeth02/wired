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
#include <time.h>
#include <openssl/evp.h>
#include <wired/wired.h>

#include "accounts.h"
#include "messages.h"
#include "profiles.h"
#include "rights.h"
#include "server.h"
#include "settings.h"
#include "store.h"
#include "style.h"
#include "text.h"
#include "users.h"

#define WD_PROFILES_TEXT_LENGTH			8192
#define WD_PROFILES_MAX_LINKS			5
#define WD_PROFILES_LINK_NAME_LENGTH	200

#define WD_PROFILES_IMAGE_CHARACTERS	"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

/* in the setting */
#define WD_PROFILES_UNLIMITED			"unlimited"
#define WD_PROFILES_MAX_HOURS			1000000

/* between deletions of old logins */
#define WD_PROFILES_TIMER_INTERVAL		60.0


static void								wd_profiles_update_with_timer(wi_timer_t *);
static wi_boolean_t						wd_profiles_read_connects_time(wi_string_t *, int64_t *);
static int64_t							wd_profiles_first_connect_time(void);
static wi_string_t *						wd_profiles_hidden_accounts(void);
static wi_boolean_t						wd_profiles_account_is_hidden(wd_account_t *);

static wi_boolean_t						wd_profiles_links_are_valid(wi_string_t *);
static wi_boolean_t						wd_profiles_is_connected(wi_string_t *);


static wi_timer_t						*wd_profiles_timer;


void wd_profiles_init(void) {
	wd_profiles_timer = wi_timer_init_with_function(wi_timer_alloc(),
													wd_profiles_update_with_timer,
													WD_PROFILES_TIMER_INTERVAL,
													true);
}



void wd_profiles_schedule(void) {
	wi_timer_schedule(wd_profiles_timer);
}



void wd_profiles_apply_settings(void) {
	int64_t			time;
	
	if(!wd_profiles_read_connects_time(wd_settings->connectstime, &time))
		wi_log_warn(WI_STR("The setting \"connects time\" must be a number of hours or \"" WD_PROFILES_UNLIMITED "\", logins are not recorded"));
	
	wd_store_expire_connects(wd_profiles_first_connect_time());
}



static void wd_profiles_update_with_timer(wi_timer_t *timer) {
	wd_store_expire_connects(wd_profiles_first_connect_time());
}



#pragma mark -

/* In seconds, or -1 without a limit. Another value stands for the safest one. */
static wi_boolean_t wd_profiles_read_connects_time(wi_string_t *string, int64_t *time) {
	uint64_t		hours;
	
	if(wi_is_equal(string, WI_STR(WD_PROFILES_UNLIMITED))) {
		*time = -1;
		
		return true;
	}
	
	if(!wd_text_parse_number(wi_string_cstring(string), WD_PROFILES_MAX_HOURS, &hours)) {
		*time = 0;
		
		return false;
	}
	
	*time = hours * 3600;
	
	return true;
}



/* The setting as clients get it, or NULL if it is malformed */
wi_string_t * wd_profiles_well_formed_connects_time(wi_string_t *string) {
	int64_t		time;
	
	if(!wd_profiles_read_connects_time(string, &time))
		return NULL;
	
	return (time < 0) ? WI_STR(WD_PROFILES_UNLIMITED) : wi_string_with_format(WI_STR("%lld"), time / 3600);
}



/* Logins before are neither kept nor listed */
static int64_t wd_profiles_first_connect_time(void) {
	int64_t			interval;
	
	wd_profiles_read_connects_time(wd_settings->connectstime, &interval);
	
	if(interval == 0)
		return INT64_MAX;
	
	return (interval < 0) ? 0 : time(NULL) - interval;
}



#pragma mark -

/* Sets the time when the session before this one began, or 0 if it is not known */
void wd_profiles_begin_session(wd_user_t *user, uint64_t *last) {
	wd_store_connect_t	*connect;
	
	connect				= wd_store_connect_record();
	connect->time		= time(NULL);
	connect->nick		= wi_retain(wd_text_line(wd_user_nick(user), WD_TEXT_NAME_LIMIT));
	connect->login		= wi_retain(wd_text_line(wd_user_login(user), WD_TEXT_NAME_LIMIT));
	connect->member		= wd_user_is_member(user);
	connect->identity	= wi_retain(wd_user_identity(user));
	
	wd_store_begin_session(connect, wd_profiles_first_connect_time() <= connect->time && !(wd_user_rights(user) & WD_RIGHT_HIDE_ACTIVITY), last);
	
	if(!connect->member)
		*last = 0;
}



void wd_profiles_end_session(wd_user_t *user) {
	if(wd_user_is_member(user) && wd_user_identity(user))
		wd_store_end_session(wd_user_identity(user));
}



#pragma mark -

/* Of the user of this thread. What was not sent is NULL, and what is empty is removed. */
uint32_t wd_profiles_change(wd_store_profile_changes_t *changes) {
	wd_user_t		*user = wd_users_user_for_thread();
	uint32_t		code = 0;
	
	if(!wd_user_is_member(user))
		return 516;
	
	if((changes->text || changes->style || changes->image || changes->links) && !(wd_user_rights(user) & WD_RIGHT_EDIT_PROFILE))
		return 516;
	
	if(changes->style && !changes->text)
		return 542;
	
	if(changes->style && wi_string_length(changes->style) == 0)
		changes->style = NULL;
	
	if(changes->text)
		code = wd_user_check_style(user, changes->style, changes->text);
	
	if(code != 0)
		return code;
	
	if((changes->text && (wi_string_length(changes->text) > WD_PROFILES_TEXT_LENGTH || !wd_text_is_valid(changes->text, true))) ||
	   (changes->image && !wd_profiles_image_is_valid(changes->image, true)) ||
	   (changes->links && !wd_profiles_links_are_valid(changes->links)))
		return 542;
	
	if(!wd_user_identity(user))
		return 500;
	
	return (wd_store_change_profile(wd_user_identity(user), changes) == WD_STORE_DONE) ? 0 : 500;
}



/* In Base64 with its padding. Only what the format is can be seen at the first bytes: PNG or, if allowed, JPEG. */
wi_boolean_t wd_profiles_image_is_valid(wi_string_t *image, wi_boolean_t jpeg) {
	const char			*string = wi_string_cstring(image);
	unsigned char		bytes[12];
	size_t				length = wi_string_length(image), characters;
	
	if(length == 0)
		return true;
	
	characters = strspn(string, WD_PROFILES_IMAGE_CHARACTERS);
	
	if(length % 4 != 0 || length < 16 || characters < length - 2 || strspn(string + characters, "=") != length - characters ||
	   length / 4 * 3 - (length - characters) > WD_PROFILES_IMAGE_SIZE)
		return false;
	
	if(EVP_DecodeBlock(bytes, (const unsigned char *) string, 16) != sizeof(bytes))
		return false;
	
	return (memcmp(bytes, "\x89PNG\r\n\x1A\n", 8) == 0 || (jpeg && memcmp(bytes, "\xFF\xD8\xFF", 3) == 0));
}



static wi_boolean_t wd_profiles_links_are_valid(wi_string_t *string) {
	wi_array_t		*links, *fields;
	wi_string_t		*name;
	wi_uinteger_t	i;
	
	if(wi_string_length(string) == 0)
		return true;
	
	links = wi_string_components_separated_by_string(string, WI_STR(WD_GROUP_SEPARATOR_STR));
	
	if(wi_array_count(links) > WD_PROFILES_MAX_LINKS)
		return false;
	
	for(i = 0; i < wi_array_count(links); i++) {
		fields = wi_string_components_separated_by_string(WI_ARRAY(links, i), WI_STR(WD_RECORD_SEPARATOR_STR));
		
		if(wi_array_count(fields) != 2)
			return false;
		
		name = WI_ARRAY(fields, 0);
		
		if(wi_string_length(name) == 0 || wi_string_length(name) > WD_PROFILES_LINK_NAME_LENGTH || !wd_text_is_valid(name, false) ||
		   !wd_style_address_is_valid(WI_ARRAY(fields, 1)))
			return false;
	}
	
	return true;
}



uint32_t wd_profiles_reply(wi_string_t *login) {
	wd_user_t			*user = wd_users_user_for_thread();
	wd_account_t		*account;
	wd_store_profile_t	*profile;
	wd_message_t		*message;
	
	wd_user_wait_for_output(user);
	
	account = wd_accounts_read_user(login);
	
	if(!account || !wd_accounts_is_member(account))
		return 540;
	
	profile = account->identity ? wd_store_profile(account->identity) : NULL;
	
	if(!profile)
		return 500;
	
	message = wd_message_with_number(371);
	wd_message_add_string(message, account->name);
	
	if(profile->text) {
		wd_message_add_attribute(message, WD_FEATURE_PROFILE, WI_STR("text=%@"), profile->text);
		
		if(profile->style)
			wd_message_add_attribute(message, WD_FEATURE_STYLE, WI_STR("style=%@"), profile->style);
	}
	
	if(profile->image)
		wd_message_add_attribute(message, WD_FEATURE_PROFILE, WI_STR("image=%@"), profile->image);
	
	if(profile->links)
		wd_message_add_attribute(message, WD_FEATURE_PROFILE, WI_STR("links=%@"), profile->links);
	
	if(profile->since > 0)
		wd_message_add_attribute(message, WD_FEATURE_PROFILE, WI_STR("since=%@"), wi_time_interval_rfc3339_string(profile->since));
	
	/* nobody learns why it is missing */
	if(profile->seen > 0 && !profile->hidden && (wd_user_rights(user) & WD_RIGHT_READ_CONNECTS) &&
	   (int64_t) profile->seen >= wd_profiles_first_connect_time() && !wd_profiles_is_connected(account->identity) &&
	   !wd_profiles_account_is_hidden(account))
		wd_message_add_attribute(message, WD_FEATURE_PROFILE, WI_STR("seen=%@"), wi_time_interval_rfc3339_string(profile->seen));
	
	if(wd_user_is_member(user) && wi_is_equal(wd_user_identity(user), account->identity))
		wd_message_add_attribute(message, WD_FEATURE_PROFILE, WI_STR("hidden=%u"), profile->hidden);
	
	wd_sreply_message(user, message);
	
	return 0;
}



static wi_boolean_t wd_profiles_is_connected(wi_string_t *identity) {
	wi_enumerator_t		*enumerator;
	wd_user_t			*user;
	
	enumerator = wi_array_data_enumerator(wd_users_all_users());
	
	while((user = wi_enumerator_next_data(enumerator))) {
		if(wd_user_state(user) == WD_USER_LOGGED_IN && wi_is_equal(wd_user_identity(user), identity))
			return true;
	}
	
	return false;
}



#pragma mark -

uint32_t wd_profiles_reply_connects(wi_uinteger_t limit) {
	wd_user_t				*user = wd_users_user_for_thread();
	wi_enumerator_t			*enumerator;
	wi_array_t				*connects;
	wi_string_t				*hidden;
	wd_store_connect_t		*connect;
	wd_message_t			*message;
	
	if(!(wd_user_rights(user) & WD_RIGHT_READ_CONNECTS))
		return 516;
	
	wd_user_wait_for_output(user);
	
	hidden		= wd_profiles_hidden_accounts();
	connects	= hidden ? wd_store_connects(wd_profiles_first_connect_time(), hidden, limit) : NULL;
	
	if(!connects)
		return 500;
	
	enumerator = wi_array_data_enumerator(connects);
	
	while((connect = wi_enumerator_next_data(enumerator))) {
		message = wd_message_with_number(370);
		wd_message_add_field(message, WI_STR("%@"), wi_time_interval_rfc3339_string(connect->time));
		wd_message_add_string(message, connect->nick);
		wd_message_add_string(message, connect->login);
		wd_message_add_attribute(message, WD_FEATURE_PROFILE, WI_STR("member=%u"), connect->member);
		wd_sreply_message(user, message);
	}
	
	return 0;
}



/* Those with the right for it, also for logins from before, in the form that the store needs. NULL if this is not known. */
static wi_string_t * wd_profiles_hidden_accounts(void) {
	wi_enumerator_t			*enumerator;
	wi_array_t				*accounts;
	wi_mutable_string_t		*hidden;
	wd_account_t			*account;
	
	accounts = wd_accounts_all_accounts();
	
	if(!accounts)
		return NULL;
	
	hidden		= wi_mutable_string_with_format(WI_STR("\n"));
	enumerator	= wi_array_data_enumerator(accounts);
	
	while((account = wi_enumerator_next_data(enumerator))) {
		if(wd_rights_for_account(account, wd_accounts_is_member(account)) & WD_RIGHT_HIDE_ACTIVITY)
			wi_mutable_string_append_format(hidden, WI_STR("%@\n%@\n"), account->identity ? account->identity : account->name, account->name);
	}
	
	return hidden;
}



/* Also if it is not known, as when the groups can't be read */
static wi_boolean_t wd_profiles_account_is_hidden(wd_account_t *account) {
	wi_string_t		*hidden = wd_profiles_hidden_accounts();
	
	return (!hidden || wi_string_contains_string(hidden, wi_string_with_format(WI_STR("\n%@\n"), account->name), 0));
}
