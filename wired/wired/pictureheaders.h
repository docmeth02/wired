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

#ifndef WD_PICTUREHEADERS_H
#define WD_PICTUREHEADERS_H 1

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* The most that a picture can claim. A small file with a huge picture takes all memory of those who show it. */
#define WD_PICTURE_MAX_SIDE			16384
#define WD_PICTURE_MAX_PIXELS		100000000


enum _wd_picture_type {
	WD_PICTURE_UNKNOWN				= 0,
	WD_PICTURE_PNG,
	WD_PICTURE_JPEG,
	WD_PICTURE_GIF,
	WD_PICTURE_HEIC,
	WD_PICTURE_WEBP
};
typedef enum _wd_picture_type		wd_picture_type_t;

/* The size is that of the stored picture, before it is turned as its metadata says */
struct _wd_picture_header {
	wd_picture_type_t				type;
	uint32_t						width;
	uint32_t						height;
};
typedef struct _wd_picture_header	wd_picture_header_t;

/* Reads exactly so many bytes at an offset, which are always inside of the file */
typedef bool						wd_picture_read_func_t(void *, uint64_t, void *, size_t);


bool								wd_picture_header_read(wd_picture_read_func_t *, void *, uint64_t, wd_picture_header_t *);
const char *						wd_picture_type_name(wd_picture_type_t);
wd_picture_type_t					wd_picture_type_with_name(const char *);
const char *						wd_picture_type_extension(wd_picture_type_t);
bool								wd_picture_type_has_extension(wd_picture_type_t, const char *);

#endif /* WD_PICTUREHEADERS_H */
