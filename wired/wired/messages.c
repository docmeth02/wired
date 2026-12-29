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

#include <stdarg.h>
#include <stdlib.h>
#include <wired/wired.h>

#include "messages.h"
#include "protocol.h"
#include "server.h"
#include "style.h"
#include "text.h"

#define WD_MESSAGE_MAX_FIELDS			32

/* bytes of a message with attributes, including its end */
#define WD_MESSAGE_MAX_LENGTH			(WD_TEXT_LIMIT + 65536)


enum _wd_message_field_type {
	WD_MESSAGE_STRING,
	WD_MESSAGE_TEXT,
	WD_MESSAGE_LINES,
	WD_MESSAGE_LINE,
	WD_MESSAGE_ADDRESS,
	WD_MESSAGE_IMAGE,
	WD_MESSAGE_ATTRIBUTE
};
typedef enum _wd_message_field_type		wd_message_field_type_t;


struct _wd_message_field {
	wd_message_field_type_t				type;
	wi_string_t							*string;
	
	/* the same without paths that not everybody can reach, or NULL if there is no difference */
	wi_string_t							*pathless_string;
	
	/* of a line */
	wi_uinteger_t						limit;
	
	/* the formatting of a text, or NULL */
	wi_string_t							*style;
	
	/* what a text gets if the session doesn't know pictures, or NULL */
	wi_string_t							*lines;
	wi_string_t							*pathless_lines;
	
	/* what a session needs to get this attribute */
	wd_features_t						feature;
};
typedef struct _wd_message_field		wd_message_field_t;


struct _wd_message_rendering {
	wd_features_t						features;
	wi_string_t							*string;
};
typedef struct _wd_message_rendering	wd_message_rendering_t;


struct _wd_message {
	wi_runtime_base_t					base;
	
	uint32_t							number;
	
	wd_message_field_t					fields[WD_MESSAGE_MAX_FIELDS];
	wi_uinteger_t						fields_count;
	
	/* the features that make a difference for this message */
	wd_features_t						features;
	
	/* one for each kind of session that has received it */
	wd_message_rendering_t				*renderings;
	wi_uinteger_t						renderings_count;
};


static void								wd_message_dealloc(wi_runtime_instance_t *);
static wd_message_field_t *				wd_message_add(wd_message_t *, wd_message_field_type_t, wi_string_t *);
static wd_message_field_t *				wd_message_last_text(wd_message_t *);
static wi_string_t *					wd_message_pathless_string(wd_message_t *, wi_string_t *, wi_string_t *);
static wi_string_t *					wd_message_string_for_features(wd_message_t *, wd_features_t);
static wi_string_t *					wd_message_string_for_line(wd_message_t *, wd_features_t, wi_string_t *);
static wi_array_t *						wd_message_lines(wd_message_t *, wd_features_t);
static wi_string_t *					wd_message_text(wd_message_field_t *, wd_features_t);
static wi_string_t *					wd_message_render(wd_message_t *, wd_features_t, wi_string_t *, wi_boolean_t);


static wi_runtime_id_t					wd_message_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				wd_message_runtime_class = {
	"wd_message_t",
	wd_message_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_messages_init(void) {
	wd_message_runtime_id = wi_runtime_register_class(&wd_message_runtime_class);
}



#pragma mark -

/* Holds what everybody may see, and becomes a string for each kind of session. Fields are added in the order of the
   protocol, and attributes at any time. */
wd_message_t * wd_message_with_number(uint32_t number) {
	wd_message_t	*message;
	
	message				= wi_runtime_create_instance(wd_message_runtime_id, sizeof(wd_message_t));
	message->number		= number;
	message->features	= WD_FEATURE_EXTENDED;
	
	return wi_autorelease(message);
}



static void wd_message_dealloc(wi_runtime_instance_t *instance) {
	wd_message_t	*message = instance;
	wi_uinteger_t	i;
	
	for(i = 0; i < message->fields_count; i++) {
		wi_release(message->fields[i].string);
		wi_release(message->fields[i].pathless_string);
		wi_release(message->fields[i].style);
		wi_release(message->fields[i].lines);
		wi_release(message->fields[i].pathless_lines);
	}
	
	for(i = 0; i < message->renderings_count; i++)
		wi_release(message->renderings[i].string);
	
	wi_free(message->renderings);
}



static wd_message_field_t * wd_message_add(wd_message_t *message, wd_message_field_type_t type, wi_string_t *string) {
	wd_message_field_t	*field;
	
	WI_ASSERT(message->fields_count < WD_MESSAGE_MAX_FIELDS, "message %u has too many fields", message->number);
	
	field			= &message->fields[message->fields_count++];
	field->type		= type;
	field->string	= wi_retain(string ? string : WI_STR(""));
	
	return field;
}



static wd_message_field_t * wd_message_last_text(wd_message_t *message) {
	wi_uinteger_t	i = message->fields_count;
	
	do {
		WI_ASSERT(i > 0, "message %u has no text", message->number);
		i--;
	} while(message->fields[i].type == WD_MESSAGE_ATTRIBUTE);
	
	return &message->fields[i];
}



/* Makes a difference between sessions only if there is one */
static wi_string_t * wd_message_pathless_string(wd_message_t *message, wi_string_t *string, wi_string_t *pathless_string) {
	if(wi_is_equal(string, pathless_string))
		return NULL;
	
	message->features |= WD_FEATURE_ALL_FILES;
	
	return wi_retain(pathless_string);
}



#pragma mark -

void wd_message_add_field(wd_message_t *message, wi_string_t *fmt, ...) {
	va_list		ap;
	
	va_start(ap, fmt);
	wd_message_add(message, WD_MESSAGE_STRING, wi_string_with_format_and_arguments(fmt, ap));
	va_end(ap);
}



/* The same in every session */
void wd_message_add_string(wd_message_t *message, wi_string_t *string) {
	wd_message_add(message, WD_MESSAGE_STRING, string);
}



/* With paths of files, and without them for those whose account is confined to another folder */
void wd_message_add_string_with_paths(wd_message_t *message, wi_string_t *string, wi_string_t *pathless_string) {
	wd_message_add(message, WD_MESSAGE_STRING, string)->pathless_string = wd_message_pathless_string(message, string, pathless_string);
}



/* Text from a client, in which extended sessions get no control characters */
void wd_message_add_text(wd_message_t *message, wi_string_t *string) {
	wd_message_add(message, WD_MESSAGE_TEXT, string);
}



/* The same for chat, which sessions that don't know entries get in a message for each line that is not empty */
void wd_message_add_lines(wd_message_t *message, wi_string_t *string) {
	wd_message_add(message, WD_MESSAGE_LINES, string);
	
	message->features |= WD_FEATURE_ENTRIES;
}



/* Text from a client, which extended sessions get in a single line that is not longer than the limit */
void wd_message_add_line(wd_message_t *message, wi_string_t *string, wi_uinteger_t limit) {
	wd_message_add(message, WD_MESSAGE_LINE, string)->limit = limit;
}



/* Empty for those who may not see it */
void wd_message_add_address(wd_message_t *message, wi_string_t *string) {
	wd_message_add(message, WD_MESSAGE_ADDRESS, string);
	
	message->features |= WD_FEATURE_ADDRESSES;
}



/* Empty in extended sessions if the message would get too long */
void wd_message_add_image(wd_message_t *message, wi_string_t *string) {
	wd_message_add(message, WD_MESSAGE_IMAGE, string);
}



/* The formatting of the text that was added last, or NULL. Sessions that don't know it get another text instead. */
void wd_message_add_style(wd_message_t *message, wi_string_t *style) {
	if(!style)
		return;
	
	wd_message_last_text(message)->style = wi_retain(style);
	
	wd_message_add_attribute(message, WD_FEATURE_STYLE, WI_STR("style=%@"), style);
}



/* The attribute with the pictures of the text that was added last, and the lines that it gets for all others. The second one of
   each is without paths. */
void wd_message_add_pictures(wd_message_t *message, wi_string_t *string, wi_string_t *pathless_string, wi_string_t *lines, wi_string_t *pathless_lines) {
	wd_message_field_t		*field;
	
	field					= wd_message_last_text(message);
	field->lines			= wi_retain(lines);
	field->pathless_lines	= wd_message_pathless_string(message, lines, pathless_lines);
	
	field					= wd_message_add(message, WD_MESSAGE_ATTRIBUTE, string);
	field->feature			= WD_FEATURE_PICTURES;
	field->pathless_string	= wd_message_pathless_string(message, string, pathless_string);
	
	message->features		|= WD_FEATURE_PICTURES;
}



/* Only for sessions with the feature. The format is that of "key=value". */
void wd_message_add_attribute(wd_message_t *message, wd_features_t feature, wi_string_t *fmt, ...) {
	va_list		ap;
	
	va_start(ap, fmt);
	wd_message_add(message, WD_MESSAGE_ATTRIBUTE, wi_string_with_format_and_arguments(fmt, ap))->feature = feature;
	va_end(ap);
	
	message->features |= feature;
}



#pragma mark -

/* Returns NULL if the user must not get the message */
wi_string_t * wd_message_string_for_user(wd_message_t *message, wd_user_t *user) {
	wd_message_rendering_t	*rendering;
	wd_features_t			features;
	wi_uinteger_t			i;
	
	features = wd_user_features(user) & message->features;
	
	for(i = 0; i < message->renderings_count; i++) {
		if(message->renderings[i].features == features)
			return message->renderings[i].string;
	}
	
	message->renderings = wi_realloc(message->renderings, (i + 1) * sizeof(wd_message_rendering_t));
	message->renderings_count++;
	
	rendering			= &message->renderings[i];
	rendering->features	= features;
	rendering->string	= wi_retain(wd_message_string_for_features(message, features));
	
	return rendering->string;
}



static wi_string_t * wd_message_string_for_features(wd_message_t *message, wd_features_t features) {
	wi_array_t				*lines;
	wi_mutable_string_t		*string;
	wi_string_t				*line;
	wi_uinteger_t			i;
	
	lines = wd_message_lines(message, features);
	
	if(!lines)
		return wd_message_string_for_line(message, features, NULL);
	
	string = wi_mutable_string();
	
	for(i = 0; i < wi_array_count(lines); i++) {
		if(wi_string_length(WI_ARRAY(lines, i)) > 0) {
			line = wd_message_string_for_line(message, features, WI_ARRAY(lines, i));
			
			if(line)
				wi_mutable_string_append_string(string, line);
		}
	}
	
	return string;
}



static wi_string_t * wd_message_string_for_line(wd_message_t *message, wd_features_t features, wi_string_t *line) {
	wi_string_t		*string;
	
	string = wd_message_render(message, features, line, true);
	
	if(features & WD_FEATURE_EXTENDED) {
		if(wi_string_length(string) > WD_MESSAGE_MAX_LENGTH)
			string = wd_message_render(message, features, line, false);
	}
	else if(!wd_protocol_message_is_plain(message->number, string)) {
		wi_log_error(WI_STR("Message %u is not for clients of Wired 1.1"), message->number);
		
#ifndef NDEBUG
		abort();
#endif
		
		return NULL;
	}
	
	return string;
}



/* Returns NULL if a single message is enough */
static wi_array_t * wd_message_lines(wd_message_t *message, wd_features_t features) {
	wi_string_t		*text;
	wi_uinteger_t	i;
	
	if(features & WD_FEATURE_ENTRIES)
		return NULL;
	
	for(i = 0; i < message->fields_count; i++) {
		if(message->fields[i].type == WD_MESSAGE_LINES) {
			text = wd_message_text(&message->fields[i], features);
			
			return wd_text_has_lines(text) ? wi_string_components_separated_by_string(text, WI_STR("\n\r")) : NULL;
		}
	}
	
	return NULL;
}



static wi_string_t * wd_message_text(wd_message_field_t *field, wd_features_t features) {
	wi_string_t		*string;
	wi_boolean_t	pathless = !(features & WD_FEATURE_ALL_FILES);
	
	string = (pathless && field->pathless_string) ? field->pathless_string : field->string;
	
	if(field->style && !(features & WD_FEATURE_STYLE))
		string = wd_style_fallback_text(field->style, string);
	
	if(field->lines && !(features & WD_FEATURE_PICTURES))
		string = wd_text_by_appending_lines(string, (pathless && field->pathless_lines) ? field->pathless_lines : field->lines);
	
	return string;
}



/* The line takes the place of the text that has several, unless it is NULL */
static wi_string_t * wd_message_render(wd_message_t *message, wd_features_t features, wi_string_t *line, wi_boolean_t image) {
	wi_mutable_string_t		*string, *attributes;
	wd_message_field_t		*field;
	wi_string_t				*value;
	wi_uinteger_t			i;
	wi_boolean_t			extended, first = true;
	
	extended	= (features & WD_FEATURE_EXTENDED);
	string		= wi_mutable_string_with_format(WI_STR("%u "), message->number);
	attributes	= wi_mutable_string();
	
	for(i = 0; i < message->fields_count; i++) {
		field = &message->fields[i];
		value = wd_message_text(field, features);
		
		switch(field->type) {
			case WD_MESSAGE_STRING:
				break;
			
			case WD_MESSAGE_LINES:
				if(line)
					value = line;
				
				if(extended)
					value = wd_text_lines(value);
				break;
			
			case WD_MESSAGE_TEXT:
				if(extended)
					value = wd_text_lines(value);
				break;
			
			case WD_MESSAGE_LINE:
				if(extended)
					value = wd_text_line(value, field->limit);
				break;
			
			case WD_MESSAGE_ADDRESS:
				if(!(features & WD_FEATURE_ADDRESSES))
					value = WI_STR("");
				break;
			
			case WD_MESSAGE_IMAGE:
				if(!image)
					value = WI_STR("");
				break;
			
			case WD_MESSAGE_ATTRIBUTE:
				if(features & field->feature) {
					wi_mutable_string_append_bytes(attributes, WD_FIELD_SEPARATOR_STR, 1);
					wi_mutable_string_append_string(attributes, value);
				}
				
				continue;
				break;
		}
		
		if(!first)
			wi_mutable_string_append_bytes(string, WD_FIELD_SEPARATOR_STR, 1);
		
		wi_mutable_string_append_string(string, value);
		first = false;
	}
	
	wi_mutable_string_append_string(string, attributes);
	wi_mutable_string_append_bytes(string, WD_MESSAGE_SEPARATOR_STR, 1);
	
	/* names of files, and data of older versions */
	return wi_string_by_replacing_invalid_utf8(string);
}
