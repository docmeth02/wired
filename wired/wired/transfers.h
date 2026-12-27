/* $Id$ */

/*
 *  Copyright (c) 2003-2007 Axel Andersson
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

#ifndef WD_TRANFERS_H
#define WD_TRANFERS_H 1

#include <wired/wired.h>

#include "files.h"
#include "connections.h"
#include "users.h"

#define WD_TRANSFERS_PARTIAL_EXTENSION	"WiredTransfer"


enum _wd_transfer_type {
	WD_TRANSFER_DOWNLOAD				= 0,
	WD_TRANSFER_UPLOAD
};
typedef enum _wd_transfer_type			wd_transfer_type_t;


enum _wd_transfer_state {
	WD_TRANSFER_QUEUED					= 0,
	WD_TRANSFER_WAITING,
	WD_TRANSFER_RUNNING,
	WD_TRANSFER_STOP,
	WD_TRANSFER_STOPPED
};
typedef enum _wd_transfer_state			wd_transfer_state_t;


struct _wd_transfer {
	wi_runtime_base_t					base;
	
	wi_condition_lock_t					*state_lock;

	wi_socket_t							*socket;
	wd_user_t							*user;
	wi_string_t							*hash;
	
	/* of the command, or NULL if it had none */
	wi_string_t							*tag;
	
	/* the number of a picture, whose transfers are none of files, or 0 */
	uint64_t							picture;

	wi_string_t							*path;
	wi_string_t							*realpath;
	
	int									fd;
	
	/* what the partial file of an upload is, no matter by which name; the first part of it must have this checksum */
	uint64_t							device;
	uint64_t							inode;
	wi_boolean_t						created;
	wi_string_t							*checksum;

	wd_transfer_state_t					state;
	wd_transfer_type_t					type;

	uint32_t							queue;
	wi_time_interval_t					queue_time;
	wi_time_interval_t					waiting_time;

	wi_file_offset_t					offset;
	wi_file_offset_t					size;
	_Atomic wi_file_offset_t			transferred;
	_Atomic uint32_t					speed;
};
typedef struct _wd_transfer				wd_transfer_t;


void									wd_transfers_init(void);
void									wd_transfers_schedule(void);

void									wd_transfers_queue_download(wi_string_t *, wi_file_offset_t);
wi_boolean_t							wd_transfers_upload_path_is_valid(wi_string_t *);
void									wd_transfers_queue_upload(wi_string_t *, wi_file_offset_t, wi_string_t *);
void									wd_transfers_remove_user(wd_user_t *);
wd_transfer_t *							wd_transfers_claim_transfer(wi_string_t *, wi_socket_t *);

wd_transfer_t *							wd_transfer_for_picture(wd_user_t *, wd_transfer_type_t, uint64_t, wi_string_t *, wi_string_t *, wi_file_offset_t);
wi_boolean_t							wd_transfer_can_be_claimed(wd_transfer_t *, wi_string_t *, wi_socket_t *);
wi_boolean_t							wd_transfer_has_expired(wd_transfer_t *);
void									wd_transfer_begin(wd_transfer_t *, wi_socket_t *);
void									wd_transfer_stop(wd_transfer_t *);

void									wd_transfer_loop(wd_transfer_t *, wd_input_t *);
uint32_t								wd_transfer_run(wd_transfer_t *, wd_input_t *);
wd_transfer_state_t						wd_transfer_state(wd_transfer_t *);


extern wi_array_t						*wd_transfers;

#endif /* WD_TRANFERS_H */
