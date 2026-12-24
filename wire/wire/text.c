/* $Id$ */

/*
 *  Copyright (c) 2004-2007 Axel Andersson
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
#include <wchar.h>
#include <wired/wired.h>

#include "client.h"
#include "text.h"

#define WR_TEXT_REPLACEMENT				"\357\277\275"


static wi_string_t *					wr_text_by_replacing_controls(wi_string_t *, wi_boolean_t);
static wi_uinteger_t					wr_text_decode(const unsigned char *, wi_uinteger_t, uint32_t *);
static wi_boolean_t						wr_text_is_control(uint32_t);
static wi_uinteger_t					wr_text_next(const char *, wi_uinteger_t, wi_uinteger_t *);


/*
	Text that did not originate in wire has to pass through one of these before it
	is written to the terminal, which would otherwise interpret control characters.
*/

wi_string_t * wr_text_printable(wi_string_t *string) {
	return wr_text_by_replacing_controls(string, true);
}



wi_string_t * wr_text_printable_line(wi_string_t *string) {
	return wr_text_by_replacing_controls(string, false);
}



static wi_string_t * wr_text_by_replacing_controls(wi_string_t *string, wi_boolean_t newlines) {
	wi_mutable_string_t		*result;
	const unsigned char		*bytes;
	wi_uinteger_t			i, length, size;
	uint32_t				character;
	
	if(!string)
		return NULL;
	
	string	= wr_string_by_converting_from_client(string);
	bytes	= (const unsigned char *) wi_string_cstring(string);
	length	= wi_string_length(string);
	result	= wi_string_init_with_capacity(wi_mutable_string_alloc(), length);
	
	for(i = 0; i < length; i += size) {
		size = wr_text_decode(bytes + i, length - i, &character);
		
		if(size == 0) {
			size = 1;
			wi_mutable_string_append_cstring(result, WR_TEXT_REPLACEMENT);
		}
		else if(character == '\r' && i + 1 < length && bytes[i + 1] == '\n')
			continue;
		else if(character == '\n' || character == '\r')
			wi_mutable_string_append_cstring(result, newlines ? "\n" : " ");
		else if(character == '\t')
			wi_mutable_string_append_cstring(result, " ");
		else if(wr_text_is_control(character))
			wi_mutable_string_append_cstring(result, WR_TEXT_REPLACEMENT);
		else
			wi_mutable_string_append_bytes(result, bytes + i, size);
	}
	
	return wr_string_by_converting_to_client(wi_autorelease(result));
}



static wi_uinteger_t wr_text_decode(const unsigned char *bytes, wi_uinteger_t length, uint32_t *character) {
	static const uint32_t	minimum[] = { 0, 0, 0x80, 0x800, 0x10000 };
	wi_uinteger_t			i, size;
	
	if(bytes[0] < 0x80) {
		*character = bytes[0];
		
		return 1;
	}
	
	if((bytes[0] & 0xE0) == 0xC0)
		size = 2;
	else if((bytes[0] & 0xF0) == 0xE0)
		size = 3;
	else if((bytes[0] & 0xF8) == 0xF0)
		size = 4;
	else
		return 0;
	
	if(size > length)
		return 0;
	
	*character = bytes[0] & (0x7F >> size);
	
	for(i = 1; i < size; i++) {
		if((bytes[i] & 0xC0) != 0x80)
			return 0;
		
		*character = (*character << 6) | (bytes[i] & 0x3F);
	}
	
	if(*character < minimum[size] || *character > 0x10FFFF || (*character >= 0xD800 && *character <= 0xDFFF))
		return 0;
	
	return size;
}



static wi_boolean_t wr_text_is_control(uint32_t character) {
	return (character < 0x20 ||
			(character >= 0x7F && character <= 0x9F) ||			/* DEL and C1 */
			character == 0x061C ||								/* direction marks */
			character == 0x200E || character == 0x200F ||
			(character >= 0x2060 && character <= 0x2064) ||		/* invisible operators, but not the joiner of emoji */
			character == 0x2028 || character == 0x2029 ||		/* line and paragraph separator */
			(character >= 0x202A && character <= 0x202E) ||		/* bidirectional embedding and override */
			(character >= 0x2066 && character <= 0x206F));		/* bidirectional isolates and deprecated format characters */
}



#pragma mark -

wi_uinteger_t wr_text_width(wi_string_t *string) {
	const char		*cstring;
	wi_uinteger_t	i, length, width, total = 0;
	
	cstring	= wi_string_cstring(string);
	length	= wi_string_length(string);
	
	for(i = 0; i < length; i += wr_text_next(cstring + i, length - i, &width), total += width)
		;
	
	return total;
}



/* returns the end of the part that starts at index and fits into the width */
wi_uinteger_t wr_text_index_for_width(wi_string_t *string, wi_uinteger_t index, wi_uinteger_t limit) {
	const char		*cstring;
	wi_uinteger_t	i, size, length, width, total = 0;
	
	cstring	= wi_string_cstring(string);
	length	= wi_string_length(string);
	
	for(i = index; i < length; i += size) {
		size = wr_text_next(cstring + i, length - i, &width);
		
		if(total + width > limit)
			break;
		
		total += width;
	}
	
	return i;
}



wi_string_t * wr_text_by_fitting_width(wi_string_t *string, wi_string_t *suffix, wi_uinteger_t width) {
	wi_mutable_string_t		*result;
	wi_uinteger_t			suffix_width;
	
	suffix_width	= wr_text_width(suffix);
	width			= width > suffix_width ? width - suffix_width : 0;
	result			= wi_autorelease(wi_mutable_copy(wi_string_substring_to_index(string, wr_text_index_for_width(string, 0, width))));
	width			-= wr_text_width(result);
	
	while(width-- > 0)
		wi_mutable_string_append_cstring(result, " ");
	
	wi_mutable_string_append_string(result, suffix);
	
	return result;
}



/* returns the size in bytes of the first character or color sequence, and its width in columns */
static wi_uinteger_t wr_text_next(const char *cstring, wi_uinteger_t length, wi_uinteger_t *width) {
	mbstate_t		state;
	wchar_t			character;
	wi_uinteger_t	i;
	size_t			size;
	int				columns;
	
	if(cstring[0] == '\033') {
		*width = 0;
		
		for(i = 1; i < length && cstring[i - 1] != 'm'; i++)
			;
		
		return i;
	}
	
	memset(&state, 0, sizeof(state));
	size = mbrtowc(&character, cstring, length, &state);
	
	if(size == 0 || size == (size_t) -1 || size == (size_t) -2) {
		*width = 1;
		
		return 1;
	}
	
	columns	= wcwidth(character);
	*width	= columns < 0 ? 1 : columns;
	
	return size;
}
