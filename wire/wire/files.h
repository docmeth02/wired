/* $Id$ */

/*
 *  Copyright (c) 2004-2007 Axel Andersson
 *  Copyright (c) 2026 docmeth02 et al.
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

#ifndef WR_FILES_H
#define WR_FILES_H 1

#include "client.h"

/* as deep as the server lists folders */
#define WR_FILES_MAX_LEVEL			20

#define WR_FILES_WILDCARDS			"*?["

enum _wr_file_type {
	WR_FILE_FILE					= 0,
	WR_FILE_DIRECTORY,
	WR_FILE_UPLOADS,
	WR_FILE_DROPBOX
};
typedef enum _wr_file_type			wr_file_type_t;

typedef struct _wr_file				wr_file_t;


void								wr_files_init(void);
void								wr_files_clear(void);
wi_boolean_t						wr_files_is_request(wr_request_t);
void								wr_files_reset_cwd(wi_string_t *, wi_uinteger_t);

wi_array_t *						wr_file_completions(wi_string_t *, wi_boolean_t);
wi_array_t *						wr_local_file_completions(wi_string_t *);

wi_string_t *						wr_files_full_path(wi_string_t *);
wi_array_t *						wr_files_full_paths(wi_array_t *);
wi_string_t *						wr_files_local_path(wi_string_t *);
wi_string_t *						wr_files_home_path(void);
wi_string_t *						wr_files_wire_path(void);
wi_file_t *							wr_files_private_file(wi_string_t *, wi_boolean_t);
wi_string_t *						wr_files_string_for_size(wi_file_offset_t);
wi_string_t *						wr_files_string_for_count(wi_uinteger_t);

wr_file_t *							wr_file_alloc(void);
wr_file_t *							wr_file_init_with_arguments(wr_file_t *, wi_array_t *);
wr_file_t *							wr_file_init_with_local_path(wr_file_t *, wi_string_t *);

wr_file_type_t						wr_file_type(wr_file_t *);
wi_file_offset_t					wr_file_size(wr_file_t *);
wi_string_t *						wr_file_name(wr_file_t *);
wi_string_t *						wr_file_path(wr_file_t *);


extern wi_string_t					*wr_files_cwd;
extern wi_mutable_array_t			*wr_files;

extern wr_request_t					wr_files_request;

#endif /* WR_FILES_H */
