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

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "pictureheaders.h"

#define WD_TEST(expression)			wd_test((expression), #expression, __LINE__)

#define WD_TEST_MAX_LENGTH			65536


struct _wd_test_file {
	const uint8_t					*bytes;
	uint64_t						length;
	
	/* how much was read of it */
	uint64_t						read;
	
	bool							exceeded;
	bool							fails;
};
typedef struct _wd_test_file		wd_test_file_t;

struct _wd_test_sample {
	const char						*name;
	wd_picture_type_t				type;
	uint32_t						width, height;
	uint8_t							bytes[WD_TEST_MAX_LENGTH];
	size_t							length;
};
typedef struct _wd_test_sample		wd_test_sample_t;


static void							wd_test(bool, const char *, int);
static void							wd_test_samples(void);
static void							wd_test_other_files(void);
static void							wd_test_sizes(void);
static void							wd_test_broken_headers(void);
static void							wd_test_many_properties(void);
static void							wd_test_random_changes(unsigned long);
static void							wd_test_types(void);

static bool							wd_test_load(const char *, wd_test_sample_t *);
static bool							wd_test_read(void *, uint64_t, void *, size_t);
static bool							wd_test_is_picture(const uint8_t *, size_t, wd_picture_header_t *);
static bool							wd_test_is_changed_picture(const char *, ptrdiff_t, const char *, size_t);
static size_t						wd_test_find(const wd_test_sample_t *, const char *);
static uint8_t *					wd_test_add_box(uint8_t *, const char *, size_t);
static uint8_t *					wd_test_add_number(uint8_t *, uint32_t, size_t);
static bool							wd_test_has_properties(uint32_t, uint32_t);
static uint32_t						wd_test_random(uint32_t);


static wd_test_sample_t				wd_test_all_samples[] = {
	{ "picture.png",	WD_PICTURE_PNG,		80,		48 },
	{ "picture.jpeg",	WD_PICTURE_JPEG,	80,		48 },
	{ "picture.gif",	WD_PICTURE_GIF,		80,		48 },
	{ "picture.heic",	WD_PICTURE_HEIC,	80,		48 },
	{ "tiles.heic",		WD_PICTURE_HEIC,	1200,	800 },
	{ "lossy.webp",		WD_PICTURE_WEBP,	80,		48 },
	{ "lossless.webp",	WD_PICTURE_WEBP,	80,		48 },
	{ "extended.webp",	WD_PICTURE_WEBP,	80,		48 }
};

#define WD_TEST_SAMPLES				(sizeof(wd_test_all_samples) / sizeof(*wd_test_all_samples))

static int							wd_tests_failed;
static uint64_t						wd_test_random_state = 1;


/* The arguments are the folder with the samples, and how many random changes are tried */
int main(int argc, const char **argv) {
	size_t		i;
	
	if(argc != 3) {
		fprintf(stderr, "usage: %s folder rounds\n", argv[0]);
		
		return EXIT_FAILURE;
	}
	
	for(i = 0; i < WD_TEST_SAMPLES; i++) {
		if(!wd_test_load(argv[1], &wd_test_all_samples[i])) {
			perror(wd_test_all_samples[i].name);
			
			return EXIT_FAILURE;
		}
	}
	
	wd_test_samples();
	wd_test_other_files();
	wd_test_sizes();
	wd_test_broken_headers();
	wd_test_many_properties();
	wd_test_random_changes(strtoul(argv[2], NULL, 10));
	wd_test_types();
	
	return (wd_tests_failed == 0) ? EXIT_SUCCESS : EXIT_FAILURE;
}



static void wd_test(bool passed, const char *expression, int line) {
	if(!passed) {
		printf("line %d: %s\n", line, expression);
		
		wd_tests_failed++;
	}
}



static void wd_test_samples(void) {
	wd_test_sample_t		*sample;
	wd_picture_header_t		header;
	size_t					i, length;
	
	for(i = 0; i < WD_TEST_SAMPLES; i++) {
		sample = &wd_test_all_samples[i];
		
		WD_TEST(wd_test_is_picture(sample->bytes, sample->length, &header));
		WD_TEST(header.type == sample->type && header.width == sample->width && header.height == sample->height);
		
		/* a part of a header is none, and nothing is read behind the end */
		for(length = 0; length < sample->length; length++) {
			if(wd_test_is_picture(sample->bytes, length, &header))
				WD_TEST(header.type == sample->type && header.width == sample->width && header.height == sample->height);
			else
				WD_TEST(header.type == WD_PICTURE_UNKNOWN && header.width == 0 && header.height == 0);
		}
		
		WD_TEST(!wd_test_is_picture(sample->bytes, 12, &header));
	}
}



static void wd_test_other_files(void) {
	static const char * const	files[] = {
		"", "G", "GIF89", "BM", "\xFF\xD8", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"8\" height=\"8\"/>",
		"<html><script>alert(1)</script></html>", "%PDF-1.7\n%\xE2\xE3\xCF\xD3\n1 0 obj\n<</Type/Catalog>>", "#!/bin/sh\necho picture.png\n",
		"II*", "MM", "RIFFxxxxAVI LIST", "RIFFxxxxWAVEfmt ", "\xCF\xFA\xED\xFE", "8BPS"
	};
	wd_picture_header_t		header;
	uint8_t					bytes[4096];
	size_t					i;
	
	for(i = 0; i < sizeof(files) / sizeof(*files); i++)
		WD_TEST(!wd_test_is_picture((const uint8_t *) files[i], strlen(files[i]), &header));
	
	memset(bytes, 0, sizeof(bytes));
	WD_TEST(!wd_test_is_picture(bytes, sizeof(bytes), &header));
	
	memset(bytes, 0xFF, sizeof(bytes));
	WD_TEST(!wd_test_is_picture(bytes, sizeof(bytes), &header));
	
	/* the start of a JPEG file, and then nothing but bytes that can be before a marker */
	bytes[1] = 0xD8;
	WD_TEST(!wd_test_is_picture(bytes, sizeof(bytes), &header));
	
	/* the same container, but another format, which is in its first box twice */
	memcpy(bytes, wd_test_all_samples[3].bytes, wd_test_all_samples[3].length);
	memcpy(bytes + 8, "avif", 4);
	WD_TEST(wd_test_is_picture(bytes, wd_test_all_samples[3].length, &header));
	memcpy(bytes + 32, "avif", 4);
	WD_TEST(!wd_test_is_picture(bytes, wd_test_all_samples[3].length, &header));
}



/* What is too large for those who show it. The offsets are those of a number in each kind of file. */
static void wd_test_sizes(void) {
	WD_TEST(wd_test_is_changed_picture("VP8X", 12, "\xFF\x3F\x00\x10\x00\x00", 6));
	WD_TEST(!wd_test_is_changed_picture("VP8X", 12, "\x00\x40\x00\x10\x00\x00", 6));
	WD_TEST(!wd_test_is_changed_picture("VP8X", 12, "\xFF\x3F\x00\xFF\x3F\x00", 6));
	WD_TEST(!wd_test_is_changed_picture("VP8X", 12, "\xFF\xFF\xFF\xFF\xFF\xFF", 6));
	
	WD_TEST(wd_test_is_changed_picture("GIF8", 6, "\x00\x40\x01\x00", 4));
	WD_TEST(!wd_test_is_changed_picture("GIF8", 6, "\x01\x40\x01\x00", 4));
	WD_TEST(!wd_test_is_changed_picture("GIF8", 6, "\x00\x00\x01\x00", 4));
	WD_TEST(!wd_test_is_changed_picture("GIF8", 6, "\x01\x00\x00\x00", 4));
	WD_TEST(!wd_test_is_changed_picture("GIF8", 6, "\x00\x40\x00\x40", 4));
	
	/* 12800 x 7812 is just below the limit */
	WD_TEST(wd_test_is_changed_picture("ispe", 8, "\x00\x00\x32\x00\x00\x00\x1E\x84", 8));
	WD_TEST(!wd_test_is_changed_picture("ispe", 8, "\x00\x00\x32\x00\x00\x00\x1E\x85", 8));
	WD_TEST(!wd_test_is_changed_picture("ispe", 8, "\x00\x00\x00\x00\x00\x00\x00\x01", 8));
	WD_TEST(!wd_test_is_changed_picture("ispe", 8, "\x80\x00\x00\x00\x00\x00\x00\x02", 8));
	
	WD_TEST(!wd_test_is_changed_picture("\xFF\xC0", 5, "\x00\x00\x00\x10", 4));
	WD_TEST(!wd_test_is_changed_picture("\xFF\xC0", 5, "\xFF\xFF\xFF\xFF", 4));
	WD_TEST(wd_test_is_changed_picture("\xFF\xC0", 5, "\x00\x01\x40\x00", 4));
}



static void wd_test_broken_headers(void) {
	/* a wrong checksum, also one that belongs to an allowed size */
	WD_TEST(!wd_test_is_changed_picture("IHDR", 4, "\x00\x00\x00\x51", 4));
	WD_TEST(!wd_test_is_changed_picture("IHDR", 17, "\x00\x00\x00\x00", 4));
	
	/* a segment that is shorter than its length, a start of the data before the size, and another kind of coding */
	WD_TEST(!wd_test_is_changed_picture("\xFF\xE0", 2, "\x00\x01", 2));
	WD_TEST(!wd_test_is_changed_picture("\xFF\xE0", 1, "\xDA", 1));
	WD_TEST(!wd_test_is_changed_picture("\xFF\xE0", 1, "\xD9", 1));
	WD_TEST(!wd_test_is_changed_picture("\xFF\xC0", 1, "\xC3", 1));
	WD_TEST(!wd_test_is_changed_picture("\xFF\xC0", 4, "\x0C", 1));
	WD_TEST(!wd_test_is_changed_picture("\xFF\xC0", 9, "\x02", 1));
	
	/* boxes that are too short, longer than the file, or longer than what they are in */
	WD_TEST(!wd_test_is_changed_picture("ftyp", -4, "\x00\x00\x00\x07", 4));
	WD_TEST(!wd_test_is_changed_picture("meta", -4, "\x7F\xFF\xFF\xFF", 4));
	WD_TEST(!wd_test_is_changed_picture("meta", -4, "\x00\x00\x00\x00", 4));
	WD_TEST(!wd_test_is_changed_picture("meta", -4, "\x00\x00\x00\x01", 4));
	WD_TEST(!wd_test_is_changed_picture("iprp", -4, "\xFF\xFF\xFF\xFF", 4));
	WD_TEST(!wd_test_is_changed_picture("ipco", -4, "\x00\x00\x00\x00", 4));
	
	/* no size for the picture that is shown, and more pictures than the box can have */
	WD_TEST(!wd_test_is_changed_picture("pitm", 8, "\x00\x63", 2));
	WD_TEST(!wd_test_is_changed_picture("ipma", 8, "\xFF\xFF\xFF\xFF\x00\x07", 6));
	
	WD_TEST(!wd_test_is_changed_picture("GIF8", 4, "8a", 2));
	WD_TEST(!wd_test_is_changed_picture("VP8L", 8, "\x2E", 1));
	WD_TEST(!wd_test_is_changed_picture("VP8L", 12, "\xE0", 1));
	WD_TEST(!wd_test_is_changed_picture("VP8L", 4, "\xFF\xFF\xFF\x7F", 4));
	WD_TEST(!wd_test_is_changed_picture("VP8 ", 11, "\x00", 1));
	WD_TEST(!wd_test_is_changed_picture("VP8 ", 8, "\x01", 1));
	WD_TEST(!wd_test_is_changed_picture("RIFF", 4, "\xFF\xFF\xFF\xFF", 4));
}



/* As many as there can be in a file must not keep the server busy, neither accepted nor refused */
static void wd_test_many_properties(void) {
	clock_t		start = clock();
	
	WD_TEST(wd_test_has_properties(1, 1));
	WD_TEST(wd_test_has_properties(4096, 4096));
	WD_TEST(wd_test_has_properties(4096, 1));
	WD_TEST(!wd_test_has_properties(4096, 4097));
	WD_TEST(!wd_test_has_properties(4097, 1));
	WD_TEST(!wd_test_has_properties(12800, 12800));
	
	WD_TEST((double) (clock() - start) / CLOCKS_PER_SEC < 1.0);
}



/* A picture with so many sizes, of which it uses this one, after many others that belong to no picture */
static bool wd_test_has_properties(uint32_t count, uint32_t used) {
	static uint8_t			bytes[1024 * 1024];
	wd_picture_header_t		header;
	uint8_t					*p = bytes;
	uint32_t				i, others = (count > 4097) ? 50000 : 20000;
	size_t					sizes = count * 20, associations = 8 + (others + 1) * 5;
	
	p = wd_test_add_box(p, "ftyp", 12);
	memcpy(p, "heic\0\0\0\0heic", 12);
	p = wd_test_add_box(p + 12, "meta", 4 + 14 + 8 + 8 + sizes + 8 + associations);
	p = wd_test_add_number(p, 0, 4);
	p = wd_test_add_box(p, "pitm", 6);
	p = wd_test_add_number(wd_test_add_number(p, 0, 4), 1, 2);
	p = wd_test_add_box(p, "iprp", 8 + sizes + 8 + associations);
	p = wd_test_add_box(p, "ipco", sizes);
	
	for(i = 0; i < count; i++) {
		p = wd_test_add_box(p, "ispe", 12);
		p = wd_test_add_number(wd_test_add_number(wd_test_add_number(p, 0, 4), 80, 4), 48, 4);
	}
	
	p = wd_test_add_box(p, "ipma", associations);
	p = wd_test_add_number(wd_test_add_number(p, 1, 4), others + 1, 4);
	
	for(i = 0; i <= others; i++)
		p = wd_test_add_number(wd_test_add_number(wd_test_add_number(p, (i < others) ? 2 : 1, 2), 1, 1), used, 2);
	
	return (wd_test_is_picture(bytes, p - bytes, &header) && header.width == 80 && header.height == 48);
}



/* Returns the place for its content, which has this length */
static uint8_t * wd_test_add_box(uint8_t *bytes, const char *type, size_t length) {
	bytes = wd_test_add_number(bytes, (uint32_t) length + 8, 4);
	memcpy(bytes, type, 4);
	
	return bytes + 4;
}



static uint8_t * wd_test_add_number(uint8_t *bytes, uint32_t number, size_t length) {
	while(length > 0)
		*bytes++ = (uint8_t) (number >> (8 * --length));
	
	return bytes;
}



/* Whatever is in a file, the parser ends soon, reads inside of it, and accepts no size that is not allowed */
static void wd_test_random_changes(unsigned long rounds) {
	static uint8_t			bytes[2 * WD_TEST_MAX_LENGTH];
	static const uint8_t	numbers[] = { 0, 1, 2, 7, 8, 0x7F, 0x80, 0xFE, 0xFF };
	wd_test_sample_t		*sample, *other;
	wd_picture_header_t		header;
	wd_test_file_t			file;
	size_t					length, head, from, to, count, i;
	unsigned long			round, accepted = 0;
	
	for(round = 0; round < rounds; round++) {
		sample	= &wd_test_all_samples[wd_test_random(WD_TEST_SAMPLES)];
		length	= sample->length;
		
		memcpy(bytes, sample->bytes, length);
		
		/* what matters is in front */
		head = (wd_test_random(4) == 0) ? length : (length < 512 ? length : 512);
		
		for(count = 1 + wd_test_random(6); count > 0; count--) {
			from	= wd_test_random((uint32_t) head);
			to		= wd_test_random((uint32_t) head);
			
			switch(wd_test_random(6)) {
				case 0:
					bytes[from] = (uint8_t) wd_test_random(256);
					break;
				
				case 1:
					bytes[from] ^= (uint8_t) (1 << wd_test_random(8));
					break;
				
				case 2:
					for(i = from; i < head && i < from + 4; i++)
						bytes[i] = numbers[wd_test_random(sizeof(numbers))];
					break;
				
				case 3:
					i = 1 + wd_test_random(64);
					
					if(from + i <= length && to + i <= length)
						memmove(bytes + to, bytes + from, i);
					break;
				
				case 4:
					other	= &wd_test_all_samples[wd_test_random(WD_TEST_SAMPLES)];
					i		= 1 + wd_test_random(64);
					
					if(from + i <= length && to + i <= other->length)
						memcpy(bytes + from, other->bytes + to, i);
					break;
				
				case 5:
					length = 1 + wd_test_random((uint32_t) length);
					
					if(head > length)
						head = length;
					break;
			}
		}
		
		file = (wd_test_file_t) { .bytes = bytes, .length = length };
		
		if(wd_picture_header_read(wd_test_read, &file, length, &header)) {
			accepted++;
			
			if(header.type == WD_PICTURE_UNKNOWN || header.width == 0 || header.height == 0 || header.width > WD_PICTURE_MAX_SIDE ||
			   header.height > WD_PICTURE_MAX_SIDE || (uint64_t) header.width * header.height > WD_PICTURE_MAX_PIXELS)
				WD_TEST(false);
		}
		
		if(file.exceeded || file.read > 1024 * 1024)
			WD_TEST(false);
	}
	
	WD_TEST(rounds == 0 || (accepted > 0 && accepted < rounds));
}



static void wd_test_types(void) {
	WD_TEST(strcmp(wd_picture_type_name(WD_PICTURE_JPEG), "jpeg") == 0);
	WD_TEST(strcmp(wd_picture_type_extension(WD_PICTURE_JPEG), "jpg") == 0);
	WD_TEST(wd_picture_type_with_name("heic") == WD_PICTURE_HEIC);
	WD_TEST(wd_picture_type_with_name("jpg") == WD_PICTURE_UNKNOWN);
	WD_TEST(wd_picture_type_name(WD_PICTURE_UNKNOWN) == NULL);
	WD_TEST(wd_picture_type_extension(WD_PICTURE_UNKNOWN) == NULL);
	WD_TEST(wd_picture_type_has_extension(WD_PICTURE_JPEG, "JPEG"));
	WD_TEST(wd_picture_type_has_extension(WD_PICTURE_HEIC, "heif"));
	WD_TEST(!wd_picture_type_has_extension(WD_PICTURE_PNG, "jpg"));
	WD_TEST(!wd_picture_type_has_extension(WD_PICTURE_PNG, ""));
	WD_TEST(!wd_picture_type_has_extension(WD_PICTURE_UNKNOWN, "png"));
}



#pragma mark -

static bool wd_test_load(const char *folder, wd_test_sample_t *sample) {
	char		path[1024];
	FILE		*fp;
	
	snprintf(path, sizeof(path), "%s/%s", folder, sample->name);
	
	fp = fopen(path, "rb");
	
	if(!fp)
		return false;
	
	sample->length = fread(sample->bytes, 1, sizeof(sample->bytes), fp);
	
	fclose(fp);
	
	return (sample->length > 0);
}



static bool wd_test_read(void *context, uint64_t offset, void *bytes, size_t length) {
	wd_test_file_t		*file = context;
	
	if(offset > file->length || length > file->length - offset) {
		file->exceeded = true;
		
		return false;
	}
	
	if(file->fails)
		return false;
	
	file->read += length;
	
	memcpy(bytes, file->bytes + offset, length);
	
	return true;
}



/* The bytes are copied, so that a sanitizer finds what is read behind them */
static bool wd_test_is_picture(const uint8_t *bytes, size_t length, wd_picture_header_t *header) {
	wd_picture_header_t		other_header;
	wd_test_file_t			file;
	uint8_t					*copy;
	bool					result;
	
	copy = malloc(length + 1);
	memcpy(copy, bytes, length);
	
	file	= (wd_test_file_t) { .bytes = copy, .length = length };
	result	= wd_picture_header_read(wd_test_read, &file, length, header);
	
	WD_TEST(!file.exceeded);
	
	/* a file that can't be read is none */
	file.fails = true;
	WD_TEST(!wd_picture_header_read(wd_test_read, &file, length, &other_header));
	
	free(copy);
	
	return result;
}



/* With other bytes at an offset from the first place where a string is, in the first sample that has it */
static bool wd_test_is_changed_picture(const char *string, ptrdiff_t offset, const char *bytes, size_t length) {
	static uint8_t			copy[WD_TEST_MAX_LENGTH];
	wd_test_sample_t		*sample;
	wd_picture_header_t		header;
	size_t					i, start;
	
	for(i = 0; i < WD_TEST_SAMPLES; i++) {
		sample	= &wd_test_all_samples[i];
		start	= wd_test_find(sample, string);
		
		if(start == sample->length)
			continue;
		
		memcpy(copy, sample->bytes, sample->length);
		
		memcpy(copy + start + offset, bytes, length);
		
		return wd_test_is_picture(copy, sample->length, &header);
	}
	
	WD_TEST(false);
	
	return false;
}



static size_t wd_test_find(const wd_test_sample_t *sample, const char *string) {
	size_t		i, length = strlen(string);
	
	for(i = 0; i + length <= sample->length; i++) {
		if(memcmp(sample->bytes + i, string, length) == 0)
			return i;
	}
	
	return sample->length;
}



static uint32_t wd_test_random(uint32_t limit) {
	wd_test_random_state = wd_test_random_state * 6364136223846793005ULL + 1442695040888963407ULL;
	
	return (uint32_t) (wd_test_random_state >> 33) % limit;
}
