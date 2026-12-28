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

#ifndef WD_PROFILES_H
#define WD_PROFILES_H 1

#include <wired/wired.h>

#include "store.h"
#include "users.h"

/* What members tell about themselves, and who has logged in. Functions for a command return 0 or the number of the error. */

/* bytes, before the image is encoded */
#define WD_PROFILES_IMAGE_SIZE			49152

#define WD_PROFILES_MAX_CONNECTS		200


void									wd_profiles_init(void);
void									wd_profiles_schedule(void);
void									wd_profiles_apply_settings(void);

void									wd_profiles_begin_session(wd_user_t *, uint64_t *);
void									wd_profiles_end_session(wd_user_t *);

uint32_t								wd_profiles_change(wd_store_profile_changes_t *);
uint32_t								wd_profiles_reply(wi_string_t *);
uint32_t								wd_profiles_reply_connects(wi_uinteger_t);

wi_boolean_t							wd_profiles_image_is_valid(wi_string_t *, wi_boolean_t);
wi_string_t *							wd_profiles_well_formed_connects_time(wi_string_t *);

#endif /* WD_PROFILES_H */
