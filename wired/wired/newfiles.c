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
#include <sys/stat.h>
#include <time.h>
#include <wired/wired.h>

#include "accounts.h"
#include "attachments.h"
#include "files.h"
#include "messages.h"
#include "newfiles.h"
#include "server.h"
#include "settings.h"
#include "store.h"
#include "text.h"
#include "transfers.h"
#include "users.h"

/* files that the index looks up at the same time, and that a command reads */
#define WD_NEWFILES_INDEX_COUNT			200
#define WD_NEWFILES_READ_COUNT			500


static wi_string_t *					wd_newfiles_path(wi_string_t *);
static wi_boolean_t						wd_newfiles_stat(wi_string_t *, wi_fs_stat_t *);

static void								wd_newfiles_check_indexed_files(void);
static wi_boolean_t						wd_newfiles_set_seen(uint64_t);
static wi_boolean_t						wd_newfiles_is_seen(uint64_t);
static wi_boolean_t						wd_newfiles_mark_missing_files(void);

static wi_boolean_t						wd_newfiles_is_hidden(wi_string_t *, wi_mutable_dictionary_t *);


/* How often the server has changed the record itself, so that the index knows whether what it has seen is still true */
static _Atomic wi_uinteger_t			wd_newfiles_changes;

/* Only for the thread of the index. The bits are for the numbers of the files that it has seen. */
static wi_mutable_array_t				*wd_newfiles_indexed_files;
static unsigned char					*wd_newfiles_seen;
static uint64_t							wd_newfiles_seen_size;
static uint64_t							wd_newfiles_last_number;
static wi_uinteger_t					wd_newfiles_changes_before;
static wi_boolean_t						wd_newfiles_is_indexing;


/* The path of the user of this thread as it is in the record */
static wi_string_t * wd_newfiles_path(wi_string_t *path) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_account_t	*account = user ? wd_user_account(user) : NULL;
	
	if(account && account->files)
		path = wi_string_with_format(WI_STR("/%@/%@"), account->files, path);
	
	return wd_files_canonical_path(path);
}



/* Of a path in the record, which can be from somebody else. Returns false unless it is a file. */
static wi_boolean_t wd_newfiles_stat(wi_string_t *path, wi_fs_stat_t *sb) {
	path = wi_string_by_resolving_aliases_in_path(wi_string_with_format(WI_STR("%@%@"), wd_settings->files, wd_files_canonical_path(path)));
	
	return (wi_fs_stat_path(path, sb) && S_ISREG(sb->mode));
}



#pragma mark -

/* A complete upload, or a file that comes out of a drop box. All in a folder that does is found by the index. */
void wd_newfiles_add(wi_string_t *path) {
	wd_store_file_t		*file;
	wi_fs_stat_t		sb;
	
	if(wd_files_path_is_dropbox(path))
		return;
	
	path = wd_newfiles_path(path);
	
	if(!wd_newfiles_stat(path, &sb))
		return;
	
	file = wd_store_file(path, sb.ino, sb.size, sb.mtime);
	
	if(wd_store_begin_files(wd_settings->files, NULL))
		wd_store_add_file(file);
	
	wd_newfiles_changes++;
}



/* A file or a folder with all that is in it. What has moved into a drop box is no longer there for others. */
void wd_newfiles_move(wi_string_t *frompath, wi_string_t *topath) {
	if(wd_files_path_is_dropbox(topath))
		wd_store_delete_files(wd_newfiles_path(frompath));
	else if(wd_files_path_is_dropbox(frompath))
		wd_files_add_new_files(topath);
	else
		wd_store_move_files(wd_newfiles_path(frompath), wd_newfiles_path(topath));
	
	wd_newfiles_changes++;
}



void wd_newfiles_delete(wi_string_t *path) {
	wd_store_delete_files(wd_newfiles_path(path));
	wd_newfiles_changes++;
}



#pragma mark -

/* The index then tells about all files that it finds, and at the end whether it has found all */
void wd_newfiles_begin_index(void) {
	wd_newfiles_changes_before	= wd_newfiles_changes;
	wd_newfiles_indexed_files	= wi_array_init_with_capacity(wi_mutable_array_alloc(), WD_NEWFILES_INDEX_COUNT);
	wd_newfiles_is_indexing		= wd_store_begin_files(wd_settings->files, &wd_newfiles_last_number);
}



/* What is not complete becomes another file at the end */
void wd_newfiles_add_indexed_file(wi_string_t *path, wi_fs_stat_t *sb) {
	if(!wd_newfiles_is_indexing || wi_string_has_suffix(path, WI_STR("." WD_TRANSFERS_PARTIAL_EXTENSION)))
		return;
	
	wi_mutable_array_add_data(wd_newfiles_indexed_files, wd_store_file(path, sb->ino, sb->size, sb->mtime));
	
	if(wi_array_count(wd_newfiles_indexed_files) == WD_NEWFILES_INDEX_COUNT)
		wd_newfiles_check_indexed_files();
}



void wd_newfiles_end_index(wi_boolean_t complete) {
	if(wd_newfiles_is_indexing && complete)
		wd_newfiles_check_indexed_files();
	
	/* something may have moved from where the index has not been to where it had been before */
	if(wd_newfiles_is_indexing && complete && wd_newfiles_changes == wd_newfiles_changes_before)
		wd_newfiles_is_indexing = wd_newfiles_mark_missing_files();
	
	if(wd_newfiles_is_indexing && complete)
		wd_store_end_files();
	
	wi_release(wd_newfiles_indexed_files);
	free(wd_newfiles_seen);
	
	wd_newfiles_indexed_files	= NULL;
	wd_newfiles_seen			= NULL;
	wd_newfiles_seen_size		= 0;
	wd_newfiles_is_indexing		= false;
}



/* One that is not known, but is the same as one that is no longer where it was, has moved. If that one is still there, both
   are the same file. */
static void wd_newfiles_check_indexed_files(void) {
	wd_store_file_t		*file;
	struct stat			sb;
	wi_uinteger_t		i;
	
	if(!wd_store_find_files(wd_newfiles_indexed_files)) {
		wd_newfiles_is_indexing = false;
	} else {
		for(i = 0; i < wi_array_count(wd_newfiles_indexed_files); i++) {
			file = WI_ARRAY(wd_newfiles_indexed_files, i);
			
			if(file->old_path && lstat(wi_string_cstring(wi_string_with_format(WI_STR("%@%@"), wd_settings->files, file->old_path)), &sb) == 0)
				file->state = WD_STORE_FILE_KNOWN;
		}
		
		wd_newfiles_is_indexing = wd_store_change_files(wd_newfiles_indexed_files);
	}
	
	for(i = 0; wd_newfiles_is_indexing && i < wi_array_count(wd_newfiles_indexed_files); i++) {
		file					= WI_ARRAY(wd_newfiles_indexed_files, i);
		wd_newfiles_is_indexing	= wd_newfiles_set_seen(file->number);
	}
	
	wi_mutable_array_remove_all_data(wd_newfiles_indexed_files);
}



static wi_boolean_t wd_newfiles_set_seen(uint64_t number) {
	unsigned char	*seen;
	uint64_t		size;
	
	if(number > wd_newfiles_last_number)
		return true;
	
	if(number / 8 >= wd_newfiles_seen_size) {
		size = wd_newfiles_last_number / 8 + 1;
		seen = realloc(wd_newfiles_seen, size);
		
		if(!seen)
			return false;
		
		memset(seen + wd_newfiles_seen_size, 0, size - wd_newfiles_seen_size);
		
		wd_newfiles_seen		= seen;
		wd_newfiles_seen_size	= size;
	}
	
	wd_newfiles_seen[number / 8] |= 1 << (number % 8);
	
	return true;
}



static wi_boolean_t wd_newfiles_is_seen(uint64_t number) {
	return (number / 8 < wd_newfiles_seen_size && (wd_newfiles_seen[number / 8] & (1 << (number % 8))));
}



/* They stay for some time, as they may be on a volume that comes back */
static wi_boolean_t wd_newfiles_mark_missing_files(void) {
	wi_pool_t				*pool;
	wi_mutable_array_t		*numbers, *missing;
	uint64_t				number = 0;
	wi_uinteger_t			i;
	wi_boolean_t			result = true;
	
	do {
		pool	= wi_pool_init(wi_pool_alloc());
		numbers	= wd_store_numbers_of_files(number, wd_newfiles_last_number);
		missing	= wi_mutable_array();
		
		for(i = 0; numbers && i < wi_array_count(numbers); i++) {
			number = wi_number_int64(WI_ARRAY(numbers, i));
			
			if(!wd_newfiles_is_seen(number))
				wi_mutable_array_add_data(missing, WI_ARRAY(numbers, i));
		}
		
		result = (numbers && wd_store_set_files_missing(missing));
		i = numbers ? wi_array_count(numbers) : 0;
		
		wi_release(pool);
	} while(result && i > 0);
	
	return result;
}



#pragma mark -

/* Those that were found since the time and have a lower number, with the highest one first. Returns 0 or the number of the
   error. */
uint32_t wd_newfiles_reply(uint64_t since, uint64_t before, wi_uinteger_t limit, wi_boolean_t *more) {
	wd_user_t					*user = wd_users_user_for_thread();
	wi_pool_t					*pool;
	wi_mutable_dictionary_t		*hidden_folders;
	wi_array_t					*files;
	wi_string_t					*folder, *path;
	wd_store_file_t				*file;
	wd_message_t				*message;
	wi_fs_stat_t				sb;
	wi_uinteger_t				i, length, count = 0;
	uint32_t					code = 0;
	
	*more			= false;
	folder			= wd_files_canonical_path(wd_user_account(user)->files);
	hidden_folders	= wi_mutable_dictionary();
	
	do {
		pool	= wi_pool_init(wi_pool_alloc());
		files	= wd_store_files(since, before, WD_NEWFILES_READ_COUNT);
		i		= 0;
		
		if(!files)
			code = 500;
		
		for(; files && i < wi_array_count(files) && !*more && !wd_user_output_is_closed(user); i++) {
			file	= WI_ARRAY(files, i);
			before	= file->number;
			length	= wd_files_prefix_length(file->path, folder);
			
			if(length == WI_NOT_FOUND || !wd_newfiles_stat(file->path, &sb))
				continue;
			
			path = wi_string_substring_from_index(file->path, length);
			
			if(wd_newfiles_is_hidden(path, hidden_folders) || wd_files_path_is_hidden(path))
				continue;
			
			if(count == limit) {
				*more = true;
				
				break;
			}
			
			message = wd_message_with_number(420);
			wd_message_add_string(message, path);
			wd_message_add_field(message, WI_STR("%u"), WD_FILE_TYPE_FILE);
			wd_message_add_field(message, WI_STR("%llu"), sb.size);
			wd_message_add_field(message, WI_STR("%@"), wi_time_interval_rfc3339_string(sb.birthtime));
			wd_message_add_field(message, WI_STR("%@"), wi_time_interval_rfc3339_string(sb.mtime));
			wd_message_add_attribute(message, WD_FEATURE_FILES, WI_STR("id=%llu"), file->number);
			wd_message_add_attribute(message, WD_FEATURE_FILES, WI_STR("found=%@"), wi_time_interval_rfc3339_string(file->found));
			wd_sreply_message(user, message);
			count++;
		}
		
		wi_release(pool);
	} while(code == 0 && i == WD_NEWFILES_READ_COUNT);
	
	return code;
}



/* A folder can have become a drop box since the file was found. The attachments are only there for clients that can't show them. */
static wi_boolean_t wd_newfiles_is_hidden(wi_string_t *path, wi_mutable_dictionary_t *hidden_folders) {
	wi_string_t		*folder = wi_string_by_deleting_last_path_component(path);
	wi_number_t		*hidden;
	
	hidden = wi_dictionary_data_for_key(hidden_folders, folder);
	
	if(!hidden) {
		hidden = wi_number_with_bool(wd_files_path_is_dropbox(path) || wd_attachments_contain_path(wd_files_real_path(folder), true));
		wi_mutable_dictionary_set_data_for_key(hidden_folders, hidden, folder);
	}
	
	return wi_number_bool(hidden);
}
