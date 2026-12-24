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

#include "config.h"

#include <wired/wired.h>

#include "buffers.h"
#include "terminal.h"
#include "text.h"

#define WR_BUFFER_MAX_LINES				10000
#define WR_BUFFER_TRIM_LINES			1000


struct _wr_buffer {
	wi_runtime_base_t					base;
	
	wi_mutable_array_t					*lines;
	wi_mutable_array_t					*rows;		/* the lines, wrapped to the width of the terminal */
	wi_uinteger_t						row;		/* the row after the last one on the screen */
};


static void								wr_buffer_dealloc(wi_runtime_instance_t *);

static void								wr_buffer_wrap_line(wr_buffer_t *, wi_string_t *);
static wi_uinteger_t					wr_buffer_height(void);
static void								wr_buffer_show_row(wr_buffer_t *, wi_uinteger_t);


static wi_runtime_id_t					wr_buffer_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				wr_buffer_runtime_class = {
	"wr_buffer_t",
	wr_buffer_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wr_buffers_init(void) {
	wr_buffer_runtime_id = wi_runtime_register_class(&wr_buffer_runtime_class);
}



#pragma mark -

wr_buffer_t * wr_buffer_alloc(void) {
	return wi_runtime_create_instance(wr_buffer_runtime_id, sizeof(wr_buffer_t));
}



wr_buffer_t * wr_buffer_init(wr_buffer_t *buffer) {
	buffer->lines	= wi_array_init(wi_mutable_array_alloc());
	buffer->rows	= wi_array_init(wi_mutable_array_alloc());
	
	return buffer;
}



static void wr_buffer_dealloc(wi_runtime_instance_t *instance) {
	wr_buffer_t		*buffer = instance;
	
	wi_release(buffer->lines);
	wi_release(buffer->rows);
}



#pragma mark -

wi_uinteger_t wr_buffer_rows(wr_buffer_t *buffer) {
	return wi_array_count(buffer->rows);
}



wi_uinteger_t wr_buffer_current_row(wr_buffer_t *buffer) {
	return buffer->row;
}



wi_string_t * wr_buffer_string(wr_buffer_t *buffer) {
	return wi_array_components_joined_by_string(buffer->lines, WI_STR("\n"));
}



#pragma mark -

/* returns true if the line was within the visible part of the buffer */
wi_boolean_t wr_buffer_add_line(wr_buffer_t *buffer, wi_string_t *line, wi_boolean_t active) {
	wi_uinteger_t	i, count;
	wi_boolean_t	visible;
	
	count	= wi_array_count(buffer->rows);
	visible	= (active && buffer->row == count);
	
	wi_mutable_array_add_data(buffer->lines, line);
	wr_buffer_wrap_line(buffer, line);
	
	if(visible) {
		wi_terminal_move(wr_terminal, wi_make_point(0, wi_terminal_scroll(wr_terminal).length));
		
		for(i = count; i < wi_array_count(buffer->rows); i++)
			wi_terminal_printf(wr_terminal, WI_STR("\n%@"), WI_ARRAY(buffer->rows, i));
	}
	
	if(visible || (!active && buffer->row == count))
		buffer->row = wi_array_count(buffer->rows);
	
	if(wi_array_count(buffer->lines) > WR_BUFFER_MAX_LINES) {
		wi_mutable_array_remove_data_in_range(buffer->lines, wi_make_range(0, WR_BUFFER_TRIM_LINES));
		wr_buffer_rewrap(buffer);
	}
	
	return visible;
}



void wr_buffer_clear(wr_buffer_t *buffer) {
	wi_mutable_array_remove_all_data(buffer->lines);
	wi_mutable_array_remove_all_data(buffer->rows);
	
	buffer->row = 0;
}



void wr_buffer_rewrap(wr_buffer_t *buffer) {
	wi_uinteger_t	i, count, rows, from_end;
	
	from_end = wi_array_count(buffer->rows) - buffer->row;
	
	wi_mutable_array_remove_all_data(buffer->rows);
	
	count = wi_array_count(buffer->lines);
	
	for(i = 0; i < count; i++)
		wr_buffer_wrap_line(buffer, WI_ARRAY(buffer->lines, i));
	
	rows = wi_array_count(buffer->rows);
	buffer->row = rows > from_end ? rows - from_end : 0;
}



static void wr_buffer_wrap_line(wr_buffer_t *buffer, wi_string_t *line) {
	wi_uinteger_t	start, end, length, width;
	
	width	= wi_terminal_size(wr_terminal).width;
	length	= wi_string_length(line);
	start	= 0;
	
	while((end = wr_text_index_for_width(line, start, width)) < length) {
		wi_mutable_array_add_data(buffer->rows, wi_string_substring_with_range(line, wi_make_range(start, end - start)));
		start = end;
	}
	
	wi_mutable_array_add_data(buffer->rows, start == 0 ? line : wi_string_substring_from_index(line, start));
}



#pragma mark -

void wr_buffer_redraw(wr_buffer_t *buffer) {
	wr_buffer_show_row(buffer, buffer->row);
}



void wr_buffer_pageup(wr_buffer_t *buffer) {
	wi_uinteger_t	height;
	
	height = wr_buffer_height();
	
	wr_buffer_show_row(buffer, buffer->row > height ? buffer->row - height : 0);
}



void wr_buffer_pagedown(wr_buffer_t *buffer) {
	wr_buffer_show_row(buffer, buffer->row + wr_buffer_height());
}



void wr_buffer_home(wr_buffer_t *buffer) {
	wr_buffer_show_row(buffer, 0);
}



void wr_buffer_end(wr_buffer_t *buffer) {
	wr_buffer_show_row(buffer, wi_array_count(buffer->rows));
}



static wi_uinteger_t wr_buffer_height(void) {
	wi_range_t		scroll;
	
	scroll = wi_terminal_scroll(wr_terminal);
	
	return scroll.length - scroll.location + 1;
}



/* shows the rows up to the given one, or a full screen if there are not enough before it */
static void wr_buffer_show_row(wr_buffer_t *buffer, wi_uinteger_t row) {
	wi_uinteger_t	i, height, bottom;
	
	height		= wr_buffer_height();
	bottom		= wi_terminal_scroll(wr_terminal).length;
	buffer->row	= WI_MIN(WI_MAX(row, height), wi_array_count(buffer->rows));
	
	for(i = 0; i < height && i < buffer->row; i++) {
		wi_terminal_move(wr_terminal, wi_make_point(0, bottom - i));
		wi_terminal_printf(wr_terminal, WI_STR("%@"), WI_ARRAY(buffer->rows, buffer->row - i - 1));
	}
}
