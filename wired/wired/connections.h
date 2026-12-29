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

#ifndef WD_CONNECTIONS_H
#define WD_CONNECTIONS_H 1

#include <wired/wired.h>

/* the most bytes of a message, including its end */
#define WD_INPUT_MAX_SIZE				262144


typedef struct _wd_input				wd_input_t;


void									wd_connections_init(void);
void									wd_connections_set_limits(wi_uinteger_t, wi_uinteger_t, wi_uinteger_t);

void									wd_connections_accept(wi_array_t *, wi_thread_func_t *, _Atomic wi_boolean_t *);
wi_boolean_t							wd_connections_add_ip(wi_string_t *);
void									wd_connections_establish_ip(wi_string_t *);
void									wd_connections_remove_ip(wi_string_t *);

wi_string_t *							wd_connections_client_for_ip(wi_string_t *);
wi_boolean_t							wd_connections_ip_is_loopback(wi_string_t *);

wd_input_t *							wd_input_with_socket(wi_socket_t *);
wi_boolean_t							wd_input_read_message(wd_input_t *, wi_time_interval_t, wi_string_t **);
wi_string_t *							wd_input_error(wd_input_t *);
wi_time_interval_t						wd_input_message_time(wd_input_t *);
wi_boolean_t							wd_input_has_data(wd_input_t *);
wi_integer_t							wd_input_read_buffer(wd_input_t *, wi_time_interval_t, void *, size_t);

#endif /* WD_CONNECTIONS_H */
