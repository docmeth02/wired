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

#include "text.h"

#define WD_TEXT_MAX_HOURS			1000000

/* This file is also part of the tests, so it must not depend on other parts of wired */

static wi_string_t *				wd_text_clean(wi_string_t *, wi_boolean_t);
static wi_uinteger_t				wd_text_control_length(const unsigned char *);


/* Whether an extended session may send this: no control characters, but several lines and tabs if these are allowed */
wi_boolean_t wd_text_is_valid(wi_string_t *string, wi_boolean_t multiline) {
	const unsigned char		*p;
	
	for(p = (const unsigned char *) wi_string_cstring(string); *p; p++) {
		if(multiline && (*p == '\n' || *p == '\t'))
			continue;
		
		if(wd_text_control_length(p) > 0)
			return false;
	}
	
	return true;
}



wi_boolean_t wd_text_has_lines(wi_string_t *string) {
	return (strpbrk(wi_string_cstring(string), "\n\r") != NULL);
}



/* Of a text in the form in which extended sessions send and get it, with the empty ones */
wi_uinteger_t wd_text_count_lines(wi_string_t *string) {
	const char		*p = wi_string_cstring(string);
	wi_uinteger_t	count = 1;
	
	while((p = strchr(p, '\n'))) {
		count++;
		p++;
	}
	
	return count;
}



/* What a plain session has sent, as extended ones get it: with LF for CR LF and CR, and a space for any other control
   character except for tabs */
wi_string_t * wd_text_lines(wi_string_t *string) {
	return wd_text_clean(string, true);
}



/* The same in a single line, with a space for each line end and tab */
wi_string_t * wd_text_line(wi_string_t *string, wi_uinteger_t limit) {
	return wd_text_by_cutting(wd_text_clean(string, false), limit);
}



/* What is longer than the limit is cut off at the end of a character. Returns the same string if it is not. */
/* If the text is empty, the first one takes its place */
wi_string_t * wd_text_by_appending_lines(wi_string_t *string, wi_string_t *lines) {
	return (wi_string_length(string) > 0) ? wi_string_with_format(WI_STR("%@\n%@"), string, lines) : lines;
}



wi_string_t * wd_text_by_cutting(wi_string_t *string, wi_uinteger_t limit) {
	if(wi_string_length(string) <= limit)
		return string;
	
	while(limit > 0 && (wi_string_cstring(string)[limit] & 0xC0) == 0x80)
		limit--;
	
	return wi_string_substring_to_index(string, limit);
}



/* Returns the same string if there is nothing to replace */
static wi_string_t * wd_text_clean(wi_string_t *string, wi_boolean_t multiline) {
	wi_mutable_string_t		*text;
	const char				*bytes;
	wi_uinteger_t			length;
	
	if(wd_text_is_valid(string, multiline))
		return string;
	
	text	= wi_mutable_string();
	bytes	= wi_string_cstring(string);
	
	while(*bytes) {
		length = wd_text_control_length((const unsigned char *) bytes);
		
		if(length == 0 || (multiline && (*bytes == '\n' || *bytes == '\t'))) {
			wi_mutable_string_append_bytes(text, bytes, 1);
			length = 1;
		} else {
			wi_mutable_string_append_bytes(text, (multiline && *bytes == '\r') ? "\n" : " ", 1);
			
			if(bytes[0] == '\r' && bytes[1] == '\n')
				length = 2;
		}
		
		bytes += length;
	}
	
	return text;
}



/* Without what is not visible but changes how the text around it looks: directions, spaces without a width and the like. With
   these, the name "photo\u202Egpj.exe" looks like that of a picture. Joiners stay, as scripts and emojis need them. */
wi_string_t * wd_text_by_removing_invisible(wi_string_t *string) {
	static const char		*invisible[] = {
		"\xC2\xAD", "\xD8\x9C", "\xE1\xA0\x8E", "\xE2\x80\x8B", "\xE2\x80\x8E", "\xE2\x80\x8F", "\xE2\x80\xAA", "\xE2\x80\xAB",
		"\xE2\x80\xAC", "\xE2\x80\xAD", "\xE2\x80\xAE", "\xE2\x81\xA0", "\xE2\x81\xA1", "\xE2\x81\xA2", "\xE2\x81\xA3", "\xE2\x81\xA4",
		"\xE2\x81\xA5", "\xE2\x81\xA6", "\xE2\x81\xA7", "\xE2\x81\xA8", "\xE2\x81\xA9", "\xE2\x81\xAA", "\xE2\x81\xAB", "\xE2\x81\xAC",
		"\xE2\x81\xAD", "\xE2\x81\xAE", "\xE2\x81\xAF", "\xEF\xBB\xBF", "\xEF\xBF\xB9", "\xEF\xBF\xBA", "\xEF\xBF\xBB"
	};
	wi_mutable_string_t		*text;
	const char				*bytes;
	wi_uinteger_t			i;
	
	text	= wi_mutable_string();
	bytes	= wi_string_cstring(string);
	
	while(*bytes) {
		for(i = 0; i < WI_ARRAY_SIZE(invisible) && strncmp(bytes, invisible[i], strlen(invisible[i])) != 0; i++)
			;
		
		if(i < WI_ARRAY_SIZE(invisible))
			bytes += strlen(invisible[i]);
		else
			wi_mutable_string_append_bytes(text, bytes++, 1);
	}
	
	return text;
}



/* Puts a space in place of each of the bytes, which must be ASCII. Returns the same string if there is none. */
wi_string_t * wd_text_by_replacing_bytes(wi_string_t *string, const char *bytes) {
	wi_string_t			*newstring;
	char				*buffer;
	wi_uinteger_t		length;
	
	length = wi_string_length(string);
	
	if(strcspn(wi_string_cstring(string), bytes) == length)
		return string;
	
	newstring	= wi_string_with_bytes(wi_string_cstring(string), length);
	buffer		= (char *) wi_string_cstring(newstring);
	
	while(*(buffer += strcspn(buffer, bytes)))
		*buffer = ' ';
	
	return newstring;
}



/* False if there is anything but digits. Numbers that are too high become the highest one. */
wi_boolean_t wd_text_parse_number(const char *string, uint64_t highest, uint64_t *number) {
	uint64_t		digit;
	
	if(*string == '\0' || string[strspn(string, "0123456789")] != '\0')
		return false;
	
	for(*number = 0; *string; string++) {
		digit = *string - '0';
		
		if(*number > (highest - digit) / 10) {
			*number = highest;
			
			break;
		}
		
		*number = *number * 10 + digit;
	}
	
	return true;
}



/* The bytes of the control character or line end at the start, or 0 if there is another character */
static wi_uinteger_t wd_text_control_length(const unsigned char *p) {
	if((p[0] > 0 && p[0] < 0x20) || p[0] == 0x7F)
		return 1;
	
	/* U+0080 to U+009F */
	if(p[0] == 0xC2 && p[1] >= 0x80 && p[1] <= 0x9F)
		return 2;
	
	/* U+2028 and U+2029 */
	if(p[0] == 0xE2 && p[1] == 0x80 && (p[2] == 0xA8 || p[2] == 0xA9))
		return 3;
	
	return 0;
}



/* In seconds, or -1 without a limit. Another value stands for nothing at all. */
wi_boolean_t wd_text_parse_hours(wi_string_t *string, int64_t *seconds) {
	uint64_t		hours;
	
	if(wi_is_equal(string, WI_STR(WD_TEXT_UNLIMITED))) {
		*seconds = -1;
		
		return true;
	}
	
	if(!wd_text_parse_number(wi_string_cstring(string), WD_TEXT_MAX_HOURS, &hours)) {
		*seconds = 0;
		
		return false;
	}
	
	*seconds = hours * 3600;
	
	return true;
}



/* NULL if it is malformed */
wi_string_t * wd_text_well_formed_hours(wi_string_t *string) {
	int64_t		seconds;
	
	if(!wd_text_parse_hours(string, &seconds))
		return NULL;
	
	return (seconds < 0) ? WI_STR(WD_TEXT_UNLIMITED) : wi_string_with_format(WI_STR("%lld"), seconds / 3600);
}
