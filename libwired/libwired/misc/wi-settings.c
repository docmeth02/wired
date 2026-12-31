/* $Id$ */

/*
 *  Copyright (c) 2005-2009 Axel Andersson
 *  Copyright (c) 2026 docmeth02 et al.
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
#include <stdarg.h>
#include <stdio.h>
#include <unistd.h>
#include <string.h>
#include <errno.h>
#include <math.h>
#include <pwd.h>
#include <grp.h>
#include <netdb.h>

#include <wired/wi-array.h>
#include <wired/wi-compat.h>
#include <wired/wi-date.h>
#include <wired/wi-data.h>
#include <wired/wi-file.h>
#include <wired/wi-fs.h>
#include <wired/wi-log.h>
#include <wired/wi-private.h>
#include <wired/wi-settings.h>
#include <wired/wi-string.h>
#include <wired/wi-system.h>
#include <wired/wi-regexp.h>
#include <wired/wi-runtime.h>

union _wi_settings_value {
	wi_boolean_t					boolean;
	wi_uinteger_t					number;
	wi_time_interval_t				time_interval;
	uid_t							uid;
	gid_t							gid;
	wi_runtime_instance_t			*instance;
};
typedef union _wi_settings_value	_wi_settings_value_t;


struct _wi_settings {
	wi_runtime_base_t				base;
	
	wi_settings_spec_t				*spec;
	wi_uinteger_t					count;
	
	_wi_settings_value_t			*values;
	wi_mutable_array_t				*replaced_instances;
	
	wi_string_t						*file;
	wi_uinteger_t					line;
};


static void							_wi_settings_dealloc(wi_runtime_instance_t *);

static wi_boolean_t					_wi_settings_parse_setting(wi_settings_t *, wi_string_t *);
static wi_boolean_t					_wi_settings_set_value(wi_settings_t *, wi_string_t *, wi_string_t *);
static wi_uinteger_t				_wi_settings_index_of_name(wi_settings_t *, wi_string_t *);
static void							_wi_settings_log_error(wi_settings_t *, wi_string_t *);

static wi_boolean_t					_wi_settings_set_bool(wi_settings_t *, wi_uinteger_t, wi_string_t *, wi_string_t *);
static wi_boolean_t					_wi_settings_set_number(wi_settings_t *, wi_uinteger_t, wi_string_t *, wi_string_t *);
static wi_boolean_t					_wi_settings_set_string(wi_settings_t *, wi_uinteger_t, wi_string_t *, wi_string_t *);
static wi_boolean_t					_wi_settings_set_string_array(wi_settings_t *, wi_uinteger_t, wi_string_t *, wi_string_t *);
static wi_boolean_t					_wi_settings_set_path(wi_settings_t *, wi_uinteger_t, wi_string_t *, wi_string_t *);
static wi_boolean_t					_wi_settings_set_user(wi_settings_t *, wi_uinteger_t, wi_string_t *, wi_string_t *);
static wi_boolean_t					_wi_settings_set_group(wi_settings_t *, wi_uinteger_t, wi_string_t *, wi_string_t *);
static wi_boolean_t					_wi_settings_set_port(wi_settings_t *, wi_uinteger_t, wi_string_t *, wi_string_t *);
static wi_boolean_t					_wi_settings_set_regexp(wi_settings_t *, wi_uinteger_t, wi_string_t *, wi_string_t *);
static wi_boolean_t					_wi_settings_set_time_interval(wi_settings_t *, wi_uinteger_t, wi_string_t *, wi_string_t *);

static wi_boolean_t					_wi_settings_parse_number(wi_string_t *, wi_uinteger_t, wi_uinteger_t *);

static void							_wi_settings_set_defaults(wi_settings_t *);
static void							_wi_settings_discard(wi_settings_t *);
static void							_wi_settings_apply(wi_settings_t *);
static void							_wi_settings_apply_instance(wi_settings_t *, wi_uinteger_t);


wi_string_t							*wi_settings_config_path = NULL;

static wi_runtime_id_t				_wi_settings_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			_wi_settings_runtime_class = {
	"wi_settings_t",
	_wi_settings_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};



void wi_settings_register(void) {
	_wi_settings_runtime_id = wi_runtime_register_class(&_wi_settings_runtime_class);
}



void wi_settings_initialize(void) {
}



#pragma mark -

wi_runtime_id_t wi_settings_runtime_id(void) {
	return _wi_settings_runtime_id;
}



#pragma mark -

wi_settings_t * wi_settings_alloc(void) {
	return wi_runtime_create_instance(_wi_settings_runtime_id, sizeof(wi_settings_t));
}



wi_settings_t * wi_settings_init_with_spec(wi_settings_t *settings, wi_settings_spec_t *spec, wi_uinteger_t count) {
	settings->spec = spec;
	settings->count = count;
	settings->values = wi_malloc(count * sizeof(_wi_settings_value_t));
	settings->replaced_instances = wi_array_init(wi_mutable_array_alloc());
	
	return settings;
}



static void _wi_settings_dealloc(wi_runtime_instance_t *instance) {
	wi_settings_t		*settings = instance;
	
	wi_free(settings->values);
	wi_release(settings->replaced_instances);
}



#pragma mark -

/*
	Changes nothing if the file has a value that can't be used. A setting with an unknown name
	is only a warning, as it can come from another version.
*/

wi_boolean_t wi_settings_read_file(wi_settings_t *settings) {
	wi_log_info(WI_STR("Reading %@"), wi_settings_config_path);
	
	return wi_settings_read_file_at_path(settings, wi_settings_config_path);
}



wi_boolean_t wi_settings_read_file_at_path(wi_settings_t *settings, wi_string_t *path) {
	wi_file_t		*file;
	wi_string_t		*string;
	char			byte;
	wi_boolean_t	result = true;
	
	file = wi_file_for_reading(path);
	
	if(!file) {
		wi_log_error(WI_STR("Could not open %@: %s"), path, strerror(errno));
		
		return false;
	}
	
	_wi_settings_set_defaults(settings);
	
	settings->file		= path;
	settings->line		= 0;
	
	while((string = wi_file_read_line(file))) {
		settings->line++;
		
		if(wi_string_has_suffix(string, WI_STR("\r")))
			string = wi_string_substring_to_index(string, wi_string_length(string) - 1);
		
		string = wi_string_by_deleting_surrounding_whitespace(string);

		if(wi_string_length(string) > 0 && !wi_string_has_prefix(string, WI_STR("#"))) {
			if(!_wi_settings_parse_setting(settings, string))
				result = false;
		}
	}

	settings->file = NULL;
	
	/* the last line also ends the loop if the file could not be read any further */
	if(wi_file_read_buffer(file, &byte, sizeof(byte)) < 0) {
		wi_log_error(WI_STR("Could not read %@: %m"), path);
		
		result = false;
	}
	
	if(result)
		_wi_settings_apply(settings);
	else
		_wi_settings_discard(settings);

	return result;
}



/*
	As if there was an empty file.
*/

void wi_settings_read_defaults(wi_settings_t *settings) {
	_wi_settings_set_defaults(settings);
	_wi_settings_apply(settings);
}



#pragma mark -

static wi_boolean_t _wi_settings_parse_setting(wi_settings_t *settings, wi_string_t *string) {
	wi_string_t		*name, *value;
	wi_uinteger_t	index;
	wi_boolean_t	result = false;
	
	/* the value can contain more of them */
	index = wi_string_index_of_string(string, WI_STR("="), 0);
	
	/* names and values are used as C strings, for which "files" and a zero with something behind it would be "files" */
	if(index == WI_NOT_FOUND || strlen(wi_string_cstring(string)) != wi_string_length(string)) {
		wi_error_set_libwired_error(WI_ERROR_SETTINGS_SYNTAXERROR);
		
		_wi_settings_log_error(settings, string);

		return false;
	}
	
	name	= wi_string_by_deleting_surrounding_whitespace(wi_string_substring_to_index(string, index));
	value	= wi_string_by_deleting_surrounding_whitespace(wi_string_substring_from_index(string, index + 1));
	result	= _wi_settings_set_value(settings, name, value);
	
	if(!result) {
		if(_wi_settings_index_of_name(settings, name) == WI_NOT_FOUND) {
			wi_log_warn(WI_STR("Ignoring the unknown setting \"%@\" at %@ line %lu"),
				name, settings->file, settings->line);
			
			return true;
		}
		
		_wi_settings_log_error(settings, name);
	}

	return result;
}



static wi_boolean_t _wi_settings_set_value(wi_settings_t *settings, wi_string_t *name, wi_string_t *value) {
	wi_uinteger_t	index;
	wi_boolean_t	result = false;
	
	index = _wi_settings_index_of_name(settings, name);
	
	if(index == WI_NOT_FOUND) {
		wi_error_set_libwired_error(WI_ERROR_SETTINGS_UNKNOWNSETTING);
		
		return false;
	}
	
	wi_log_debug(WI_STR("  %@ = %@"), name, value);
	
	switch(settings->spec[index].type) {
		case WI_SETTINGS_NUMBER:
		case WI_SETTINGS_SIZE:
			result = _wi_settings_set_number(settings, index, name, value);
			break;

		case WI_SETTINGS_BOOL:
			result = _wi_settings_set_bool(settings, index, name, value);
			break;

		case WI_SETTINGS_STRING:
			result = _wi_settings_set_string(settings, index, name, value);
			break;

		case WI_SETTINGS_STRING_ARRAY:
			result = _wi_settings_set_string_array(settings, index, name, value);
			break;

		case WI_SETTINGS_PATH:
			result = _wi_settings_set_path(settings, index, name, value);
			break;

		case WI_SETTINGS_USER:
			result = _wi_settings_set_user(settings, index, name, value);
			break;

		case WI_SETTINGS_GROUP:
			result = _wi_settings_set_group(settings, index, name, value);
			break;

		case WI_SETTINGS_PORT:
			result = _wi_settings_set_port(settings, index, name, value);
			break;
		
		case WI_SETTINGS_REGEXP:
			result = _wi_settings_set_regexp(settings, index, name, value);
			break;
		
		case WI_SETTINGS_TIME_INTERVAL:
			result = _wi_settings_set_time_interval(settings, index, name, value);
			break;
	}
	
	return result;
}



static wi_uinteger_t _wi_settings_index_of_name(wi_settings_t *settings, wi_string_t *name) {
	const char		*cstring;
	wi_uinteger_t	i, min, max;
	int				cmp;

	cstring = wi_string_cstring(name);
	min = 0;
	max = settings->count;

	while(min < max) {
		i = (min + max) / 2;
		cmp	= strcasecmp(cstring, settings->spec[i].name);

		if(cmp == 0)
			return i;
		else if(cmp < 0)
			max = i;
		else
			min = i + 1;
	}

	return WI_NOT_FOUND;
}



static void _wi_settings_log_error(wi_settings_t *settings, wi_string_t *name) {
	wi_log_error(WI_STR("Could not interpret the setting \"%@\" at %@ line %lu: %m"),
		name, settings->file, settings->line);
}



#pragma mark -

wi_boolean_t _wi_settings_set_bool(wi_settings_t *settings, wi_uinteger_t index, wi_string_t *name, wi_string_t *value) {
	wi_uinteger_t	number;
	
	if(wi_string_case_insensitive_compare(value, WI_STR("yes")) == 0 ||
	   wi_string_case_insensitive_compare(value, WI_STR("true")) == 0) {
		settings->values[index].boolean = true;
	}
	else if(wi_string_case_insensitive_compare(value, WI_STR("no")) == 0 ||
	        wi_string_case_insensitive_compare(value, WI_STR("false")) == 0) {
		settings->values[index].boolean = false;
	}
	else if(_wi_settings_parse_number(value, UINT32_MAX, &number)) {
		settings->values[index].boolean = (number > 0);
	}
	else {
		wi_error_set_libwired_error(WI_ERROR_SETTINGS_INVALIDBOOLEAN);
		
		return false;
	}
	
	return true;
}



wi_boolean_t _wi_settings_set_number(wi_settings_t *settings, wi_uinteger_t index, wi_string_t *name, wi_string_t *value) {
	wi_uinteger_t	limit = (settings->spec[index].type == WI_SETTINGS_SIZE) ? INT64_MAX : UINT32_MAX;
	
	return _wi_settings_parse_number(value, limit, &settings->values[index].number);
}



wi_boolean_t _wi_settings_set_string(wi_settings_t *settings, wi_uinteger_t index, wi_string_t *name, wi_string_t *value) {
	wi_release(settings->values[index].instance);
	settings->values[index].instance = wi_retain(value);
	
	return true;
}



wi_boolean_t _wi_settings_set_string_array(wi_settings_t *settings, wi_uinteger_t index, wi_string_t *name, wi_string_t *value) {
	wi_mutable_array_add_data(settings->values[index].instance, value);

	return true;
}



wi_boolean_t _wi_settings_set_path(wi_settings_t *settings, wi_uinteger_t index, wi_string_t *name, wi_string_t *value) {
	value = wi_fs_path_with_native_path(value);
	
	if(!value)
		return false;
	
	wi_release(settings->values[index].instance);
	settings->values[index].instance = wi_retain(value);
	
	return true;
}



wi_boolean_t _wi_settings_set_user(wi_settings_t *settings, wi_uinteger_t index, wi_string_t *name, wi_string_t *value) {
	struct passwd		*user;
	uint32_t			uid;
	
	user = getpwnam(wi_string_cstring(value));
	
	if(!user) {
		uid = wi_string_uint32(value);
		
		if(uid != 0 || wi_is_equal(value, WI_STR("0")))
			user = getpwuid(uid);
	}
	
	if(!user) {
		wi_error_set_libwired_error(WI_ERROR_SETTINGS_NOSUCHUSER);
		
		return false;
	}

	settings->values[index].uid = user->pw_uid;
	
	return true;
}



wi_boolean_t _wi_settings_set_group(wi_settings_t *settings, wi_uinteger_t index, wi_string_t *name, wi_string_t *value) {
	struct group		*group;
	uint32_t			gid;
	
	group = getgrnam(wi_string_cstring(value));
	
	if(!group) {
		gid = wi_string_uint32(value);
		
		if(gid != 0 || wi_is_equal(value, WI_STR("0")))
			group = getgrgid(wi_string_uint32(value));
	}

	if(!group) {
		wi_error_set_libwired_error(WI_ERROR_SETTINGS_NOSUCHGROUP);

		return false;
	}

	settings->values[index].gid = group->gr_gid;
	
	return true;
}



static wi_boolean_t _wi_settings_set_port(wi_settings_t *settings, wi_uinteger_t index, wi_string_t *name, wi_string_t *value) {
	struct servent		*servent;
	wi_uinteger_t		port;
	
	port = wi_string_uinteger(value);
	
	if(port > 65535) {
		wi_error_set_libwired_error(WI_ERROR_SETTINGS_INVALIDPORT);
		
		return false;
	}
	
	if(port == 0) {
		servent = getservbyname(wi_string_cstring(value), "tcp");
		
		if(!servent) {
			wi_error_set_libwired_error(WI_ERROR_SETTINGS_NOSUCHSERVICE);

			return false;
		}
		
		port = ntohs(servent->s_port);
	}
	
	settings->values[index].number = port;
	
	return true;
}



wi_boolean_t _wi_settings_set_regexp(wi_settings_t *settings, wi_uinteger_t index, wi_string_t *name, wi_string_t *value) {
	wi_release(settings->values[index].instance);
	settings->values[index].instance = NULL;
	
	if(wi_string_length(value) == 0)
		return true;
	
	settings->values[index].instance = wi_regexp_init_with_string(wi_regexp_alloc(), value);

	return (settings->values[index].instance != NULL);
}



wi_boolean_t _wi_settings_set_time_interval(wi_settings_t *settings, wi_uinteger_t index, wi_string_t *name, wi_string_t *value) {
	const char			*cstring;
	char				*end;
	wi_time_interval_t	interval;
	
	cstring		= wi_string_cstring(value);
	interval	= strtod(cstring, &end);
	
	if(*end != '\0' || !isfinite(interval) || interval < 0.0) {
		wi_error_set_libwired_error(WI_ERROR_SETTINGS_INVALIDNUMBER);
		
		return false;
	}
	
	settings->values[index].time_interval = interval;
	
	return true;
}



/* like a missing setting, an empty value is 0 */

static wi_boolean_t _wi_settings_parse_number(wi_string_t *value, wi_uinteger_t limit, wi_uinteger_t *number) {
	const char			*cstring;
	char				*end;
	unsigned long long	ull;
	
	cstring	= wi_string_cstring(value);
	errno	= 0;
	ull		= strtoull(cstring, &end, 0);
	
	if(*end != '\0' || errno == ERANGE || ull > limit || cstring[0] == '-') {
		wi_error_set_libwired_error(WI_ERROR_SETTINGS_INVALIDNUMBER);
		
		return false;
	}
	
	*number = ull;
	
	return true;
}



#pragma mark -

static void _wi_settings_set_defaults(wi_settings_t *settings) {
	wi_uinteger_t	i;
	
	memset(settings->values, 0, settings->count * sizeof(_wi_settings_value_t));
	
	for(i = 0; i < settings->count; i++) {
		if(settings->spec[i].type == WI_SETTINGS_USER)
			settings->values[i].uid = geteuid();
		else if(settings->spec[i].type == WI_SETTINGS_GROUP)
			settings->values[i].gid = getegid();
		else if(settings->spec[i].type == WI_SETTINGS_STRING_ARRAY)
			settings->values[i].instance = wi_array_init(wi_mutable_array_alloc());
		
		/* an array has no default, as values in the file are added to it */
		if(settings->spec[i].default_value && settings->spec[i].type != WI_SETTINGS_STRING_ARRAY)
			_wi_settings_set_value(settings, wi_string_with_cstring(settings->spec[i].name), wi_string_with_cstring(settings->spec[i].default_value));
	}
}



static void _wi_settings_discard(wi_settings_t *settings) {
	wi_uinteger_t	i;
	
	for(i = 0; i < settings->count; i++) {
		switch(settings->spec[i].type) {
			case WI_SETTINGS_STRING:
			case WI_SETTINGS_STRING_ARRAY:
			case WI_SETTINGS_PATH:
			case WI_SETTINGS_REGEXP:
				wi_release(settings->values[i].instance);
				settings->values[i].instance = NULL;
				break;
				
			default:
				break;
		}
	}
}



static void _wi_settings_apply(wi_settings_t *settings) {
	void			*setting;
	wi_uinteger_t	i;
	
	/* other threads read the settings without a lock, so they change in one step from the old value to the new one */
	for(i = 0; i < settings->count; i++) {
		setting = settings->spec[i].setting;
		
		switch(settings->spec[i].type) {
			case WI_SETTINGS_NUMBER:
			case WI_SETTINGS_SIZE:
			case WI_SETTINGS_PORT:
				*(wi_uinteger_t *) setting = settings->values[i].number;
				break;
				
			case WI_SETTINGS_BOOL:
				*(wi_boolean_t *) setting = settings->values[i].boolean;
				break;
				
			case WI_SETTINGS_USER:
				*(uid_t *) setting = settings->values[i].uid;
				break;
				
			case WI_SETTINGS_GROUP:
				*(gid_t *) setting = settings->values[i].gid;
				break;
				
			case WI_SETTINGS_TIME_INTERVAL:
				*(wi_time_interval_t *) setting = settings->values[i].time_interval;
				break;
				
			case WI_SETTINGS_STRING:
			case WI_SETTINGS_STRING_ARRAY:
			case WI_SETTINGS_PATH:
			case WI_SETTINGS_REGEXP:
				_wi_settings_apply_instance(settings, i);
				break;
		}
	}
}



static void _wi_settings_apply_instance(wi_settings_t *settings, wi_uinteger_t index) {
	wi_runtime_instance_t	**setting, *old_instance, *new_instance;
	
	setting			= settings->spec[index].setting;
	old_instance	= *setting;
	new_instance	= settings->values[index].instance;
	
	settings->values[index].instance = NULL;
	
	if(wi_is_equal(old_instance, new_instance)) {
		wi_release(new_instance);
		
		return;
	}
	
	/* other threads can still use the old instance, so keep it */
	if(old_instance) {
		wi_mutable_array_add_data(settings->replaced_instances, old_instance);
		wi_release(old_instance);
	}
	
	__atomic_store_n(setting, new_instance, __ATOMIC_RELEASE);
}
