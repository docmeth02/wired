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

#ifndef WD_RIGHTS_H
#define WD_RIGHTS_H 1

#include <wired/wired.h>

#include "accounts.h"
#include "rightrules.h"

#define WD_RIGHTS_MAX_LENGTH		4096


wd_rights_t							wd_rights_for_account(wd_account_t *, wi_boolean_t);
wi_string_t *						wd_rights_names(wd_rights_t);

wd_rights_t							wd_rights_set_in_settings(wi_string_t *);
wi_boolean_t						wd_rights_settings_exceed(wi_string_t *, wi_string_t *);
wi_string_t *						wd_rights_well_formed_settings(wi_string_t *);
wi_boolean_t						wd_rights_changes_are_valid(wi_string_t *);
wi_string_t *						wd_rights_settings_by_changing(wi_string_t *, wi_string_t *);
wi_string_t *						wd_rights_settings_by_denying(wi_string_t *, wd_rights_t);

#endif /* WD_RIGHTS_H */
