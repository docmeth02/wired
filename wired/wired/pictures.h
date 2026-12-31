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

#ifndef WD_PICTURES_H
#define WD_PICTURES_H 1

#include <wired/wired.h>

#include "chats.h"
#include "connections.h"
#include "messages.h"
#include "store.h"
#include "transfers.h"
#include "users.h"

/* bytes */
#define WD_PICTURES_NAME_LIMIT			200


void									wd_pictures_init(void);
void									wd_pictures_start(void);
void									wd_pictures_schedule(void);
void									wd_pictures_clean_up(void);
void									wd_pictures_files_have_changed(void);
void									wd_pictures_files_were_deleted(void);
wi_boolean_t							wd_pictures_are_available(void);

uint32_t								wd_pictures_attach(wi_string_t *, uint64_t, wi_uinteger_t *);
uint32_t								wd_pictures_request(uint64_t);
wd_transfer_t *							wd_pictures_claim_transfer(wi_string_t *, wi_socket_t *);
void									wd_pictures_transfer(wd_transfer_t *, wd_input_t *);
void									wd_pictures_remove_user(wd_user_t *);
void									wd_pictures_remove_chat(wd_cid_t);

uint32_t								wd_pictures_take(wi_string_t *, wi_array_t **);
void									wd_pictures_give_back(wi_array_t *);
void									wd_pictures_add_files(wi_array_t *);
void									wd_pictures_remove_files(wi_array_t *);
void									wd_pictures_were_stored(wi_array_t *);
void									wd_pictures_were_delivered(wi_array_t *, wi_array_t *, wd_cid_t);

wi_boolean_t							wd_pictures_can_remove_files_of_board(uint64_t);
wi_boolean_t							wd_pictures_remove_files_of_board(uint64_t);

wi_array_t *							wd_pictures_by_removing_deleted(wi_array_t *);
void									wd_pictures_add_to_message(wd_message_t *, wi_array_t *);
wi_string_t *							wd_pictures_fallback_text(wi_string_t *, wi_array_t *, wi_boolean_t);

#endif /* WD_PICTURES_H */
