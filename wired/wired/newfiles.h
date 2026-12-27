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

#ifndef WD_NEWFILES_H
#define WD_NEWFILES_H 1

#include <wired/wired.h>

/* The record of all files, which gives each of them a number and the time when it was found, so that users can list those that
   are new. It learns of them from uploads and from the index. Paths begin at the files folder, or at the folder of the account
   that the thread works for. */

#define WD_NEWFILES_MAX_LIMIT			1000


void									wd_newfiles_add(wi_string_t *);
void									wd_newfiles_move(wi_string_t *, wi_string_t *);
void									wd_newfiles_delete(wi_string_t *);

void									wd_newfiles_begin_index(void);
void									wd_newfiles_add_indexed_file(wi_string_t *, wi_fs_stat_t *);
void									wd_newfiles_end_index(wi_boolean_t);

uint32_t								wd_newfiles_reply(uint64_t, uint64_t, wi_uinteger_t, wi_boolean_t *);

#endif /* WD_NEWFILES_H */
