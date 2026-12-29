/* $Id$ */

#include "config.h"

#include <sys/stat.h>
#include <math.h>
#include <stddef.h>
#include <string.h>
#include <unistd.h>
#include <wired/wired.h>

#include "accounts.h"
#include "commands.h"
#include "configfile.h"
#include "events.h"
#include "messages.h"
#include "profiles.h"
#include "ratelimits.h"
#include "registration.h"
#include "remotesettings.h"
#include "rights.h"
#include "server.h"
#include "settings.h"
#include "storage.h"
#include "text.h"

/* like those that Wired Classic Server.app writes */
#define WD_REMOTESETTINGS_BANNER_NAME		"banner-"
#define WD_REMOTESETTINGS_BANNER_SUFFIX		".png"
#define WD_REMOTESETTINGS_MAX_BANNERS		1000


enum _wd_remotesetting_type {
	WD_REMOTESETTING_LINE,
	WD_REMOTESETTING_BANNER,
	WD_REMOTESETTING_BOOLEAN,
	WD_REMOTESETTING_NUMBER,
	WD_REMOTESETTING_SECONDS,
	WD_REMOTESETTING_HOURS,
	WD_REMOTESETTING_NEW_ACCOUNTS,
	WD_REMOTESETTING_GROUP,
	
	/* only used by settings that are fixed */
	WD_REMOTESETTING_LINES,
	WD_REMOTESETTING_EXPRESSION
};
typedef enum _wd_remotesetting_type	wd_remotesetting_type_t;

struct _wd_remotesetting {
	const char						*name;
	wd_remotesetting_type_t			type;
	size_t							offset;
	
	/* of a number, or the length of a line */
	uint64_t						min;
	uint64_t						max;
	
	/* whether a number can also be 0 */
	wi_boolean_t					zero;
	
	wi_boolean_t					fixed;
};
typedef struct _wd_remotesetting	wd_remotesetting_t;


static wi_boolean_t					wd_remotesettings_user_may_change(void);
static const char *					wd_remotesettings_file_state(wi_string_t *);
static void							wd_remotesettings_refuse(const wd_remotesetting_t *);

static uint32_t						wd_remotesettings_read_changes(wi_array_t *, wi_mutable_dictionary_t *, wi_string_t **);
static uint32_t						wd_remotesetting_check(const wd_remotesetting_t *, wi_string_t *, wi_string_t **);

static uint32_t						wd_remotesettings_write(wi_string_t *, wi_mutable_dictionary_t *, wi_string_t *);
static uint32_t						wd_remotesettings_replace_file(wi_string_t *, wi_string_t *, wi_dictionary_t *, wi_boolean_t *);
static wi_boolean_t					wd_remotesettings_are_as_requested(const wd_settings_t *, wi_dictionary_t *);
static uint32_t						wd_remotesettings_check_new_accounts(const wd_settings_t *, wi_dictionary_t *);
static wi_string_t *				wd_remotesettings_write_banner(wi_string_t *, wi_string_t *, wi_string_t *);
static void							wd_remotesettings_delete_banner(wi_string_t *, wi_string_t *);

static void							wd_remotesettings_announce(const wd_settings_t *, const wd_settings_t *);
static void							wd_remotesettings_add_event(const wd_remotesetting_t *, const wd_settings_t *, const wd_settings_t *);
static wd_message_t *				wd_remotesetting_message(uint32_t, const wd_remotesetting_t *, const wd_settings_t *);
static wi_string_t *				wd_remotesetting_config_name(const wd_remotesetting_t *);
static wi_string_t *				wd_remotesetting_value(const wd_remotesetting_t *, const wd_settings_t *);
static wi_boolean_t					wd_remotesetting_is_equal(const wd_remotesetting_t *, const wd_settings_t *, const wd_settings_t *);


#define WD_FIELD(field)				offsetof(wd_settings_t, field)

/* Those that clients can see. All others would only tell an attacker something. */
static const wd_remotesetting_t		wd_remotesettings[] = {
	{ "name",					WD_REMOTESETTING_LINE,			WD_FIELD(name),					1,			200 },
	{ "description",			WD_REMOTESETTING_LINE,			WD_FIELD(description),			1,			1000 },
	{ "banner",					WD_REMOTESETTING_BANNER,		WD_FIELD(banner) },
	{ "idle-time",				WD_REMOTESETTING_SECONDS,		WD_FIELD(idletime),				60,			UINT32_MAX },
	{ "ban-time",				WD_REMOTESETTING_SECONDS,		WD_FIELD(bantime),				60,			2592000 },
	{ "new-accounts",			WD_REMOTESETTING_NEW_ACCOUNTS,	WD_FIELD(newaccounts) },
	{ "new-accounts-group",		WD_REMOTESETTING_GROUP,			WD_FIELD(newaccountsgroup) },
	{ "history-time",			WD_REMOTESETTING_SECONDS,		WD_FIELD(historytime),			0,			UINT32_MAX },
	{ "history-size",			WD_REMOTESETTING_NUMBER,		WD_FIELD(historysize),			WD_SETTINGS_MIN_HISTORY_SIZE, INT64_MAX },
	{ "connects-time",			WD_REMOTESETTING_HOURS,			WD_FIELD(connectstime) },
	{ "news-limit",				WD_REMOTESETTING_NUMBER,		WD_FIELD(newslimit),			0,			UINT32_MAX },
	{ "pictures",				WD_REMOTESETTING_BOOLEAN,		WD_FIELD(pictures) },
	{ "picture-size",			WD_REMOTESETTING_NUMBER,		WD_FIELD(picturesize),			1,			WD_SETTINGS_MAX_PICTURE_SIZE },
	{ "message-pictures",		WD_REMOTESETTING_NUMBER,		WD_FIELD(messagepictures),		1,			WD_SETTINGS_MAX_MESSAGE_PICTURES },
	{ "picture-space",			WD_REMOTESETTING_NUMBER,		WD_FIELD(picturespace),			1000000,	INT64_MAX,	true },
	{ "attachments",			WD_REMOTESETTING_BOOLEAN,		WD_FIELD(attachments) },
	{ "index-time",				WD_REMOTESETTING_SECONDS,		WD_FIELD(indextime),			300,		UINT32_MAX,	true },
	{ "total-downloads",		WD_REMOTESETTING_NUMBER,		WD_FIELD(totaldownloads),		0,			UINT32_MAX },
	{ "total-uploads",			WD_REMOTESETTING_NUMBER,		WD_FIELD(totaluploads),			0,			UINT32_MAX },
	{ "client-downloads",		WD_REMOTESETTING_NUMBER,		WD_FIELD(clientdownloads),		0,			UINT32_MAX },
	{ "client-uploads",			WD_REMOTESETTING_NUMBER,		WD_FIELD(clientuploads),		0,			UINT32_MAX },
	{ "total-download-speed",	WD_REMOTESETTING_NUMBER,		WD_FIELD(totaldownloadspeed),	1024,		UINT32_MAX,	true },
	{ "total-upload-speed",		WD_REMOTESETTING_NUMBER,		WD_FIELD(totaluploadspeed),		1024,		UINT32_MAX,	true },
	
	{ "port",					WD_REMOTESETTING_NUMBER,		WD_FIELD(port),					.fixed = true },
	{ "total-connections",		WD_REMOTESETTING_NUMBER,		WD_FIELD(totalconnections),		.fixed = true },
	{ "client-connections",		WD_REMOTESETTING_NUMBER,		WD_FIELD(clientconnections),	.fixed = true },
	{ "login-timeout",			WD_REMOTESETTING_SECONDS,		WD_FIELD(logintimeout),			.fixed = true },
	{ "zeroconf",				WD_REMOTESETTING_BOOLEAN,		WD_FIELD(zeroconf),				.fixed = true },
	{ "legacy-tls",				WD_REMOTESETTING_BOOLEAN,		WD_FIELD(legacytls),			.fixed = true },
	{ "show-addresses",			WD_REMOTESETTING_BOOLEAN,		WD_FIELD(showaddresses),		.fixed = true },
	{ "show-dot-files",			WD_REMOTESETTING_BOOLEAN,		WD_FIELD(showdotfiles),			.fixed = true },
	{ "show-invisible-files",	WD_REMOTESETTING_BOOLEAN,		WD_FIELD(showinvisiblefiles),	.fixed = true },
	{ "ignore-expression",		WD_REMOTESETTING_EXPRESSION,	WD_FIELD(ignoreexpression),		.fixed = true },
	{ "attachments-folder",		WD_REMOTESETTING_LINE,			WD_FIELD(attachmentsfolder),	.fixed = true },
	{ "search-method",			WD_REMOTESETTING_LINE,			WD_FIELD(searchmethod),			.fixed = true },
	{ "register",				WD_REMOTESETTING_BOOLEAN,		WD_FIELD(_register),			.fixed = true },
	{ "events-time",			WD_REMOTESETTING_HOURS,			WD_FIELD(eventstime),			.fixed = true },
	{ "tracker",				WD_REMOTESETTING_LINES,			WD_FIELD(tracker),				.fixed = true },
	{ "url",					WD_REMOTESETTING_LINE,			WD_FIELD(url),					.fixed = true },
	{ "bandwidth",				WD_REMOTESETTING_NUMBER,		WD_FIELD(bandwidth),			.fixed = true }
};


/* After the file was changed by hand or by another program. Returns false if it can't be used. */
wi_boolean_t wd_remotesettings_reload(wi_boolean_t *index_changed) {
	const wd_settings_t		*old_settings;
	wi_boolean_t			result;
	
	wd_settings_begin_changing();
	
	old_settings	= wd_settings;
	result			= wd_settings_read_config();
	
	if(result) {
		wd_settings_apply_settings();
		wd_settings_schedule_settings();
		wd_remotesettings_announce(old_settings, wd_settings);
		
		*index_changed = wd_settings->index_changed;
	}
	
	wd_settings_end_changing();
	
	return result;
}



#pragma mark -

uint32_t wd_remotesettings_reply(void) {
	const wd_settings_t		*settings;
	const char				*state;
	wi_uinteger_t			i;
	
	if(!wd_remotesettings_user_may_change())
		return 516;
	
	wd_settings_begin_changing();
	settings	= wd_settings;
	state		= wd_remotesettings_file_state(wd_storage_read_file(wi_settings_config_path));
	wd_settings_end_changing();
	
	for(i = 0; i < WI_ARRAY_SIZE(wd_remotesettings); i++)
		wd_reply_message(wd_remotesetting_message(650, &wd_remotesettings[i], settings));
	
	wd_message_add_attribute(wd_command_result(), WD_FEATURE_SETTINGS, WI_STR("file=%s"), state);
	
	return 0;
}



/* The arguments are attributes with the names of settings. All of them change, or none. */
uint32_t wd_remotesettings_change(wi_array_t *arguments, wi_uinteger_t *retry) {
	wi_mutable_dictionary_t		*changes;
	wi_string_t					*banner = NULL;
	const wd_settings_t			*old_settings;
	uint32_t					code;
	
	if(!wd_remotesettings_user_may_change())
		return 516;
	
	changes	= wi_mutable_dictionary();
	code	= wd_remotesettings_read_changes(arguments, changes, &banner);
	
	if(code != 0)
		return code;
	
	if(!wd_ratelimits_count(WD_RATELIMIT_SETTINGS, wd_users_user_for_thread(), retry))
		return 541;
	
	wd_settings_begin_changing();
	
	old_settings	= wd_settings;
	code			= wd_remotesettings_write(wd_storage_resolved_path(wi_settings_config_path), changes, banner);
	
	if(code == 0 && wd_settings != old_settings) {
		wd_settings_apply_change();
		wd_remotesettings_announce(old_settings, wd_settings);
	}
	
	wd_settings_end_changing();
	
	return code;
}



static wi_boolean_t wd_remotesettings_user_may_change(void) {
	wd_user_t	*user = wd_users_user_for_thread();
	
	return (wd_user_state(user) == WD_USER_LOGGED_IN && (wd_user_rights(user) & WD_RIGHT_CHANGE_SETTINGS));
}



/* Whether settings can be changed, given the current contents of the file or NULL. Must be called between
   wd_settings_begin_changing() and wd_settings_end_changing(). */
static const char * wd_remotesettings_file_state(wi_string_t *contents) {
	if(!wd_storage_can_replace_file(wi_settings_config_path))
		return "unwritable";
	
	return wi_is_equal(contents, wd_settings_contents()) ? "writable" : "changed";
}



/* Tells the client which one was not accepted */
static void wd_remotesettings_refuse(const wd_remotesetting_t *setting) {
	wd_message_add_attribute(wd_command_result(), WD_FEATURE_SETTINGS, WI_STR("setting=%s"), setting->name);
}



#pragma mark -

/* The values as they are written to the file, by their names there. An empty one stands for the default. */
static uint32_t wd_remotesettings_read_changes(wi_array_t *arguments, wi_mutable_dictionary_t *changes, wi_string_t **banner) {
	const wd_remotesetting_t	*setting;
	wi_string_t					*value;
	wi_uinteger_t				i;
	uint32_t					code;
	
	for(i = 0; i < WI_ARRAY_SIZE(wd_remotesettings); i++) {
		setting	= &wd_remotesettings[i];
		value	= wd_command_attribute(arguments, 0, setting->name);
		
		if(!value)
			continue;
		
		/* what follows after a zero byte would not be checked */
		if(strlen(wi_string_cstring(value)) != wi_string_length(value)) {
			wd_remotesettings_refuse(setting);
			
			return 542;
		}
		
		value	= wi_string_by_deleting_surrounding_whitespace(value);
		code	= setting->fixed ? 516 : (wi_string_length(value) == 0) ? 0 : wd_remotesetting_check(setting, value, &value);
		
		if(code != 0) {
			wd_remotesettings_refuse(setting);
			
			return code;
		}
		
		if(setting->type == WD_REMOTESETTING_BANNER)
			*banner = value;
		
		wi_mutable_dictionary_set_data_for_key(changes, value, wd_remotesetting_config_name(setting));
	}
	
	return 0;
}



/* The value is not empty. If it is accepted, the result is how it is written. */
static uint32_t wd_remotesetting_check(const wd_remotesetting_t *setting, wi_string_t *value, wi_string_t **result) {
	uint64_t	number;
	
	switch(setting->type) {
		case WD_REMOTESETTING_LINE:
			return (wi_string_length(value) >= setting->min && wi_string_length(value) <= setting->max && wd_text_is_valid(value, false)) ? 0 : 542;
		
		case WD_REMOTESETTING_BANNER:
			return wd_profiles_image_is_valid(value, false) ? 0 : 542;
		
		case WD_REMOTESETTING_BOOLEAN:
			if(!wi_is_equal(value, WI_STR("0")) && !wi_is_equal(value, WI_STR("1")))
				return 542;
			
			*result = wi_is_equal(value, WI_STR("1")) ? WI_STR("yes") : WI_STR("no");
			
			return 0;
		
		case WD_REMOTESETTING_NUMBER:
		case WD_REMOTESETTING_SECONDS:
			if(!wd_text_parse_number(wi_string_cstring(value), UINT64_MAX, &number) || number > setting->max ||
			   (number < setting->min && !(setting->zero && number == 0)))
				return 542;
			
			/* the file would read leading zeros as an octal number */
			*result = wi_string_with_format(WI_STR("%llu"), number);
			
			return 0;
		
		case WD_REMOTESETTING_HOURS:
			return wi_is_equal(value, wd_text_well_formed_hours(value)) ? 0 : 542;
		
		case WD_REMOTESETTING_NEW_ACCOUNTS:
			return wd_registration_mode_is_valid(value) ? 0 : 542;
		
		/* whether it exists is checked when it is used */
		case WD_REMOTESETTING_GROUP:
			return (wi_string_length(value) <= WD_TEXT_NAME_LIMIT && wd_text_is_valid(value, false)) ? 0 : 540;
		
		case WD_REMOTESETTING_LINES:
		case WD_REMOTESETTING_EXPRESSION:
			break;
	}
	
	return 516;
}



#pragma mark -

/* Changes the file, and uses it if exactly these settings are different then. The banner is NULL if it stays the same. Must be
   called between wd_settings_begin_changing() and wd_settings_end_changing(). */
static uint32_t wd_remotesettings_write(wi_string_t *path, wi_mutable_dictionary_t *changes, wi_string_t *banner) {
	wi_enumerator_t		*enumerator;
	wi_string_t			*contents, *old_contents, *old_banner, *new_banner = NULL, *name, *value;
	const char			*state;
	uint32_t			code = 500;
	int					folder;
	wi_boolean_t		is_file_problem = true;
	
	if(!path || !wd_storage_lock_folder(path, &folder)) {
		wd_message_add_attribute(wd_command_result(), WD_FEATURE_SETTINGS, WI_STR("file=unwritable"));
		
		return 500;
	}
	
	old_contents	= contents = wd_storage_read_file(path);
	old_banner		= wi_autorelease(wi_retain(wd_settings_values()->banner));
	state			= wd_remotesettings_file_state(contents);
	
	if(strcmp(state, "writable") == 0) {
		if(banner && wi_string_length(banner) > 0) {
			new_banner = wd_remotesettings_write_banner(path, banner, old_banner);
			
			if(new_banner)
				wi_mutable_dictionary_set_data_for_key(changes, new_banner, WI_STR("banner"));
		}
		
		if(new_banner || !banner || wi_string_length(banner) == 0) {
			enumerator = wi_array_data_enumerator(wi_dictionary_all_keys(changes));
			
			while((name = wi_enumerator_next_data(enumerator))) {
				value		= wi_dictionary_data_for_key(changes, name);
				contents	= wd_configfile_by_setting(contents, name, (wi_string_length(value) > 0) ? value : NULL);
			}
			
			code = wi_is_equal(contents, old_contents) ? 0 : wd_remotesettings_replace_file(path, contents, changes, &is_file_problem);
		}
		
		/* somebody can have changed it meanwhile */
		if(code == 500) {
			state = wd_remotesettings_file_state(wd_storage_read_file(path));
			
			if(strcmp(state, "writable") == 0)
				state = "unwritable";
		}
	}
	
	if(code == 500 && is_file_problem)
		wd_message_add_attribute(wd_command_result(), WD_FEATURE_SETTINGS, WI_STR("file=%s"), state);
	
	if(code != 0)
		wd_remotesettings_delete_banner(path, new_banner);
	else if(banner)
		wd_remotesettings_delete_banner(path, old_banner);
	
	wd_storage_unlock_folder(folder);
	
	return code;
}



/* If it fails with a 500, the last argument says whether the file is the reason */
static uint32_t wd_remotesettings_replace_file(wi_string_t *path, wi_string_t *contents, wi_dictionary_t *changes, wi_boolean_t *is_file_problem) {
	const wd_settings_t		*new_values;
	wi_string_t				*temporary;
	struct stat				sb;
	uint32_t				code = 500;
	
	if(stat(wi_string_cstring(path), &sb) < 0)
		return 500;
	
	temporary = wd_storage_prepare_file(path, wi_string_cstring(contents), wi_string_length(contents), sb.st_mode & 0777);
	
	if(!temporary)
		return 500;
	
	/* what counts is not what was written, but how it is read */
	new_values = wd_settings_read_new_values(temporary);
	
	if(!new_values || !wd_settings_new_values_are_equal_except(wi_dictionary_all_keys(changes)) ||
	   !wd_remotesettings_are_as_requested(new_values, changes)) {
		wi_log_error(WI_STR("Not changing %@, as it would be read in another way"), path);
		*is_file_problem = false;
	} else {
		/* from here on, the rights and the group stay as they are checked */
		wd_accounts_begin_reading();
		
		code = wd_remotesettings_user_may_change() ? wd_remotesettings_check_new_accounts(new_values, changes) : 516;
		*is_file_problem = (code == 0);
		
		/* an editor doesn't lock the folder */
		if(code == 0) {
			if(!wi_is_equal(wd_storage_read_file(path), wd_settings_contents()) ||
			   !wd_storage_write_file(wi_string_with_format(WI_STR("%@.previous"), path), wd_settings_contents(), sb.st_mode & 0777) ||
			   !wd_storage_commit_file(path, temporary))
				code = 500;
			else
				wd_settings_use_new_values(contents);
		}
		
		wd_accounts_end_reading();
	}
	
	if(code == 0) {
		wd_storage_sync_folder(wi_string_by_deleting_last_path_component(path));
	} else {
		wd_storage_discard_file(temporary);
		wd_settings_discard_new_values();
	}
	
	return code;
}



static wi_boolean_t wd_remotesettings_are_as_requested(const wd_settings_t *values, wi_dictionary_t *changes) {
	const wd_remotesetting_t	*setting;
	wi_string_t					*name, *value, *requested_value;
	wi_uinteger_t				i;
	wi_boolean_t				is_as_requested;
	
	for(i = 0; i < WI_ARRAY_SIZE(wd_remotesettings); i++) {
		setting			= &wd_remotesettings[i];
		name			= wd_remotesetting_config_name(setting);
		requested_value	= wi_dictionary_data_for_key(changes, name);
		
		if(!requested_value)
			continue;
		
		if(wi_string_length(requested_value) == 0) {
			is_as_requested = wd_settings_new_value_is_default(name);
		}
		else if(setting->type == WD_REMOTESETTING_BANNER) {
			is_as_requested = wi_is_equal(values->banner, requested_value);
		} else {
			value = wd_remotesetting_value(setting, values);
			
			if(setting->type == WD_REMOTESETTING_BOOLEAN)
				value = wi_is_equal(value, WI_STR("1")) ? WI_STR("yes") : WI_STR("no");
			
			is_as_requested = wi_is_equal(value, requested_value);
		}
		
		if(!is_as_requested)
			return false;
	}
	
	return true;
}



/* Nobody can let others register and get more than they have themselves. A new group counts while nobody can register as
   well, as somebody with more rights can allow it later without looking at the group. What was set before stays allowed. */
static uint32_t wd_remotesettings_check_new_accounts(const wd_settings_t *values, wi_dictionary_t *changes) {
	const wd_remotesetting_t	*setting = NULL;
	wd_account_t				*group;
	wd_accounts_result_t		result = WD_ACCOUNTS_OK;
	wi_string_t					*name;
	wi_uinteger_t				i;
	uint32_t					code = 0;
	wi_boolean_t				is_new_group;
	
	for(i = 0; i < WI_ARRAY_SIZE(wd_remotesettings); i++) {
		if((wd_remotesettings[i].type == WD_REMOTESETTING_NEW_ACCOUNTS || wd_remotesettings[i].type == WD_REMOTESETTING_GROUP) &&
		   !wd_remotesetting_is_equal(&wd_remotesettings[i], values, wd_settings_values()))
			setting = &wd_remotesettings[i];
	}
	
	name			= values->newaccountsgroup;
	is_new_group	= !wi_is_equal(name, wd_settings_values()->newaccountsgroup);
	
	if(!setting || !name || wi_string_length(name) == 0)
		return 0;
	
	group = wd_accounts_read_group(name);
	
	if(!group)
		code = (setting->type == WD_REMOTESETTING_GROUP) ? 540 : 0;
	else if(is_new_group || !wi_is_equal(values->newaccounts, WI_STR("off")))
		result = wd_accounts_check_group_for_registration(group);
	
	if(result != WD_ACCOUNTS_OK)
		code = (result == WD_ACCOUNTS_DENIED) ? 516 : 500;
	
	if(code == 516 || code == 540)
		wd_remotesettings_refuse(setting);
	
	return code;
}



#pragma mark -

/* The server only loads a banner again if it has another name than the old one, whose file can be missing. Returns the new
   path, or NULL. */
static wi_string_t * wd_remotesettings_write_banner(wi_string_t *config_path, wi_string_t *banner, wi_string_t *old_path) {
	wi_string_t		*folder, *path;
	wi_data_t		*data;
	wi_uinteger_t	i;
	
	data	= wi_data_with_base64(banner);
	folder	= wi_string_by_deleting_last_path_component(config_path);
	
	for(i = 1; i <= WD_REMOTESETTINGS_MAX_BANNERS; i++) {
		path = wi_string_by_appending_path_component(folder, wi_string_with_format(WI_STR("%s%u%s"),
			WD_REMOTESETTINGS_BANNER_NAME, i, WD_REMOTESETTINGS_BANNER_SUFFIX));
		
		if(wd_storage_is_missing(path) && !wi_is_equal(path, old_path))
			return wd_storage_write_bytes(path, wi_data_bytes(data), wi_data_length(data), 0644) ? path : NULL;
	}
	
	wi_log_error(WI_STR("Could not write a banner: There are too many next to %@"), config_path);
	
	return NULL;
}



/* Only one that this server or Wired Classic Server.app has written */
static void wd_remotesettings_delete_banner(wi_string_t *config_path, wi_string_t *path) {
	wi_string_t		*name;
	const char		*string;
	
	if(!path || !wi_is_equal(wi_string_by_deleting_last_path_component(path), wi_string_by_deleting_last_path_component(config_path)))
		return;
	
	name	= wi_string_last_path_component(path);
	string	= wi_string_cstring(name);
	
	if(!wi_string_has_prefix(name, WI_STR(WD_REMOTESETTINGS_BANNER_NAME)))
		return;
	
	string += strlen(WD_REMOTESETTINGS_BANNER_NAME);
	
	if(strcmp(string + strspn(string, "0123456789"), WD_REMOTESETTINGS_BANNER_SUFFIX) == 0)
		(void) unlink(wi_string_cstring(path));
}



#pragma mark -

/* Nobody has done it if the file was read again */
static void wd_remotesettings_add_event(const wd_remotesetting_t *setting, const wd_settings_t *old_settings, const wd_settings_t *new_settings) {
	wd_store_event_t	*event;
	
	event = wd_events_event("setting-changed", wd_users_user_for_thread());
	wd_events_set_subject(event, wi_string_with_cstring(setting->name));
	
	if(setting->type != WD_REMOTESETTING_BANNER)
		wd_events_set_values(event, wd_remotesetting_value(setting, old_settings), wd_remotesetting_value(setting, new_settings));
	
	wd_events_add(event);
}



/* To all who may read them */
static void wd_remotesettings_announce(const wd_settings_t *old_settings, const wd_settings_t *new_settings) {
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*messages;
	wi_array_t				*users;
	wd_user_t				*user;
	wi_uinteger_t			i;
	
	messages = wi_mutable_array();
	
	for(i = 0; i < WI_ARRAY_SIZE(wd_remotesettings); i++) {
		if(!wd_remotesetting_is_equal(&wd_remotesettings[i], old_settings, new_settings)) {
			wi_mutable_array_add_data(messages, wd_remotesetting_message(651, &wd_remotesettings[i], new_settings));
			wd_remotesettings_add_event(&wd_remotesettings[i], old_settings, new_settings);
		}
	}
	
	users = wd_users_all_users();
	
	wd_accounts_begin_reading();
	
	enumerator = wi_array_data_enumerator(users);
	
	while((user = wi_enumerator_next_data(enumerator))) {
		if(!(wd_user_features(user) & WD_FEATURE_SETTINGS) || wd_user_state(user) != WD_USER_LOGGED_IN ||
		   !(wd_user_rights(user) & WD_RIGHT_CHANGE_SETTINGS))
			continue;
		
		for(i = 0; i < wi_array_count(messages); i++)
			wd_sreply_message(user, WI_ARRAY(messages, i));
	}
	
	wd_accounts_end_reading();
}



static wd_message_t * wd_remotesetting_message(uint32_t number, const wd_remotesetting_t *setting, const wd_settings_t *settings) {
	wd_message_t	*message;
	
	message = wd_message_with_number(number);
	wd_message_add_field(message, WI_STR("%s"), setting->name);
	wd_message_add_string(message, wd_remotesetting_value(setting, settings));
	
	if(setting->type != WD_REMOTESETTING_BANNER)
		wd_message_add_attribute(message, WD_FEATURE_SETTINGS, WI_STR("default=%@"), wd_remotesetting_value(setting, wd_settings_defaults()));
	
	if(setting->fixed)
		wd_message_add_attribute(message, WD_FEATURE_SETTINGS, WI_STR("fixed=1"));
	
	return message;
}



/* The one in the file has spaces */
static wi_string_t * wd_remotesetting_config_name(const wd_remotesetting_t *setting) {
	return wi_array_components_joined_by_string(wi_string_components_separated_by_string(wi_string_with_cstring(setting->name), WI_STR("-")), WI_STR(" "));
}



/* As clients get it */
static wi_string_t * wd_remotesetting_value(const wd_remotesetting_t *setting, const wd_settings_t *settings) {
	const void				*field = (const char *) settings + setting->offset;
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*lines;
	wi_string_t				*string = NULL;
	
	switch(setting->type) {
		case WD_REMOTESETTING_LINE:
		case WD_REMOTESETTING_GROUP:
			string = *(wi_string_t **) field;
			break;
		
		case WD_REMOTESETTING_BANNER:
			break;
		
		case WD_REMOTESETTING_BOOLEAN:
			return *(wi_boolean_t *) field ? WI_STR("1") : WI_STR("0");
		
		case WD_REMOTESETTING_NUMBER:
			return wi_string_with_format(WI_STR("%llu"), (unsigned long long) *(wi_uinteger_t *) field);
		
		case WD_REMOTESETTING_SECONDS:
			return wi_string_with_format(WI_STR("%.0f"), floor(WI_MIN(*(wi_time_interval_t *) field, UINT32_MAX)));
		
		case WD_REMOTESETTING_HOURS:
			string = wd_text_well_formed_hours(*(wi_string_t **) field);
			
			return string ? string : WI_STR("0");
		
		case WD_REMOTESETTING_NEW_ACCOUNTS:
			string = *(wi_string_t **) field;
			
			return wd_registration_mode_is_valid(string) ? string : WI_STR("off");
		
		case WD_REMOTESETTING_LINES:
			lines		= wi_mutable_array();
			enumerator	= wi_array_data_enumerator(*(wi_array_t **) field);
			
			while((string = wi_enumerator_next_data(enumerator)))
				wi_mutable_array_add_data(lines, wd_text_line(string, WD_TEXT_LIMIT));
			
			return wi_array_components_joined_by_string(lines, WI_STR(WD_GROUP_SEPARATOR_STR));
		
		case WD_REMOTESETTING_EXPRESSION:
			if(*(wi_regexp_t **) field)
				string = wi_regexp_string(*(wi_regexp_t **) field);
			break;
	}
	
	return string ? wd_text_line(string, WD_TEXT_LIMIT) : WI_STR("");
}



static wi_boolean_t wd_remotesetting_is_equal(const wd_remotesetting_t *setting, const wd_settings_t *settings, const wd_settings_t *other_settings) {
	if(setting->type == WD_REMOTESETTING_BANNER)
		return wi_is_equal(settings->banner, other_settings->banner);
	
	return wi_is_equal(wd_remotesetting_value(setting, settings), wd_remotesetting_value(setting, other_settings));
}
