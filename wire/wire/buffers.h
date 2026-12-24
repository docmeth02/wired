/* $Id$ */

/*
 *  Copyright (c) 2004-2007 Axel Andersson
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

#ifndef WR_BUFFERS_H
#define WR_BUFFERS_H 1

typedef struct _wr_buffer				wr_buffer_t;


void									wr_buffers_init(void);

wr_buffer_t *							wr_buffer_alloc(void);
wr_buffer_t *							wr_buffer_init(wr_buffer_t *);

wi_uinteger_t							wr_buffer_rows(wr_buffer_t *);
wi_uinteger_t							wr_buffer_current_row(wr_buffer_t *);
wi_string_t *							wr_buffer_string(wr_buffer_t *);

wi_boolean_t							wr_buffer_add_line(wr_buffer_t *, wi_string_t *, wi_boolean_t);
void									wr_buffer_clear(wr_buffer_t *);
void									wr_buffer_rewrap(wr_buffer_t *);

void									wr_buffer_redraw(wr_buffer_t *);
void									wr_buffer_pageup(wr_buffer_t *);
void									wr_buffer_pagedown(wr_buffer_t *);
void									wr_buffer_home(wr_buffer_t *);
void									wr_buffer_end(wr_buffer_t *);

#endif /* WR_BUFFERS_H */
