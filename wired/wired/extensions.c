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

#include "boards.h"
#include "connections.h"
#include "extensions.h"
#include "history.h"
#include "messages.h"
#include "pictures.h"
#include "profiles.h"
#include "reactions.h"
#include "registration.h"
#include "server.h"
#include "settings.h"
#include "store.h"
#include "style.h"
#include "text.h"


/* what this server implements, and the draft that describes it */
#define WD_EXTENSIONS_FRAMEWORK			1
#define WD_EXTENSIONS_DRAFT				1


struct _wd_capability {
	const char							*name;
	uint32_t							version;
	wd_features_t						feature;
	
	/* what version 2 has in addition */
	wd_features_t						second_feature;
	
	/* the other one that it is of no use without */
	wd_features_t						needed_feature;
	
	/* whether it can only be offered while the store works */
	wi_boolean_t						stored;
};
typedef struct _wd_capability			wd_capability_t;


static wi_boolean_t						wd_extensions_framework_is_supported(wi_string_t *);
static wi_boolean_t						wd_extensions_draft_is_supported(wi_array_t *);
static uint32_t							wd_extensions_offered_version(wi_array_t *, const char *);
static const char *						wd_extensions_value(wi_string_t *, const char *);
static void								wd_extensions_send_parameters(wd_user_t *);


/* Everything that this server has beyond Wired 1.1, with the highest version */
static const wd_capability_t			wd_capabilities[] = {
	{ "transfers",	1,	WD_FEATURE_TRANSFERS,	0,						0,						false },
	{ "entries",	1,	WD_FEATURE_ENTRIES,		0,						0,						true },
	{ "style",		1,	WD_FEATURE_STYLE,		0,						WD_FEATURE_ENTRIES,		true },
	{ "change",		2,	WD_FEATURE_CHANGE,		WD_FEATURE_REPLIES,		WD_FEATURE_ENTRIES,		true },
	{ "rights",		1,	WD_FEATURE_RIGHTS,		0,						0,						false },
	{ "account",	2,	WD_FEATURE_ACCOUNT,		WD_FEATURE_APPLICATIONS,	0,						true },
	{ "page",		1,	WD_FEATURE_PAGE,		0,						0,						true },
	{ "boards",		1,	WD_FEATURE_BOARDS,		0,						WD_FEATURE_ENTRIES,		true },
	{ "profile",	1,	WD_FEATURE_PROFILE,		0,						0,						true },
	{ "files",		1,	WD_FEATURE_FILES,		0,						0,						true },
	{ "pictures",	1,	WD_FEATURE_PICTURES,	0,						WD_FEATURE_ENTRIES,		true },
	{ "settings",	1,	WD_FEATURE_SETTINGS,	0,						0,						false },
	{ "monitor",	1,	WD_FEATURE_MONITOR,		0,						0,						false },
	{ "events",		1,	WD_FEATURE_EVENTS,		0,						0,						true },
};


/* The first extension that a client sends decides, also if the session stays a plain one because of it */
void wd_extensions_negotiate(wd_user_t *user, wi_string_t *extension) {
	wi_mutable_string_t		*granted;
	wi_array_t				*items;
	wd_features_t			features = WD_FEATURE_EXTENDED;
	uint32_t				version;
	wi_uinteger_t			i;
	
	if(!wd_user_begin_negotiation(user) || wi_socket_is_legacy(wd_user_socket(user)))
		return;
	
	items = wi_string_components_separated_by_string(extension, WI_STR(" "));
	
	if(!wd_extensions_framework_is_supported(WI_ARRAY(items, 0)) || !wd_extensions_draft_is_supported(items))
		return;
	
	granted = wi_mutable_string_with_format(WI_STR("x%u draft=%u"), WD_EXTENSIONS_FRAMEWORK, WD_EXTENSIONS_DRAFT);
	
	for(i = 0; i < WI_ARRAY_SIZE(wd_capabilities); i++) {
		version = wd_extensions_offered_version(items, wd_capabilities[i].name);
		
		if(version > 0 && (features & wd_capabilities[i].needed_feature) == wd_capabilities[i].needed_feature &&
		   (!wd_capabilities[i].stored || (wd_store_is_available() && wd_boards_load())) &&
		   (wd_capabilities[i].feature != WD_FEATURE_PICTURES || wd_pictures_are_available())) {
			wi_mutable_string_append_format(granted, WI_STR(" %s=%u"),
				wd_capabilities[i].name, WI_MIN(version, wd_capabilities[i].version));
			
			features |= wd_capabilities[i].feature;
			
			if(version >= 2)
				features |= wd_capabilities[i].second_feature;
		}
	}
	
	wd_user_set_extension(user, granted, features);
	wd_extensions_send_parameters(user);
}



/* A client for a later framework gets the one of this server */
static wi_boolean_t wd_extensions_framework_is_supported(wi_string_t *item) {
	uint64_t		framework;
	
	return (wi_string_has_prefix(item, WI_STR("x")) &&
			wd_text_parse_number(wi_string_cstring(item) + 1, UINT32_MAX, &framework) &&
			framework >= WD_EXTENSIONS_FRAMEWORK);
}



/* Two programs that follow different drafts would misunderstand each other */
static wi_boolean_t wd_extensions_draft_is_supported(wi_array_t *items) {
	wi_string_t			*item, *mark;
	wi_uinteger_t		i, marks = 0;
	
	mark = wi_string_with_format(WI_STR("draft=%u"), WD_EXTENSIONS_DRAFT);
	
	for(i = 1; i < wi_array_count(items); i++) {
		item = WI_ARRAY(items, i);
		
		if(wi_is_equal(item, WI_STR("draft")) || wd_extensions_value(item, "draft")) {
			if(!wi_is_equal(item, mark))
				return false;
			
			marks++;
		}
	}
	
	return (marks == 1);
}



/* Returns 0 if the client does not offer the capability */
static uint32_t wd_extensions_offered_version(wi_array_t *items, const char *name) {
	const char			*value;
	uint64_t			version;
	wi_uinteger_t		i;
	
	for(i = 1; i < wi_array_count(items); i++) {
		value = wd_extensions_value(WI_ARRAY(items, i), name);
		
		if(value && wd_text_parse_number(value, UINT32_MAX, &version))
			return version;
	}
	
	return 0;
}



/* Returns what follows after "name=", or NULL if the item has another name */
static const char * wd_extensions_value(wi_string_t *item, const char *name) {
	const char		*string = wi_string_cstring(item);
	size_t			length = strlen(name);
	
	return (strncmp(string, name, length) == 0 && string[length] == '=') ? string + length + 1 : NULL;
}



static void wd_extensions_send_parameters(wd_user_t *user) {
	wd_message_t			*message;
	wi_mutable_string_t		*parameters;
	wd_features_t			features = wd_user_features(user);
	
	parameters = wi_mutable_string_with_format(WI_STR("protocol=%s command=%u text=%u"),
		WD_EXTENSIONS_PROTOCOL_VERSION, WD_INPUT_MAX_SIZE, WD_TEXT_LIMIT);
	
	if(features & WD_FEATURE_ENTRIES) {
		wi_mutable_string_append_format(parameters, WI_STR(" store=%@ history=%lld latest=%u"),
			wd_store_last_identifier(), wd_history_time(), WD_HISTORY_LATEST);
	}
	
	/* with the time, clients know how long an entry can still be edited */
	if(features & WD_FEATURE_CHANGE) {
		wi_mutable_string_append_format(parameters, WI_STR(" edit=%lld time=%@"),
			wd_history_edit_time(), wi_time_interval_rfc3339_string(wi_time_interval()));
	}
	
	if(features & WD_FEATURE_ENTRIES)
		wi_mutable_string_append_format(parameters, WI_STR(" lines=%u"), WD_HISTORY_LINES);
	
	if(features & WD_FEATURE_STYLE)
		wi_mutable_string_append_format(parameters, WI_STR(" styles=%u"), WD_STYLE_MAX_RANGES);
	
	/* they can be switched off since the capability was granted */
	if(features & WD_FEATURE_PICTURES) {
		wi_mutable_string_append_format(parameters, WI_STR(" pictures=%u picture-size=%u"),
			wd_settings->pictures ? wd_settings->messagepictures : 0, wd_settings->picturesize);
	}
	
	if(features & WD_FEATURE_REPLIES)
		wi_mutable_string_append_format(parameters, WI_STR(" reactions=%u"), WD_REACTIONS_LIMIT);
	
	if(features & WD_FEATURE_PROFILE)
		wi_mutable_string_append_format(parameters, WI_STR(" image-size=%u"), WD_PROFILES_IMAGE_SIZE);
	
	/* what is sent later must not be older */
	wd_accounts_begin_reading();
	
	if(features & WD_FEATURE_ACCOUNT)
		wi_mutable_string_append_format(parameters, WI_STR(" register=%s"), wd_registration_mode_name(features));
	
	message = wd_message_with_number(210);
	wd_message_add_string(message, wd_user_extension(user));
	wd_message_add_string(message, parameters);
	
	wd_sreply_message(user, message);
	
	wd_accounts_end_reading();
}



/* The configuration has changed, or the group for new accounts, and with it perhaps the parameters */
void wd_extensions_announce_parameters(void) {
	wi_enumerator_t		*enumerator;
	wd_user_t			*user;
	
	enumerator = wi_array_data_enumerator(wd_users_all_users());
	
	while((user = wi_enumerator_next_data(enumerator))) {
		if(wd_user_features(user) & WD_FEATURE_EXTENDED)
			wd_extensions_send_parameters(user);
	}
}
