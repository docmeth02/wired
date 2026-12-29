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

#include "style.h"
#include "text.h"

/* This file is also part of the tests, so it must not depend on other parts of wired */

#define WD_STYLE_MAX_DIGITS			7

#define WD_STYLE_MAX_ADDRESS		2048
#define WD_STYLE_MAX_HOST			253
#define WD_STYLE_MAX_PORT_DIGITS	5

#define WD_STYLE_DIGITS				"0123456789"
#define WD_STYLE_HEX_DIGITS			WD_STYLE_DIGITS "ABCDEFabcdef"
#define WD_STYLE_LETTERS_AND_DIGITS	WD_STYLE_DIGITS "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"


enum _wd_style_kind {
	WD_STYLE_BOLD					= (1 << 0),
	WD_STYLE_ITALIC					= (1 << 1),
	WD_STYLE_STRIKE					= (1 << 2),
	WD_STYLE_CODE					= (1 << 3),
	WD_STYLE_COLOR					= (1 << 4),
	WD_STYLE_LINK					= (1 << 5),
	WD_STYLE_QUOTE					= (1 << 6),
	WD_STYLE_ITEM					= (1 << 7),
	WD_STYLE_PRE					= (1 << 8)
};
typedef enum _wd_style_kind			wd_style_kind_t;

/* these cover whole lines, and those must stay within one */
#define WD_STYLE_BLOCKS				(WD_STYLE_QUOTE | WD_STYLE_ITEM | WD_STYLE_PRE)
#define WD_STYLE_WITHIN_LINE		(WD_STYLE_CODE | WD_STYLE_LINK)


struct _wd_style_name {
	const char						*name;
	wd_style_kind_t					kind;
};
typedef struct _wd_style_name		wd_style_name_t;


struct _wd_style_range {
	wd_style_kind_t					kind;
	wi_uinteger_t					start;
	wi_uinteger_t					end;
	
	/* NULL if there is none; ends with the length, as what follows it is the next range */
	const char						*argument;
	wi_uinteger_t					argument_length;
};
typedef struct _wd_style_range		wd_style_range_t;


static wi_boolean_t					wd_style_get_ranges(wi_string_t *, wi_string_t *, wd_style_range_t *, wi_uinteger_t *);
static wi_boolean_t					wd_style_parse_range(const char *, wi_uinteger_t, wd_style_range_t *);
static const char *					wd_style_parse_number(const char *, wi_uinteger_t *);
static wi_boolean_t					wd_style_argument_is_valid(wd_style_range_t *);
static wi_boolean_t					wd_style_is_color(const char *, wi_uinteger_t);
static wi_boolean_t					wd_style_is_address(const char *, wi_uinteger_t);
static wi_boolean_t					wd_style_range_fits(wd_style_range_t *, wi_string_t *);
static wi_boolean_t					wd_style_ranges_can_overlap(wd_style_range_t *, wd_style_range_t *);
static wi_boolean_t					wd_style_link_shows_address(wd_style_range_t *, const char *);


static const wd_style_name_t		wd_style_names[] = {
	{ "bold",		WD_STYLE_BOLD },
	{ "italic",		WD_STYLE_ITALIC },
	{ "strike",		WD_STYLE_STRIKE },
	{ "code",		WD_STYLE_CODE },
	{ "color",		WD_STYLE_COLOR },
	{ "link",		WD_STYLE_LINK },
	{ "quote",		WD_STYLE_QUOTE },
	{ "item",		WD_STYLE_ITEM },
	{ "number",		WD_STYLE_ITEM },
	{ "pre",		WD_STYLE_PRE }
};

/* each one also with "bright-" */
static const char					*wd_style_colors[] = {
	"black", "red", "green", "yellow", "blue", "magenta", "cyan", "white"
};

static const char					*wd_style_schemes[] = {
	"http://", "https://", "wired://"
};


/* Whether a client may send the text with this formatting. The text must be valid UTF-8. */
wi_boolean_t wd_style_is_valid(wi_string_t *style, wi_string_t *text) {
	wd_style_range_t	ranges[WD_STYLE_MAX_RANGES];
	wi_uinteger_t		count;
	
	return (wd_style_get_ranges(style, text, ranges, &count) &&
			wi_string_length(wd_style_fallback_text(style, text)) <= WD_TEXT_LIMIT);
}



/* What those get who can't see the formatting: the text with the addresses of links, and with marks for quotations and
   items of lists */
wi_string_t * wd_style_fallback_text(wi_string_t *style, wi_string_t *text) {
	wd_style_range_t		ranges[WD_STYLE_MAX_RANGES], *range, *quote = NULL, *item = NULL, *link = NULL;
	wi_mutable_string_t		*string;
	const char				*bytes = wi_string_cstring(text);
	wi_uinteger_t			i, count, length, next = 0, copied = 0;
	
	if(!wd_style_get_ranges(style, text, ranges, &count))
		return text;
	
	string	= wi_mutable_string();
	length	= wi_string_length(text);
	
	for(i = 0; i <= length; i++) {
		if(link && link->end == i) {
			if(!wd_style_link_shows_address(link, bytes)) {
				wi_mutable_string_append_bytes(string, bytes + copied, i - copied);
				wi_mutable_string_append_bytes(string, " (", 2);
				wi_mutable_string_append_bytes(string, link->argument, link->argument_length);
				wi_mutable_string_append_bytes(string, ")", 1);
				copied = i;
			}
			
			link = NULL;
		}
		
		/* ranges of the same kind don't overlap, so there is only one of each at the same time */
		for(; next < count && ranges[next].start == i; next++) {
			range = &ranges[next];
			
			if(range->kind == WD_STYLE_QUOTE)
				quote = range;
			else if(range->kind == WD_STYLE_ITEM)
				item = range;
			else if(range->kind == WD_STYLE_LINK)
				link = range;
		}
		
		if(i == 0 || bytes[i - 1] == '\n') {
			wi_mutable_string_append_bytes(string, bytes + copied, i - copied);
			copied = i;
			
			if(quote && i <= quote->end)
				wi_mutable_string_append_bytes(string, "> ", 2);
			
			if(item && i == item->start)
				wi_mutable_string_append_bytes(string, "- ", 2);
		}
	}
	
	wi_mutable_string_append_bytes(string, bytes + copied, length - copied);
	
	return string;
}



#pragma mark -

/* Returns false if anything is wrong with them. There must be room for as many as are allowed. */
static wi_boolean_t wd_style_get_ranges(wi_string_t *style, wi_string_t *text, wd_style_range_t *ranges, wi_uinteger_t *count) {
	const char			*p = wi_string_cstring(style);
	wd_style_range_t	*range;
	wi_uinteger_t		i, length;
	
	*count = 0;
	
	if(wi_string_length(style) > WD_STYLE_MAX_LENGTH)
		return false;
	
	while(*p) {
		if(*count == WD_STYLE_MAX_RANGES)
			return false;
		
		range	= &ranges[*count];
		length	= strcspn(p, " ");
		
		if(!wd_style_parse_range(p, length, range) || !wd_style_range_fits(range, text) ||
		   (*count > 0 && range->start < ranges[*count - 1].start))
			return false;
		
		for(i = 0; i < *count; i++) {
			if(ranges[i].end > range->start && !wd_style_ranges_can_overlap(&ranges[i], range))
				return false;
		}
		
		(*count)++;
		p += length;
		
		/* exactly one between two of them */
		if(*p == ' ' && *++p == '\0')
			return false;
	}
	
	return true;
}



/* Reads "kind:start,length" and ":argument" if there is one */
static wi_boolean_t wd_style_parse_range(const char *string, wi_uinteger_t length, wd_style_range_t *range) {
	const char			*p = string;
	wi_uinteger_t		i, name_length, range_length;
	
	name_length = strcspn(string, ": ");
	
	for(i = 0; i < WI_ARRAY_SIZE(wd_style_names); i++) {
		if(strlen(wd_style_names[i].name) == name_length && strncmp(string, wd_style_names[i].name, name_length) == 0)
			break;
	}
	
	if(i == WI_ARRAY_SIZE(wd_style_names))
		return false;
	
	range->kind	= wd_style_names[i].kind;
	p			+= name_length;
	
	if(*p != ':' || !(p = wd_style_parse_number(p + 1, &range->start)) ||
	   *p != ',' || !(p = wd_style_parse_number(p + 1, &range_length)))
		return false;
	
	range->end				= range->start + range_length;
	range->argument			= NULL;
	range->argument_length	= 0;
	
	if(p < string + length) {
		if(*p != ':')
			return false;
		
		range->argument			= p + 1;
		range->argument_length	= string + length - range->argument;
	}
	
	return wd_style_argument_is_valid(range);
}



/* Returns what follows the number, or NULL if there is none or it has too many digits */
static const char * wd_style_parse_number(const char *string, wi_uinteger_t *number) {
	const char		*end;
	
	end = string + strspn(string, WD_STYLE_DIGITS);
	
	if(end == string || end > string + WD_STYLE_MAX_DIGITS)
		return NULL;
	
	for(*number = 0; string < end; string++)
		*number = *number * 10 + (*string - '0');
	
	return end;
}



static wi_boolean_t wd_style_argument_is_valid(wd_style_range_t *range) {
	switch(range->kind) {
		case WD_STYLE_COLOR:
			return (range->argument && wd_style_is_color(range->argument, range->argument_length));
		
		case WD_STYLE_LINK:
			return (range->argument && wd_style_is_address(range->argument, range->argument_length));
		
		/* the depth */
		case WD_STYLE_ITEM:
			return (!range->argument || (range->argument_length == 1 && *range->argument >= '1' && *range->argument <= '4'));
		
		default:
			return !range->argument;
	}
}



static wi_boolean_t wd_style_is_color(const char *name, wi_uinteger_t length) {
	size_t				prefix_length = strlen("bright-");
	wi_uinteger_t		i;
	
	if(length > prefix_length && strncmp(name, "bright-", prefix_length) == 0) {
		name	+= prefix_length;
		length	-= prefix_length;
	}
	
	for(i = 0; i < WI_ARRAY_SIZE(wd_style_colors); i++) {
		if(strlen(wd_style_colors[i]) == length && strncmp(name, wd_style_colors[i], length) == 0)
			return true;
	}
	
	return false;
}



/* A name before the host could look like another host, so there is none, and all other characters are encoded */
wi_boolean_t wd_style_address_is_valid(wi_string_t *address) {
	return wd_style_is_address(wi_string_cstring(address), wi_string_length(address));
}



static wi_boolean_t wd_style_is_address(const char *address, wi_uinteger_t length) {
	const char			*p = NULL, *host, *end = address + length;
	wi_uinteger_t		i, digits;
	
	if(length > WD_STYLE_MAX_ADDRESS)
		return false;
	
	for(i = 0; !p && i < WI_ARRAY_SIZE(wd_style_schemes); i++) {
		if(strncmp(address, wd_style_schemes[i], strlen(wd_style_schemes[i])) == 0)
			p = address + strlen(wd_style_schemes[i]);
	}
	
	if(!p)
		return false;
	
	host = p;
	
	if(*p == '[') {
		p += 1 + strspn(p + 1, WD_STYLE_HEX_DIGITS ":.");
		
		if(p == host + 1 || *p++ != ']')
			return false;
	} else {
		p += strspn(p, WD_STYLE_LETTERS_AND_DIGITS "-._");
	}
	
	if(p == host || p > host + WD_STYLE_MAX_HOST)
		return false;
	
	if(*p == ':') {
		digits	= strspn(p + 1, WD_STYLE_DIGITS);
		p		+= 1 + digits;
		
		if(digits > WD_STYLE_MAX_PORT_DIGITS)
			return false;
	}
	
	if(p < end && !strchr("/?#", *p))
		return false;
	
	while(p < end) {
		if(*p == '%') {
			if(strspn(p + 1, WD_STYLE_HEX_DIGITS) < 2)
				return false;
			
			p += 3;
		} else {
			if(!strchr(WD_STYLE_LETTERS_AND_DIGITS "-._~:/?#[]@!$&'()*+,;=", *p))
				return false;
			
			p++;
		}
	}
	
	return true;
}



static wi_boolean_t wd_style_range_fits(wd_style_range_t *range, wi_string_t *text) {
	const char			*bytes = wi_string_cstring(text);
	wi_uinteger_t		length = wi_string_length(text);
	
	if(range->start == range->end || range->end > length)
		return false;
	
	/* not within a character; the text ends with a zero */
	if((bytes[range->start] & 0xC0) == 0x80 || (bytes[range->end] & 0xC0) == 0x80)
		return false;
	
	if(range->kind & WD_STYLE_BLOCKS) {
		return ((range->start == 0 || bytes[range->start - 1] == '\n') &&
				(range->end == length || bytes[range->end] == '\n'));
	}
	
	return (!(range->kind & WD_STYLE_WITHIN_LINE) || !memchr(bytes + range->start, '\n', range->end - range->start));
}



/* Whether both can apply to the same characters */
static wi_boolean_t wd_style_ranges_can_overlap(wd_style_range_t *range1, wd_style_range_t *range2) {
	wi_uinteger_t		kinds = range1->kind | range2->kind;
	
	if(range1->kind == range2->kind || (kinds & WD_STYLE_PRE))
		return false;
	
	if(kinds & WD_STYLE_CODE)
		return (kinds & (WD_STYLE_LINK | WD_STYLE_BLOCKS)) != 0;
	
	/* a quotation and an item: one must be inside the other one */
	if(!(kinds & ~WD_STYLE_BLOCKS)) {
		return ((range1->start <= range2->start && range1->end >= range2->end) ||
				(range2->start <= range1->start && range2->end >= range1->end));
	}
	
	return true;
}



static wi_boolean_t wd_style_link_shows_address(wd_style_range_t *link, const char *text) {
	return (link->end - link->start == link->argument_length &&
			memcmp(text + link->start, link->argument, link->argument_length) == 0);
}
