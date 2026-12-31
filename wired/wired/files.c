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

#include "config.h"

#ifdef HAVE_CORESERVICES_CORESERVICES_H
#import <CoreFoundation/CoreFoundation.h>
#else
#include <unicase.h>
#endif

#include <sys/param.h>
#include <sys/stat.h>
#include <ctype.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <wired/wired.h>

#include "accounts.h"
#include "attachments.h"
#include "commands.h"
#include "events.h"
#include "files.h"
#include "main.h"
#include "newfiles.h"
#include "server.h"
#include "settings.h"
#include "storage.h"
#include "text.h"
#include "transfers.h"
#include "users.h"

#define WD_FILES_COMMENT_FIELD_SEPARATOR	"\34"
#define WD_FILES_COMMENT_SEPARATOR			"\35"

/* what a name must not contain in a message, and in a record of the index, which consists of several fields */
#define WD_FILES_NAME_SEPARATORS			WD_FILES_RECORD_SEPARATORS WD_FIELD_SEPARATOR_STR
#define WD_FILES_RECORD_SEPARATORS			WD_MESSAGE_SEPARATOR_STR WD_GROUP_SEPARATOR_STR WD_RECORD_SEPARATOR_STR


enum _wd_files_fts_action {
	WD_FILES_FTS_KEEP,
	WD_FILES_FTS_IGNORE,
	WD_FILES_FTS_SKIP,
	WD_FILES_FTS_ERROR
};
typedef enum _wd_files_fts_action			wd_files_fts_action_t;


static wi_string_t *						wd_files_string_for_user(wi_string_t *, const char *, wd_user_t *);
static wi_file_offset_t						wd_files_count_path(wi_string_t *, wi_boolean_t);

static wi_boolean_t							wd_files_links_allow_move(wi_string_t *, wi_string_t *);
static wi_boolean_t							wd_files_link_leaves_folder(const char *, wi_uinteger_t);
static wi_boolean_t							wd_files_path_in_folder_is_dropbox(wi_string_t *, wi_string_t *);
static void									wd_files_move_thread(wi_runtime_instance_t *);

static void									wd_files_search_index(wi_string_t *);
static void									wd_files_search_live(wi_string_t *, wi_string_t *, wi_string_t *, wi_uinteger_t);

static void									wd_files_update_index(wi_timer_t *);
static void									wd_files_update_index_size(void);
static wi_boolean_t							wd_files_index_should_start(void);
static wi_boolean_t							wd_files_index_should_repeat(wd_settings_t *);
static wi_boolean_t							wd_files_is_removed_attachment(wi_string_t *);
static void									wd_files_index_thread(wi_runtime_instance_t *);
static void									wd_files_index_files_folder(wd_settings_t *);
static void									wd_files_set_totals(wi_uinteger_t, wi_file_offset_t);
static void									wd_files_index_path(wi_string_t *, wi_file_t *, wi_string_t *);
static void									wd_files_index_write(wi_file_t *, wi_string_t *);

static wd_file_type_t						wd_files_type_with_stat(wi_string_t *path, wi_fs_stat_t *);

static void									wd_files_clear_comment(wi_string_t *);
static wi_boolean_t							wd_files_read_comment(wi_string_t *, wi_string_t **, wi_string_t **);
static wi_array_t *							wd_files_comments_at_path(wi_string_t *);
static wi_boolean_t							wd_files_name_is_metadata(const char *);
static wi_boolean_t							wd_files_name_is_hidden(const char *, const char *);
static wi_boolean_t							wd_files_name_has_control_characters(wi_string_t *);

static WI_FTS *								wd_files_fts_open(wi_string_t *, wi_boolean_t);
static wd_files_fts_action_t				wd_files_fts_action(WI_FTSENT *, int *);
static int									wd_files_fts_namecmp(const WI_FTSENT **, const WI_FTSENT **);


static wi_timer_t							*wd_files_index_timer;
static wi_rwlock_t							*wd_files_index_lock;
static wi_lock_t							*wd_files_indexer_lock;
static wi_boolean_t							wd_files_indexer_running;
static wi_boolean_t							wd_files_indexer_requested;
static wi_uinteger_t						wd_files_index_level;
static wi_mutable_dictionary_t				*wd_files_index_dictionary;

static wi_lock_t							*wd_files_comments_lock;

/* what the indexer has found so far */
static wi_uinteger_t						wd_files_index_files;
static wi_uinteger_t						wd_files_index_directories;
static wi_file_offset_t						wd_files_index_size;
static wi_boolean_t							wd_files_index_failed;

static wi_lock_t							*wd_files_totals_lock;
static wi_uinteger_t						wd_files_count;
static wi_file_offset_t						wd_files_size;


void wd_files_init(void) {
	wd_files_index_lock = wi_rwlock_init(wi_rwlock_alloc());
	wd_files_indexer_lock = wi_lock_init(wi_lock_alloc());
	wd_files_totals_lock = wi_lock_init(wi_lock_alloc());
	wd_files_comments_lock = wi_lock_init(wi_lock_alloc());
	
	wd_files_index_timer = wi_timer_init_with_function(wi_timer_alloc(),
													   wd_files_update_index,
													   0.0,
													   true);
}



void wd_files_schedule(void) {
	if(wd_settings->index && wd_settings->indextime > 0.0)
		wi_timer_reschedule(wd_files_index_timer, wd_settings->indextime);
	else
		wi_timer_invalidate(wd_files_index_timer);
}



#pragma mark -

void wd_files_list_path(wi_string_t *path, wi_boolean_t recursive) {
	wd_user_t				*user = wd_users_user_for_thread();
	wi_boolean_t			interactive;
	wi_pool_t				*pool;
	WI_FTS					*fts = NULL;
	WI_FTSENT				*p;
	wi_string_t				*realpath, *filepath, *virtualpath, *birthtime, *mtime;
	wd_account_t			*account;
	wi_fs_statfs_t			sfb;
	wi_file_offset_t		size, available;
	wd_file_type_t			type, pathtype;
	wd_files_fts_action_t	action;
	wi_fs_stat_t			sb;
	wi_uinteger_t			pathlength;
	int						error;
	wi_boolean_t			root, upload;
	
	/* the list goes on without a folder that can't be read, so this is no error of a tagged command */
	interactive = (wd_command_tag() == NULL);
	
	root		= wi_is_equal(path, WI_STR("/"));
	realpath	= wi_string_by_resolving_aliases_in_path(wd_files_real_path(path));
	account		= wd_user_account(user);

	/* check for drop box privileges */
	pathtype = wd_files_type(realpath);
	
	if(!account->view_dropboxes) {
		if(pathtype == WD_FILE_TYPE_DROPBOX || wd_files_path_is_dropbox(path))
			goto done;
	}

	fts = wd_files_fts_open(realpath, true);
	
	if(!fts) {
		error = errno;
		wi_log_warn(WI_STR("Could not open %@: %s"),
			realpath, strerror(error));
		wd_reply_errno(error);

		goto error;
	}
	
	pathlength = wi_string_length(realpath);
	
	if(pathlength == 1)
		pathlength--;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	while(!wd_user_output_is_closed(user) && (p = wi_fts_read(fts))) {
		wi_pool_drain(pool);
		
		/* skip item? */
		action = wd_files_fts_action(p, &error);
		
		switch(action) {
			case WD_FILES_FTS_KEEP:
				break;
				
			case WD_FILES_FTS_IGNORE:
				continue;
				break;
				
			case WD_FILES_FTS_SKIP:
				wi_fts_set(fts, p, WI_FTS_SKIP);
				
				continue;
				break;
			
			case WD_FILES_FTS_ERROR:
				wi_log_warn(WI_STR("Could not list %s: %s"),
					p->fts_path, strerror(error));

				continue;
				break;
		}
		
		/* skip if we're not recursive */
		if(!recursive)
			wi_fts_set(fts, p, WI_FTS_SKIP);
		
		/* create real path */
		filepath = wi_string_with_cstring(p->fts_path);
		
		/* create virtual path */
		virtualpath = wi_string_substring_from_index(filepath, pathlength);
		
		if(!root)
			virtualpath = wi_string_by_inserting_string_at_index(virtualpath, path, 0);
		
		/* if it's a Mac alias, resolve real path */
		if(wi_fs_cpath_is_alias(p->fts_path))
			filepath = wi_string_by_resolving_aliases_in_path(filepath);

		if(!wi_fs_stat_path(filepath, &sb)) {
			if(!wi_fs_lstat_path(filepath, &sb)) {
				wi_log_warn(WI_STR("Could not list %@: %m"), filepath);
				wi_fts_set(fts, p, WI_FTS_SKIP);

				continue;
			}
		}

		/* get file type & size */
		type = wd_files_type_with_stat(filepath, &sb);

		switch(type) {
			case WD_FILE_TYPE_DROPBOX:
				if(account->view_dropboxes)
					size = wd_files_count_path(filepath, interactive);
				else
					size = 0;
				break;

			case WD_FILE_TYPE_DIR:
			case WD_FILE_TYPE_UPLOADS:
				size = wd_files_count_path(filepath, interactive);
				break;

			case WD_FILE_TYPE_FILE:
			default:
				size = sb.size;
				break;
		}
		
		/* reply file message */
		birthtime = wi_time_interval_rfc3339_string(sb.birthtime);
		mtime = wi_time_interval_rfc3339_string(sb.mtime);
		
		wd_reply(410, WI_STR("%#@%c%u%c%llu%c%#@%c%#@"),
				 wd_files_string_for_user(virtualpath, WD_FILES_NAME_SEPARATORS, user),
				 					WD_FIELD_SEPARATOR,
				 type,				WD_FIELD_SEPARATOR,
				 size,				WD_FIELD_SEPARATOR,
				 birthtime,			WD_FIELD_SEPARATOR,
				 mtime);
		
		/* check for drop box privileges */
		if(recursive && !account->view_dropboxes) {
			if(type == WD_FILE_TYPE_DROPBOX) {
				wi_fts_set(fts, p, WI_FTS_SKIP);
				
				continue;
			}
		}
	}
	
	wi_release(pool);
	
done:
	/* if user can upload, get amount of free space */
	if(account->upload_anywhere)
		upload = true;
	else if(pathtype == WD_FILE_TYPE_DROPBOX || pathtype == WD_FILE_TYPE_UPLOADS)
		upload = account->upload;
	else
		upload = false;

	if(upload && wi_fs_statfs_path(realpath, &sfb))
		available = (wi_file_offset_t) sfb.bavail * (wi_file_offset_t) sfb.frsize;
	else
		available = 0;
	
	wd_reply(411, WI_STR("%#@%c%llu"),
			 path,		WD_FIELD_SEPARATOR,
			 available);

error:
	if(fts)
		wi_fts_close(fts);
}



/* Any name can be on the disk. Extended sessions rely on the number of fields, where a separator in a name adds one. */
static wi_string_t * wd_files_string_for_user(wi_string_t *string, const char *separators, wd_user_t *user) {
	if(!(wd_user_features(user) & WD_FEATURE_EXTENDED))
		return string;
	
	return wd_text_by_replacing_bytes(string, separators);
}



static wi_file_offset_t wd_files_count_path(wi_string_t *path, wi_boolean_t interactive) {
	wi_pool_t				*pool;
	wi_string_t				*filepath;
	DIR						*dir;
	struct dirent			*dep;
	wi_file_offset_t		count = 0;
	int						error;
	
	dir = opendir(wi_string_cstring(path));
	
	if(!dir) {
		error = errno;
		wi_log_warn(WI_STR("Could not open %@: %s"),
			path, strerror(error));
		
		if(interactive)
			wd_reply_errno(error);
		
		return 0;
	}
	
	pool = wi_pool_init(wi_pool_alloc());
	
	while((dep = readdir(dir))) {
		wi_pool_drain(pool);
		
		if(wd_files_name_is_metadata(dep->d_name))
			continue;
		
		/* skip . files */
		if(dep->d_name[0] == '.') {
			if(!wd_settings->showdotfiles)
				continue;
		}
		
		/* skip regular expression */
		if(wd_settings->ignoreexpression) {
			if(wi_regexp_matches_cstring(wd_settings->ignoreexpression, dep->d_name))
				continue;
		}
		
		/* skip mac invisibles */
		if(!wd_settings->showinvisiblefiles) {
			filepath = wi_string_by_appending_format(path, WI_STR("/%s"), dep->d_name);

			if(wi_fs_path_is_invisible(filepath))
				continue;
		}
		
		count++;
	}

	wi_release(pool);
	closedir(dir);
	
	return count;
}




void wd_files_stat_path(wi_string_t *path) {
	wd_user_t			*user = wd_users_user_for_thread();
	wi_string_t			*realpath, *checksum, *comment, *birthtime, *mtime;
	wi_file_offset_t	size;
	wd_file_type_t		type;
	wi_fs_stat_t		sb;
	
	realpath = wi_string_by_resolving_aliases_in_path(wd_files_real_path(path));
	
	if(!wi_fs_stat_path(realpath, &sb)) {
		if(!wi_fs_lstat_path(realpath, &sb)) {
			wi_log_warn(WI_STR("Could not read info for %@: %m"), realpath);
			wd_reply_error();
			
			return;
		}
	}

	type = wd_files_type_with_stat(realpath, &sb);
	checksum = NULL;
	comment = wd_files_comment(path);
	
	/* one from an older version or the Finder. The answer has no invalid bytes, and what replaces them is longer. */
	if(comment)
		comment = wd_text_by_cutting(wi_string_by_replacing_invalid_utf8(comment), WD_TEXT_LIMIT);
	
	switch(type) {
		case WD_FILE_TYPE_DROPBOX:
			if(wd_user_account(user)->view_dropboxes)
				size = wd_files_count_path(realpath, true);
			else
				size = 0;
			break;

		case WD_FILE_TYPE_DIR:
		case WD_FILE_TYPE_UPLOADS:
			size = wd_files_count_path(realpath, true);
			break;

		case WD_FILE_TYPE_FILE:
		default:
			size = sb.size;
			checksum = wi_fs_sha1_for_path(realpath, WD_FILES_CHECKSUM_SIZE);
			break;
	}
	
	birthtime = wi_time_interval_rfc3339_string(sb.birthtime);
	mtime = wi_time_interval_rfc3339_string(sb.mtime);
	
	wd_reply(402, WI_STR("%#@%c%u%c%llu%c%#@%c%#@%c%#@%c%#@"),
			 path,			WD_FIELD_SEPARATOR,
			 type,			WD_FIELD_SEPARATOR,
			 size,			WD_FIELD_SEPARATOR,
			 birthtime,		WD_FIELD_SEPARATOR,
			 mtime,			WD_FIELD_SEPARATOR,
			 checksum,		WD_FIELD_SEPARATOR,
			 comment);
}



wi_boolean_t wd_files_create_path(wi_string_t *path, wd_file_type_t type) {
	wi_string_t		*realpath;
	
	if(!wd_files_name_can_be_created(wi_string_last_path_component(path))) {
		wd_reply(520, WI_STR("File or Directory Not Found"));
		
		return false;
	}
	
	realpath = wi_string_by_resolving_aliases_in_path(wd_files_real_path(path));
	
	if(!wi_fs_create_directory(realpath, 0777)) {
		wi_log_warn(WI_STR("Could not create %@: %m"), realpath);
		wd_reply_error();

		return false;
	}

	if(type != WD_FILE_TYPE_DIR)
		wd_files_set_type(path, type);
	
	return true;
}



wi_boolean_t wd_files_delete_path(wi_string_t *path) {
	wi_mutable_string_t		*realpath;
	wi_string_t				*component;
	wi_boolean_t			result;
	
	realpath	= wi_autorelease(wi_mutable_copy(wd_files_real_path(path)));
	component	= wi_string_last_path_component(realpath);

	wi_mutable_string_delete_last_path_component(realpath);
	wi_mutable_string_resolve_aliases_in_path(realpath);
	wi_mutable_string_append_path_component(realpath, component);
	
	result = wi_fs_delete_path(realpath);
	
	if(result) {
		wd_files_clear_comment(path);
		wd_newfiles_delete(path);
	} else {
		wi_log_warn(WI_STR("Could not delete %@: %m"), realpath);
		wd_reply_error();
	}
	
	return result;
}



wi_boolean_t wd_files_move_path(wi_string_t *frompath, wi_string_t *topath) {
	wi_array_t				*array;
	wi_mutable_string_t		*realfrompath, *realtopath;
	wi_string_t				*realfromname;
	wi_string_t				*path;
	wi_fs_stat_t			sb;
	wi_boolean_t			result = false;
	
	if(!wd_files_name_can_be_created(wi_string_last_path_component(topath))) {
		wd_reply(520, WI_STR("File or Directory Not Found"));
		
		return false;
	}
	
	realfrompath	= wi_autorelease(wi_mutable_copy(wd_files_real_path(frompath)));
	realtopath		= wi_autorelease(wi_mutable_copy(wd_files_real_path(topath)));
	realfromname	= wi_string_last_path_component(realfrompath);

	wi_mutable_string_delete_last_path_component(realfrompath);
	wi_mutable_string_resolve_aliases_in_path(realfrompath);
	wi_mutable_string_resolve_aliases_in_path(realtopath);
	wi_mutable_string_append_path_component(realfrompath, realfromname);
	
	if(!wi_fs_lstat_path(realfrompath, &sb)) {
		wi_log_warn(WI_STR("Could not rename %@: %m"), realfrompath);
		wd_reply_error();

		return false;
	}

	if(!wd_files_links_allow_move(realfrompath, realtopath)) {
		wi_log_warn(WI_STR("Could not move %@ to %@: A symbolic link would point somewhere else"),
			realfrompath, realtopath);
		wd_reply(516, WI_STR("Permission Denied"));
		
		return false;
	}

	if(wi_string_case_insensitive_compare(realfrompath, realtopath) == 0) {
		path = wi_fs_temporary_path_with_template(
			wi_string_with_format(WI_STR("%@/.%@.XXXXXXXX"),
								  wi_string_by_deleting_last_path_component(realfrompath),
								  realfromname));
		
		if(path) {
			result = wi_fs_rename_path_without_replacing(realfrompath, path);
			
			if(result) {
				result = wi_fs_rename_path_without_replacing(path, realtopath);
				
				/* on a case-sensitive volume the other name may be taken */
				if(!result && !wi_fs_rename_path_without_replacing(path, realfrompath))
					wi_log_error(WI_STR("Could not rename %@ back to %@: %m"), path, realfrompath);
			}
		}
	} else {
		if(wi_fs_lstat_path(realtopath, &sb)) {
			wd_reply(521, WI_STR("File or Directory Exists"));

			return false;
		}
		
		result = wi_fs_rename_path_without_replacing(realfrompath, realtopath);
	}
	
	if(result) {
		wd_files_move_comment(frompath, topath);
		wd_newfiles_move(frompath, topath);
		wd_events_add_with_paths("file-moved", frompath, topath);
	} else {
		if(wi_error_code() == EXDEV) {
			array = wi_array_init_with_data(wi_array_alloc(),
											frompath,
											topath,
											realfrompath,
											realtopath,
											wd_users_user_for_thread(),
											(void *) NULL);
			
			if(!wi_thread_create_thread(wd_files_move_thread, array)) {
				wi_log_warn(WI_STR("Could not create a move thread: %m"));
				wd_reply(500, WI_STR("Command Failed"));
			}
			
			wi_release(array);
			
			result = true;
		} else {
			wi_log_warn(WI_STR("Could not rename %@ to %@: %m"),
				realfrompath, realtopath);
			wd_reply_error();
		}
	}
	
	return result;
}



/*
	Links in the files folder are the work of the administrator and may lead anywhere. Clients can't create any, but
	moving a relative link to another folder would change where it leads.
*/

static wi_boolean_t wd_files_links_allow_move(wi_string_t *frompath, wi_string_t *topath) {
	WI_FTS			*fts;
	WI_FTSENT		*p;
	char			*paths[2];
	wi_boolean_t	result = true;
	
	if(wi_is_equal(wi_string_by_deleting_last_path_component(frompath), wi_string_by_deleting_last_path_component(topath)))
		return true;
	
	paths[0] = (char *) wi_string_cstring(frompath);
	paths[1] = NULL;
	
	fts = wi_fts_open(paths, WI_FTS_PHYSICAL | WI_FTS_NOCHDIR, NULL);
	
	if(!fts)
		return false;
	
	while(result && (p = wi_fts_read(fts))) {
		if(p->fts_info == WI_FTS_SL || p->fts_info == WI_FTS_SLNONE)
			result = !wd_files_link_leaves_folder(p->fts_path, p->fts_level);
	}
	
	wi_fts_close(fts);
	
	return result;
}



/* The level is the number of folders that a relative target can go up without leaving the one that is moved */
static wi_boolean_t wd_files_link_leaves_folder(const char *path, wi_uinteger_t level) {
	char			target[MAXPATHLEN];
	char			*component, *p = target;
	ssize_t			length;
	wi_integer_t	depth = (wi_integer_t) level - 1;
	
	length = readlink(path, target, sizeof(target) - 1);
	
	if(length < 0)
		return true;
	
	target[length] = '\0';
	
	if(target[0] == '/')
		return false;
	
	while(depth >= 0 && (component = strsep(&p, "/"))) {
		if(strcmp(component, "..") == 0)
			depth--;
		else if(*component && strcmp(component, ".") != 0)
			depth++;
	}
	
	return (depth < 0);
}



static void wd_files_move_thread(wi_runtime_instance_t *argument) {
	wi_pool_t		*pool;
	wi_array_t		*array = argument;
	wi_string_t		*frompath, *topath, *realfrompath, *realtopath;
	
	pool			= wi_pool_init(wi_pool_alloc());
	frompath		= WI_ARRAY(array, 0);
	topath			= WI_ARRAY(array, 1);
	realfrompath	= WI_ARRAY(array, 2);
	realtopath		= WI_ARRAY(array, 3);
	
	wd_users_set_user_for_thread(WI_ARRAY(array, 4));
	
	if(wi_fs_copy_path(realfrompath, realtopath)) {
		if(wi_fs_delete_path(realfrompath)) {
			wd_files_move_comment(frompath, topath);
			wd_newfiles_move(frompath, topath);
			wd_events_add_with_paths("file-moved", frompath, topath);
		} else {
			wi_log_warn(WI_STR("Could not delete %@: %m"), realfrompath);
		}
	} else {
		wi_log_warn(WI_STR("Could not copy %@ to %@: %m"), realfrompath, realtopath);
	}
	
	wd_users_unset_user_for_thread();
	
	wi_release(pool);
}



#pragma mark -

void wd_files_search(wi_string_t *query) {
	if(wi_is_equal(wd_settings->searchmethod, WI_STR("index")) && wd_settings->index)
		wd_files_search_index(query);
	else
		wd_files_search_live(wd_files_real_path(WI_STR("/")), query, NULL, 1);
}



static void wd_files_search_live(wi_string_t *path, wi_string_t *query, wi_string_t *pathprefix, wi_uinteger_t level) {
	wd_user_t				*user = wd_users_user_for_thread();
	wi_boolean_t			interactive;
	wi_pool_t				*pool;
	WI_FTS					*fts;
	WI_FTSENT				*p;
	wi_string_t				*filepath, *virtualpath, *resolvedpath, *newpathprefix, *name, *birthtime, *mtime;
	wd_account_t			*account;
	wi_file_offset_t		size;
	wd_files_fts_action_t	action;
	wd_file_type_t			type;
	wi_fs_stat_t			sb;
	wi_uinteger_t			pathlength;
	int						error;
	wi_boolean_t			alias, recurse;

	fts = wd_files_fts_open(path, false);

	if(!fts) {
		error = errno;
		wi_log_warn(WI_STR("Could not open %@: %s"),
			path, strerror(error));

		if(!pathprefix)
			wd_reply_errno(error);
		
		return;
	}
	
	/* the list goes on without a folder that can't be read, so this is no error of a tagged command */
	interactive = (wd_command_tag() == NULL);
	
	pathlength = wi_string_length(path);
	
	if(pathlength == 1)
		pathlength--;
	
	account = wd_user_account(user);

	pool = wi_pool_init(wi_pool_alloc());

	while(!wd_user_output_is_closed(user) && (p = wi_fts_read(fts))) {
		wi_pool_drain(pool);
		
		/* skip item? */
		action = wd_files_fts_action(p, &error);
		
		switch(action) {
			case WD_FILES_FTS_KEEP:
				break;
				
			case WD_FILES_FTS_IGNORE:
				continue;
				break;
				
			case WD_FILES_FTS_SKIP:
				wi_fts_set(fts, p, WI_FTS_SKIP);
				
				continue;
				break;
				
			case WD_FILES_FTS_ERROR:
				wi_log_warn(WI_STR("Could not search %s: %s"),
					p->fts_path, strerror(error));

				continue;
				break;
		}
		
		/* create and resolve aliased path */
		filepath	= wi_string_with_cstring(p->fts_path);
		name		= wi_string_with_cstring(p->fts_name);
		alias		= wi_fs_path_is_alias(filepath);
		
		if(alias)
			resolvedpath = wi_string_by_resolving_aliases_in_path(filepath);
		else
			resolvedpath = filepath;

		if(!wi_fs_stat_path(resolvedpath, &sb)) {
			if(!wi_fs_lstat_path(resolvedpath, &sb)) {
				wi_fts_set(fts, p, WI_FTS_SKIP);

				continue;
			}
		}
		
		recurse = (alias && S_ISDIR(sb.mode));
		
		/* get file type */
		type = wd_files_type_with_stat(resolvedpath, &sb);
		
		if(wd_files_name_matches_query(name, query, false)) {
			/* matched, get size */
			switch(type) {
				case WD_FILE_TYPE_DROPBOX:
					if(account->view_dropboxes)
						size = wd_files_count_path(resolvedpath, interactive);
					else
						size = 0;
					break;
					
				case WD_FILE_TYPE_DIR:
				case WD_FILE_TYPE_UPLOADS:
					size = wd_files_count_path(resolvedpath, interactive);
					break;
					
				case WD_FILE_TYPE_FILE:
				default:
					size = sb.size;
					break;
			}
			
			/* reply file record */
			virtualpath		= wi_string_substring_from_index(filepath, pathlength);
			birthtime		= wi_time_interval_rfc3339_string(sb.birthtime);
			mtime			= wi_time_interval_rfc3339_string(sb.mtime);
			
			if(pathprefix)
				virtualpath = wi_string_by_appending_string(pathprefix, virtualpath);
			
			wd_reply(420, WI_STR("%#@%c%u%c%llu%c%#@%c%#@"),
					 wd_files_string_for_user(virtualpath, WD_FILES_NAME_SEPARATORS, user),
					 						WD_FIELD_SEPARATOR,
					 type,					WD_FIELD_SEPARATOR,
					 size,					WD_FIELD_SEPARATOR,
					 birthtime,				WD_FIELD_SEPARATOR,
					 mtime);
		}
		
		/* skip files in drop boxes */
		if(type == WD_FILE_TYPE_DROPBOX && !account->view_dropboxes) {
			wi_fts_set(fts, p, WI_FTS_SKIP);

			continue;
		}

		/* recurse into alias directory */
		if(recurse && level < WD_FILES_MAX_LEVEL) {
			if(pathprefix)
				newpathprefix = wi_string_by_appending_path_component(pathprefix, wi_string_with_cstring(p->fts_path + pathlength + 1));
			else
				newpathprefix = wi_string_with_cstring(p->fts_path + pathlength);

			wd_files_search_live(resolvedpath, query, newpathprefix, level + 1);
		}
	}
	
	wi_release(pool);
	
	if(!pathprefix)
		wd_reply(421, WI_STR("Done"));
	
	wi_fts_close(fts);
}



static void wd_files_search_index(wi_string_t *query) {
	wd_user_t			*user = wd_users_user_for_thread();
	wi_pool_t			*pool;
	wi_file_t			*file;
	wi_string_t			*string, *folder;
	wi_uinteger_t		i = 0, index, length;
	
	/* a new index replaces the file, so an open one can be read without the lock */
	wi_rwlock_rdlock(wd_files_index_lock);
	file = wi_file_for_reading(wd_settings->index);
	wi_rwlock_unlock(wd_files_index_lock);
	
	if(!file) {
		wi_log_warn(WI_STR("Could not open %@: %m"), wd_settings->index);
		wd_reply_error();
		wd_reply(421, WI_STR("Done"));

		return;
	}
	
	folder		= wd_files_canonical_path(wd_user_account(user)->files);
	pool		= wi_pool_init(wi_pool_alloc());

	while(!wd_user_output_is_closed(user) && (string = wi_file_read_line(file))) {
		/* the last line starts with a slash and has the totals */
		if(!wi_string_has_prefix(string, WI_STR("/")) && wd_files_name_matches_query(string, query, true)) {
			index	= wi_string_index_of_char(string, WD_FIELD_SEPARATOR, 0);
			string	= wi_string_by_deleting_characters_to_index(string, index + 1);
			length	= wd_files_prefix_length(string, folder);
			
			if(length != WI_NOT_FOUND) {
				string = wi_string_by_deleting_characters_to_index(string, length);
				
				if(!wd_files_is_removed_attachment(string))
					wd_reply(420, WI_STR("%@"), wd_files_string_for_user(string, WD_FILES_RECORD_SEPARATORS, user));
			}
		}

		if(++i % 100 == 0)
			wi_pool_drain(pool);
	}

	wi_release(pool);

	wd_reply(421, WI_STR("Done"));
}



/* The server deletes the file of a picture that not everybody can see any more, but the index still has its name. Their names
   begin with a number, so most files need no look at the disk. */
static wi_boolean_t wd_files_is_removed_attachment(wi_string_t *record) {
	wi_string_t		*path;
	const char		*name;
	struct stat		sb;
	
	path	= wi_string_substring_to_index(record, wi_string_index_of_char(record, WD_FIELD_SEPARATOR, 0));
	name	= wi_string_cstring(wi_string_last_path_component(path));
	
	if(!isdigit((unsigned char) *name))
		return false;
	
	path = wd_files_real_path(path);
	
	return (lstat(wi_string_cstring(path), &sb) < 0 && (errno == ENOENT || errno == ENOTDIR) && wd_attachments_contain_path(path, true));
}



/* How much of a path in the files folder a client must not see, which has its own folder, or WI_NOT_FOUND if it is not inside
   that one */
wi_uinteger_t wd_files_prefix_length(wi_string_t *path, wi_string_t *folder) {
	wi_uinteger_t	length;
	int				result;
	wi_boolean_t	sensitive = true;
	
	length = wi_string_length(folder);
	
	if(length == 1)
		return 0;
	
#ifdef _PC_CASE_SENSITIVE
	sensitive = (pathconf(wi_string_cstring(wd_settings->files), _PC_CASE_SENSITIVE) != 0);
#endif
	
	result = sensitive
		? strncmp(wi_string_cstring(path), wi_string_cstring(folder), length)
		: strncasecmp(wi_string_cstring(path), wi_string_cstring(folder), length);
	
	return (result == 0 && wi_string_length(path) > length && wi_string_character_at_index(path, length) == '/')
		? length
		: WI_NOT_FOUND;
}



#pragma mark -

static void wd_files_update_index(wi_timer_t *timer) {
	wd_files_index(true);
}



void wd_files_index(wi_boolean_t force) {
	wd_settings_t		*settings = wd_settings;
	wi_fs_stat_t		sb;
	wi_time_interval_t	interval;
	wi_boolean_t		index = true;
	
	if(!force) {
		if(wi_fs_stat_path(settings->index, &sb)) {
			interval = wi_date_time_interval_since_now(wi_date_with_time(sb.mtime));
			
			if(interval < settings->indextime) {
				wi_log_info(WI_STR("Reusing existing index created %.2f seconds ago"), interval);
				
				index = false;
			}
		}
	}
	
	if(index) {
		if(wd_files_index_should_start() && !wi_thread_create_thread_with_priority(wd_files_index_thread, NULL, 0.0)) {
			wi_log_warn(WI_STR("Could not create an index thread: %m"));
			
			wd_files_index_should_repeat(settings);
		}
	} else {
		wd_files_update_index_size();
	}
}



static void wd_files_update_index_size(void) {
	wi_file_t			*file;
	wi_array_t			*array;
	wi_string_t			*string;
	wi_file_offset_t	offset;
	
	file = wi_file_for_reading(wd_settings->index);
	
	if(!file)
		return;
	
	offset = wi_file_seek_to_end_of_file(file);
	wi_file_seek(file, (offset > 1024) ? offset - 1024 : 0);
		
	while((string = wi_file_read_line(file))) {
		if(wi_string_has_prefix(string, WI_STR("/"))) {
			array = wi_string_components_separated_by_string(string, WI_STR(WD_FIELD_SEPARATOR_STR));
			
			if(wi_array_count(array) == 3) {
				wd_files_set_totals(wi_string_uint32(WI_ARRAY(array, 1)), wi_string_uint64(WI_ARRAY(array, 2)));
			}
		}
	}
}



/* Returns false if the indexer is running, and makes it run again, because it may have passed what has changed */
static wi_boolean_t wd_files_index_should_start(void) {
	wi_boolean_t	result;
	
	wi_lock_lock(wd_files_indexer_lock);
	result = !wd_files_indexer_running;
	wd_files_indexer_requested = !result;
	wd_files_indexer_running = true;
	wi_lock_unlock(wd_files_indexer_lock);
	
	return result;
}



/* Returns false if the indexer has nothing left to do, and ends its run. Settings that have changed since its start may
   have changed the files, the index, or what belongs into it. */
static wi_boolean_t wd_files_index_should_repeat(wd_settings_t *settings) {
	wi_boolean_t	result;
	
	wi_lock_lock(wd_files_indexer_lock);
	result = (wd_files_indexer_requested || settings != wd_settings);
	wd_files_indexer_requested = false;
	wd_files_indexer_running = result;
	wi_lock_unlock(wd_files_indexer_lock);
	
	return result;
}



static void wd_files_index_thread(wi_runtime_instance_t *argument) {
	wi_pool_t		*pool;
	wd_settings_t	*settings;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	do {
		settings = wd_settings;
		
		if(settings->index)
			wd_files_index_files_folder(settings);
		
		wi_pool_drain(pool);
	} while(wd_files_index_should_repeat(settings));
	
	wi_release(pool);
}



/* The old index stays if the new one can't be completed */
static void wd_files_index_files_folder(wd_settings_t *settings) {
	wi_file_t			*file;
	wi_string_t			*path, *realpath;
	wi_time_interval_t	interval;
	
	wi_log_info(WI_STR("Indexing files..."));

	interval = wi_monotonic_time_interval();

	wd_files_index_files = 0;
	wd_files_index_directories = 0;
	wd_files_index_size = 0;
	wd_files_index_level = 0;
	wd_files_index_failed = false;
	
	path = wi_string_with_format(WI_STR("%@~"), settings->index);
	file = wi_file_for_writing(path);
	
	if(!file) {
		wi_log_warn(WI_STR("Could not open %@: %m"), path);

		return;
	}
	
	wd_files_index_dictionary = wi_dictionary_init_with_capacity_and_callbacks(wi_mutable_dictionary_alloc(), 0,
		wi_dictionary_null_key_callbacks, wi_dictionary_default_value_callbacks);
	
	realpath = wi_string_by_resolving_aliases_in_path(settings->files);
	wd_newfiles_begin_index();
	wd_files_index_path(realpath, file, NULL);
	
	wd_files_index_write(file, wi_string_with_format(WI_STR("%s%c%u%c%llu"),
		"/",					WD_FIELD_SEPARATOR,
		wd_files_index_files,	WD_FIELD_SEPARATOR,
		wd_files_index_size));
	
	wi_release(wd_files_index_dictionary);
	wd_newfiles_end_index(!wd_files_index_failed);
	
	if(wd_files_index_failed) {
		wi_fs_delete_path(path);
		wi_log_warn(WI_STR("Could not index %@, keeping the old index"), realpath);
		
		return;
	}
	
	wi_rwlock_wrlock(wd_files_index_lock);

	if(wi_fs_rename_path(path, settings->index)) {
		wd_files_set_totals(wd_files_index_files, wd_files_index_size);
		
		wi_log_info(WI_STR("Indexed %u %s and %u %s for a total of %@ (%llu bytes) in %.2f seconds"),
			wd_files_index_files,
			wd_files_index_files == 1
				? "file"
				: "files",
			wd_files_index_directories,
			wd_files_index_directories == 1
				? "directory"
				: "directories",
			wd_files_string_for_bytes(wd_files_index_size),
			wd_files_index_size,
			wi_monotonic_time_interval() - interval);
	} else {
		wi_log_warn(WI_STR("Could not rename %@ to %@: %m"),
			path, settings->index);
	}
	
	wi_rwlock_unlock(wd_files_index_lock);
	
	wd_server_send_server_info(true);
}



/* Both totals change together, so that nobody sees one of the old and one of the new index */
static void wd_files_set_totals(wi_uinteger_t count, wi_file_offset_t size) {
	wi_lock_lock(wd_files_totals_lock);
	wd_files_count = count;
	wd_files_size = size;
	wi_lock_unlock(wd_files_totals_lock);
}



void wd_files_get_totals(wi_uinteger_t *count, wi_file_offset_t *size) {
	wi_lock_lock(wd_files_totals_lock);
	*count = wd_files_count;
	*size = wd_files_size;
	wi_lock_unlock(wd_files_totals_lock);
}



static void wd_files_index_write(wi_file_t *file, wi_string_t *string) {
	if(wd_files_index_failed)
		return;
	
	if(!wd_storage_write_descriptor(wi_file_descriptor(file), wi_string_cstring(string), wi_string_length(string))) {
		wi_log_warn(WI_STR("Could not write the index: %s"), strerror(errno));
		
		wd_files_index_failed = true;
	}
}



static void wd_files_index_path(wi_string_t *path, wi_file_t *file, wi_string_t *pathprefix) {
	wi_pool_t				*pool;
	WI_FTS					*fts = NULL;
	WI_FTSENT				*p;
	wi_string_t				*filepath, *virtualpath, *resolvedpath, *newpathprefix, *birthtime, *mtime;
	wi_mutable_set_t		*set;
	wi_number_t				*number = NULL;
	wi_file_offset_t		size;
	wd_file_type_t			type;
	wd_files_fts_action_t	action;
	wi_fs_stat_t			sb;
	int						error;
	wi_uinteger_t			i = 0, pathlength;
	wi_boolean_t			alias, recurse;
	
	pool = wi_pool_init_with_debug(wi_pool_alloc(), false);

	if(++wd_files_index_level > WD_FILES_MAX_LEVEL) {
		wi_log_warn(WI_STR("Skipping index of %@: %s"),
			path, "Directory too deep");

		goto end;
	}

	fts = wd_files_fts_open(path, false);

	if(!fts) {
		wi_log_warn(WI_STR("Could not open %@: %s"),
			path, strerror(errno));
		
		if(wd_files_index_level == 1)
			wd_files_index_failed = true;

		goto end;
	}
	
	pathlength = wi_string_length(path);
	
	if(pathlength == 1)
		pathlength--;
	
	while(!wd_files_index_failed && (p = wi_fts_read(fts))) {
		if(++i % 100 == 0)
			wi_pool_drain(pool);
		
		/* a volume that is not mounted at the moment does not make the index useless */
		if(p->fts_level == 0 && wd_files_index_level == 1 && (p->fts_info == WI_FTS_NS || p->fts_info == WI_FTS_DNR)) {
			wi_log_warn(WI_STR("Could not open %@: %s"), path, strerror(p->fts_errno));
			
			wd_files_index_failed = true;
			
			break;
		}

		/* skip item? */
		action = wd_files_fts_action(p, &error);
		
		switch(action) {
			case WD_FILES_FTS_KEEP:
				break;
				
			case WD_FILES_FTS_IGNORE:
				continue;
				break;
				
			case WD_FILES_FTS_SKIP:
				wi_fts_set(fts, p, WI_FTS_SKIP);
				
				continue;
				break;
				
			case WD_FILES_FTS_ERROR:
				wi_log_warn(WI_STR("Skipping index of %s: %s"),
					p->fts_path, strerror(error));

				continue;
				break;
		}

		/* names like this would look like other records */
		if(strpbrk(p->fts_name, "\n" WD_FIELD_SEPARATOR_STR)) {
			wi_log_warn(WI_STR("Skipping index of %s: Unsupported characters in name"), p->fts_path);
			wi_fts_set(fts, p, WI_FTS_SKIP);
			
			continue;
		}

		/* create and resolve aliased path */
		filepath	= wi_string_with_cstring(p->fts_path);
		alias		= wi_fs_path_is_alias(filepath);
		
		if(alias)
			resolvedpath = wi_string_by_resolving_aliases_in_path(filepath);
		else
			resolvedpath = filepath;

		if(!wi_fs_stat_path(resolvedpath, &sb)) {
			if(!wi_fs_lstat_path(resolvedpath, &sb)) {
				wi_log_warn(WI_STR("Skipping index of %@: %m"), resolvedpath);
				wi_fts_set(fts, p, WI_FTS_SKIP);

				continue;
			}
		}
		
		/* track unique inodes */
		set = wi_dictionary_data_for_key(wd_files_index_dictionary, (void *) (intptr_t) sb.dev);
		
		if(!set) {
			set = wi_set_init_with_capacity(wi_mutable_set_alloc(), 1000, false);
			wi_mutable_dictionary_set_data_for_key(wd_files_index_dictionary, set, (void *) (intptr_t) sb.dev);
			wi_release(set);
		}
		
		number = wi_number_with_value(WI_NUMBER_INT64, &sb.ino);
		
		if(!wi_set_contains_data(set, number)) {
			wi_mutable_set_add_data(set, number);

			recurse = (alias && S_ISDIR(sb.mode));
			
			/* get file type & size */
			type = wd_files_type_with_stat(resolvedpath, &sb);

			switch(type) {
				case WD_FILE_TYPE_DROPBOX:
					size = 0;
					break;

				case WD_FILE_TYPE_DIR:
				case WD_FILE_TYPE_UPLOADS:
					size = wd_files_count_path(resolvedpath, false);
					break;

				case WD_FILE_TYPE_FILE:
				default:
					size = sb.size;
					break;
			}
			
			/* write file record */
			virtualpath		= wi_string_substring_from_index(filepath, pathlength);
			birthtime		= wi_time_interval_rfc3339_string(sb.birthtime);
			mtime			= wi_time_interval_rfc3339_string(sb.mtime);
			
			wd_files_index_write(file, wi_string_with_format(WI_STR("%#s%c%#@%#@%c%u%c%llu%c%#@%c%#@\n"),
								 p->fts_name,			WD_FIELD_SEPARATOR,
								 pathprefix,
								 virtualpath,			WD_FIELD_SEPARATOR,
								 type,					WD_FIELD_SEPARATOR,
								 size,					WD_FIELD_SEPARATOR,
								 birthtime,				WD_FIELD_SEPARATOR,
								 mtime));
			
			/* update count */
			if(S_ISDIR(sb.mode)) {
				wd_files_index_directories++;
			} else {
				wd_files_index_files++;
				wd_files_index_size += size;
				
				wd_newfiles_add_indexed_file(wi_string_with_format(WI_STR("%#@%@"), pathprefix, virtualpath), &sb);
			}
			
			/* skip files in drop boxes */
			if(type == WD_FILE_TYPE_DROPBOX) {
				wi_fts_set(fts, p, WI_FTS_SKIP);

				continue;
			}

			/* recurse into alias directory */
			if(recurse) {
				if(pathprefix)
					newpathprefix = wi_string_by_appending_path_component(pathprefix, wi_string_with_cstring(p->fts_path + pathlength + 1));
				else
					newpathprefix = wi_string_with_cstring(p->fts_path + pathlength);

				wd_files_index_path(resolvedpath, file, newpathprefix);
			}
		}
	}

end:
	wd_files_index_level--;
	
	if(fts)
		wi_fts_close(fts);
	
	wi_release(pool);
}



#pragma mark -

wd_file_type_t wd_files_type(wi_string_t *path) {
	wi_fs_stat_t	sb;
	
	if(!wi_fs_stat_path(path, &sb)) {
		wi_log_warn(WI_STR("Could not read type for %@: %m"), path);
		
		return WD_FILE_TYPE_FILE;
	}
	
	return wd_files_type_with_stat(path, &sb);
}



static wd_file_type_t wd_files_type_with_stat(wi_string_t *path, wi_fs_stat_t *sbp) {
	wi_string_t		*typepath, *string;
	wi_fs_stat_t	sb;
	wd_file_type_t	type;
	
	if(!S_ISDIR(sbp->mode))
		return WD_FILE_TYPE_FILE;
	
	typepath = wi_string_by_appending_path_component(path, WI_STR(WD_FILES_META_TYPE_PATH));
	
	if(!wi_fs_stat_path(typepath, &sb) || sb.size > 8)
		return WD_FILE_TYPE_DIR;
	
	string = wi_autorelease(wi_string_init_with_contents_of_file(wi_string_alloc(), typepath));
	
	if(!string)
		return WD_FILE_TYPE_DIR;
	
	type = wi_string_uint32(wi_string_by_deleting_surrounding_whitespace(string));
	
	if(type == WD_FILE_TYPE_FILE)
		type = WD_FILE_TYPE_DIR;
	
	return type;
}



wi_boolean_t wd_files_set_type(wi_string_t *path, wd_file_type_t type) {
	wi_string_t		*realpath, *metapath, *typepath;
	wi_boolean_t	was_dropbox;
	
	realpath	= wi_string_by_resolving_aliases_in_path(wd_files_real_path(path));
	metapath	= wi_string_by_appending_path_component(realpath, WI_STR(WD_FILES_META_PATH));
	typepath	= wi_string_by_appending_path_component(realpath, WI_STR(WD_FILES_META_TYPE_PATH));
	was_dropbox	= (wd_files_type(realpath) == WD_FILE_TYPE_DROPBOX);
	
	if(type != WD_FILE_TYPE_DIR) {
		if(!wi_fs_create_directory(metapath, 0777) && wi_error_code() != EEXIST) {
			wi_log_warn(WI_STR("Could not create %@: %m"), metapath);

			return false;
		}
		
		if(!wi_string_write_to_file(wi_string_with_format(WI_STR("%u\n"), type), typepath)) {
			wi_log_warn(WI_STR("Could not write to %@: %m"), typepath);
			
			return false;
		}
	} else {
		/* if resetting to regular directory, just remove type file */
		if(wi_fs_delete_path(typepath)) {
			/* clean up .wired (will fail unless empty) */
			(void) rmdir(wi_string_cstring(metapath));
		}
	}
	
	if(was_dropbox && type != WD_FILE_TYPE_DROPBOX)
		wd_files_add_new_files(path);
	else if(!was_dropbox && type == WD_FILE_TYPE_DROPBOX)
		wd_newfiles_delete(path);
	
	return true;
}



/* A file or those in a folder, which have come out of a drop box. Those that are still in one stay hidden. */
void wd_files_add_new_files(wi_string_t *path) {
	wi_pool_t				*pool;
	WI_FTS					*fts;
	WI_FTSENT				*p;
	wi_string_t				*realpath;
	wi_fs_stat_t			sb;
	wi_uinteger_t			pathlength;
	int						error;
	
	realpath	= wi_string_by_resolving_aliases_in_path(wd_files_real_path(path));
	pathlength	= wi_string_length(realpath);
	
	if(pathlength == 1)
		pathlength--;
	
	if(!wi_fs_stat_path(realpath, &sb) || !S_ISDIR(sb.mode)) {
		wd_newfiles_add(path);
		
		return;
	}
	
	if(wd_files_type(realpath) == WD_FILE_TYPE_DROPBOX || wd_files_path_is_dropbox(path))
		return;
	
	fts = wd_files_fts_open(realpath, false);
	
	if(!fts) {
		wi_log_warn(WI_STR("Could not open %@: %s"), realpath, strerror(errno));
		
		return;
	}
	
	pool = wi_pool_init(wi_pool_alloc());
	
	while((p = wi_fts_read(fts))) {
		wi_pool_drain(pool);
		
		switch(wd_files_fts_action(p, &error)) {
			case WD_FILES_FTS_KEEP:
				if(p->fts_info == WI_FTS_D) {
					if(wd_files_type(wi_string_with_cstring(p->fts_path)) == WD_FILE_TYPE_DROPBOX)
						wi_fts_set(fts, p, WI_FTS_SKIP);
				} else if(!wi_string_has_suffix(wi_string_with_cstring(p->fts_name), WI_STR("." WD_TRANSFERS_PARTIAL_EXTENSION))) {
					wd_newfiles_add(wi_string_by_appending_path_component(path,
						wi_string_with_cstring(p->fts_path + pathlength + 1)));
				}
				break;
			
			case WD_FILES_FTS_IGNORE:
				break;
			
			case WD_FILES_FTS_SKIP:
				wi_fts_set(fts, p, WI_FTS_SKIP);
				break;
			
			case WD_FILES_FTS_ERROR:
				wi_log_warn(WI_STR("Skipping %s: %s"), p->fts_path, strerror(error));
				break;
		}
	}
	
	wi_fts_close(fts);
	wi_release(pool);
}



#pragma mark -

wi_string_t * wd_files_comment(wi_string_t *path) {
	wi_enumerator_t	*enumerator;
	wi_array_t		*comments;
#ifdef HAVE_CORESERVICES_CORESERVICES_H
	wi_string_t		*realpath;
#endif
	wi_string_t		*name, *dirpath, *realdirpath, *commentpath;
	wi_string_t		*string, *eachname, *eachcomment;

	name		= wi_string_last_path_component(path);
	dirpath		= wi_string_by_deleting_last_path_component(path);
	realdirpath = wi_string_by_resolving_aliases_in_path(wd_files_real_path(dirpath));
	commentpath	= wi_string_by_appending_path_component(realdirpath, WI_STR(WD_FILES_META_COMMENTS_PATH));
	comments	= wd_files_comments_at_path(commentpath);
	
	if(!comments)
		return NULL;
	
	enumerator = wi_array_data_enumerator(comments);

	while((string = wi_enumerator_next_data(enumerator))) {
		if(wd_files_read_comment(string, &eachname, &eachcomment) && wi_is_equal(name, eachname))
			return eachcomment;
	}
	
#ifdef HAVE_CORESERVICES_CORESERVICES_H
	/* the administrator may have commented files in the Finder */
	realpath = wi_string_by_resolving_aliases_in_path(wd_files_real_path(path));
	
	return wi_fs_finder_comment_for_path(realpath);
#else
	return NULL;
#endif
}



wi_boolean_t wd_files_set_comment(wi_string_t *path, wi_string_t *comment) {
	wi_enumerator_t			*enumerator;
	wi_array_t				*old_comments;
	wi_mutable_string_t		*comments;
	wi_string_t				*name, *dirpath, *realdirpath, *metapath, *commentpath;
	wi_string_t				*string, *eachname, *eachcomment;
	wi_boolean_t			result = true;
	
	name		= wi_string_last_path_component(path);
	dirpath		= wi_string_by_deleting_last_path_component(path);
	realdirpath = wi_string_by_resolving_aliases_in_path(wd_files_real_path(dirpath));
	metapath	= wi_string_by_appending_path_component(realdirpath, WI_STR(WD_FILES_META_PATH));
	commentpath	= wi_string_by_appending_path_component(realdirpath, WI_STR(WD_FILES_META_COMMENTS_PATH));
	comments	= wi_mutable_string();
	
	/* a separator would damage the comments of other files */
	if(comment)
		comment = wd_storage_replace_separator(comment, WI_STR(WD_FILES_COMMENT_SEPARATOR));
	
	if(comment && wi_string_contains_string(name, WI_STR(WD_FILES_COMMENT_SEPARATOR), 0))
		return false;
	
	/* also covers the folder, which is removed with its last comment */
	wi_lock_lock(wd_files_comments_lock);
	
	old_comments = wd_files_comments_at_path(commentpath);
	
	/* writing now would lose the comments of all other files */
	if(!old_comments) {
		wi_lock_unlock(wd_files_comments_lock);
		
		return false;
	}
	
	if(comment && wi_string_length(comment) > 0) {
		if(!wi_fs_create_directory(metapath, 0777) && wi_error_code() != EEXIST) {
			wi_log_warn(WI_STR("Could not create %@: %m"), metapath);
			
			wi_lock_unlock(wd_files_comments_lock);
			
			return false;
		}
		
		wi_mutable_string_append_format(comments, WI_STR("%#@%s%#@%s"),
										name,		WD_FILES_COMMENT_FIELD_SEPARATOR,
										comment,	WD_FILES_COMMENT_SEPARATOR);
	}
	
	enumerator = wi_array_data_enumerator(old_comments);
	
	while((string = wi_enumerator_next_data(enumerator))) {
		if(wd_files_read_comment(string, &eachname, &eachcomment) && !wi_is_equal(name, eachname))
			wi_mutable_string_append_format(comments, WI_STR("%@%s"), string, WD_FILES_COMMENT_SEPARATOR);
	}
	
	if(wi_string_length(comments) > 0) {
		result = wd_storage_write_file(commentpath, comments, 0644);
	}
	else if(wi_fs_path_exists(commentpath, NULL) && wi_fs_delete_path(commentpath)) {
		/* clean up .wired (will fail unless empty) */
		(void) rmdir(wi_string_cstring(metapath));
	}
	
	wi_lock_unlock(wd_files_comments_lock);
	
	return result;
}



static void wd_files_clear_comment(wi_string_t *path) {
	wd_files_set_comment(path, NULL);
}



void wd_files_move_comment(wi_string_t *frompath, wi_string_t *topath) {
	wi_string_t		*comment;
	
	comment = wd_files_comment(frompath);
	
	if(comment && wd_files_set_comment(topath, comment))
		wd_files_set_comment(frompath, NULL);
}



/* Returns NULL if there are comments but they can't be read */
static wi_array_t * wd_files_comments_at_path(wi_string_t *path) {
	wi_string_t		*contents;
	
	if(wd_storage_is_missing(path))
		return wi_array();
	
	contents = wd_storage_read_file(path);
	
	return contents
		? wi_string_components_separated_by_string(contents, WI_STR(WD_FILES_COMMENT_SEPARATOR))
		: NULL;
}



static wi_boolean_t wd_files_read_comment(wi_string_t *string, wi_string_t **name, wi_string_t **comment) {
	wi_array_t		*array;
	
	array = wi_string_components_separated_by_string(string, WI_STR(WD_FILES_COMMENT_FIELD_SEPARATOR));

	if(wi_array_count(array) != 2)
		return false;
	
	*name		= WI_ARRAY(array, 0);
	*comment	= WI_ARRAY(array, 1);
	
	return true;
}



#pragma mark -

/*
	The path of a client is relative to the folder of its account. It must not go up from there or name the metadata of
	the server. Everything that it reaches from there, also through links, is what the administrator put there.
*/

wi_boolean_t wd_files_path_is_valid(wi_string_t *path) {
	wi_enumerator_t		*enumerator;
	wi_string_t			*component;
	
	enumerator = wi_array_data_enumerator(wi_string_components_separated_by_string(path, WI_STR("/")));
	
	while((component = wi_enumerator_next_data(enumerator))) {
		if(wi_is_equal(component, WI_STR("..")) ||
		   wd_files_name_is_metadata(wi_string_cstring(component)) ||
		   wd_files_name_has_control_characters(component))
			return false;
	}
	
	return true;
}



/* Starts with a slash and has no empty components, and "~" has no meaning */
wi_string_t * wd_files_canonical_path(wi_string_t *path) {
	return wi_string_by_normalizing_path(wi_string_with_format(WI_STR("/%#@"), path));
}



wi_boolean_t wd_files_path_is_inside(wi_string_t *path, wi_string_t *folder) {
	path	= wd_files_canonical_path(path);
	folder	= wd_files_canonical_path(folder);
	
	return (wi_is_equal(folder, WI_STR("/")) ||
			wi_is_equal(path, folder) ||
			wi_string_has_prefix(path, wi_string_with_format(WI_STR("%@/"), folder)));
}



/* File systems may ignore the case and, like HFS+, invisible characters */
/* Whether the settings leave it, or a folder that it is in, out of all lists */
wi_boolean_t wd_files_path_is_hidden(wi_string_t *path) {
	wi_mutable_string_t		*realpath;
	wi_string_t				*name;
	wi_array_t				*array;
	wi_uinteger_t			i, count;
	
	realpath	= wi_autorelease(wi_mutable_copy(wi_string_by_resolving_aliases_in_path(wd_files_real_path(WI_STR("/")))));
	array		= wi_string_path_components(path);
	count		= wi_array_count(array);
	
	for(i = 0; i < count; i++) {
		name = WI_ARRAY(array, i);
		
		if(wi_is_equal(name, WI_STR("/")))
			continue;
		
		wi_mutable_string_append_path_component(realpath, name);
		
		if(wd_files_name_is_hidden(wi_string_cstring(name), wi_string_cstring(realpath)))
			return true;
		
		wi_mutable_string_resolve_aliases_in_path(realpath);
	}
	
	return false;
}



static wi_boolean_t wd_files_name_is_hidden(const char *name, const char *path) {
	return ((name[0] == '.' && !wd_settings->showdotfiles) ||
			(wd_settings->ignoreexpression && wi_regexp_matches_cstring(wd_settings->ignoreexpression, name)) ||
			(!wd_settings->showinvisiblefiles && wi_fs_cpath_is_invisible(path)));
}



static wi_boolean_t wd_files_name_is_metadata(const char *name) {
	static const char		metadata[] = WD_FILES_META_PATH;
	const unsigned char		*p = (const unsigned char *) name;
	wi_uinteger_t			i = 0;
	
	while(*p) {
		if((p[0] == 0xE2 && p[1] == 0x80 && ((p[2] >= 0x8C && p[2] <= 0x8F) || (p[2] >= 0xAA && p[2] <= 0xAE))) ||
		   (p[0] == 0xE2 && p[1] == 0x81 && (p[2] >= 0xAA && p[2] <= 0xAF)) ||
		   (p[0] == 0xEF && p[1] == 0xBB && p[2] == 0xBF)) {
			p += 3;
		} else {
			if(i == sizeof(metadata) - 1 || tolower(*p) != metadata[i])
				return false;
			
			p++;
			i++;
		}
	}
	
	return (i == sizeof(metadata) - 1);
}



/*
	The index, the comments and the messages to clients use these characters as separators. A "._" file holds the
	attributes of another file on volumes without their own, so it could turn that file into an alias.
*/

wi_boolean_t wd_files_name_can_be_created(wi_string_t *name) {
	return (!wi_string_has_prefix(name, WI_STR("._")) && !wd_files_name_has_control_characters(name));
}



/* They separate fields in messages and files, and lines in the log. The Finder uses one for custom icons. */
static wi_boolean_t wd_files_name_has_control_characters(wi_string_t *name) {
	return (!wi_is_equal(name, WI_STR("Icon\r")) && !wi_is_equal(name, wd_storage_printable_string(name)));
}



wi_boolean_t wd_files_path_is_dropbox(wi_string_t *path) {
	return wd_files_path_in_folder_is_dropbox(wd_files_real_path(WI_STR("/")), path);
}



/* The same for a path that another user sees, whose account can have another folder */
wi_boolean_t wd_files_path_of_user_is_dropbox(wd_user_t *user, wi_string_t *path) {
	return wd_files_path_in_folder_is_dropbox(wd_settings->files, wd_files_server_path(wd_user_account(user), path));
}



static wi_boolean_t wd_files_path_in_folder_is_dropbox(wi_string_t *folder, wi_string_t *path) {
	wi_mutable_string_t		*realpath;
	wi_string_t				*dirpath;
	wi_array_t				*array;
	wi_uinteger_t			i, count;
	
	realpath	= wi_autorelease(wi_mutable_copy(wi_string_by_resolving_aliases_in_path(folder)));
	dirpath		= wi_string_by_deleting_last_path_component(path);
	array		= wi_string_path_components(dirpath);
	count		= wi_array_count(array);
	
	for(i = 0; i < count; i++) {
		wi_mutable_string_append_path_component(realpath, WI_ARRAY(array, i));
		wi_mutable_string_resolve_aliases_in_path(realpath);
		
		if(wd_files_type(realpath) == WD_FILE_TYPE_DROPBOX)
			return true;
	}
	
	return false;
}



/* What is a path for a user with this account, as a path in the folder of all files */
wi_string_t * wd_files_server_path(wd_account_t *account, wi_string_t *path) {
	if(!account || !account->files)
		return wi_string_by_normalizing_path(path);
	
	return wi_string_by_normalizing_path(wi_string_with_format(WI_STR("/%@/%@"), account->files, path));
}



wi_string_t * wd_files_real_path(wi_string_t *path) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_string_t		*realpath;
	wd_account_t	*account;
	
	account = user ? wd_user_account(user) : NULL;
	
	if(account && account->files)
		realpath = wi_string_with_format(WI_STR("%@/%@/%@"), wd_settings->files, account->files, path);
	else
		realpath = wi_string_with_format(WI_STR("%@/%@"), wd_settings->files, path);
	
	return wi_string_by_normalizing_path(realpath);
}



wi_boolean_t wd_files_name_matches_query(wi_string_t *name, wi_string_t *query, wi_boolean_t index) {
#ifdef HAVE_CORESERVICES_CORESERVICES_H
	CFMutableStringRef		nameString;
	CFStringRef				queryString;
	CFRange					range;
	wi_boolean_t			matches;
	
	queryString = CFStringCreateWithCString(NULL, wi_string_cstring(query), kCFStringEncodingUTF8);
	
	/* not UTF-8 */
	if(!queryString)
		return false;
	
	nameString = CFStringCreateMutable(NULL, 0);
	CFStringAppendCString(nameString, wi_string_cstring(name), kCFStringEncodingUTF8);
	CFStringNormalize(nameString, kCFStringNormalizationFormC);
	
	if(index)
		range = CFRangeMake(0, CFStringFind(nameString, CFSTR(WD_FIELD_SEPARATOR_STR), 0).location);
	else
		range = CFRangeMake(0, CFStringGetLength(nameString));
	
	if(range.length == kCFNotFound)
		matches = false;
	else
		matches = CFStringFindWithOptions(nameString, queryString, range, kCFCompareCaseInsensitive, NULL);

	CFRelease(nameString);
	CFRelease(queryString);
	
	return matches;
#else
	uint8_t					*foldedName, *foldedQuery;
	size_t					nameLength, queryLength;
	wi_uinteger_t			length;
	wi_boolean_t			matches;
	
	length = index ? wi_string_index_of_char(name, WD_FIELD_SEPARATOR, 0) : wi_string_length(name);
	
	if(length == WI_NOT_FOUND || wi_string_length(query) == 0)
		return false;
	
	/* these are NULL for text that is not UTF-8 */
	foldedName	= u8_casefold((const uint8_t *) wi_string_cstring(name), length, NULL, UNINORM_NFC, NULL, &nameLength);
	foldedQuery	= u8_casefold((const uint8_t *) wi_string_cstring(query), wi_string_length(query), NULL, UNINORM_NFC, NULL, &queryLength);
	matches		= (foldedName && foldedQuery && memmem(foldedName, nameLength, foldedQuery, queryLength));
	
	free(foldedName);
	free(foldedQuery);
	
	return matches;
#endif
}



#pragma mark -

static WI_FTS * wd_files_fts_open(wi_string_t *path, wi_boolean_t sorted) {
	WI_FTS		*fts;
	char		*paths[2];
	int			options;
	
	paths[0] = (char *) wi_string_cstring(path);
	paths[1] = NULL;

	options = WI_FTS_NOSTAT | WI_FTS_LOGICAL;
	errno = 0;
	fts = wi_fts_open(paths, options, sorted ? wd_files_fts_namecmp : NULL);
	
	if(fts && errno != 0) {
		wi_fts_close(fts);
		
		fts = NULL;
	}
	
	return fts;
}



static wd_files_fts_action_t wd_files_fts_action(WI_FTSENT *p, int *err) {
	/* skip root */
	if(p->fts_level == 0)
		return WD_FILES_FTS_IGNORE;

	/* skip when level reached */
	if(p->fts_level > WD_FILES_MAX_LEVEL)
		return WD_FILES_FTS_SKIP;
		
	/* skip fts errors */
	switch(p->fts_info) {
		case WI_FTS_DC:
			*err = ELOOP;
			
			return WD_FILES_FTS_ERROR;
			break;

		case WI_FTS_DP:
			return WD_FILES_FTS_SKIP;
			break;

		case WI_FTS_DNR:
		case WI_FTS_ERR:
			*err = p->fts_errno;
			
			return WD_FILES_FTS_ERROR;
			break;
	}

	if(wd_files_name_is_metadata(p->fts_name) || wd_files_name_is_hidden(p->fts_name, p->fts_path))
		return WD_FILES_FTS_SKIP;
	
	return WD_FILES_FTS_KEEP;
}



static int wd_files_fts_namecmp(const WI_FTSENT **a, const WI_FTSENT **b) {
	return strcasecmp((*a)->fts_name, (*b)->fts_name);
}



#pragma mark -

wi_string_t * wd_files_string_for_bytes(wi_file_offset_t bytes) {
	double						kb, mb, gb, tb, pb;

	if(bytes < 1024)
		return wi_string_with_format(WI_STR("%llu bytes"), bytes);

	kb = (double) bytes / 1024.0;

	if(kb < 1024.0)
		return wi_string_with_format(WI_STR("%.1f KB"), kb);

	mb = (double) kb / 1024.0;

	if(mb < 1024.0)
		return wi_string_with_format(WI_STR("%.1f MB"), mb);

	gb = (double) mb / 1024.0;

	if(gb < 1024.0)
		return wi_string_with_format(WI_STR("%.1f GB"), gb);

	tb = (double) gb / 1024.0;

	if(tb < 1024.0)
		return wi_string_with_format(WI_STR("%.1f TB"), tb);

	pb = (double) tb / 1024.0;

	if(pb < 1024.0)
		return wi_string_with_format(WI_STR("%.1f PB"), pb);

	return NULL;
}
