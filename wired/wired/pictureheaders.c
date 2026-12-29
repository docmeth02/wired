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

#include "config.h"

#include <stdlib.h>
#include <string.h>
#include <strings.h>

#include "pictureheaders.h"

/* Finds out what a file from a stranger is, and how large its picture claims to be. Nothing is decoded. Everything that
   is read has a limit, and what is unusual is refused, because it is more likely an attack than a picture. */

#define WD_PICTURE_JPEG_MAX_SEGMENTS	1024
#define WD_PICTURE_HEIC_MAX_BOXES		64
#define WD_PICTURE_HEIC_MAX_BRANDS		32
#define WD_PICTURE_HEIC_MAX_META		(512 * 1024)
#define WD_PICTURE_HEIC_MAX_PROPERTIES	4096

#define WD_PICTURE_BOX(a, b, c, d)		(((uint32_t) (a) << 24) | ((uint32_t) (b) << 16) | ((uint32_t) (c) << 8) | (uint32_t) (d))


struct _wd_picture_file {
	wd_picture_read_func_t				*read;
	void								*context;
	uint64_t							size;
};
typedef struct _wd_picture_file			wd_picture_file_t;

/* A part of a buffer that is read from front to back. Reading over its end gives 0 and sets a flag. */
struct _wd_picture_reader {
	const uint8_t						*bytes;
	size_t								length;
	bool								failed;
};
typedef struct _wd_picture_reader		wd_picture_reader_t;

struct _wd_picture_format {
	wd_picture_type_t					type;
	const char							*name;
	const char							*extensions[4];
	bool								(*read_size)(const wd_picture_file_t *, wd_picture_header_t *);
};
typedef struct _wd_picture_format		wd_picture_format_t;


static bool								wd_picture_read_png(const wd_picture_file_t *, wd_picture_header_t *);
static bool								wd_picture_read_jpeg(const wd_picture_file_t *, wd_picture_header_t *);
static bool								wd_picture_read_gif(const wd_picture_file_t *, wd_picture_header_t *);
static bool								wd_picture_read_heic(const wd_picture_file_t *, wd_picture_header_t *);
static bool								wd_picture_read_webp(const wd_picture_file_t *, wd_picture_header_t *);

static bool								wd_picture_heic_has_brand(const wd_picture_file_t *, uint64_t, uint64_t);
static bool								wd_picture_heic_read_meta(wd_picture_reader_t, wd_picture_header_t *);
static bool								wd_picture_heic_find_properties(wd_picture_reader_t, uint32_t, uint8_t *);

static bool								wd_picture_read_bytes(const wd_picture_file_t *, uint64_t, void *, size_t);
static bool								wd_picture_size_is_allowed(uint32_t, uint32_t);
static uint32_t							wd_picture_crc(const uint8_t *, size_t);
static uint32_t							wd_picture_big(const uint8_t *, size_t);
static uint32_t							wd_picture_little(const uint8_t *, size_t);

static uint32_t							wd_picture_reader_number(wd_picture_reader_t *, size_t);
static wd_picture_reader_t				wd_picture_reader_part(wd_picture_reader_t *, size_t);
static bool								wd_picture_reader_box(wd_picture_reader_t *, uint32_t *, wd_picture_reader_t *);
static bool								wd_picture_reader_find_box(wd_picture_reader_t, uint32_t, wd_picture_reader_t *);


static const wd_picture_format_t		wd_picture_formats[] = {
	{ WD_PICTURE_PNG,	"png",	{ "png" },					wd_picture_read_png },
	{ WD_PICTURE_JPEG,	"jpeg",	{ "jpg", "jpeg", "jpe" },	wd_picture_read_jpeg },
	{ WD_PICTURE_GIF,	"gif",	{ "gif" },					wd_picture_read_gif },
	{ WD_PICTURE_HEIC,	"heic",	{ "heic", "heif" },			wd_picture_read_heic },
	{ WD_PICTURE_WEBP,	"webp",	{ "webp" },					wd_picture_read_webp }
};

#define WD_PICTURE_FORMATS_COUNT		(sizeof(wd_picture_formats) / sizeof(*wd_picture_formats))



bool wd_picture_header_read(wd_picture_read_func_t *read, void *context, uint64_t size, wd_picture_header_t *header) {
	wd_picture_file_t	file = { read, context, size };
	size_t				i;
	
	for(i = 0; i < WD_PICTURE_FORMATS_COUNT; i++) {
		*header = (wd_picture_header_t) { .type = wd_picture_formats[i].type };
		
		if(wd_picture_formats[i].read_size(&file, header) && wd_picture_size_is_allowed(header->width, header->height))
			return true;
	}
	
	*header = (wd_picture_header_t) { .type = WD_PICTURE_UNKNOWN };
	
	return false;
}



const char * wd_picture_type_name(wd_picture_type_t type) {
	size_t		i;
	
	for(i = 0; i < WD_PICTURE_FORMATS_COUNT; i++) {
		if(wd_picture_formats[i].type == type)
			return wd_picture_formats[i].name;
	}
	
	return NULL;
}



wd_picture_type_t wd_picture_type_with_name(const char *name) {
	size_t		i;
	
	for(i = 0; i < WD_PICTURE_FORMATS_COUNT; i++) {
		if(strcmp(wd_picture_formats[i].name, name) == 0)
			return wd_picture_formats[i].type;
	}
	
	return WD_PICTURE_UNKNOWN;
}



const char * wd_picture_type_extension(wd_picture_type_t type) {
	size_t		i;
	
	for(i = 0; i < WD_PICTURE_FORMATS_COUNT; i++) {
		if(wd_picture_formats[i].type == type)
			return wd_picture_formats[i].extensions[0];
	}
	
	return NULL;
}



bool wd_picture_type_has_extension(wd_picture_type_t type, const char *extension) {
	const char * const	*extensions;
	size_t				i;
	
	for(i = 0; i < WD_PICTURE_FORMATS_COUNT; i++) {
		if(wd_picture_formats[i].type != type)
			continue;
		
		for(extensions = wd_picture_formats[i].extensions; *extensions; extensions++) {
			if(strcasecmp(*extensions, extension) == 0)
				return true;
		}
	}
	
	return false;
}



#pragma mark -

static bool wd_picture_read_png(const wd_picture_file_t *file, wd_picture_header_t *header) {
	static const uint8_t	start[] = { 0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n', 0, 0, 0, 13, 'I', 'H', 'D', 'R' };
	static const uint8_t	depths[] = { 1 | 2 | 4 | 8 | 16, 0, 8 | 16, 1 | 2 | 4 | 8, 8 | 16, 0, 8 | 16 };
	uint8_t					bytes[33];
	uint8_t					depth, color;
	
	if(!wd_picture_read_bytes(file, 0, bytes, sizeof(bytes)) || memcmp(bytes, start, sizeof(start)) != 0)
		return false;
	
	if(wd_picture_crc(bytes + 12, 17) != wd_picture_big(bytes + 29, 4))
		return false;
	
	depth = bytes[24];
	color = bytes[25];
	
	if(color >= sizeof(depths) || depth == 0 || (depth & (depth - 1)) != 0 || !(depths[color] & depth))
		return false;
	
	if(bytes[26] != 0 || bytes[27] != 0 || bytes[28] > 1)
		return false;
	
	header->width	= wd_picture_big(bytes + 16, 4);
	header->height	= wd_picture_big(bytes + 20, 4);
	
	return true;
}



static bool wd_picture_read_jpeg(const wd_picture_file_t *file, wd_picture_header_t *header) {
	uint8_t			bytes[10];
	uint64_t		offset = 2;
	uint32_t		length;
	unsigned int	i;
	
	if(!wd_picture_read_bytes(file, 0, bytes, 3) || bytes[0] != 0xFF || bytes[1] != 0xD8 || bytes[2] != 0xFF)
		return false;
	
	for(i = 0; i < WD_PICTURE_JPEG_MAX_SEGMENTS; i++) {
		if(!wd_picture_read_bytes(file, offset, bytes, 4) || bytes[0] != 0xFF)
			return false;
		
		/* any number of these can be before a marker */
		if(bytes[1] == 0xFF) {
			offset++;
			
			continue;
		}
		
		length = wd_picture_big(bytes + 2, 2);
		
		if(length < 2)
			return false;
		
		switch(bytes[1]) {
			case 0xC0:
			case 0xC1:
			case 0xC2:
				if(!wd_picture_read_bytes(file, offset, bytes, sizeof(bytes)))
					return false;
				
				if(bytes[4] != 8 || (bytes[9] != 1 && bytes[9] != 3 && bytes[9] != 4) || length != 8 + 3 * (uint32_t) bytes[9])
					return false;
				
				header->height	= wd_picture_big(bytes + 5, 2);
				header->width	= wd_picture_big(bytes + 7, 2);
				
				return true;
			
			/* tables, comments and data of applications */
			case 0xC4:
			case 0xDB:
			case 0xDD:
			case 0xFE:
				break;
			
			default:
				if(bytes[1] < 0xE0 || bytes[1] > 0xEF)
					return false;
				break;
		}
		
		offset += 2 + length;
	}
	
	return false;
}



static bool wd_picture_read_gif(const wd_picture_file_t *file, wd_picture_header_t *header) {
	uint8_t			bytes[13];
	uint8_t			block;
	uint64_t		offset = sizeof(bytes);
	
	if(!wd_picture_read_bytes(file, 0, bytes, sizeof(bytes)))
		return false;
	
	if(memcmp(bytes, "GIF87a", 6) != 0 && memcmp(bytes, "GIF89a", 6) != 0)
		return false;
	
	/* the colors */
	if(bytes[10] & 0x80)
		offset += 3 * ((uint64_t) 2 << (bytes[10] & 7));
	
	if(!wd_picture_read_bytes(file, offset, &block, 1) || (block != 0x21 && block != 0x2C))
		return false;
	
	header->width	= wd_picture_little(bytes + 6, 2);
	header->height	= wd_picture_little(bytes + 8, 2);
	
	return true;
}



static bool wd_picture_read_webp(const wd_picture_file_t *file, wd_picture_header_t *header) {
	uint8_t			bytes[30];
	uint32_t		length;
	
	if(!wd_picture_read_bytes(file, 0, bytes, sizeof(bytes)))
		return false;
	
	if(memcmp(bytes, "RIFF", 4) != 0 || memcmp(bytes + 8, "WEBP", 4) != 0)
		return false;
	
	length = wd_picture_little(bytes + 16, 4);
	
	if((uint64_t) wd_picture_little(bytes + 4, 4) + 8 > file->size || (uint64_t) length + 20 > file->size || length < 10)
		return false;
	
	if(memcmp(bytes + 12, "VP8 ", 4) == 0) {
		if((bytes[20] & 1) != 0 || bytes[23] != 0x9D || bytes[24] != 0x01 || bytes[25] != 0x2A)
			return false;
		
		header->width	= wd_picture_little(bytes + 26, 2) & 0x3FFF;
		header->height	= wd_picture_little(bytes + 28, 2) & 0x3FFF;
	}
	else if(memcmp(bytes + 12, "VP8L", 4) == 0) {
		/* the version is in the three bits at the end */
		if(bytes[20] != 0x2F || (bytes[24] >> 5) != 0)
			return false;
		
		header->width	= (wd_picture_little(bytes + 21, 4) & 0x3FFF) + 1;
		header->height	= ((wd_picture_little(bytes + 21, 4) >> 14) & 0x3FFF) + 1;
	}
	else if(memcmp(bytes + 12, "VP8X", 4) == 0) {
		header->width	= wd_picture_little(bytes + 24, 3) + 1;
		header->height	= wd_picture_little(bytes + 27, 3) + 1;
	}
	else {
		return false;
	}
	
	return true;
}



#pragma mark -

/* A sequence of boxes, as in a video. The first one says what the file is, and "meta" what is in it. */
static bool wd_picture_read_heic(const wd_picture_file_t *file, wd_picture_header_t *header) {
	uint8_t			bytes[16];
	uint8_t			*meta;
	uint64_t		offset = 0, size;
	uint32_t		type, start;
	unsigned int	i;
	bool			result;
	
	for(i = 0; i < WD_PICTURE_HEIC_MAX_BOXES; i++) {
		if(!wd_picture_read_bytes(file, offset, bytes, 8))
			return false;
		
		size	= wd_picture_big(bytes, 4);
		type	= wd_picture_big(bytes + 4, 4);
		start	= 8;
		
		if(size == 1) {
			if(!wd_picture_read_bytes(file, offset, bytes, 16))
				return false;
			
			size	= ((uint64_t) wd_picture_big(bytes + 8, 4) << 32) | wd_picture_big(bytes + 12, 4);
			start	= 16;
		}
		
		if(size < start || size > file->size - offset)
			return false;
		
		if(i == 0) {
			if(type != WD_PICTURE_BOX('f', 't', 'y', 'p') || !wd_picture_heic_has_brand(file, offset + start, size - start))
				return false;
		}
		else if(type == WD_PICTURE_BOX('m', 'e', 't', 'a')) {
			size -= start;
			
			if(size == 0 || size > WD_PICTURE_HEIC_MAX_META || !(meta = malloc(size)))
				return false;
			
			result = (wd_picture_read_bytes(file, offset + start, meta, size) &&
					  wd_picture_heic_read_meta((wd_picture_reader_t) { meta, size, false }, header));
			
			free(meta);
			
			return result;
		}
		
		offset += size;
	}
	
	return false;
}



/* Other formats, such as AVIF, have the same structure */
static bool wd_picture_heic_has_brand(const wd_picture_file_t *file, uint64_t offset, uint64_t length) {
	uint8_t			bytes[4 * WD_PICTURE_HEIC_MAX_BRANDS];
	uint32_t		brand;
	size_t			i;
	
	if(length < 8 || length > sizeof(bytes) || length % 4 != 0 || !wd_picture_read_bytes(file, offset, bytes, length))
		return false;
	
	for(i = 0; i < length; i += 4) {
		brand = wd_picture_big(bytes + i, 4);
		
		/* the second one is a version */
		if(i != 4 && (brand == WD_PICTURE_BOX('h', 'e', 'i', 'c') || brand == WD_PICTURE_BOX('h', 'e', 'i', 'x') ||
					  brand == WD_PICTURE_BOX('h', 'e', 'i', 'm') || brand == WD_PICTURE_BOX('h', 'e', 'i', 's')))
			return true;
	}
	
	return false;
}



/* The file can contain several pictures, such as parts and previews. "pitm" says which one is shown, "ipma" which
   properties each has, and "ispe" is the property with the size. None of them may be too large. */
static bool wd_picture_heic_read_meta(wd_picture_reader_t meta, wd_picture_header_t *header) {
	wd_picture_reader_t		primary, properties, container, associations, box;
	uint8_t					item_properties[WD_PICTURE_HEIC_MAX_PROPERTIES / 8 + 1] = { 0 };
	uint32_t				item, type, version, width, height, i;
	bool					found = false;
	
	wd_picture_reader_number(&meta, 4);
	
	if(meta.failed || !wd_picture_reader_find_box(meta, WD_PICTURE_BOX('p', 'i', 't', 'm'), &primary) ||
	   !wd_picture_reader_find_box(meta, WD_PICTURE_BOX('i', 'p', 'r', 'p'), &properties) ||
	   !wd_picture_reader_find_box(properties, WD_PICTURE_BOX('i', 'p', 'c', 'o'), &container) ||
	   !wd_picture_reader_find_box(properties, WD_PICTURE_BOX('i', 'p', 'm', 'a'), &associations))
		return false;
	
	version	= wd_picture_reader_number(&primary, 1);
	wd_picture_reader_number(&primary, 3);
	item	= wd_picture_reader_number(&primary, (version == 0) ? 2 : 4);
	
	if(primary.failed || !wd_picture_heic_find_properties(associations, item, item_properties))
		return false;
	
	/* the properties are numbered from 1 */
	for(i = 1; wd_picture_reader_box(&container, &type, &box); i++) {
		if(i > WD_PICTURE_HEIC_MAX_PROPERTIES)
			return false;
		
		if(type != WD_PICTURE_BOX('i', 's', 'p', 'e'))
			continue;
		
		wd_picture_reader_number(&box, 4);
		width	= wd_picture_reader_number(&box, 4);
		height	= wd_picture_reader_number(&box, 4);
		
		if(box.failed || !wd_picture_size_is_allowed(width, height))
			return false;
		
		if(!found && (item_properties[i / 8] & (1 << (i % 8)))) {
			header->width	= width;
			header->height	= height;
			found			= true;
		}
	}
	
	return (found && !container.failed);
}



/* Sets a bit for the number of each property that the item has, so that the associations are read only once */
static bool wd_picture_heic_find_properties(wd_picture_reader_t reader, uint32_t item, uint8_t *properties) {
	uint32_t		version, flags, count, associations, number, property, i;
	
	version	= wd_picture_reader_number(&reader, 1);
	flags	= wd_picture_reader_number(&reader, 3);
	count	= wd_picture_reader_number(&reader, 4);
	
	for(; count > 0 && !reader.failed; count--) {
		number			= wd_picture_reader_number(&reader, (version == 0) ? 2 : 4);
		associations	= wd_picture_reader_number(&reader, 1);
		
		for(i = 0; i < associations && !reader.failed; i++) {
			/* the first bit says whether the property is essential */
			property = (flags & 1) ? wd_picture_reader_number(&reader, 2) & 0x7FFF : wd_picture_reader_number(&reader, 1) & 0x7F;
			
			if(number == item && property <= WD_PICTURE_HEIC_MAX_PROPERTIES)
				properties[property / 8] |= 1 << (property % 8);
		}
	}
	
	return !reader.failed;
}



#pragma mark -

static bool wd_picture_read_bytes(const wd_picture_file_t *file, uint64_t offset, void *bytes, size_t length) {
	if(offset > file->size || length > file->size - offset)
		return false;
	
	return file->read(file->context, offset, bytes, length);
}



static bool wd_picture_size_is_allowed(uint32_t width, uint32_t height) {
	return (width > 0 && height > 0 && width <= WD_PICTURE_MAX_SIDE && height <= WD_PICTURE_MAX_SIDE &&
			(uint64_t) width * height <= WD_PICTURE_MAX_PIXELS);
}



static uint32_t wd_picture_crc(const uint8_t *bytes, size_t length) {
	uint32_t		crc = 0xFFFFFFFF;
	unsigned int	bit;
	
	while(length-- > 0) {
		crc ^= *bytes++;
		
		for(bit = 0; bit < 8; bit++)
			crc = (crc >> 1) ^ ((crc & 1) ? 0xEDB88320 : 0);
	}
	
	return ~crc;
}



static uint32_t wd_picture_big(const uint8_t *bytes, size_t length) {
	uint32_t	value = 0;
	
	while(length-- > 0)
		value = (value << 8) | *bytes++;
	
	return value;
}



static uint32_t wd_picture_little(const uint8_t *bytes, size_t length) {
	uint32_t	value = 0;
	
	while(length-- > 0)
		value = (value << 8) | bytes[length];
	
	return value;
}



#pragma mark -

/* At most 4 bytes */
static uint32_t wd_picture_reader_number(wd_picture_reader_t *reader, size_t length) {
	wd_picture_reader_t		part;
	
	part = wd_picture_reader_part(reader, length);
	
	return wd_picture_big(part.bytes, part.length);
}



static wd_picture_reader_t wd_picture_reader_part(wd_picture_reader_t *reader, size_t length) {
	wd_picture_reader_t		part = { reader->bytes, length, false };
	
	if(length > reader->length) {
		reader->failed	= true;
		part.failed		= true;
		part.length		= 0;
		length			= reader->length;
	}
	
	reader->bytes	+= length;
	reader->length	-= length;
	
	return part;
}



/* Returns false at the end, and if the next box is longer than what is left. Only the latter is a failure. */
static bool wd_picture_reader_box(wd_picture_reader_t *reader, uint32_t *type, wd_picture_reader_t *box) {
	uint32_t	size;
	
	if(reader->length == 0)
		return false;
	
	size	= wd_picture_reader_number(reader, 4);
	*type	= wd_picture_reader_number(reader, 4);
	
	if(size < 8)
		reader->failed = true;
	
	if(!reader->failed)
		*box = wd_picture_reader_part(reader, size - 8);
	
	return !reader->failed;
}



static bool wd_picture_reader_find_box(wd_picture_reader_t reader, uint32_t wanted_type, wd_picture_reader_t *box) {
	uint32_t	type;
	
	while(wd_picture_reader_box(&reader, &type, box)) {
		if(type == wanted_type)
			return true;
	}
	
	return false;
}
