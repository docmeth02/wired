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

#include <sys/param.h>
#include <sys/stat.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <wired/wired.h>

#include "attachments.h"
#include "files.h"
#include "identities.h"
#include "settings.h"
#include "storage.h"
#include "text.h"

/* a file in the folder of the attachments, by which the server knows it again, whatever its name is */
#define WD_ATTACHMENTS_MARK				WD_FILES_META_PATH "/attachments"

/* bytes of the name of a picture in that of its file, which some volumes limit to 143 */
#define WD_ATTACHMENTS_NAME_LENGTH		110

/* attempts to create a file in a folder that may be deleted at the same time */
#define WD_ATTACHMENTS_TRIES			3


static wi_boolean_t						wd_attachments_prepare_folder(wi_string_t *);
static wi_boolean_t						wd_attachments_create_folder(wi_string_t *);
static wi_boolean_t						wd_attachments_folder_is_own(wi_string_t *);
static wi_boolean_t						wd_attachments_file_is_valid(wi_string_t *);
static wi_string_t *					wd_attachments_folder_of_file(wi_string_t *);
static void								wd_attachments_enumerate_folder(wi_string_t *, wd_attachments_func_t *);
static wi_boolean_t						wd_attachments_find_folder(const char *);


/* protects the folder while it is created, and the following */
static wi_lock_t						*wd_attachments_lock;

/* what the folder of this server is marked with, or NULL as long as this is unknown */
static wi_string_t						*_Atomic wd_attachments_mark;

/* one that belongs to somebody else, which is logged once */
static wi_string_t						*wd_attachments_refused_path;

static _Atomic uint64_t					wd_attachments_created_folders;


void wd_attachments_init(void) {
	wd_attachments_lock = wi_lock_init(wi_lock_alloc());
}



/* It stays the same as long as the server runs */
void wd_attachments_set_mark(wi_string_t *mark) {
	wi_lock_lock(wd_attachments_lock);
	
	if(!wd_attachments_mark)
		wd_attachments_mark = wi_retain(mark);
	
	wi_lock_unlock(wd_attachments_lock);
}



wi_boolean_t wd_attachments_are_enabled(void) {
	return wd_settings->attachments;
}



/* The folder has to be there before the first picture, or somebody else could take the name */
void wd_attachments_prepare(void) {
	if(wd_attachments_are_enabled()) {
		wi_lock_lock(wd_attachments_lock);
		wd_attachments_prepare_folder(wd_attachments_path(wd_settings->attachmentsfolder));
		wi_lock_unlock(wd_attachments_lock);
	}
}



#pragma mark -

/* Returns the path in the files area, or NULL if there is no file */
wi_string_t * wd_attachments_add(wi_string_t *source, uint64_t number, wi_string_t *name, wd_picture_type_t type) {
	wi_string_t		*file;
	struct tm		tm;
	time_t			now = time(NULL);
	char			month[16];
	wi_boolean_t	result;
	
	if(!wd_attachments_are_enabled())
		return NULL;
	
	wi_lock_lock(wd_attachments_lock);
	result = wd_attachments_prepare_folder(wd_attachments_path(wd_settings->attachmentsfolder));
	wi_lock_unlock(wd_attachments_lock);
	
	if(!result)
		return NULL;
	
	localtime_r(&now, &tm);
	strftime(month, sizeof(month), "%Y-%m", &tm);
	
	file = wi_string_with_format(WI_STR("%@/%s/%@"), wd_settings->attachmentsfolder, month, wd_attachments_file_name(number, name, type));
	
	return wd_attachments_create_file(source, file) ? file : NULL;
}



wi_boolean_t wd_attachments_create_file(wi_string_t *source, wi_string_t *file) {
	wi_string_t		*folder, *path;
	wi_uinteger_t	i;
	wi_boolean_t	result;
	
	folder	= wd_attachments_path(wi_string_by_deleting_last_path_component(file));
	path	= wd_attachments_path(file);
	
	/* somebody may delete the last file of the month in between, and the folder with it */
	for(i = 0, result = false; i < WD_ATTACHMENTS_TRIES && !result; i++) {
		if(mkdir(wi_string_cstring(folder), 0777) == 0)
			wd_storage_sync_folder(wi_string_by_deleting_last_path_component(folder));
		else if(errno != EEXIST)
			break;
		
		/* the same file takes no more space, but both can be on different volumes */
		result = (link(wi_string_cstring(source), wi_string_cstring(path)) == 0 ||
				  wd_storage_copy_file(source, path, 0666));
		
		if(!result && errno != ENOENT)
			break;
	}
	
	if(!result) {
		wi_log_error(WI_STR("Could not create %@: %s"), path, strerror(errno));
		
		return false;
	}
	
	/* a missing file would look like one that somebody has deleted */
	wd_storage_sync_folder(folder);
	
	return true;
}



/* Returns false with the reason if wd_attachments_remove() would fail, as far as this can be known before */
wi_boolean_t wd_attachments_can_remove(wi_string_t *file, wi_string_t **error) {
	wi_string_t		*path = wd_attachments_path(file);
	
	if(wd_attachments_state(file) != WD_ATTACHMENT_FOUND)
		return true;
	
	/* what the file permits does not matter, unless it is locked */
	if(faccessat(AT_FDCWD, wi_string_cstring(wi_string_by_deleting_last_path_component(path)), W_OK | X_OK, AT_EACCESS) == 0 &&
	   (faccessat(AT_FDCWD, wi_string_cstring(path), W_OK, AT_EACCESS) == 0 || errno != EPERM))
		return true;
	
	*error = wi_string_with_format(WI_STR("%@: %s"), path, strerror(errno));
	
	return false;
}



/* Returns false with what has failed if the file is still there. What is in a folder that is gone or that belongs to somebody
   else is not waited for, as it may never come back. */
wi_boolean_t wd_attachments_remove(wi_string_t *file, wi_string_t **error) {
	wi_string_t		*path = wd_attachments_path(file);
	
	if(wd_attachments_state(file) != WD_ATTACHMENT_FOUND)
		return true;
	
	if(unlink(wi_string_cstring(path)) < 0 && errno != ENOENT) {
		*error = wi_string_with_format(WI_STR("%@: %s"), path, strerror(errno));
		
		return false;
	}
	
	/* fails unless the month is empty */
	(void) rmdir(wi_string_cstring(wi_string_by_deleting_last_path_component(path)));
	
	return true;
}



wd_attachment_state_t wd_attachments_state(wi_string_t *file) {
	struct stat		sb;
	
	if(!wd_attachments_file_is_valid(file) || !wd_attachments_folder_is_own(wd_attachments_path(wd_attachments_folder_of_file(file))))
		return WD_ATTACHMENT_UNKNOWN;
	
	/* with any other error it may still be there */
	return (lstat(wi_string_cstring(wd_attachments_path(file)), &sb) < 0 && (errno == ENOENT || errno == ENOTDIR))
		? WD_ATTACHMENT_DELETED
		: WD_ATTACHMENT_FOUND;
}



/* Returns false if the files are not there */
wi_boolean_t wd_attachments_get_place(wd_attachments_place_t *place) {
	struct stat		sb;
	
	if(stat(wi_string_cstring(wd_settings->files), &sb) < 0)
		return false;
	
	place->device			= sb.st_dev;
	place->files			= sb.st_ino;
	place->created_folders	= wd_attachments_created_folders;
	
	return true;
}



/* Only those that have the name of one. The function can remove the file. */
void wd_attachments_enumerate(wd_attachments_func_t *function) {
	wi_string_t		*path = wd_attachments_path(wd_settings->attachmentsfolder);
	DIR				*directory;
	struct dirent	*entry;
	int				year, month, length;
	
	if(!wd_attachments_folder_is_own(path) || !(directory = opendir(wi_string_cstring(path))))
		return;
	
	while((entry = readdir(directory))) {
		if(sscanf(entry->d_name, "%4d-%2d%n", &year, &month, &length) == 2 && length == 7 && entry->d_name[length] == '\0') {
			wd_attachments_enumerate_folder(
				wi_string_with_format(WI_STR("%@/%s"), wd_settings->attachmentsfolder, entry->d_name), function);
		}
	}
	
	closedir(directory);
}



static void wd_attachments_enumerate_folder(wi_string_t *folder, wd_attachments_func_t *function) {
	wi_pool_t		*pool;
	wi_string_t		*path = wd_attachments_path(folder), *file;
	DIR				*directory;
	struct dirent	*entry;
	size_t			length;
	uint64_t		number;
	
	directory = opendir(wi_string_cstring(path));
	
	if(!directory)
		return;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	while((entry = readdir(directory))) {
		length = strspn(entry->d_name, "0123456789");
		
		if(length == 0 || entry->d_name[length] != '-' ||
		   !wd_text_parse_number(wi_string_cstring(wi_string_with_bytes(entry->d_name, length)), INT64_MAX, &number))
			continue;
		
		file = wi_string_with_format(WI_STR("%@/%s"), folder, entry->d_name);
		
		function(number, file, wd_attachments_path(file));
		
		wi_pool_drain(pool);
	}
	
	wi_release(pool);
	closedir(directory);
	
	(void) rmdir(wi_string_cstring(path));
}



#pragma mark -

/* Whether creating, moving or changing something there would change the attachments. What counts is the place and not the
   name: links can lead there, and some volumes know a file by several names. The last part of the path can be missing. With
   a link at the end, it is the link itself that counts, unless it is followed. */
wi_boolean_t wd_attachments_contain_path(wi_string_t *path, wi_boolean_t follow) {
	char			resolved[MAXPATHLEN];
	wi_string_t		*parent;
	struct stat		sb;
	
	if(!follow && lstat(wi_string_cstring(path), &sb) == 0 && S_ISLNK(sb.st_mode))
		path = wi_string_by_deleting_last_path_component(path);
	
	while(!realpath(wi_string_cstring(path), resolved)) {
		parent = wi_string_by_deleting_last_path_component(path);
		
		if(wi_string_length(parent) == 0 || wi_is_equal(parent, path))
			return false;
		
		path = parent;
	}
	
	return wd_attachments_find_folder(resolved);
}



/* Pictures and whole months can go, but not the folder itself */
wi_boolean_t wd_attachments_allow_deletion(wi_string_t *path) {
	wi_string_t		*parent = wi_string_by_deleting_last_path_component(path);
	
	if(!wd_attachments_contain_path(path, false))
		return true;
	
	return wd_attachments_contain_path(parent, true);
}



/* Whether it is this path, or one above it */
static wi_boolean_t wd_attachments_find_folder(const char *path) {
	char			folder[MAXPATHLEN], mark[MAXPATHLEN + sizeof(WD_ATTACHMENTS_MARK)];
	char			*separator;
	struct stat		sb;
	
	wi_strlcpy(folder, path, sizeof(folder));
	
	while(true) {
		snprintf(mark, sizeof(mark), "%s/%s", folder, WD_ATTACHMENTS_MARK);
		
		if(lstat(mark, &sb) == 0)
			return true;
		
		separator = strrchr(folder, '/');
		
		if(!separator || separator == folder)
			return false;
		
		*separator = '\0';
	}
}



#pragma mark -

/* The number comes first, so that no two are the same, whatever the volume takes for the same name */
wi_string_t * wd_attachments_file_name(uint64_t number, wi_string_t *name, wd_picture_type_t type) {
	wi_string_t		*extension;
	char			*string, *p;
	
	extension = wi_string_path_extension(name);
	
	if(wd_picture_type_has_extension(type, wi_string_cstring(extension)))
		name = wi_string_by_deleting_path_extension(name);
	
	string = strdup(wi_string_cstring(wd_text_by_cutting(name, WD_ATTACHMENTS_NAME_LENGTH)));
	
	for(p = string; *p; p++) {
		if((unsigned char) *p < 0x20 || *p == 0x7F || *p == '/' || *p == ':' || (p == string && *p == '.'))
			*p = '_';
	}
	
	name = wi_string_with_format(WI_STR("%llu-%s.%s"), number, *string ? string : "Picture", wd_picture_type_extension(type));
	
	free(string);
	
	return name;
}



/* On the disk */
wi_string_t * wd_attachments_path(wi_string_t *file) {
	return wi_string_with_format(WI_STR("%@/%@"), wd_settings->files, file);
}



/* The database can be from somebody else, and must not lead to files that this server has not created */
static wi_boolean_t wd_attachments_file_is_valid(wi_string_t *file) {
	return (strlen(wi_string_cstring(file)) == wi_string_length(file) &&
			!wi_array_contains_data(wi_string_components_separated_by_string(file, WI_STR("/")), WI_STR("..")));
}



/* Its first part */
static wi_string_t * wd_attachments_folder_of_file(wi_string_t *file) {
	return wi_array_first_data(wi_string_components_separated_by_string(file, WI_STR("/")));
}



/* Must be called with the lock held */
static wi_boolean_t wd_attachments_prepare_folder(wi_string_t *path) {
	struct stat		sb;
	
	if(!wd_attachments_mark)
		return false;
	
	if(lstat(wi_string_cstring(path), &sb) < 0) {
		if(errno == ENOENT && wd_attachments_create_folder(path))
			return true;
		
		wi_log_error(WI_STR("Could not create %@: %s"), path, strerror(errno));
		
		return false;
	}
	
	if(wd_attachments_folder_is_own(path))
		return true;
	
	if(!wi_is_equal(path, wd_attachments_refused_path)) {
		wi_release(wd_attachments_refused_path);
		wd_attachments_refused_path = wi_retain(path);
		
		wi_log_error(WI_STR("%@ exists already and was not created by this server: Pictures will not be among the files, "
							"unless \"attachments folder\" in the config is another name"), path);
	}
	
	return false;
}



/* It is complete when it gets its name */
static wi_boolean_t wd_attachments_create_folder(wi_string_t *path) {
	wi_string_t		*folder, *mark;
	wi_boolean_t	result;
	
	folder	= wd_attachments_path(wi_string_with_format(WI_STR(".attachments.%@"), wd_identity_random()));
	mark	= wi_string_by_appending_path_component(folder, WI_STR(WD_ATTACHMENTS_MARK));
	result	= (mkdir(wi_string_cstring(folder), 0777) == 0 &&
			  mkdir(wi_string_cstring(wi_string_by_deleting_last_path_component(mark)), 0777) == 0 &&
			  wd_storage_write_file(mark, wd_attachments_mark, 0644));
	
	if(result) {
		wd_storage_sync_folder(wi_string_by_deleting_last_path_component(mark));
		wd_storage_sync_folder(folder);
		
		/* before a file can be missing in it */
		wd_attachments_created_folders++;
		
		result = wi_fs_rename_path_without_replacing(folder, path);
		
		wd_storage_sync_folder(wd_settings->files);
	}
	
	if(!result)
		wi_fs_delete_path(folder);
	
	return result;
}



static wi_boolean_t wd_attachments_folder_is_own(wi_string_t *path) {
	wi_string_t		*mark = wi_string_by_appending_path_component(path, WI_STR(WD_ATTACHMENTS_MARK));
	char			buffer[64];
	struct stat		sb;
	ssize_t			length;
	int				fd;
	
	if(!wd_attachments_mark || lstat(wi_string_cstring(path), &sb) < 0 || !S_ISDIR(sb.st_mode))
		return false;
	
	fd = open(wi_string_cstring(mark), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
	
	if(fd < 0)
		return false;
	
	length = read(fd, buffer, sizeof(buffer));
	close(fd);
	
	return (length > 0 && wi_is_equal(wi_string_with_bytes(buffer, length), wd_attachments_mark));
}
