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

#ifndef WD_MESSAGES_H
#define WD_MESSAGES_H 1

#include <wired/wired.h>

#include "users.h"

typedef struct _wd_message				wd_message_t;


void									wd_messages_init(void);

wd_message_t *							wd_message_with_number(uint32_t);

void									wd_message_add_field(wd_message_t *, wi_string_t *, ...);
void									wd_message_add_string(wd_message_t *, wi_string_t *);
void									wd_message_add_string_with_paths(wd_message_t *, wi_string_t *, wi_string_t *);
void									wd_message_add_text(wd_message_t *, wi_string_t *);
void									wd_message_add_lines(wd_message_t *, wi_string_t *);
void									wd_message_add_line(wd_message_t *, wi_string_t *, wi_uinteger_t);
void									wd_message_add_address(wd_message_t *, wi_string_t *);
void									wd_message_add_image(wd_message_t *, wi_string_t *);
void									wd_message_add_style(wd_message_t *, wi_string_t *);
void									wd_message_add_pictures(wd_message_t *, wi_string_t *, wi_string_t *, wi_string_t *, wi_string_t *);
void									wd_message_add_attribute(wd_message_t *, wd_features_t, wi_string_t *, ...);

wi_string_t *							wd_message_string_for_user(wd_message_t *, wd_user_t *);

#endif /* WD_MESSAGES_H */
