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

#ifndef WD_ATTACHMENTS_H
#define WD_ATTACHMENTS_H 1

#include <wired/wired.h>

#include "pictureheaders.h"

/* The folder in the files area with copies of the pictures that everybody can see, for clients that can't show them */

enum _wd_attachment_state {
	WD_ATTACHMENT_FOUND					= 0,
	WD_ATTACHMENT_DELETED,
	
	/* the folder itself is not there, or is another one */
	WD_ATTACHMENT_UNKNOWN
};
typedef enum _wd_attachment_state		wd_attachment_state_t;

/* Another one than before if files can be missing that nobody has deleted: the volume was not there, or the server had to
   create the folder again */
struct _wd_attachments_place {
	dev_t								device;
	ino_t								files;
	uint64_t							created_folders;
};
typedef struct _wd_attachments_place	wd_attachments_place_t;

/* The number of the picture for which this file was created, the path in the files area without the "/" at its start, and the
   one on the disk */
typedef void							wd_attachments_func_t(uint64_t, wi_string_t *, wi_string_t *);


void									wd_attachments_init(void);
void									wd_attachments_set_mark(wi_string_t *);

wi_boolean_t							wd_attachments_are_enabled(void);
void									wd_attachments_prepare(void);
wi_string_t *							wd_attachments_add(wi_string_t *, uint64_t, wi_string_t *, wd_picture_type_t);
wi_boolean_t							wd_attachments_create_file(wi_string_t *, wi_string_t *);
wi_boolean_t							wd_attachments_can_remove(wi_string_t *, wi_string_t **);
wi_boolean_t							wd_attachments_remove(wi_string_t *, wi_string_t **);
wd_attachment_state_t					wd_attachments_state(wi_string_t *);
wi_boolean_t							wd_attachments_get_place(wd_attachments_place_t *);
void									wd_attachments_enumerate(wd_attachments_func_t *);

wi_boolean_t							wd_attachments_contain_path(wi_string_t *, wi_boolean_t);
wi_boolean_t							wd_attachments_allow_deletion(wi_string_t *);

wi_string_t *							wd_attachments_path(wi_string_t *);
wi_string_t *							wd_attachments_file_name(uint64_t, wi_string_t *, wd_picture_type_t);

#endif /* WD_ATTACHMENTS_H */
