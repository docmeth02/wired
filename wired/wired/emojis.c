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

#include <wired/wired.h>

#include "emojis.h"

/* A reaction is shown to everybody beside the text of others, so it must be one symbol, and no word or trick. This is the
   grammar of Unicode Technical Standard #51 for a single emoji. */

#define WD_EMOJIS_MAX_LENGTH			64

#define WD_EMOJIS_JOINER				0x200D
#define WD_EMOJIS_KEYCAP				0x20E3
#define WD_EMOJIS_VARIATION				0xFE0F
#define WD_EMOJIS_BLACK_FLAG			0x1F3F4
#define WD_EMOJIS_LAST_TAG				0xE007F

#define WD_EMOJIS_IS_REGION(c)			((c) >= 0x1F1E6 && (c) <= 0x1F1FF)
#define WD_EMOJIS_IS_SKIN_TONE(c)		((c) >= 0x1F3FB && (c) <= 0x1F3FF)
#define WD_EMOJIS_IS_TAG(c)				((c) >= 0xE0020 && (c) <= 0xE007E)


struct _wd_emojis_range {
	uint32_t							first;
	uint32_t							last;
	wi_boolean_t						has_skin_tones;
};
typedef struct _wd_emojis_range			wd_emojis_range_t;


static uint32_t							wd_emojis_next(const unsigned char **);
static const wd_emojis_range_t *		wd_emojis_range(uint32_t);


/* The property "Emoji" of Unicode 17 without ASCII, regions and skin tones, and the gaps in the blocks where new ones are added */
static const wd_emojis_range_t			wd_emojis_ranges[] = {
	{ 0x00A9, 0x00A9 }, { 0x00AE, 0x00AE }, { 0x203C, 0x203C }, { 0x2049, 0x2049 }, { 0x2122, 0x2122 },
	{ 0x2139, 0x2139 }, { 0x2194, 0x2199 }, { 0x21A9, 0x21AA }, { 0x231A, 0x231B }, { 0x2328, 0x2328 },
	{ 0x23CF, 0x23CF }, { 0x23E9, 0x23F3 }, { 0x23F8, 0x23FA }, { 0x24C2, 0x24C2 }, { 0x25AA, 0x25AB },
	{ 0x25B6, 0x25B6 }, { 0x25C0, 0x25C0 }, { 0x25FB, 0x25FE }, { 0x2600, 0x2604 }, { 0x260E, 0x260E },
	{ 0x2611, 0x2611 }, { 0x2614, 0x2615 }, { 0x2618, 0x2618 }, { 0x261D, 0x261D, true }, { 0x2620, 0x2620 },
	{ 0x2622, 0x2623 }, { 0x2626, 0x2626 }, { 0x262A, 0x262A }, { 0x262E, 0x262F }, { 0x2638, 0x263A },
	{ 0x2640, 0x2640 }, { 0x2642, 0x2642 }, { 0x2648, 0x2653 }, { 0x265F, 0x2660 }, { 0x2663, 0x2663 },
	{ 0x2665, 0x2666 }, { 0x2668, 0x2668 }, { 0x267B, 0x267B }, { 0x267E, 0x267F }, { 0x2692, 0x2697 },
	{ 0x2699, 0x2699 }, { 0x269B, 0x269C }, { 0x26A0, 0x26A1 }, { 0x26A7, 0x26A7 }, { 0x26AA, 0x26AB },
	{ 0x26B0, 0x26B1 }, { 0x26BD, 0x26BE }, { 0x26C4, 0x26C5 }, { 0x26C8, 0x26C8 }, { 0x26CE, 0x26CF },
	{ 0x26D1, 0x26D1 }, { 0x26D3, 0x26D4 }, { 0x26E9, 0x26EA }, { 0x26F0, 0x26F5 }, { 0x26F7, 0x26F8 },
	{ 0x26F9, 0x26F9, true }, { 0x26FA, 0x26FA }, { 0x26FD, 0x26FD }, { 0x2702, 0x2702 }, { 0x2705, 0x2705 },
	{ 0x2708, 0x2709 }, { 0x270A, 0x270D, true }, { 0x270F, 0x270F }, { 0x2712, 0x2712 }, { 0x2714, 0x2714 },
	{ 0x2716, 0x2716 }, { 0x271D, 0x271D }, { 0x2721, 0x2721 }, { 0x2728, 0x2728 }, { 0x2733, 0x2734 },
	{ 0x2744, 0x2744 }, { 0x2747, 0x2747 }, { 0x274C, 0x274C }, { 0x274E, 0x274E }, { 0x2753, 0x2755 },
	{ 0x2757, 0x2757 }, { 0x2763, 0x2764 }, { 0x2795, 0x2797 }, { 0x27A1, 0x27A1 }, { 0x27B0, 0x27B0 },
	{ 0x27BF, 0x27BF }, { 0x2934, 0x2935 }, { 0x2B05, 0x2B07 }, { 0x2B1B, 0x2B1C }, { 0x2B50, 0x2B50 },
	{ 0x2B55, 0x2B55 }, { 0x3030, 0x3030 }, { 0x303D, 0x303D }, { 0x3297, 0x3297 }, { 0x3299, 0x3299 },
	{ 0x1F004, 0x1F004 }, { 0x1F0CF, 0x1F0CF }, { 0x1F170, 0x1F171 }, { 0x1F17E, 0x1F17F }, { 0x1F18E, 0x1F18E },
	{ 0x1F191, 0x1F19A }, { 0x1F201, 0x1F202 }, { 0x1F21A, 0x1F21A }, { 0x1F22F, 0x1F22F }, { 0x1F232, 0x1F23A },
	{ 0x1F250, 0x1F251 }, { 0x1F300, 0x1F321 }, { 0x1F324, 0x1F384 }, { 0x1F385, 0x1F385, true },
	{ 0x1F386, 0x1F393 }, { 0x1F396, 0x1F397 }, { 0x1F399, 0x1F39B }, { 0x1F39E, 0x1F3C1 },
	{ 0x1F3C2, 0x1F3C4, true }, { 0x1F3C5, 0x1F3C6 }, { 0x1F3C7, 0x1F3C7, true }, { 0x1F3C8, 0x1F3C9 },
	{ 0x1F3CA, 0x1F3CC, true }, { 0x1F3CD, 0x1F3F0 }, { 0x1F3F3, 0x1F3F5 }, { 0x1F3F7, 0x1F3FA },
	{ 0x1F400, 0x1F441 }, { 0x1F442, 0x1F443, true }, { 0x1F444, 0x1F445 }, { 0x1F446, 0x1F450, true },
	{ 0x1F451, 0x1F465 }, { 0x1F466, 0x1F478, true }, { 0x1F479, 0x1F47B }, { 0x1F47C, 0x1F47C, true },
	{ 0x1F47D, 0x1F480 }, { 0x1F481, 0x1F483, true }, { 0x1F484, 0x1F484 }, { 0x1F485, 0x1F487, true },
	{ 0x1F488, 0x1F48E }, { 0x1F48F, 0x1F48F, true }, { 0x1F490, 0x1F490 }, { 0x1F491, 0x1F491, true },
	{ 0x1F492, 0x1F4A9 }, { 0x1F4AA, 0x1F4AA, true }, { 0x1F4AB, 0x1F4FD }, { 0x1F4FF, 0x1F53D },
	{ 0x1F549, 0x1F54E }, { 0x1F550, 0x1F567 }, { 0x1F56F, 0x1F570 }, { 0x1F573, 0x1F573 },
	{ 0x1F574, 0x1F575, true }, { 0x1F576, 0x1F579 }, { 0x1F57A, 0x1F57A, true }, { 0x1F587, 0x1F587 },
	{ 0x1F58A, 0x1F58D }, { 0x1F590, 0x1F590, true }, { 0x1F595, 0x1F596, true }, { 0x1F5A4, 0x1F5A5 },
	{ 0x1F5A8, 0x1F5A8 }, { 0x1F5B1, 0x1F5B2 }, { 0x1F5BC, 0x1F5BC }, { 0x1F5C2, 0x1F5C4 }, { 0x1F5D1, 0x1F5D3 },
	{ 0x1F5DC, 0x1F5DE }, { 0x1F5E1, 0x1F5E1 }, { 0x1F5E3, 0x1F5E3 }, { 0x1F5E8, 0x1F5E8 }, { 0x1F5EF, 0x1F5EF },
	{ 0x1F5F3, 0x1F5F3 }, { 0x1F5FA, 0x1F644 }, { 0x1F645, 0x1F647, true }, { 0x1F648, 0x1F64A },
	{ 0x1F64B, 0x1F64F, true }, { 0x1F680, 0x1F6A2 }, { 0x1F6A3, 0x1F6A3, true }, { 0x1F6A4, 0x1F6B3 },
	{ 0x1F6B4, 0x1F6B6, true }, { 0x1F6B7, 0x1F6BF }, { 0x1F6C0, 0x1F6C0, true }, { 0x1F6C1, 0x1F6C5 },
	{ 0x1F6CB, 0x1F6CB }, { 0x1F6CC, 0x1F6CC, true }, { 0x1F6CD, 0x1F6D2 }, { 0x1F6D5, 0x1F6E5 },
	{ 0x1F6E9, 0x1F6E9 }, { 0x1F6EB, 0x1F6EC }, { 0x1F6F0, 0x1F6F0 }, { 0x1F6F3, 0x1F6FF }, { 0x1F7E0, 0x1F7FF },
	{ 0x1F90C, 0x1F90C, true }, { 0x1F90D, 0x1F90E }, { 0x1F90F, 0x1F90F, true }, { 0x1F910, 0x1F917 },
	{ 0x1F918, 0x1F91F, true }, { 0x1F920, 0x1F925 }, { 0x1F926, 0x1F926, true }, { 0x1F927, 0x1F92F },
	{ 0x1F930, 0x1F939, true }, { 0x1F93A, 0x1F93A }, { 0x1F93C, 0x1F93E, true }, { 0x1F93F, 0x1F945 },
	{ 0x1F947, 0x1F976 }, { 0x1F977, 0x1F977, true }, { 0x1F978, 0x1F9B4 }, { 0x1F9B5, 0x1F9B6, true },
	{ 0x1F9B7, 0x1F9B7 }, { 0x1F9B8, 0x1F9B9, true }, { 0x1F9BA, 0x1F9BA }, { 0x1F9BB, 0x1F9BB, true },
	{ 0x1F9BC, 0x1F9CC }, { 0x1F9CD, 0x1F9CF, true }, { 0x1F9D0, 0x1F9D0 }, { 0x1F9D1, 0x1F9DD, true },
	{ 0x1F9DE, 0x1F9FF }, { 0x1FA70, 0x1FAC2 }, { 0x1FAC3, 0x1FAC5, true }, { 0x1FAC6, 0x1FAEF },
	{ 0x1FAF0, 0x1FAFF, true }
};


wi_boolean_t wd_emojis_is_emoji(wi_string_t *string) {
	const unsigned char			*p = (const unsigned char *) wi_string_cstring(string);
	const wd_emojis_range_t		*range;
	uint32_t					character;
	
	if(wi_string_length(string) > WD_EMOJIS_MAX_LENGTH)
		return false;
	
	character = wd_emojis_next(&p);
	
	/* a flag is two letters for a region */
	if(WD_EMOJIS_IS_REGION(character)) {
		character = wd_emojis_next(&p);
		
		return (WD_EMOJIS_IS_REGION(character) && *p == '\0');
	}
	
	if((character >= '0' && character <= '9') || character == '#' || character == '*') {
		character = wd_emojis_next(&p);
		
		if(character == WD_EMOJIS_VARIATION)
			character = wd_emojis_next(&p);
		
		return (character == WD_EMOJIS_KEYCAP && *p == '\0');
	}
	
	/* one or several that are joined, each with a skin tone or a sign that it is shown in color */
	while((range = wd_emojis_range(character))) {
		if(character == WD_EMOJIS_BLACK_FLAG) {
			character = wd_emojis_next(&p);
			
			if(WD_EMOJIS_IS_TAG(character)) {
				while(WD_EMOJIS_IS_TAG(character))
					character = wd_emojis_next(&p);
				
				return (character == WD_EMOJIS_LAST_TAG && *p == '\0');
			}
		} else {
			character = wd_emojis_next(&p);
		}
		
		if(character == WD_EMOJIS_VARIATION || (range->has_skin_tones && WD_EMOJIS_IS_SKIN_TONE(character)))
			character = wd_emojis_next(&p);
		
		if(character == 0)
			return true;
		
		if(character != WD_EMOJIS_JOINER)
			return false;
		
		character = wd_emojis_next(&p);
	}
	
	return false;
}



/* Returns 0 at the end, and for what is no UTF-8 */
static uint32_t wd_emojis_next(const unsigned char **p) {
	const unsigned char		*bytes = *p;
	uint32_t				character;
	wi_uinteger_t			i, length;
	
	if(bytes[0] == '\0')
		return 0;
	
	length		= (bytes[0] < 0x80) ? 1 : (bytes[0] < 0xE0) ? 2 : (bytes[0] < 0xF0) ? 3 : 4;
	character	= (length == 1) ? bytes[0] : bytes[0] & (0x7F >> length);
	
	for(i = 1; i < length; i++) {
		if((bytes[i] & 0xC0) != 0x80)
			return 0;
		
		character = (character << 6) | (bytes[i] & 0x3F);
	}
	
	*p += length;
	
	return character;
}



static const wd_emojis_range_t * wd_emojis_range(uint32_t character) {
	wi_uinteger_t	i;
	
	for(i = 0; i < WI_ARRAY_SIZE(wd_emojis_ranges); i++) {
		if(character >= wd_emojis_ranges[i].first && character <= wd_emojis_ranges[i].last)
			return &wd_emojis_ranges[i];
	}
	
	return NULL;
}
