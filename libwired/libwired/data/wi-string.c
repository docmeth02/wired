/* $Id$ */

/*
 *  Copyright (c) 2003-2009 Axel Andersson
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

#ifdef HAVE_CARBON_CARBON_H
#include <Carbon/Carbon.h>
#endif

#include <sys/types.h>
#include <sys/time.h>
#include <sys/stat.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <string.h>
#include <limits.h>
#include <float.h>
#include <time.h>
#include <pwd.h>
#include <ctype.h>
#include <errno.h>

#ifdef HAVE_INTTYPES_H
#include <inttypes.h>
#endif

#ifdef WI_ICONV
#include <iconv.h>
#endif

#include <wired/wi-array.h>
#include <wired/wi-assert.h>
#include <wired/wi-compat.h>
#include <wired/wi-data.h>
#include <wired/wi-dictionary.h>
#include <wired/wi-digest.h>
#include <wired/wi-file.h>
#include <wired/wi-lock.h>
#include <wired/wi-macros.h>
#include <wired/wi-private.h>
#include <wired/wi-random.h>
#include <wired/wi-runtime.h>
#include <wired/wi-string.h>
#include <wired/wi-system.h>

#define _WI_STRING_MIN_SIZE				256
#define _WI_STRING_FORMAT_BUFSIZ		64

#define _WI_STRING_GROW(string, n)												\
	WI_STMT_START																\
		if((string)->length + (n) >= (string)->capacity)						\
			_wi_string_grow((string), (string)->length + (n) + 1);				\
	WI_STMT_END

#define _WI_STRING_RANGE_ASSERT(string, range)									\
	WI_STMT_START																\
		_WI_STRING_INDEX_ASSERT((string), (range).location);					\
		_WI_STRING_INDEX_ASSERT((string), (range).length);						\
		_WI_STRING_INDEX_ASSERT((string), (range).location + (range).length);	\
	WI_STMT_END

#define _WI_STRING_INDEX_ASSERT(string, index)									\
	WI_ASSERT((index) <= (string)->length,										\
		"index %lu out of range (length %lu) in \"%@\"",						\
		(index), (string)->length, (string))


struct _wi_string {
	wi_runtime_base_t					base;
	
	char								*string;
	wi_uinteger_t						length;
	wi_uinteger_t						capacity;
	wi_boolean_t						free;
};


static void								_wi_string_dealloc(wi_runtime_instance_t *);
static wi_runtime_instance_t *			_wi_string_copy(wi_runtime_instance_t *);
static wi_boolean_t						_wi_string_is_equal(wi_runtime_instance_t *, wi_runtime_instance_t *);
static wi_string_t *					_wi_string_description(wi_runtime_instance_t *);
static wi_hash_code_t					_wi_string_hash(wi_runtime_instance_t *);

static void								_wi_string_grow(wi_string_t *, wi_uinteger_t);
static void								_wi_string_append_arguments(wi_string_t *, const char *, va_list);
static void								_wi_string_append_formatted(wi_string_t *, const char *, ...);
static void								_wi_string_append_cstring(wi_string_t *, const char *);
static void								_wi_string_append_bytes(wi_string_t *, const void *, wi_uinteger_t);
static void								_wi_string_insert_bytes(wi_string_t *, const void *, wi_uinteger_t, wi_uinteger_t);

static wi_string_t *					_wi_string_sqlite3_escaped_string(wi_string_t *);

static wi_boolean_t						_wi_mutable_string_char_is_whitespace(char);

static wi_uinteger_t						_wi_string_utf8_prefix_length(const unsigned char *, wi_uinteger_t);
static wi_uinteger_t						_wi_string_utf8_sequence_length(const unsigned char *, wi_uinteger_t);

static wi_mutable_array_t *				_wi_string_path_components(wi_string_t *);

#ifdef HAVE_CARBON_CARBON_H
static void								_wi_mutable_string_resolve_mac_alias_in_path(wi_string_t *);
#endif


static wi_lock_t						*_wi_string_constant_string_lock;
static wi_dictionary_t					*_wi_string_constant_string_table;

static wi_runtime_id_t					_wi_string_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				_wi_string_runtime_class = {
	"wi_string_t",
	_wi_string_dealloc,
	_wi_string_copy,
	_wi_string_is_equal,
	_wi_string_description,
	_wi_string_hash
};



#ifdef WI_ICONV

struct _wi_string_encoding {
	wi_runtime_base_t					base;
	
	wi_string_t							*charset;
	wi_mutable_string_t					*encoding;

	wi_uinteger_t						options;
};


static void								_wi_string_encoding_dealloc(wi_runtime_instance_t *);
static wi_string_t *					_wi_string_encoding_description(wi_runtime_instance_t *);


static wi_runtime_id_t					_wi_string_encoding_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				_wi_string_encoding_runtime_class = {
	"wi_string_encoding_t",
	_wi_string_encoding_dealloc,
	NULL,
	NULL,
	_wi_string_encoding_description,
	NULL
};

#endif



void wi_string_register(void) {
	_wi_string_runtime_id = wi_runtime_register_class(&_wi_string_runtime_class);
	
#ifdef WI_ICONV
	_wi_string_encoding_runtime_id = wi_runtime_register_class(&_wi_string_encoding_runtime_class);
#endif
}



void wi_string_initialize(void) {
	_wi_string_constant_string_lock = wi_lock_init(wi_lock_alloc());
	_wi_string_constant_string_table = wi_dictionary_init_with_capacity_and_callbacks(wi_mutable_dictionary_alloc(),
		2000, wi_dictionary_null_key_callbacks, wi_dictionary_default_value_callbacks);
}



#pragma mark -

wi_runtime_id_t wi_string_runtime_id(void) {
	return _wi_string_runtime_id;
}



#pragma mark -

wi_string_t * wi_string(void) {
	return wi_autorelease(wi_string_init(wi_string_alloc()));
}



wi_string_t * wi_string_with_cstring(const char *cstring) {
	return wi_autorelease(wi_string_init_with_cstring(wi_string_alloc(), cstring));
}



wi_string_t * wi_string_with_cstring_no_copy(char *cstring, wi_boolean_t free) {
	return wi_autorelease(wi_string_init_with_cstring_no_copy(wi_string_alloc(), cstring, free));
}



wi_string_t * wi_string_with_format(wi_string_t *fmt, ...) {
	wi_string_t		*string;
	va_list			ap;
	
	va_start(ap, fmt);
	string = wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	va_end(ap);
	
	return wi_autorelease(string);
}



wi_string_t * wi_string_with_format_and_arguments(wi_string_t *fmt, va_list ap) {
	return wi_autorelease(wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap));
}



wi_string_t * wi_string_with_data(wi_data_t *data) {
	return wi_autorelease(wi_string_init_with_data(wi_string_alloc(), data));
}



wi_string_t * wi_string_with_bytes(const void *buffer, wi_uinteger_t size) {
	return wi_autorelease(wi_string_init_with_bytes(wi_string_alloc(), buffer, size));
}



wi_string_t * wi_string_with_bytes_no_copy(void *buffer, wi_uinteger_t size, wi_boolean_t free) {
	return wi_autorelease(wi_string_init_with_bytes_no_copy(wi_string_alloc(), buffer, size, free));
}



wi_string_t * wi_string_with_base64(wi_string_t *base64) {
	return wi_autorelease(wi_string_init_with_base64(wi_string_alloc(), base64));
}



wi_mutable_string_t * wi_mutable_string(void) {
	return wi_autorelease(wi_string_init(wi_mutable_string_alloc()));
}



wi_mutable_string_t * wi_mutable_string_with_format(wi_string_t *fmt, ...) {
	wi_mutable_string_t		*string;
	va_list					ap;
	
	va_start(ap, fmt);
	string = wi_string_init_with_format_and_arguments(wi_mutable_string_alloc(), fmt, ap);
	va_end(ap);
	
	return wi_autorelease(string);
}



#pragma mark -

wi_string_t * wi_string_alloc(void) {
	return wi_runtime_create_instance_with_options(_wi_string_runtime_id, sizeof(wi_string_t), WI_RUNTIME_OPTION_IMMUTABLE);
}



wi_mutable_string_t * wi_mutable_string_alloc(void) {
	return wi_runtime_create_instance_with_options(_wi_string_runtime_id, sizeof(wi_string_t), WI_RUNTIME_OPTION_MUTABLE);
}



wi_string_t * wi_string_init(wi_string_t *string) {
	return wi_string_init_with_capacity(string, 0);
}



wi_string_t * wi_string_init_with_capacity(wi_string_t *string, wi_uinteger_t capacity) {
	string->capacity	= WI_MAX(wi_exp2m1(wi_log2(capacity + 1) + 1), _WI_STRING_MIN_SIZE);
	string->string		= wi_malloc(string->capacity);
	string->length		= 0;
	string->free		= true;
	
	return string;
}



wi_string_t * wi_string_init_with_cstring_no_copy(wi_string_t *string, char *cstring, wi_boolean_t free) {
	string->length		= strlen(cstring);
	string->capacity	= string->length + 1;
	string->string		= cstring;
	string->free		= free;
	
	return string;
}



wi_string_t * wi_string_init_with_cstring(wi_string_t *string, const char *cstring) {
	string = wi_string_init_with_capacity(string, strlen(cstring));
	
	_wi_string_append_cstring(string, cstring);

	return string;
}



wi_string_t * wi_string_init_with_data(wi_string_t *string, wi_data_t *data) {
	return wi_string_init_with_bytes(string, wi_data_bytes(data), wi_data_length(data));
}



wi_string_t * wi_string_init_with_bytes(wi_string_t *string, const void *buffer, wi_uinteger_t size) {
	string = wi_string_init_with_capacity(string, size);
	
	_wi_string_append_bytes(string, buffer, size);

	return string;
}



wi_string_t * wi_string_init_with_bytes_no_copy(wi_string_t *string, void *buffer, wi_uinteger_t size, wi_boolean_t free) {
	/* the buffer has no room for the terminating NUL, so it has to be copied */
	string = wi_string_init_with_bytes(string, buffer, size);
	
	if(free)
		wi_free(buffer);
	
	return string;
}



wi_string_t * wi_string_init_with_random_bytes(wi_string_t *string, wi_uinteger_t length) {
	string = wi_string_init_with_capacity(string, length);
	
	wi_random_get_bytes(string->string, length);
	
	string->length = length;
	
	return string;
}



wi_string_t * wi_string_init_with_format(wi_string_t *string, wi_string_t *fmt, ...) {
	va_list		ap;
	
	va_start(ap, fmt);
	string = wi_string_init_with_format_and_arguments(string, fmt, ap);
	va_end(ap);
	
	return string;
}



wi_string_t * wi_string_init_with_format_and_arguments(wi_string_t *string, wi_string_t *fmt, va_list ap) {
	string = wi_string_init(string);
	
	_wi_string_append_arguments(string, wi_string_cstring(fmt), ap);
	
	return string;
}



wi_string_t * wi_string_init_with_base64(wi_string_t *string, wi_string_t *base64) {
	return wi_string_init_with_data(string, wi_data_from_base64_string(base64));
}



wi_string_t * wi_string_init_with_contents_of_file(wi_string_t *string, wi_string_t *path) {
	wi_file_t       *file;
	
	wi_release(string);
		
	file = wi_file_for_reading(path);
	
	if(!file)
		return NULL;
	
	string = wi_file_read_to_end_of_file(file);
	
	wi_file_close(file);
	
	return wi_retain(string);
}



static void _wi_string_dealloc(wi_runtime_instance_t *instance) {
	wi_string_t		*string = instance;
	
	if(string->string && string->free)
		wi_free(string->string);
}



static wi_runtime_instance_t * _wi_string_copy(wi_runtime_instance_t *instance) {
	wi_string_t		*string = instance;
	
	return wi_string_init_with_bytes(wi_string_alloc(), string->string, string->length);
}



static wi_boolean_t _wi_string_is_equal(wi_runtime_instance_t *instance1, wi_runtime_instance_t *instance2) {
	return (wi_string_compare(instance1, instance2) == 0);
}



static wi_string_t * _wi_string_description(wi_runtime_instance_t *instance) {
	wi_string_t		*string = instance;

	return string;
}



static wi_hash_code_t _wi_string_hash(wi_runtime_instance_t *instance) {
	wi_string_t		*string = instance;
	
	return wi_hash_cstring(string->string, string->length);
}



#pragma mark -


wi_integer_t wi_string_compare(wi_runtime_instance_t *instance1, wi_runtime_instance_t *instance2) {
	wi_string_t		*string1 = instance1;
	wi_string_t		*string2 = instance2;
	int				result;

	result = memcmp(string1->string, string2->string, WI_MIN(string1->length, string2->length));
	
	if(result == 0 && string1->length != string2->length)
		return (string1->length < string2->length) ? -1 : 1;
	
	return result;
}



wi_integer_t wi_string_case_insensitive_compare(wi_runtime_instance_t *instance1, wi_runtime_instance_t *instance2) {
	wi_string_t		*string1 = instance1;
	wi_string_t		*string2 = instance2;

	return strcasecmp(string1->string, string2->string);
}



#pragma mark -

wi_uinteger_t wi_string_length(wi_string_t *string) {
	return string ? string->length : 0;
}



const char * wi_string_cstring(wi_string_t *string) {
	return string ? string->string : "";
}



char wi_string_character_at_index(wi_string_t *string, wi_uinteger_t index) {
	_WI_STRING_INDEX_ASSERT(string, index);

	return string->string[index];
}



#pragma mark -

wi_string_t * _wi_string_constant_string(const char *cstring) {
	wi_string_t			*string;
	
	wi_lock_lock(_wi_string_constant_string_lock);
	string = wi_dictionary_data_for_key(_wi_string_constant_string_table, (void *) cstring);
	
	if(!string) {
		string = wi_string_init_with_cstring(wi_string_alloc(), cstring);
		wi_mutable_dictionary_set_data_for_key(_wi_string_constant_string_table, string, (void *) cstring);
		wi_release(string);
	}
	
	wi_lock_unlock(_wi_string_constant_string_lock);

	return string;
}



#pragma mark -

static void _wi_string_grow(wi_string_t *string, wi_uinteger_t capacity) {
	capacity = WI_MAX(wi_exp2m1(wi_log2(capacity) + 1), _WI_STRING_MIN_SIZE);

	if(string->free) {
		string->string = wi_realloc(string->string, capacity);
	} else {
		string->string = memcpy(wi_malloc(capacity), string->string, string->length + 1);
		string->free = true;
	}

	string->capacity = capacity;
}



static void _wi_string_append_arguments(wi_string_t *string, const char *fmt, va_list ap) {
	wi_string_t			*description;
	const char			*p, *pfmt;
	char				*s, buffer, cfmt[_WI_STRING_FORMAT_BUFSIZ];
	wi_uinteger_t		i;
	int					ch, length;
	wi_boolean_t		alt, j, t, l, ll, L, z;
	
	pfmt = fmt;
	
	while(true) {
		i = 0;
		p = pfmt;
		
		while(*pfmt && *pfmt != '%')
			pfmt++;

		if(pfmt > p)
			_wi_string_append_bytes(string, p, pfmt - p);
		
		if(!*pfmt)
			return;
		
		alt = j = t = l = ll = L = z = false;
		
		ch			= *pfmt++;
		cfmt[i++]	= ch;

nextflag:
		/* leave room for a width and the terminating NUL */
		WI_ASSERT(i < sizeof(cfmt) - 12, "conversion in format \"%s\" is too long", fmt);
		
		ch			= *pfmt++;
		cfmt[i++]	= ch;
		cfmt[i]		= '\0';

		switch(ch) {
			case '#':
				alt = true;
				
				goto nextflag;
				break;
				
			case '@':
				description = wi_description(va_arg(ap, wi_runtime_instance_t *));
				
				if(description)
					_wi_string_append_bytes(string, description->string, description->length);
				else if(!alt)
					_wi_string_append_cstring(string, "(null)");
				break;
			
			case 'q':
				description = wi_description(va_arg(ap, wi_runtime_instance_t *));
				
				if(description) {
					description = _wi_string_sqlite3_escaped_string(description);
					_wi_string_append_bytes(string, description->string, description->length);
				} else {
					_wi_string_append_cstring(string, "'(null)'");
				}
				break;
				
			case 'Q':
				description = wi_description(va_arg(ap, wi_runtime_instance_t *));
				
				if(description) {
					description = _wi_string_sqlite3_escaped_string(description);
					_wi_string_append_cstring(string, "'");
					_wi_string_append_bytes(string, description->string, description->length);
					_wi_string_append_cstring(string, "'");
				} else {
					_wi_string_append_cstring(string, "NULL");
				}
				break;
			
			case ' ':
			case '-':
			case '+':
			case '.':
			case '\'':
			case '0':
			case '1':
			case '2':
			case '3':
			case '4':
			case '5':
			case '6':
			case '7':
			case '8':
			case '9':
				goto nextflag;
				break;
			
			case '*':
				length = va_arg(ap, int);
				i--;
				
				/* a negative precision counts as none */
				if(cfmt[i - 1] == '.' && length < 0)
					i--;
				else
					i += snprintf(cfmt + i, sizeof(cfmt) - i, "%d", length);
				
				goto nextflag;
				break;
				
			case 'h':
				goto nextflag;
				break;
				
			case 'j':
				j = true;
				
				goto nextflag;
				break;
			
			case 't':
				t = true;
				
				goto nextflag;
				break;
			
			case 'l':
				if(l)
					ll = true;
				else
					l = true;

				goto nextflag;
				break;

			case 'L':
				L = true;
				
				goto nextflag;
				break;
			
			case 'a':
			case 'A':
			case 'e':
			case 'E':
			case 'f':
			case 'g':
			case 'G':
				if(L)
					_wi_string_append_formatted(string, cfmt, va_arg(ap, long double));
				else
					_wi_string_append_formatted(string, cfmt, va_arg(ap, double));
				break;
				
			case 'c':
			case 'D':
			case 'd':
			case 'i':
			case 'O':
			case 'o':
			case 'p':
			case 'U':
			case 'u':
			case 'X':
			case 'x':
				if(ll)
					_wi_string_append_formatted(string, cfmt, va_arg(ap, long long));
				else if(l || ch == 'D' || ch == 'O' || ch == 'U')
					_wi_string_append_formatted(string, cfmt, va_arg(ap, long));
				else if(ch == 'p')
#ifdef _WIN32
					/* its C library writes them in another way */
					_wi_string_append_formatted(string, "%#llx", (unsigned long long) va_arg(ap, void *));
#else
					_wi_string_append_formatted(string, cfmt, va_arg(ap, void *));
#endif
#ifdef HAVE_INTMAX_T
				else if(j)
					_wi_string_append_formatted(string, cfmt, va_arg(ap, intmax_t));
#endif
#ifdef HAVE_PTRDIFF_T
				else if(t)
					_wi_string_append_formatted(string, cfmt, va_arg(ap, ptrdiff_t));
#endif
				else if(z)
					_wi_string_append_formatted(string, cfmt, va_arg(ap, size_t));
				else
					_wi_string_append_formatted(string, cfmt, va_arg(ap, int));
				break;
			
			case 'm':
				description = wi_error_string();
				_wi_string_append_bytes(string, description->string, description->length);
				break;
			
			case 's':
				s = va_arg(ap, char *);
				
				if(s)
					_wi_string_append_formatted(string, cfmt, s);
				else if(!alt)
					_wi_string_append_cstring(string, "(null)");
				break;
			
			case 'z':
				z = true;
				
				goto nextflag;
				break;
				
			default:
				if(ch == '\0')
					return;
				
				buffer = ch;

				_wi_string_append_bytes(string, &buffer, 1);
				break;
		}
	}
}



static void _wi_string_append_formatted(wi_string_t *string, const char *fmt, ...) {
	char		buffer[_WI_STRING_FORMAT_BUFSIZ], *longbuffer;
	va_list		ap;
	int			size;
	
	va_start(ap, fmt);
	size = vsnprintf(buffer, sizeof(buffer), fmt, ap);
	va_end(ap);
	
	if(size < 0)
		return;
	
	if((size_t) size < sizeof(buffer)) {
		_wi_string_append_bytes(string, buffer, size);
	} else {
		longbuffer = wi_malloc((size_t) size + 1);
		
		va_start(ap, fmt);
		vsnprintf(longbuffer, (size_t) size + 1, fmt, ap);
		va_end(ap);
		
		_wi_string_append_bytes(string, longbuffer, size);
		
		wi_free(longbuffer);
	}
}



static void _wi_string_append_cstring(wi_string_t *string, const char *cstring) {
	_wi_string_append_bytes(string, cstring, strlen(cstring));
}



static void _wi_string_append_bytes(wi_string_t *string, const void *buffer, wi_uinteger_t length) {
	_wi_string_insert_bytes(string, buffer, length, string->length);
}



static void _wi_string_insert_bytes(wi_string_t *string, const void *buffer, wi_uinteger_t length, wi_uinteger_t index) {
	char		*copy = NULL;
	
	/* the bytes can come from the string itself, which moves when it grows */
	if((const char *) buffer >= string->string && (const char *) buffer <= string->string + string->length)
		buffer = copy = memcpy(wi_malloc(length + 1), buffer, length);
	
	_WI_STRING_GROW(string, length);
	
	memmove(string->string + index + length, string->string + index, string->length - index);
	memcpy(string->string + index, buffer, length);
	
	string->length += length;
	string->string[string->length] = '\0';
	
	if(copy)
		wi_free(copy);
}



#pragma mark -

static wi_string_t * _wi_string_sqlite3_escaped_string(wi_string_t *string) {
	wi_mutable_string_t		*newstring;
	wi_range_t				range, searchrange;
	
	newstring		= wi_mutable_copy(string);
	searchrange		= wi_make_range(0, wi_string_length(newstring));
	
	while((range = wi_string_range_of_string_in_range(newstring, WI_STR("'"), 0, searchrange)).location != WI_NOT_FOUND) {
		wi_mutable_string_replace_characters_in_range_with_string(newstring, range, WI_STR("''"));
		
		searchrange.location	= range.location + 2;
		searchrange.length		= wi_string_length(newstring) - searchrange.location;
	}
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



#pragma mark -

wi_string_t * wi_string_by_appending_cstring(wi_string_t *string, const char *cstring) {
	wi_mutable_string_t		*newstring;
	
	newstring = wi_mutable_copy(string);
	
	wi_mutable_string_append_cstring(newstring, cstring);
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



wi_string_t * wi_string_by_appending_bytes(wi_string_t *string, const void *buffer, wi_uinteger_t length) {
	wi_mutable_string_t		*newstring;
	
	newstring = wi_mutable_copy(string);

	wi_mutable_string_append_bytes(newstring, buffer, length);
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



wi_string_t * wi_string_by_appending_string(wi_string_t *string, wi_string_t *otherstring) {
	wi_mutable_string_t		*newstring;
	
	newstring = wi_mutable_copy(string);

	wi_mutable_string_append_string(newstring, otherstring);
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



wi_string_t * wi_string_by_appending_format(wi_string_t *string, wi_string_t *fmt, ...) {
	wi_mutable_string_t		*newstring;
	va_list					ap;
	
	newstring = wi_mutable_copy(string);

	va_start(ap, fmt);
	wi_mutable_string_append_format_and_arguments(newstring, fmt, ap);
	va_end(ap);
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



wi_string_t * wi_string_by_appending_format_and_arguments(wi_string_t *string, wi_string_t *fmt, va_list ap) {
	wi_mutable_string_t		*newstring;
	
	newstring = wi_mutable_copy(string);

	wi_mutable_string_append_format_and_arguments(newstring, fmt, ap);
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



#pragma mark -

wi_string_t * wi_string_by_inserting_string_at_index(wi_string_t *string, wi_string_t *otherstring, wi_uinteger_t index) {
	wi_mutable_string_t		*newstring;
	
	newstring = wi_mutable_copy(string);

	wi_mutable_string_insert_string_at_index(newstring, otherstring, index);
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



#pragma mark -

wi_string_t * wi_string_by_replacing_characters_in_range_with_string(wi_string_t *string, wi_range_t range, wi_string_t *replacement) {
	wi_mutable_string_t		*newstring;
	
	newstring = wi_mutable_copy(string);
	
	wi_mutable_string_replace_characters_in_range_with_string(newstring, range, replacement);
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



wi_string_t * wi_string_by_replacing_string_with_string(wi_string_t *string, wi_string_t *target, wi_string_t *replacement, wi_uinteger_t options) {
	wi_mutable_string_t		*newstring;
	
	newstring = wi_mutable_copy(string);

	wi_mutable_string_replace_string_with_string(newstring, target, replacement, options);
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



#pragma mark -

wi_string_t * wi_string_by_deleting_characters_in_range(wi_string_t *string, wi_range_t range) {
	wi_string_t		*newstring;
	
	newstring = wi_mutable_copy(string);

	wi_mutable_string_delete_characters_in_range(newstring, range);
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



wi_string_t * wi_string_by_deleting_characters_from_index(wi_string_t *string, wi_uinteger_t index) {
	wi_string_t		*newstring;
	
	newstring = wi_mutable_copy(string);

	wi_mutable_string_delete_characters_from_index(newstring, index);
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



wi_string_t * wi_string_by_deleting_characters_to_index(wi_string_t *string, wi_uinteger_t index) {
	wi_string_t		*newstring;
	
	newstring = wi_mutable_copy(string);

	wi_mutable_string_delete_characters_to_index(newstring, index);
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



wi_string_t * wi_string_by_deleting_surrounding_whitespace(wi_string_t *string) {
	wi_string_t		*newstring;
	
	newstring = wi_mutable_copy(string);

	wi_mutable_string_delete_surrounding_whitespace(newstring);
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



#pragma mark -

wi_string_t * wi_string_substring_with_range(wi_string_t *string, wi_range_t range) {
	_WI_STRING_RANGE_ASSERT(string, range);
	
	return wi_autorelease(wi_string_init_with_bytes(wi_string_alloc(), string->string + range.location, range.length));
}



wi_string_t * wi_string_substring_from_index(wi_string_t *string, wi_uinteger_t index) {
	return wi_string_substring_with_range(string, wi_make_range(index, string->length - index));
}



wi_string_t * wi_string_substring_to_index(wi_string_t *string, wi_uinteger_t index) {
	return wi_string_substring_with_range(string, wi_make_range(0, index));
}



wi_array_t * wi_string_components_separated_by_string(wi_string_t *string, wi_string_t *separator) {
	wi_string_t			*component;
	wi_mutable_array_t	*array;
	wi_uinteger_t		i, start;
	
	array = wi_array_init(wi_mutable_array_alloc());
	start = 0;
	
	/* each character of the separator separates */
	for(i = 0; i <= string->length; i++) {
		if(i == string->length || memchr(separator->string, string->string[i], separator->length)) {
			component = wi_string_init_with_bytes(wi_string_alloc(), string->string + start, i - start);
			wi_mutable_array_add_data(array, component);
			wi_release(component);
			
			start = i + 1;
		}
	}
	
	wi_runtime_make_immutable(array);
	
	return wi_autorelease(array);
}



#pragma mark -

wi_range_t wi_string_range_of_string(wi_string_t *string, wi_string_t *otherstring, wi_uinteger_t options) {
	return wi_string_range_of_string_in_range(string, otherstring, options, wi_make_range(0, string->length));
}



wi_range_t wi_string_range_of_string_in_range(wi_string_t *string, wi_string_t *otherstring, wi_uinteger_t options, wi_range_t inrange) {
	wi_range_t		range;
	
	range.location = wi_string_index_of_string_in_range(string, otherstring, options, inrange);
	
	if(range.location == WI_NOT_FOUND)
		range.length = 0;
	else
		range.length = otherstring->length;
	
	return range;
}



wi_uinteger_t wi_string_index_of_string(wi_string_t *string, wi_string_t *otherstring, wi_uinteger_t options) {
	return wi_string_index_of_string_in_range(string, otherstring, options, wi_make_range(0, string->length));
}



wi_uinteger_t wi_string_index_of_string_in_range(wi_string_t *string, wi_string_t *otherstring, wi_uinteger_t options, wi_range_t range) {
	const char		*p;
	wi_uinteger_t	i, index, count;
	wi_boolean_t	insensitive = false;

	/* callers often compute the range from received text, so search only the valid part of it */
	if(range.location >= string->length)
		return WI_NOT_FOUND;
	
	range.length = WI_MIN(range.length, string->length - range.location);
	
	if(range.length == 0)
		return WI_NOT_FOUND;

	if(options & WI_STRING_CASE_INSENSITIVE) {
		insensitive = true;
	}
	else if(options & WI_STRING_SMART_CASE_INSENSITIVE) {
		insensitive = true;
		
		for(i = 0; i < otherstring->length; i++) {
			if(isupper(otherstring->string[i])) {
				insensitive = false;
				
				break;
			}
		}
	}

	if(otherstring->length > range.length)
		return WI_NOT_FOUND;
	
	count = range.length - otherstring->length + 1;
	
	for(i = 0; i < count; i++) {
		index	= range.location + ((options & WI_STRING_BACKWARDS) ? count - i - 1 : i);
		p		= string->string + index;
		
		if(insensitive ? strncasecmp(p, otherstring->string, otherstring->length) == 0
					   : memcmp(p, otherstring->string, otherstring->length) == 0)
			return index;
	}
	
	return WI_NOT_FOUND;
}



wi_uinteger_t wi_string_index_of_char(wi_string_t *string, int ch, wi_uinteger_t options) {
	wi_uinteger_t	i, index = WI_NOT_FOUND;
	char			*p;
	int				c;
	wi_boolean_t	insensitive = false;

	if((options & WI_STRING_CASE_INSENSITIVE) ||
	   (options & WI_STRING_SMART_CASE_INSENSITIVE && isupper(ch))) {
		insensitive = true;
		ch = tolower((unsigned int) ch);
	}

	p = string->string;
	
	for(i = 0; i < string->length; p++, i++) {
		c = insensitive ? tolower((unsigned int) *p) : *p;
		
		if(c == ch) {
			index = i;

			if(!(options & WI_STRING_BACKWARDS))
				break;
		}
	}
	
	return index;
}

 

wi_boolean_t wi_string_contains_string(wi_string_t *string, wi_string_t *otherstring, wi_uinteger_t options) {
	return (wi_string_index_of_string(string, otherstring, options) != WI_NOT_FOUND);
}



wi_boolean_t wi_string_has_prefix(wi_string_t *string, wi_string_t *prefix) {
	if(string->length < prefix->length)
		return false;

	return (memcmp(string->string, prefix->string, prefix->length) == 0);
}



wi_boolean_t wi_string_has_suffix(wi_string_t *string, wi_string_t *suffix) {
	if(string->length < suffix->length)
		return false;

	return (memcmp(string->string + string->length - suffix->length, suffix->string, suffix->length) == 0);
}



#pragma mark -

wi_string_t * wi_string_lowercase_string(wi_string_t *string) {
	wi_mutable_string_t		*newstring;
	wi_uinteger_t			i;
	
	newstring = wi_mutable_copy(string);
	
	for(i = 0; i < newstring->length; i++)
		newstring->string[i] = tolower((unsigned int) newstring->string[i]);
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



wi_string_t * wi_string_uppercase_string(wi_string_t *string) {
	wi_mutable_string_t		*newstring;
	wi_uinteger_t			i;
	
	newstring = wi_mutable_copy(string);
	
	for(i = 0; i < newstring->length; i++)
		newstring->string[i] = toupper((unsigned int) newstring->string[i]);
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



#pragma mark -

static wi_mutable_array_t * _wi_string_path_components(wi_string_t *path) {
	wi_array_t		*array, *components;
	wi_string_t		*component;
	wi_uinteger_t	i, count;
	
	components	= wi_string_components_separated_by_string(path, WI_STR("/"));
	count		= wi_array_count(components);
	array		= wi_array_init_with_capacity(wi_mutable_array_alloc(), count);

	for(i = 0; i < count; i++) {
		component = WI_ARRAY(components, i);

		if(wi_string_length(component) > 0)
			wi_mutable_array_add_data(array, component);
		else if(i == 0)
			wi_mutable_array_add_data(array, WI_STR("/"));
	}

	return wi_autorelease(array);
}



wi_array_t * wi_string_path_components(wi_string_t *path) {
	wi_mutable_array_t		*array;

	array = _wi_string_path_components(path);
	
	wi_runtime_make_immutable(array);

	return array;
}



wi_string_t * wi_string_by_normalizing_path(wi_string_t *path) {
	wi_mutable_string_t		*string;
	
	string = wi_mutable_copy(path);
	
	wi_mutable_string_normalize_path(string);
	
	wi_runtime_make_immutable(string);
	
	return wi_autorelease(string);
}



wi_string_t * wi_string_by_resolving_aliases_in_path(wi_string_t *path) {
	wi_mutable_string_t		*string;
	
	string = wi_mutable_copy(path);
	
	wi_mutable_string_resolve_aliases_in_path(string);
	
	wi_runtime_make_immutable(string);
	
	return wi_autorelease(string);
}



wi_string_t * wi_string_by_expanding_tilde_in_path(wi_string_t *path) {
	wi_mutable_string_t		*string;
	
	string = wi_mutable_copy(path);
	
	wi_mutable_string_expand_tilde_in_path(string);
	
	wi_runtime_make_immutable(string);
	
	return wi_autorelease(string);
}



wi_string_t * wi_string_by_appending_path_component(wi_string_t *path, wi_string_t *component) {
	wi_mutable_string_t		*string;
	
	string = wi_mutable_copy(path);
	
	wi_mutable_string_append_path_component(string, component);
	
	wi_runtime_make_immutable(string);
	
	return wi_autorelease(string);
}



wi_string_t * wi_string_by_appending_path_components(wi_string_t *path, wi_array_t *components) {
	wi_mutable_string_t		*string;
	
	string = wi_mutable_copy(path);
	
	wi_mutable_string_append_path_components(string, components);
	
	wi_runtime_make_immutable(string);
	
	return wi_autorelease(string);
}



wi_string_t * wi_string_last_path_component(wi_string_t *path) {
	wi_uinteger_t		length, index;

	length = wi_string_length(path);
	
	while(length > 0 && path->string[length - 1] == '/')
		length--;
	
	if(length == 0)
		return wi_string_length(path) > 0 ? WI_STR("/") : path;
	
	index = length;
	
	while(index > 0 && path->string[index - 1] != '/')
		index--;
	
	return wi_string_substring_with_range(path, wi_make_range(index, length - index));
}



wi_string_t * wi_string_by_appending_path_extension(wi_string_t *path, wi_string_t *extension) {
	wi_mutable_string_t		*string;
	
	string = wi_mutable_copy(path);
	
	wi_mutable_string_append_path_extension(string, extension);
	
	wi_runtime_make_immutable(string);
	
	return wi_autorelease(string);
}



wi_string_t * wi_string_path_extension(wi_string_t *path) {
	wi_uinteger_t	index;
	
	index = wi_string_index_of_char(path, '.', WI_STRING_BACKWARDS);

	if(index != WI_NOT_FOUND && index + 1 < path->length)
		return wi_string_by_deleting_characters_to_index(path, index + 1);
	
	return WI_STR("");
}



wi_string_t * wi_string_by_deleting_last_path_component(wi_string_t *path) {
	wi_mutable_string_t		*string;
	
	string = wi_mutable_copy(path);
	
	wi_mutable_string_delete_last_path_component(string);
	
	wi_runtime_make_immutable(string);
	
	return wi_autorelease(string);
}



wi_string_t * wi_string_by_deleting_path_extension(wi_string_t *path) {
	wi_mutable_string_t		*string;
	
	string = wi_mutable_copy(path);
	
	wi_mutable_string_delete_path_extension(string);
	
	wi_runtime_make_immutable(string);
	
	return wi_autorelease(string);
}



#pragma mark -

wi_boolean_t wi_string_bool(wi_string_t *string) {
	if(strcasecmp(string->string, "yes") == 0)
		return true;
	
	return (wi_string_int32(string) > 0);
}



int32_t wi_string_int32(wi_string_t *string) {
	long		l;
	char		*ep;
	
	errno = 0;
	l = strtol(string->string, &ep, 0);
	
	if(string->string == ep || *ep != '\0' || errno == ERANGE)
		return 0;
	
	if(l > INT32_MAX || l < INT32_MIN)
		return 0;
	
	return (int32_t) l;
}



uint32_t wi_string_uint32(wi_string_t *string) {
	unsigned long long	ull;
	char				*ep;
	
	/* a negative number has to be too large, also where long has only 32 bits */
	errno = 0;
	ull = strtoull(string->string, &ep, 0);
	
	if(string->string == ep || *ep != '\0' || errno == ERANGE)
		return 0;
	
	if(ull > UINT32_MAX)
		return 0;
	
	return (uint32_t) ull;
}



int64_t wi_string_int64(wi_string_t *string) {
	long long	ll;
	char		*ep;
	
	errno = 0;
	ll = strtoll(string->string, &ep, 0);
	
	if(string->string == ep || *ep != '\0' || errno == ERANGE)
		return 0;
	
	return (int64_t) ll;
}



uint64_t wi_string_uint64(wi_string_t *string) {
	unsigned long long	ull;
	char				*ep;
	
	errno = 0;
	ull = strtoull(string->string, &ep, 0);
	
	if(string->string == ep || *ep != '\0' || errno == ERANGE)
		return 0ULL;
	
	return (uint64_t) ull;
}



wi_integer_t wi_string_integer(wi_string_t *string) {
#if WI_32
	return (wi_integer_t) wi_string_int32(string);
#else
	return (wi_integer_t) wi_string_int64(string);
#endif
}



wi_uinteger_t wi_string_uinteger(wi_string_t *string) {
#if WI_32
	return (wi_uinteger_t) wi_string_uint32(string);
#else
	return (wi_uinteger_t) wi_string_uint64(string);
#endif
}



float wi_string_float(wi_string_t *string) {
	double		d;
	char		*ep;
	
	errno = 0;
	d = strtod(string->string, &ep);
	
	if(string->string == ep || *ep != '\0' || errno == ERANGE)
		return 0.0;
	
	if(d > FLT_MAX || d < FLT_MIN)
		return 0.0;
	
	return (float) d;
}



double wi_string_double(wi_string_t *string) {
	double		d;
	char		*ep;
	
	errno = 0;
	d = strtod(string->string, &ep);
	
	if(string->string == ep || *ep != '\0' || errno == ERANGE)
		return 0.0;
	
	return d;
}



#pragma mark -

wi_data_t * wi_string_data(wi_string_t *string) {
	return wi_autorelease(wi_data_init_with_bytes(wi_data_alloc(), string->string, string->length));
}



#ifdef WI_DIGESTS

wi_string_t * wi_string_md5(wi_string_t *string) {
	return wi_md5_digest_string(wi_string_data(string));
}



wi_string_t * wi_string_sha1(wi_string_t *string) {
	return wi_sha1_digest_string(wi_string_data(string));
}

#endif



wi_string_t * wi_string_base64(wi_string_t *string) {
	return wi_base64_string_from_data(wi_string_data(string));
}



#pragma mark -

/* As in RFC 3629: neither overlong forms nor surrogates nor values above U+10FFFF are valid */
wi_boolean_t wi_string_is_utf8(wi_string_t *string) {
	return (_wi_string_utf8_prefix_length((const unsigned char *) string->string, string->length) == string->length);
}



/* Puts U+FFFD in place of each byte that is not part of a valid sequence. Returns the same string if there is none. */
wi_string_t * wi_string_by_replacing_invalid_utf8(wi_string_t *string) {
	wi_mutable_string_t		*newstring;
	const unsigned char		*bytes = (const unsigned char *) string->string;
	wi_uinteger_t			i = 0, length;
	
	if(wi_string_is_utf8(string))
		return string;
	
	newstring = wi_string_init_with_capacity(wi_mutable_string_alloc(), string->length);
	
	while(i < string->length) {
		length = _wi_string_utf8_prefix_length(bytes + i, string->length - i);
		
		wi_mutable_string_append_bytes(newstring, bytes + i, length);
		i += length;
		
		if(i < string->length) {
			wi_mutable_string_append_bytes(newstring, "\357\277\275", 3);
			i++;
		}
	}
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}



/* The number of bytes before the first one that is not part of a valid sequence */
static wi_uinteger_t _wi_string_utf8_prefix_length(const unsigned char *bytes, wi_uinteger_t length) {
	uint64_t		word;
	wi_uinteger_t	i = 0, sequence;
	
	while(i < length) {
		/* most text is ASCII */
		if(length - i >= sizeof(word)) {
			memcpy(&word, bytes + i, sizeof(word));
			
			if((word & 0x8080808080808080ULL) == 0) {
				i += sizeof(word);
				
				continue;
			}
		}
		
		sequence = _wi_string_utf8_sequence_length(bytes + i, length - i);
		
		if(sequence == 0)
			break;
		
		i += sequence;
	}
	
	return i;
}



/* The number of bytes of the character at the start, or 0 if it is not valid. There must be at least one byte. */
static wi_uinteger_t _wi_string_utf8_sequence_length(const unsigned char *bytes, wi_uinteger_t length) {
	wi_uinteger_t	i, count;
	unsigned char	min = 0x80, max = 0xBF;
	
	if(bytes[0] < 0x80)
		return 1;
	else if(bytes[0] >= 0xC2 && bytes[0] <= 0xDF)
		count = 2;
	else if(bytes[0] >= 0xE0 && bytes[0] <= 0xEF)
		count = 3;
	else if(bytes[0] >= 0xF0 && bytes[0] <= 0xF4)
		count = 4;
	else
		return 0;
	
	if(count > length)
		return 0;
	
	/* the second byte tells overlong forms, surrogates and values that are too high */
	switch(bytes[0]) {
		case 0xE0:	min = 0xA0;		break;
		case 0xED:	max = 0x9F;		break;
		case 0xF0:	min = 0x90;		break;
		case 0xF4:	max = 0x8F;		break;
	}
	
	if(bytes[1] < min || bytes[1] > max)
		return 0;
	
	for(i = 2; i < count; i++) {
		if((bytes[i] & 0xC0) != 0x80)
			return 0;
	}
	
	return count;
}



#ifdef WI_ICONV

wi_string_t * wi_string_by_converting_encoding(wi_string_t *string, wi_string_encoding_t *from, wi_string_encoding_t *to) {
	wi_string_t		*newstring;
	
	newstring = wi_mutable_copy(string);
	
	wi_mutable_string_convert_encoding(newstring, from, to);
	
	wi_runtime_make_immutable(newstring);
	
	return wi_autorelease(newstring);
}

#endif



#pragma mark -

wi_boolean_t wi_string_write_to_file(wi_string_t *string, wi_string_t *path) {
	wi_string_t		*fullpath;
	FILE			*fp;
	wi_boolean_t	result;
	
	fullpath = wi_string_by_appending_cstring(path, "~");
	fp = fopen(wi_string_cstring(fullpath), "w");

	if(!fp) {
		wi_error_set_errno(errno);

		return false;
	}
	
	result = (fwrite(string->string, 1, string->length, fp) == string->length);
	
	if(!result)
		wi_error_set_errno(errno);
	
	if(fclose(fp) != 0 && result) {
		wi_error_set_errno(errno);
		
		result = false;
	}
	
	if(result && rename(wi_string_cstring(fullpath), wi_string_cstring(path)) < 0) {
		wi_error_set_errno(errno);
		
		result = false;
	}
	
	if(!result)
		(void) unlink(wi_string_cstring(fullpath));
	
	return result;
}



#pragma mark -

void wi_mutable_string_set_cstring(wi_mutable_string_t *string, const char *othercstring) {
	WI_RUNTIME_ASSERT_MUTABLE(string);
	
	if(string->string != othercstring) {
		string->string[0]	= '\0';
		string->length		= 0;

		wi_mutable_string_append_cstring(string, othercstring);
	}
}



void wi_mutable_string_set_string(wi_mutable_string_t *string, wi_string_t *otherstring) {
	WI_RUNTIME_ASSERT_MUTABLE(string);
	
	if(string != otherstring) {
		string->string[0]	= '\0';
		string->length		= 0;

		wi_mutable_string_append_string(string, otherstring);
	}
}



void wi_mutable_string_set_format(wi_mutable_string_t *string, wi_string_t *fmt, ...) {
	va_list		ap;
	
	WI_RUNTIME_ASSERT_MUTABLE(string);
	
	va_start(ap, fmt);
	wi_mutable_string_set_format_and_arguments(string, fmt, ap);
	va_end(ap);
}



void wi_mutable_string_set_format_and_arguments(wi_mutable_string_t *string, wi_string_t *fmt, va_list ap) {
	wi_string_t		*newstring;
	
	newstring = wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	wi_mutable_string_set_string(string, newstring);
	wi_release(newstring);
}



#pragma mark -

void wi_mutable_string_append_cstring(wi_mutable_string_t *string, const char *cstring) {
	WI_RUNTIME_ASSERT_MUTABLE(string);
	
	_wi_string_append_bytes(string, cstring, strlen(cstring));
}



void wi_mutable_string_append_bytes(wi_mutable_string_t *string, const void *buffer, wi_uinteger_t length) {
	WI_RUNTIME_ASSERT_MUTABLE(string);
	
	_wi_string_append_bytes(string, buffer, length);
}



void wi_mutable_string_append_string(wi_mutable_string_t *string, wi_string_t *otherstring) {
	WI_RUNTIME_ASSERT_MUTABLE(string);
	
	_wi_string_append_bytes(string, otherstring->string, otherstring->length);
}



void wi_mutable_string_append_format(wi_mutable_string_t *string, wi_string_t *fmt, ...) {
	va_list			ap;
	
	WI_RUNTIME_ASSERT_MUTABLE(string);
	
	va_start(ap, fmt);
	_wi_string_append_arguments(string, wi_string_cstring(fmt), ap);
	va_end(ap);
}



void wi_mutable_string_append_format_and_arguments(wi_mutable_string_t *string, wi_string_t *fmt, va_list ap) {
	WI_RUNTIME_ASSERT_MUTABLE(string);
	
	_wi_string_append_arguments(string, wi_string_cstring(fmt), ap);
}



#pragma mark -

void wi_mutable_string_insert_string_at_index(wi_mutable_string_t *string, wi_string_t *otherstring, wi_uinteger_t index) {
	WI_RUNTIME_ASSERT_MUTABLE(string);
	
	_WI_STRING_INDEX_ASSERT(string, index);
	
	_wi_string_insert_bytes(string, otherstring->string, otherstring->length, index);
}



void wi_mutable_string_insert_cstring_at_index(wi_mutable_string_t *string, const char *otherstring, wi_uinteger_t index) {
	WI_RUNTIME_ASSERT_MUTABLE(string);
	_WI_STRING_INDEX_ASSERT(string, index);
	
	_wi_string_insert_bytes(string, otherstring, strlen(otherstring), index);
}



#pragma mark -

void wi_mutable_string_replace_characters_in_range_with_string(wi_mutable_string_t *string, wi_range_t range, wi_string_t *replacement) {
	WI_RUNTIME_ASSERT_MUTABLE(string);
	_WI_STRING_RANGE_ASSERT(string, range);
	
	wi_mutable_string_delete_characters_in_range(string, range);
	wi_mutable_string_insert_string_at_index(string, replacement, range.location);
}



void wi_mutable_string_replace_string_with_string(wi_mutable_string_t *string, wi_string_t *target, wi_string_t *replacement, wi_uinteger_t options) {
	wi_mutable_string_t		*newstring;
	wi_range_t				range;
	wi_uinteger_t			index;
	
	WI_RUNTIME_ASSERT_MUTABLE(string);
	
	if(target->length == 0)
		return;
	
	newstring	= wi_string_init_with_capacity(wi_mutable_string_alloc(), string->length);
	options		&= ~WI_STRING_BACKWARDS;
	index		= 0;
	
	while((range = wi_string_range_of_string_in_range(string, target, options, wi_make_range(index, string->length - index))).location != WI_NOT_FOUND) {
		_wi_string_append_bytes(newstring, string->string + index, range.location - index);
		wi_mutable_string_append_string(newstring, replacement);
		
		index = range.location + range.length;
	}
	
	_wi_string_append_bytes(newstring, string->string + index, string->length - index);
	wi_mutable_string_set_string(string, newstring);
	wi_release(newstring);
}



#pragma mark -

void wi_mutable_string_delete_characters_in_range(wi_mutable_string_t *string, wi_range_t range) {
	WI_RUNTIME_ASSERT_MUTABLE(string);
	_WI_STRING_RANGE_ASSERT(string, range);

	if(range.location + range.length < string->length) {
		memmove(string->string + range.location,
				string->string + range.location + range.length,
				string->length - range.location - range.length);
	}
	
	string->length -= range.length;
	string->string[string->length] = '\0';
}



void wi_mutable_string_delete_characters_from_index(wi_mutable_string_t *string, wi_uinteger_t index) {
	WI_RUNTIME_ASSERT_MUTABLE(string);
	
	wi_mutable_string_delete_characters_in_range(string, wi_make_range(index, string->length - index));
}



void wi_mutable_string_delete_characters_to_index(wi_mutable_string_t *string, wi_uinteger_t index) {
	WI_RUNTIME_ASSERT_MUTABLE(string);
	
	wi_mutable_string_delete_characters_in_range(string, wi_make_range(0, index));
}



static wi_boolean_t _wi_mutable_string_char_is_whitespace(char ch) {
	return (ch == ' ' || ch == '\t' || ch == '\n');
}



void wi_mutable_string_delete_surrounding_whitespace(wi_mutable_string_t *string) {
	wi_uinteger_t	start, end;
	
	WI_RUNTIME_ASSERT_MUTABLE(string);
	
	start	= 0;
	end		= string->length;
	
	while(start < end && _wi_mutable_string_char_is_whitespace(string->string[start]))
		start++;

	while(end > start && _wi_mutable_string_char_is_whitespace(string->string[end - 1]))
		end--;
	
	wi_mutable_string_delete_characters_from_index(string, end);
	wi_mutable_string_delete_characters_to_index(string, start);
}



#pragma mark -

void wi_mutable_string_normalize_path(wi_mutable_string_t *path) {
	wi_mutable_array_t		*array;
	wi_array_t				*components;
	wi_string_t				*component, *string;
	wi_boolean_t			absolute;
	wi_uinteger_t			i, count;
	
	WI_RUNTIME_ASSERT_MUTABLE(path);
	
	if(wi_string_length(path) == 0 || wi_is_equal(path, WI_STR("/")))
	   return;

	absolute	= wi_string_has_prefix(path, WI_STR("/"));
	components	= wi_string_path_components(path);
	count		= wi_array_count(components);
	array		= wi_array_init_with_capacity(wi_mutable_array_alloc(), count);
	
	for(i = 0; i < count; i++) {
		component = WI_ARRAY(components, i);

		if(wi_is_equal(component, WI_STR("/")) || wi_is_equal(component, WI_STR(".")))
			continue;
		
		if(absolute && wi_is_equal(component, WI_STR(".."))) {
			/* the parent of the root is the root */
			if(wi_array_count(array) > 0)
				wi_mutable_array_remove_data_at_index(array, wi_array_count(array) - 1);
		} else {
			wi_mutable_array_add_data(array, component);
		}
	}
	
	string = wi_array_components_joined_by_string(array, WI_STR("/"));
	
	if(absolute)
		wi_mutable_string_set_format(path, WI_STR("/%@"), string);
	else
		wi_mutable_string_set_string(path, string);
	
	wi_release(array);
}



#ifdef HAVE_CARBON_CARBON_H

static void _wi_mutable_string_resolve_mac_alias_in_path(wi_mutable_string_t *path) {
	FSRef		fsRef;
	Boolean		isDir, isAlias;

	if(FSPathMakeRef((UInt8 *) path->string, &fsRef, NULL) != noErr)
		return;
	
	if(FSIsAliasFile(&fsRef, &isAlias, &isDir) != noErr)
		return;
	
	if(!isAlias)
		return;

	if(FSResolveAliasFileWithMountFlags(&fsRef, true, &isDir, &isAlias, kResolveAliasFileNoUI | kResolveAliasTryFileIDFirst) != noErr)
		return;

	if(FSRefMakePath(&fsRef, (UInt8 *) path->string, WI_PATH_SIZE) != noErr)
		return;
	
	path->length = strlen(path->string);
}

#endif



void wi_mutable_string_resolve_aliases_in_path(wi_mutable_string_t *path) {
	wi_mutable_string_t		*partialpath;
	wi_string_t				*component;
	wi_array_t				*components;
	wi_uinteger_t			i, count;
	
	WI_RUNTIME_ASSERT_MUTABLE(path);
	
	components		= wi_string_path_components(path);
	count			= wi_array_count(components);
	partialpath		= wi_string_init_with_capacity(wi_mutable_string_alloc(), WI_PATH_SIZE);
	
	for(i = 0; i < count; i++) {
		component = WI_ARRAY(components, i);
		
		wi_mutable_string_append_path_component(partialpath, component);
		
#ifdef HAVE_CARBON_CARBON_H
		_wi_mutable_string_resolve_mac_alias_in_path(partialpath);
#endif
	}
	
	wi_mutable_string_set_string(path, partialpath);

	wi_release(partialpath);
}



void wi_mutable_string_expand_tilde_in_path(wi_mutable_string_t *path) {
	wi_string_t		*component;
	struct passwd	passwd, *user;
	char			buffer[WI_PATH_SIZE];
	wi_uinteger_t	length;
	int				err;
	
	WI_RUNTIME_ASSERT_MUTABLE(path);
	
	if(!wi_string_has_prefix(path, WI_STR("~")))
		return;

	component	= WI_ARRAY(wi_string_path_components(path), 0);
	length		= wi_string_length(component);
	
	if(length == 1)
		err = getpwuid_r(getuid(), &passwd, buffer, sizeof(buffer), &user);
	else
		err = getpwnam_r(wi_string_cstring(wi_string_substring_from_index(component, 1)), &passwd, buffer, sizeof(buffer), &user);
	
	if(err == 0 && user) {
		wi_mutable_string_delete_characters_to_index(path, length);
		wi_mutable_string_insert_cstring_at_index(path, user->pw_dir, 0);
	}
}



void wi_mutable_string_append_path_component(wi_mutable_string_t *path, wi_string_t *component) {
	WI_RUNTIME_ASSERT_MUTABLE(path);
	
	if(wi_string_length(path) == 0) {
		wi_mutable_string_append_string(path, component);
	}
	else if(wi_string_has_suffix(path, WI_STR("/"))) {
		if(wi_string_has_prefix(component, WI_STR("/")))
		   wi_mutable_string_delete_characters_from_index(path, path->length - 1);

		wi_mutable_string_append_string(path, component);
	}
	else if(!wi_is_equal(component, WI_STR("/"))) {
	   wi_mutable_string_append_format(path, WI_STR("/%@"), component);
	}
}



void wi_mutable_string_append_path_components(wi_mutable_string_t *path, wi_array_t *components) {
	wi_uinteger_t		i, count;
	
	WI_RUNTIME_ASSERT_MUTABLE(path);
	
	count = wi_array_count(components);
	
	for(i = 0; i < count; i++)
		wi_mutable_string_append_path_component(path, WI_ARRAY(components, i));
}



void wi_mutable_string_delete_last_path_component(wi_mutable_string_t *path) {
	wi_mutable_array_t		*array;
	wi_string_t				*string;
	wi_uinteger_t			count;
	
	WI_RUNTIME_ASSERT_MUTABLE(path);
	
	if(wi_is_equal(path, WI_STR("/")))
		return;
	
	array = _wi_string_path_components(path);
	count = wi_array_count(array);
	
	if(count > 0) {
		wi_mutable_array_remove_data_at_index(array, count - 1);
		
		string = wi_array_components_joined_by_string(array, WI_STR("/"));
		wi_mutable_string_set_string(path, string);
		wi_mutable_string_normalize_path(path);
	}
}



void wi_mutable_string_append_path_extension(wi_mutable_string_t *path, wi_string_t *extension) {
	WI_RUNTIME_ASSERT_MUTABLE(path);
	
	wi_mutable_string_append_format(path, WI_STR(".%@"), extension);
}



void wi_mutable_string_delete_path_extension(wi_mutable_string_t *path) {
	wi_uinteger_t	index;
	
	WI_RUNTIME_ASSERT_MUTABLE(path);
	
	index = wi_string_index_of_char(path, '.', WI_STRING_BACKWARDS);

	if(index != WI_NOT_FOUND)
		wi_mutable_string_delete_characters_from_index(path, index);
}



#pragma mark -

#ifdef WI_ICONV

void wi_mutable_string_convert_encoding(wi_mutable_string_t *string, wi_string_encoding_t *from, wi_string_encoding_t *to) {
	char		*in, *out, *buffer;
	size_t		bytes, outbytes, inbytesleft, outbytesleft;
	iconv_t		conv;
	
	WI_RUNTIME_ASSERT_MUTABLE(string);
	
	conv = iconv_open(wi_string_cstring(to->encoding), wi_string_cstring(from->encoding));
	
	if(conv == (iconv_t) -1)
		return;
	
	inbytesleft = string->length;
	outbytes = outbytesleft = string->length * 4;
	
	buffer = wi_malloc(outbytes);
	
	in = string->string;
	out = buffer;

	bytes = iconv(conv, (void *) &in, &inbytesleft, (void *) &out, &outbytesleft);

	if(bytes == (size_t) -1) {
		wi_error_set_errno(errno);
	} else {
		string->string[0]	= '\0';
		string->length		= 0;

		_wi_string_append_bytes(string, buffer, outbytes - outbytesleft);
	}
	
	wi_free(buffer);
	
	iconv_close(conv);
}

#endif

#pragma mark -

#ifdef WI_ICONV

wi_runtime_id_t wi_string_encoding_runtime_id(void) {
	return _wi_string_encoding_runtime_id;
}



#pragma mark -

wi_string_encoding_t * wi_string_encoding_with_charset(wi_string_t *charset, wi_string_encoding_options_t options) {
	return wi_autorelease(wi_string_encoding_init_with_charset(wi_string_encoding_alloc(), charset, options));
}



#pragma mark -

wi_string_encoding_t * wi_string_encoding_alloc(void) {
	return wi_runtime_create_instance_with_options(_wi_string_encoding_runtime_id, sizeof(wi_string_encoding_t), WI_RUNTIME_OPTION_IMMUTABLE);
}



wi_string_encoding_t * wi_string_encoding_init_with_charset(wi_string_encoding_t *encoding, wi_string_t *charset, wi_string_encoding_options_t options) {
	iconv_t			iconv;
	
	encoding->charset		= wi_copy(charset);
	encoding->encoding		= wi_mutable_copy(charset);
	encoding->options		= options;
	
	if(options & WI_STRING_ENCODING_IGNORE)
		wi_mutable_string_append_string(encoding->encoding, WI_STR("//IGNORE"));
		
	if(options & WI_STRING_ENCODING_TRANSLITERATE)
		wi_mutable_string_append_string(encoding->encoding, WI_STR("//TRANSLIT"));
	
	iconv = iconv_open(wi_string_cstring(encoding->encoding), wi_string_cstring(encoding->encoding));
	
	if(iconv == (iconv_t) -1) {
		wi_error_set_errno(errno);

		wi_release(encoding);
		
		return NULL;
	}
	
	iconv_close(iconv);
	
	return encoding;
}



static void _wi_string_encoding_dealloc(wi_runtime_instance_t *instance) {
	wi_string_encoding_t		*encoding = instance;
	
	wi_release(encoding->charset);
	wi_release(encoding->encoding);
}



static wi_string_t * _wi_string_encoding_description(wi_runtime_instance_t *instance) {
	wi_string_encoding_t		*encoding = instance;
	
	return wi_string_with_format(WI_STR("<%@ %p>{encoding = %@}"),
		wi_runtime_class_name(encoding),
		encoding,
		encoding->encoding);
}



#pragma mark -

wi_string_t * wi_string_encoding_charset(wi_string_encoding_t *encoding) {
	return encoding->charset;
}

#endif /* WI_ICONV */
