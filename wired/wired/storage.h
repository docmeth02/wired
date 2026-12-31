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

#ifndef WD_STORAGE_H
#define WD_STORAGE_H 1

#include <wired/wired.h>

wi_boolean_t						wd_storage_is_missing(wi_string_t *);
wi_string_t *						wd_storage_read_file(wi_string_t *);
wi_string_t *						wd_storage_read_accounts(wi_string_t *);
wi_file_t *							wd_storage_open_list(wi_string_t *);
wi_boolean_t						wd_storage_write_file(wi_string_t *, wi_string_t *, uint32_t);
wi_boolean_t						wd_storage_write_bytes(wi_string_t *, const void *, size_t, uint32_t);
wi_string_t *						wd_storage_prepare_file(wi_string_t *, const void *, size_t, uint32_t);
wi_boolean_t						wd_storage_commit_file(wi_string_t *, wi_string_t *);
void								wd_storage_discard_file(wi_string_t *);
void								wd_storage_sync_folder(wi_string_t *);
void								wd_storage_sync_folder_of_file(wi_string_t *);
wi_string_t *						wd_storage_resolved_path(wi_string_t *);
wi_boolean_t						wd_storage_can_replace_file(wi_string_t *);
wi_boolean_t						wd_storage_copy_file(wi_string_t *, wi_string_t *, mode_t);
wi_boolean_t						wd_storage_files_are_equal(wi_string_t *, wi_string_t *);
wi_boolean_t						wd_storage_lock_folder(wi_string_t *, int *);
void								wd_storage_unlock_folder(int);
wi_boolean_t						wd_storage_folder_is_same(wi_string_t *, wi_string_t *);
wi_boolean_t						wd_storage_write_descriptor(int, const char *, size_t);

wi_boolean_t						wd_storage_field_is_valid(wi_string_t *);
wi_string_t *						wd_storage_printable_string(wi_string_t *);
wi_string_t *						wd_storage_replace_separator(wi_string_t *, wi_string_t *);

#endif /* WD_STORAGE_H */
