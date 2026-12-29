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

#ifndef WD_TEXT_H
#define WD_TEXT_H 1

#include <wired/wired.h>

/* the most bytes of a text, far more than anyone types or pastes, and for extended sessions of a name */
#define WD_TEXT_LIMIT				65536
#define WD_TEXT_NAME_LIMIT			1024

#define WD_TEXT_UNLIMITED			"unlimited"


wi_boolean_t						wd_text_is_valid(wi_string_t *, wi_boolean_t);
wi_boolean_t						wd_text_has_lines(wi_string_t *);
wi_uinteger_t						wd_text_count_lines(wi_string_t *);
wi_string_t *						wd_text_lines(wi_string_t *);
wi_string_t *						wd_text_line(wi_string_t *, wi_uinteger_t);
wi_string_t *						wd_text_by_appending_lines(wi_string_t *, wi_string_t *);
wi_string_t *						wd_text_by_cutting(wi_string_t *, wi_uinteger_t);
wi_string_t *						wd_text_by_removing_invisible(wi_string_t *);
wi_string_t *						wd_text_by_replacing_bytes(wi_string_t *, const char *);
wi_boolean_t						wd_text_parse_number(const char *, uint64_t, uint64_t *);
wi_boolean_t						wd_text_parse_hours(wi_string_t *, int64_t *);
wi_string_t *						wd_text_well_formed_hours(wi_string_t *);

#endif /* WD_TEXT_H */
