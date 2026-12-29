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
#include <openssl/rand.h>
#include <wired/wired.h>

#include "accounts.h"
#include "connections.h"
#include "events.h"
#include "identities.h"
#include "logins.h"
#include "messages.h"
#include "passwords.h"
#include "ratelimits.h"
#include "registration.h"
#include "rights.h"
#include "server.h"
#include "settings.h"
#include "store.h"
#include "text.h"

/* between checks for codes that have expired or whose registration was interrupted */
#define WD_REGISTRATION_TIMER_INTERVAL	60.0

#define WD_REGISTRATION_LOGIN_LENGTH	32
#define WD_REGISTRATION_LOGIN_CHARACTERS "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"

/* each character stands for 5 of the random bits */
#define WD_REGISTRATION_CODE_LENGTH		16
#define WD_REGISTRATION_CODE_CHARACTERS	"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"

/* codes of an account that are valid at the same time */
#define WD_REGISTRATION_MAX_CODES		100

/* seconds */
#define WD_REGISTRATION_CODE_TIME		(7 * 86400)
#define WD_REGISTRATION_MAX_CODE_TIME	(365 * 86400)

#define WD_REGISTRATION_NOTE_LENGTH		200

/* applications that wait at the same time, of a client and of all */
#define WD_REGISTRATION_MAX_APPLICATIONS_OF_CLIENT	1
#define WD_REGISTRATION_MAX_APPLICATIONS			100

#define WD_REGISTRATION_TEXT_LENGTH		1000

/* attempts to change the password of an account that changes at the same time */
#define WD_REGISTRATION_PASSWORD_CHECKS	3


enum _wd_registration_mode {
	WD_REGISTRATION_OFF					= 0,
	WD_REGISTRATION_INVITE,
	WD_REGISTRATION_OPEN,
	WD_REGISTRATION_APPROVAL
};
typedef enum _wd_registration_mode		wd_registration_mode_t;


static void								wd_registration_update_with_timer(wi_timer_t *);
static wi_boolean_t						wd_registration_read_mode(wi_string_t *, wd_registration_mode_t *);
static wd_registration_mode_t			wd_registration_mode(wd_account_t **);

static uint32_t							wd_registration_find_code(wi_string_t *, wd_store_code_t **);
static uint32_t							wd_registration_check_room(wd_user_t *);
static uint32_t							wd_registration_check(wi_string_t *, wd_store_code_t *, wi_boolean_t, wd_account_t **);
static uint32_t							wd_registration_check_code(wd_store_code_t *, wd_account_t *, wd_account_t **);
static uint32_t							wd_registration_check_login(wi_string_t *);
static uint32_t							wd_registration_check_applications(wi_string_t *);
static wi_boolean_t						wd_registration_login_is_valid(wi_string_t *);
static uint32_t							wd_registration_store_account(wi_string_t *, wi_string_t *, wi_string_t *, wd_store_code_t *);
static uint32_t							wd_registration_store_application(wd_user_t *, wi_string_t *, wi_string_t *, wi_string_t *);
static void								wd_registration_settle_code(wi_string_t *);

static void								wd_registration_delete_useless_applications(void);
static wd_message_t *					wd_registration_application_message(uint32_t, wd_store_application_t *, wi_boolean_t);

static wi_string_t *					wd_registration_random_code(void);
static wi_string_t *					wd_registration_hash_of_code(wi_string_t *);
static wd_message_t *					wd_registration_code_message(wd_store_code_t *, wi_string_t *);


static const char						*wd_registration_modes[] = {
	[WD_REGISTRATION_OFF]				= "off",
	[WD_REGISTRATION_INVITE]			= "invite",
	[WD_REGISTRATION_OPEN]				= "open",
	[WD_REGISTRATION_APPROVAL]			= "approval"
};

static wi_timer_t						*wd_registration_timer;


void wd_registration_init(void) {
	wd_registration_timer = wi_timer_init_with_function(wi_timer_alloc(),
														wd_registration_update_with_timer,
														WD_REGISTRATION_TIMER_INTERVAL,
														true);
}



void wd_registration_schedule(void) {
	wi_timer_schedule(wd_registration_timer);
}



void wd_registration_apply_settings(void) {
	wd_registration_mode_t	mode;
	wi_string_t				*name = wd_settings->newaccountsgroup;
	wd_account_t			*group;
	
	if(!wd_registration_read_mode(wd_settings->newaccounts, &mode))
		wi_log_warn(WI_STR("The setting \"new accounts\" must be \"off\", \"invite\", \"approval\" or \"open\", users can not register"));
	
	if(mode == WD_REGISTRATION_OFF || !name || wi_string_length(name) == 0)
		return;
	
	group = wd_accounts_read_group(name);
	
	if(!group)
		wi_log_warn(WI_STR("Users can not register: There is no group \"%@\" for new accounts"), name);
	else if(wd_accounts_has_admin_privileges(group))
		wi_log_warn(WI_STR("The group \"%@\" for new accounts can administer the server"), name);
}



static void wd_registration_update_with_timer(wi_timer_t *timer) {
	wd_registration_update();
}



/* Deletes codes and applications that have expired, and settles codes whose registration was interrupted, also by a crash.
   None is under way meanwhile. */
void wd_registration_update(void) {
	wi_enumerator_t		*enumerator;
	wi_array_t			*identities;
	wi_string_t			*identity;
	
	if(!wd_logins_begin_new_password())
		return;
	
	wd_store_expire_codes();
	wd_store_expire_applications();
	wd_registration_delete_useless_applications();
	
	identities = wd_store_reservations();
	
	if(identities && wi_array_count(identities) > 0) {
		wd_accounts_begin_reading();
		
		enumerator = wi_array_data_enumerator(identities);
		
		while((identity = wi_enumerator_next_data(enumerator)))
			wd_registration_settle_code(identity);
		
		wd_accounts_end_reading();
	}
	
	wd_logins_end_new_password();
}



#pragma mark -

/* Another value stands for the safest one */
static wi_boolean_t wd_registration_read_mode(wi_string_t *string, wd_registration_mode_t *mode) {
	wi_uinteger_t	i;
	
	for(i = 0; i < WI_ARRAY_SIZE(wd_registration_modes); i++) {
		if(wi_is_equal(string, wi_string_with_cstring(wd_registration_modes[i]))) {
			*mode = i;
			
			return true;
		}
	}
	
	*mode = WD_REGISTRATION_OFF;
	
	return false;
}



/* Without a group, an account would have nothing that somebody has chosen for it. Must be called between
   wd_accounts_begin_reading() and wd_accounts_end_reading(). */
static wd_registration_mode_t wd_registration_mode(wd_account_t **group) {
	wd_settings_t			*settings = wd_settings;
	wd_registration_mode_t	mode;
	
	*group = NULL;
	
	if(wd_registration_read_mode(settings->newaccounts, &mode) && mode != WD_REGISTRATION_OFF &&
	   settings->newaccountsgroup && wi_string_length(settings->newaccountsgroup) > 0)
		*group = wd_accounts_read_group(settings->newaccountsgroup);
	
	return *group ? mode : WD_REGISTRATION_OFF;
}



/* As clients get it: those that can't apply need a code. Must be called between wd_accounts_begin_reading() and
   wd_accounts_end_reading(). */
const char * wd_registration_mode_name(wd_features_t features) {
	wd_registration_mode_t	mode;
	wd_account_t			*group;
	
	mode = wd_registration_mode(&group);
	
	if(mode == WD_REGISTRATION_APPROVAL && !(features & WD_FEATURE_APPLICATIONS))
		mode = WD_REGISTRATION_INVITE;
	
	return wd_registration_modes[mode];
}



/* Of the setting "new accounts" */
wi_boolean_t wd_registration_mode_is_valid(wi_string_t *string) {
	wd_registration_mode_t	mode;
	
	return wd_registration_read_mode(string, &mode);
}



#pragma mark -

/* The code is NULL if none was sent. The account may have to wait until somebody approves it, who then reads the text. Returns
   0, or the number of the error, with the seconds until the next attempt if they are known. Takes some time for the hash of
   the password, so all other checks come first. */
uint32_t wd_registration_create_account(wd_user_t *user, wi_string_t *login, wi_string_t *token, wi_string_t *string, wi_string_t *text, wi_boolean_t *waiting, wi_uinteger_t *retry) {
	wd_store_code_t			*code = NULL;
	wd_account_t			*group, *inviter = NULL;
	wi_string_t				*identity, *password, *ip = wd_user_ip(user);
	wd_registration_mode_t	mode;
	uint32_t				result;
	
	wd_accounts_begin_reading();
	mode = wd_registration_mode(&group);
	wd_accounts_end_reading();
	
	*waiting = (mode == WD_REGISTRATION_APPROVAL && !string && (wd_user_features(user) & WD_FEATURE_APPLICATIONS));
	
	if(mode == WD_REGISTRATION_OFF)
		return 544;
	
	*retry = wd_logins_refusal_for_ip(ip);
	
	if(*retry > 0)
		return 541;
	
	if(!wd_registration_login_is_valid(login) || !wd_password_is_token(token) ||
	   wi_string_length(text) > WD_REGISTRATION_TEXT_LENGTH || !wd_text_is_valid(text, true))
		return 542;
	
	if(!wd_store_is_available())
		return 500;
	
	if(string) {
		result = wd_registration_find_code(string, &code);
		
		if(result != 0) {
			/* somebody may be guessing */
			if(result == 543)
				wd_logins_add_failure_for_ip(ip);
			
			return result;
		}
	}
	else if(mode != WD_REGISTRATION_OPEN && !*waiting) {
		return 543;
	}
	
	if(!wd_ratelimits_check(WD_RATELIMIT_ALL_REGISTRATIONS, user, retry) ||
	   !wd_ratelimits_count(WD_RATELIMIT_REGISTRATIONS, user, retry) ||
	   !wd_ratelimits_count(WD_RATELIMIT_ALL_REGISTRATIONS, user, retry))
		return 541;
	
	result = *waiting ? wd_registration_check_room(user) : 0;
	
	if(result == 0) {
		wd_accounts_begin_reading();
		result = wd_registration_check(login, code, *waiting, &inviter);
		wd_accounts_end_reading();
	}
	
	if(result != 0)
		return result;
	
	if(!wd_logins_begin_new_password())
		return 541;
	
	/* others from this address may have failed while this one waited */
	*retry = wd_logins_refusal_for_ip(ip);
	
	if(*retry > 0) {
		wd_logins_end_new_password();
		
		return 541;
	}
	
	/* The account gets an identity that nobody else can have, and the code is reserved for it. So it is always known
	   whether the code was used, also if the server crashes somewhere in between. */
	identity = wd_identity_random();
	
	if(code) {
		switch(wd_store_reserve_code(code->number, identity)) {
			case WD_STORE_DONE:			break;
			case WD_STORE_NOT_FOUND:	result = 543; break;
			default:					result = 500; break;
		}
	}
	
	if(result == 0) {
		password	= wd_logins_hash_new_password(token);
		
		if(!password)
			result = 541;
		else if(*waiting)
			result = wd_registration_store_application(user, login, password, text);
		else
			result = wd_registration_store_account(login, password, identity, code);
		
		if(code && result != 0) {
			wd_accounts_begin_reading();
			wd_registration_settle_code(identity);
			wd_accounts_end_reading();
		}
	}
	
	wd_logins_end_new_password();
	
	if(result == 0) {
		wd_user_restart_login_time(user);
		
		wi_log_info(WI_STR("%@ %@ the user \"%@\"%@"),
			wd_user_identifier(user),
			*waiting ? WI_STR("applied for") : WI_STR("registered"),
			login,
			code ? wi_string_with_format(WI_STR(" with code %llu of \"%@\""), code->number, inviter->name) : WI_STR(""));
		
		if(!*waiting)
			wd_events_add_registration(wd_user_ip(user), login, code ? code->number : 0);
	}
	
	return result;
}



/* So that nobody can apply for any number of accounts. Those who have waited for the hash can't be too many, as only one of
   them is there at a time. */
static uint32_t wd_registration_check_room(wd_user_t *user) {
	switch(wd_store_check_application(wd_connections_client_for_ip(wd_user_ip(user)), WD_REGISTRATION_MAX_APPLICATIONS_OF_CLIENT,
									  WD_REGISTRATION_MAX_APPLICATIONS)) {
		case WD_STORE_DONE:
			return 0;
		
		case WD_STORE_NO_ROOM:
			wi_log_warn(WI_STR("Could not store an application from %@: Too many are waiting for a decision"), wd_user_ip(user));
			return 541;
		
		default:
			return 500;
	}
}



/* All that was checked before can have changed in the meantime */
static uint32_t wd_registration_store_account(wi_string_t *login, wi_string_t *password, wi_string_t *identity, wd_store_code_t *code) {
	wd_account_t	*inviter;
	uint32_t		result;
	int				folder;
	
	if(!wd_accounts_begin_change(wd_settings->users, &folder))
		return 500;
	
	result = wd_registration_check(login, code, false, &inviter);
	
	if(result == 0) {
		if(!wd_accounts_add_member_of_group(login, password, wd_settings->newaccountsgroup, identity))
			result = 500;
		else if(code)
			wd_registration_settle_code(identity);
	}
	
	wd_accounts_end_change(folder);
	
	return result;
}



/* The same, and tells all who can decide */
static uint32_t wd_registration_store_application(wd_user_t *user, wi_string_t *login, wi_string_t *password, wi_string_t *text) {
	wi_enumerator_t			*enumerator;
	wd_store_application_t	*application;
	wd_message_t			*message, *message_with_address;
	wd_user_t				*receiver;
	uint32_t				result;
	
	application				= wd_store_application();
	application->login		= wi_retain(login);
	application->password	= wi_retain(password);
	application->text		= wi_retain(text);
	application->ip			= wi_retain(wd_user_ip(user));
	application->time		= time(NULL);
	
	message					= wd_registration_application_message(641, application, false);
	message_with_address	= wd_registration_application_message(641, application, true);
	
	wd_accounts_begin_reading();
	
	result = wd_registration_check_room(user);
	
	if(result == 0)
		result = wd_registration_check(login, NULL, true, NULL);
	
	if(result == 0 && !wd_store_add_application(application, wd_connections_client_for_ip(application->ip)))
		result = 500;
	
	if(result == 0) {
		enumerator = wi_array_data_enumerator(wd_users_all_users());
		
		while((receiver = wi_enumerator_next_data(enumerator))) {
			if(wd_user_state(receiver) == WD_USER_LOGGED_IN && (wd_user_features(receiver) & WD_FEATURE_APPLICATIONS) &&
			   (wd_user_rights(receiver) & WD_RIGHT_APPROVE_ACCOUNTS))
				wd_sreply_message(receiver, wd_user_account(receiver)->get_user_info ? message_with_address : message);
		}
	}
	
	wd_accounts_end_reading();
	
	return result;
}



/* Whether the account can be created now, or somebody can apply for it. Must be called between wd_accounts_begin_reading() and
   wd_accounts_end_reading(), as the following. */
static uint32_t wd_registration_check(wi_string_t *login, wd_store_code_t *code, wi_boolean_t waiting, wd_account_t **inviter) {
	wd_registration_mode_t	mode;
	wd_account_t			*group;
	uint32_t				result;
	
	mode = wd_registration_mode(&group);
	
	if(mode == WD_REGISTRATION_OFF)
		return 544;
	
	if(code) {
		result = wd_registration_check_code(code, group, inviter);
		
		if(result != 0)
			return result;
	}
	else if(mode != (waiting ? WD_REGISTRATION_APPROVAL : WD_REGISTRATION_OPEN)) {
		return 543;
	}
	
	result = wd_registration_check_login(login);
	
	return (result == 0) ? wd_registration_check_applications(login) : result;
}



/* Who has created the code must still be able to hand out what the account will have */
static uint32_t wd_registration_check_code(wd_store_code_t *code, wd_account_t *group, wd_account_t **inviter) {
	switch(wd_accounts_check_invitation_by_account(code->creator, group, inviter)) {
		case WD_ACCOUNTS_OK:		return 0;
		case WD_ACCOUNTS_FAILED:	return 500;
		default:					return 543;
	}
}



static uint32_t wd_registration_check_login(wi_string_t *login) {
	/* accounts that every server has or had */
	if(wi_string_case_insensitive_compare(login, WI_STR("guest")) == 0 ||
	   wi_string_case_insensitive_compare(login, WI_STR("admin")) == 0)
		return 514;
	
	switch(wd_accounts_find_similar_name(login)) {
		case WD_ACCOUNTS_NOT_FOUND:	break;
		case WD_ACCOUNTS_FAILED:	return 500;
		default:					return 514;
	}
	
	/* somebody who is gone must not seem to have come back */
	switch(wd_store_find_login_in_entries(login)) {
		case WD_STORE_NOT_FOUND:	return 0;
		case WD_STORE_FAILED:		return 500;
		default:					return 514;
	}
}



static uint32_t wd_registration_check_applications(wi_string_t *login) {
	wd_store_result_t	result;
	
	wd_store_application_for_login(login, &result);
	
	switch(result) {
		case WD_STORE_NOT_FOUND:	return 0;
		case WD_STORE_FAILED:		return 500;
		default:					return 514;
	}
}



/* There are no letters that look like others, and nothing that has a meaning in a file */
static wi_boolean_t wd_registration_login_is_valid(wi_string_t *login) {
	wi_uinteger_t	length = wi_string_length(login);
	
	return (length > 0 && length <= WD_REGISTRATION_LOGIN_LENGTH &&
			strspn(wi_string_cstring(login), WD_REGISTRATION_LOGIN_CHARACTERS) == length);
}



/* The code is used up if the account exists, and valid again if it does not. If this can't be found out or stored, it stays
   reserved until the next attempt. Must be called between wd_accounts_begin_reading() and wd_accounts_end_reading(). */
static void wd_registration_settle_code(wi_string_t *identity) {
	wd_account_t	*account;
	wi_string_t		*name;
	
	switch(wd_accounts_find_user_with_identity(identity, &account)) {
		case WD_ACCOUNTS_OK:
			wd_store_use_code(identity, account->name);
			break;
		
		case WD_ACCOUNTS_NOT_FOUND:
			/* another program may have removed the account since */
			switch(wd_store_account_state(WD_STORE_USER, identity, &name)) {
				case WD_STORE_UNKNOWN:
					wd_store_release_code(identity);
					break;
				
				case WD_STORE_KNOWN:
				case WD_STORE_DELETED:
					wd_store_use_code(identity, name ? name : WI_STR(""));
					break;
				
				case WD_STORE_UNAVAILABLE:
					break;
			}
			break;
		
		default:
			break;
	}
}



#pragma mark -

/* Returns 0 or the number of the error, as above */
uint32_t wd_registration_change_password(wd_user_t *user, wi_string_t *old_token, wi_string_t *new_token, wi_uinteger_t *retry) {
	wd_account_t	*account;
	wi_string_t		*password = NULL, *ip = wd_user_ip(user);
	wi_uinteger_t	i;
	uint32_t		result = 500;
	
	if(!wd_user_is_member(user) || !(wd_user_rights(user) & WD_RIGHT_CHANGE_PASSWORD))
		return 516;
	
	*retry = wd_logins_refusal_for_ip(ip);
	
	if(*retry > 0 || !wd_ratelimits_check(WD_RATELIMIT_PASSWORDS, user, retry))
		return 541;
	
	if(!wd_password_is_token(new_token))
		return 542;
	
	if(!wd_logins_begin_new_password())
		return 541;
	
	/* repeated if the account changes meanwhile, also because a login with it converts the password */
	for(i = 0; i < WD_REGISTRATION_PASSWORD_CHECKS && result == 500; i++) {
		account = wd_accounts_read_user(wd_user_account(user)->name);
		
		if(!account || !wd_logins_check_password(account->password, old_token, ip)) {
			result = 510;
			break;
		}
		
		if(!password) {
			if(!wd_ratelimits_count(WD_RATELIMIT_PASSWORDS, user, retry)) {
				result = 541;
				break;
			}
			
			password = wd_logins_hash_new_password(new_token);
			
			if(!password) {
				result = 541;
				break;
			}
		}
		
		switch(wd_accounts_change_password(account->password, password)) {
			case WD_ACCOUNTS_OK:			result = 0; break;
			case WD_ACCOUNTS_DENIED:		result = 516; break;
			case WD_ACCOUNTS_NOT_FOUND:		break;
			default:						i = WD_REGISTRATION_PASSWORD_CHECKS; break;
		}
	}
	
	wd_logins_end_new_password();
	
	if(result == 0)
		wi_log_info(WI_STR("%@ changed the own password"), wd_user_identifier(user));
	
	return result;
}



#pragma mark -

/* Those of the user, or all for users who can see them. Each has the login of its creator, and is not listed if nobody could
   use it. Returns 0 or the number of the error, as the following. */
uint32_t wd_registration_reply_codes(wd_user_t *user) {
	wi_enumerator_t				*enumerator;
	wi_mutable_dictionary_t		*creators;
	wi_array_t					*codes = NULL;
	wi_mutable_array_t			*messages;
	wi_string_t					*identity = NULL;
	wd_store_code_t				*code;
	wd_message_t				*message;
	wd_account_t				*group, *creator;
	wd_accounts_result_t		check;
	uint32_t					result = 0;
	
	messages	= wi_mutable_array();
	creators	= wi_mutable_dictionary();
	
	wd_accounts_begin_reading();
	
	if(wd_user_state(user) != WD_USER_LOGGED_IN || !(wd_user_rights(user) & (WD_RIGHT_INVITE | WD_RIGHT_APPROVE_ACCOUNTS)))
		result = 516;
	
	if(result == 0) {
		if(!(wd_user_rights(user) & WD_RIGHT_APPROVE_ACCOUNTS))
			identity = wd_user_identity(user);
		
		if(identity || (wd_user_rights(user) & WD_RIGHT_APPROVE_ACCOUNTS))
			codes = wd_store_codes(identity);
		
		if(!codes)
			result = 500;
	}
	
	if(result == 0) {
		wd_registration_mode(&group);
		enumerator = wi_array_data_enumerator(codes);
		
		while(result == 0 && (code = wi_enumerator_next_data(enumerator))) {
			creator = wi_dictionary_data_for_key(creators, code->creator);
			
			if(!creator) {
				check = wd_accounts_check_invitation_by_account(code->creator, group, &creator);
				
				if(check == WD_ACCOUNTS_FAILED)
					result = 500;
				
				if(check != WD_ACCOUNTS_OK)
					continue;
				
				wi_mutable_dictionary_set_data_for_key(creators, creator, code->creator);
			}
			
			wi_mutable_array_add_data(messages, wd_registration_code_message(code, creator->name));
		}
	}
	
	wd_accounts_end_reading();
	
	if(result == 0) {
		enumerator = wi_array_data_enumerator(messages);
		
		while((message = wi_enumerator_next_data(enumerator)))
			wd_reply_message(message);
	}
	
	return result;
}



/* The time and the note are NULL if they were not sent. This is the only time that anybody gets to see the code. */
uint32_t wd_registration_reply_new_code(wd_user_t *user, wi_string_t *expires, wi_string_t *note, wi_uinteger_t *retry) {
	wd_store_code_t		*code;
	wd_account_t		*group;
	wd_message_t		*message;
	wi_date_t			*date;
	wi_string_t			*string;
	wi_time_interval_t	interval;
	uint32_t			result = 0;
	
	if(!(wd_user_rights(user) & WD_RIGHT_INVITE))
		return 516;
	
	string			= wd_registration_random_code();
	code			= wd_store_code();
	code->hash		= wi_retain(wd_registration_hash_of_code(string));
	code->creator	= wi_retain(wd_user_identity(user));
	code->created	= time(NULL);
	code->expires	= code->created + WD_REGISTRATION_CODE_TIME;
	code->note		= wi_retain(note ? note : WI_STR(""));
	
	if(expires) {
		date		= wi_date_with_rfc3339_string(expires);
		interval	= date ? wi_date_time_interval(date) - code->created : 0.0;
		
		if(interval < 1.0 || interval > WD_REGISTRATION_MAX_CODE_TIME)
			return 542;
		
		code->expires = code->created + (int64_t) interval;
	}
	
	if(wi_string_length(code->note) > WD_REGISTRATION_NOTE_LENGTH || !wd_text_is_valid(code->note, false))
		return 542;
	
	wd_accounts_begin_reading();
	
	if(wd_registration_mode(&group) == WD_REGISTRATION_OFF) {
		result = 544;
	} else {
		switch(wd_accounts_check_invitation(group)) {
			case WD_ACCOUNTS_OK:		break;
			case WD_ACCOUNTS_DENIED:	result = 516; break;
			default:					result = 500; break;
		}
	}
	
	/* it can only belong to an account that is known */
	if(result == 0 && !code->creator)
		result = 500;
	
	if(result == 0 && !wd_ratelimits_count(WD_RATELIMIT_CODES, user, retry))
		result = 541;
	
	if(result == 0) {
		switch(wd_store_add_code(code, WD_REGISTRATION_MAX_CODES)) {
			case WD_STORE_DONE:			break;
			case WD_STORE_NO_ROOM:		result = 541; break;
			default:					result = 500; break;
		}
	}
	
	wd_accounts_end_reading();
	
	if(result == 0) {
		message = wd_registration_code_message(code, wd_user_login(user));
		wd_message_add_attribute(message, WD_FEATURE_ACCOUNT, WI_STR("code=%@"), string);
		wd_reply_message(message);
		
		wi_log_info(WI_STR("%@ created invitation code %llu"), wd_user_identifier(user), code->number);
		wd_events_add_with_code("code-created", code->number);
	}
	
	return result;
}



uint32_t wd_registration_delete_code(wd_user_t *user, uint64_t number) {
	wd_store_code_t		*code;
	wd_store_result_t	result = WD_STORE_NOT_FOUND;
	wd_rights_t			rights;
	
	wd_accounts_begin_reading();
	
	rights = (wd_user_state(user) == WD_USER_LOGGED_IN) ? wd_user_rights(user) : 0;
	
	if(rights & (WD_RIGHT_INVITE | WD_RIGHT_APPROVE_ACCOUNTS)) {
		code = wd_store_code_with_number(number, &result);
		
		if(code) {
			if((rights & WD_RIGHT_APPROVE_ACCOUNTS) || wi_is_equal(code->creator, wd_user_identity(user)))
				result = wd_store_delete_code(number);
			else
				result = WD_STORE_NOT_FOUND;
		}
	}
	
	wd_accounts_end_reading();
	
	if(!(rights & (WD_RIGHT_INVITE | WD_RIGHT_APPROVE_ACCOUNTS)))
		return 516;
	
	if(result == WD_STORE_FAILED)
		return 500;
	
	if(result != WD_STORE_DONE)
		return 540;
	
	wi_log_info(WI_STR("%@ deleted invitation code %llu"), wd_user_identifier(user), number);
	wd_events_add_with_code("code-deleted", number);
	
	return 0;
}



#pragma mark -

/* Returns 0 or the number of the error, as the following */
uint32_t wd_registration_reply_applications(wd_user_t *user) {
	wi_enumerator_t			*enumerator;
	wi_array_t				*applications;
	wd_store_application_t	*application;
	
	if(wd_user_state(user) != WD_USER_LOGGED_IN || !(wd_user_rights(user) & WD_RIGHT_APPROVE_ACCOUNTS))
		return 516;
	
	applications = wd_store_applications();
	
	if(!applications)
		return 500;
	
	enumerator = wi_array_data_enumerator(applications);
	
	while((application = wi_enumerator_next_data(enumerator)))
		wd_reply_message(wd_registration_application_message(640, application, wd_user_account(user)->get_user_info));
	
	return 0;
}



/* The account is there before the application is gone. If the server is stopped in between, the latter goes with the next
   update. */
uint32_t wd_registration_decide(wd_user_t *user, wi_string_t *login, wi_boolean_t approve) {
	wd_store_application_t	*application;
	wd_store_result_t		stored;
	wd_account_t			*group;
	uint32_t				result = 0;
	int						folder;
	
	if(!wd_accounts_begin_change(wd_settings->users, &folder))
		return 500;
	
	if(wd_user_state(user) != WD_USER_LOGGED_IN || !(wd_user_rights(user) & WD_RIGHT_APPROVE_ACCOUNTS)) {
		result = 516;
	} else {
		application = wd_store_application_for_login(login, &stored);
		
		if(stored == WD_STORE_FAILED)
			result = 500;
		else if(!application || !wi_is_equal(application->login, login))
			result = 540;
		else if(approve && wd_registration_mode(&group) == WD_REGISTRATION_OFF)
			result = 544;
		else if(approve)
			result = wd_registration_check_login(login);
	}
	
	if(result == 0 && approve && !wd_accounts_add_member_of_group(login, application->password, wd_settings->newaccountsgroup, wd_identity_random()))
		result = 500;
	
	if(result == 0 && wd_store_delete_application(login) == WD_STORE_FAILED && !approve)
		result = 500;
	
	wd_accounts_end_change(folder);
	
	if(result == 0) {
		wi_log_info(WI_STR("%@ %@ the application for the user \"%@\""),
			wd_user_identifier(user),
			approve ? WI_STR("approved") : WI_STR("refused"),
			login);
		
		wd_events_add_with_user(approve ? "application-approved" : "application-refused", login);
	}
	
	return result;
}



/* The hash of the password that somebody has applied with, or NULL */
wi_string_t * wd_registration_password_of_application(wi_string_t *login) {
	wd_store_application_t	*application;
	wd_store_result_t		result;
	
	application = wd_store_application_for_login(login, &result);
	
	return (application && wi_is_equal(application->login, login)) ? application->password : NULL;
}



/* Another program may have created an account with the same login */
static void wd_registration_delete_useless_applications(void) {
	wi_enumerator_t			*enumerator;
	wi_array_t				*applications;
	wi_dictionary_t			*accounts;
	wd_store_application_t	*application;
	
	applications = wd_store_applications();
	
	if(!applications || wi_array_count(applications) == 0)
		return;
	
	wd_accounts_begin_reading();
	
	accounts	= wd_accounts_identities(WD_STORE_USER);
	enumerator	= wi_array_data_enumerator(applications);
	
	while(accounts && (application = wi_enumerator_next_data(enumerator))) {
		if(wd_accounts_have_similar_name(accounts, application->login))
			wd_store_delete_application(application->login);
	}
	
	wd_accounts_end_reading();
}



static wd_message_t * wd_registration_application_message(uint32_t number, wd_store_application_t *application, wi_boolean_t address) {
	wd_message_t	*message;
	
	message = wd_message_with_number(number);
	wd_message_add_string(message, application->login);
	wd_message_add_field(message, WI_STR("%@"), wi_time_interval_rfc3339_string(application->time));
	wd_message_add_text(message, application->text);
	
	if(address)
		wd_message_add_attribute(message, WD_FEATURE_APPLICATIONS, WI_STR("ip=%@"), application->ip);
	
	return message;
}



#pragma mark -

static wi_string_t * wd_registration_random_code(void) {
	unsigned char	bytes[WD_REGISTRATION_CODE_LENGTH];
	char			string[WD_REGISTRATION_CODE_LENGTH + 1];
	wi_uinteger_t	i;
	
	if(RAND_bytes(bytes, sizeof(bytes)) != 1)
		wi_log_fatal(WI_STR("Could not create random bytes"));
	
	for(i = 0; i < WD_REGISTRATION_CODE_LENGTH; i++)
		string[i] = WD_REGISTRATION_CODE_CHARACTERS[bytes[i] % 32];
	
	string[i] = '\0';
	
	return wi_string_with_cstring(string);
}



/* What the store has of a code, so that nobody can take one from there. It needs no salt, as nobody can try so many. */
static wi_string_t * wd_registration_hash_of_code(wi_string_t *code) {
	wi_mutable_string_t		*string;
	unsigned char			hash[EVP_MAX_MD_SIZE];
	unsigned int			i, length;
	
	code = wi_string_uppercase_string(code);
	
	if(EVP_Digest(wi_string_cstring(code), wi_string_length(code), hash, &length, EVP_sha256(), NULL) != 1)
		wi_log_fatal(WI_STR("Could not hash an invitation code"));
	
	string = wi_mutable_string();
	
	for(i = 0; i < length; i++)
		wi_mutable_string_append_format(string, WI_STR("%02x"), hash[i]);
	
	return string;
}



static uint32_t wd_registration_find_code(wi_string_t *string, wd_store_code_t **code) {
	wd_store_result_t	result;
	
	if(wi_string_length(string) != WD_REGISTRATION_CODE_LENGTH)
		return 543;
	
	*code = wd_store_code_with_hash(wd_registration_hash_of_code(string), &result);
	
	switch(result) {
		case WD_STORE_DONE:			return 0;
		case WD_STORE_NOT_FOUND:	return 543;
		default:					return 500;
	}
}



static wd_message_t * wd_registration_code_message(wd_store_code_t *code, wi_string_t *creator) {
	wd_message_t	*message;
	
	message = wd_message_with_number(630);
	wd_message_add_field(message, WI_STR("%llu"), code->number);
	wd_message_add_line(message, creator, WD_TEXT_NAME_LIMIT);
	wd_message_add_field(message, WI_STR("%@"), wi_time_interval_rfc3339_string(code->created));
	wd_message_add_field(message, WI_STR("%@"), wi_time_interval_rfc3339_string(code->expires));
	
	if(wi_string_length(code->note) > 0)
		wd_message_add_attribute(message, WD_FEATURE_ACCOUNT, WI_STR("note=%@"), code->note);
	
	return message;
}
