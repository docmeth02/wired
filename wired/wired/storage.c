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

#include <sys/file.h>
#include <sys/param.h>
#include <sys/stat.h>
#include <errno.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <wired/wired.h>

#include "storage.h"

/* This file is also part of trackerd, so it must not depend on other parts of wired */

#define WD_STORAGE_LOCK_TIMEOUT		5.0


static wi_boolean_t				wd_storage_resolve_link(wi_string_t *, char *, size_t);
static wi_boolean_t				wd_storage_resolve_folder(wi_string_t *, char *, size_t);
static ssize_t					wd_storage_read_block(int, char *, size_t);


/* False for a link that leads nowhere, so that nothing gets created in its place */
wi_boolean_t wd_storage_is_missing(wi_string_t *path) {
	wi_fs_stat_t	sb;
	
	return (!wi_fs_lstat_path(path, &sb) && wi_error_code() == ENOENT);
}



/* Unlike wi_string_init_with_contents_of_file(), distinguishes an unreadable file (NULL) from an empty one */
wi_string_t * wd_storage_read_file(wi_string_t *path) {
	wi_mutable_string_t		*string;
	char					buffer[WI_FILE_BUFFER_SIZE];
	ssize_t					bytes;
	int						fd;
	
	fd = open(wi_string_cstring(path), O_RDONLY | O_CLOEXEC);
	
	if(fd < 0) {
		wi_log_error(WI_STR("Could not open %@: %s"), path, strerror(errno));
		
		return NULL;
	}
	
	string = wi_mutable_string();
	
	while((bytes = read(fd, buffer, sizeof(buffer))) > 0)
		wi_mutable_string_append_bytes(string, buffer, bytes);
	
	if(bytes < 0) {
		wi_log_error(WI_STR("Could not read %@: %s"), path, strerror(errno));
		string = NULL;
	}
	
	close(fd);
	
	return string;
}



/* For the files of accounts. Editors on Windows can end lines with two characters, which would be a part of the last field. */
wi_string_t * wd_storage_read_accounts(wi_string_t *path) {
	wi_string_t		*contents = wd_storage_read_file(path);
	
#ifdef _WIN32
	if(contents)
		contents = wi_string_by_replacing_string_with_string(contents, WI_STR("\r\n"), WI_STR("\n"), 0);
#endif
	
	return contents;
}



/* For the ban list, which every connection reads: a missing file is an empty list, and any other error is logged only
   once, until the file can be read again or a reload brings another path */
wi_file_t * wd_storage_open_list(wi_string_t *path) {
	static wi_string_t		*_Atomic failed_path;
	wi_file_t				*file;
	wi_boolean_t			is_directory = false;
	int						error;
	
	file = wi_file_for_reading(path);
	
	/* a folder can be opened, but not read */
	if(file && !(wi_fs_path_exists(path, &is_directory) && is_directory)) {
		failed_path = NULL;
		
		return file;
	}
	
	error = file ? EISDIR : wi_error_code();
	
	if(wd_storage_is_missing(path))
		failed_path = NULL;
	else if(atomic_exchange(&failed_path, path) != path)
		wi_log_error(WI_STR("Could not read %@: %s"), path, strerror(error));
	
	return NULL;
}



wi_boolean_t wd_storage_write_file(wi_string_t *path, wi_string_t *contents, uint32_t mode) {
	return wd_storage_write_bytes(path, wi_string_cstring(contents), wi_string_length(contents), mode);
}



/* Readers see either the old or the new contents, and so does the disk after a crash */
wi_boolean_t wd_storage_write_bytes(wi_string_t *path, const void *bytes, size_t length, uint32_t mode) {
	wi_string_t		*temporary;
	
	temporary = wd_storage_prepare_file(path, bytes, length, mode);
	
	return (temporary && wd_storage_commit_file(path, temporary));
}



/* Writes everything to a temporary file, so that hardly anything can go wrong when it replaces the other one. Returns its
   path, for wd_storage_commit_file() or wd_storage_discard_file(). */
wi_string_t * wd_storage_prepare_file(wi_string_t *path, const void *bytes, size_t length, uint32_t mode) {
	struct stat		sb;
	char			target[MAXPATHLEN], temporary[MAXPATHLEN];
	int				fd;
	wi_boolean_t	exists, result;
	
	if(!wd_storage_resolve_link(path, target, sizeof(target))) {
		wi_log_error(WI_STR("Could not write to %@: %s"), path, strerror(errno));
		
		return NULL;
	}
	
	exists = (stat(target, &sb) == 0);
	
	if(snprintf(temporary, sizeof(temporary), "%s.XXXXXX", target) >= (int) sizeof(temporary)) {
		wi_log_error(WI_STR("Could not write to %@: %s"), path, strerror(ENAMETOOLONG));
		
		return NULL;
	}
	
	fd = mkstemp(temporary);
	
	if(fd < 0) {
		wi_log_error(WI_STR("Could not create a file next to %@: %s"), path, strerror(errno));
		
		return NULL;
	}
	
	/* only root can keep a different owner, but others their groups: whoever changed the file as a member still can */
	if(exists && fchown(fd, sb.st_uid, sb.st_gid) < 0 && fchown(fd, -1, sb.st_gid) < 0 && geteuid() == 0)
		wi_log_warn(WI_STR("Could not keep the owner of %@: %s"), path, strerror(errno));
	
	result = (wd_storage_write_descriptor(fd, bytes, length) &&
			  fchmod(fd, mode) == 0 &&
			  fsync(fd) == 0);
	
	if(!result) {
		wi_log_error(WI_STR("Could not write to %@: %s"), path, strerror(errno));
		
		unlink(temporary);
	}
	
	close(fd);
	
	return result ? wi_string_with_cstring(temporary) : NULL;
}



wi_boolean_t wd_storage_commit_file(wi_string_t *path, wi_string_t *temporary) {
	char			target[MAXPATHLEN];
	
	if(!wd_storage_resolve_link(path, target, sizeof(target)) || rename(wi_string_cstring(temporary), target) < 0) {
		wi_log_error(WI_STR("Could not write to %@: %s"), path, strerror(errno));
		
		wd_storage_discard_file(temporary);
		
		return false;
	}
	
	return true;
}



void wd_storage_discard_file(wi_string_t *temporary) {
	unlink(wi_string_cstring(temporary));
}




/* So that new files are still there after a crash of the system. Some volumes can't do this. */
void wd_storage_sync_folder(wi_string_t *path) {
	int		fd;
	
	fd = open(wi_string_cstring(path), O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	
	if(fd >= 0) {
		(void) fsync(fd);
		close(fd);
	}
}



/* After it was renamed or created */
void wd_storage_sync_folder_of_file(wi_string_t *path) {
	char	folder[MAXPATHLEN];
	
	if(wd_storage_resolve_folder(path, folder, sizeof(folder)))
		wd_storage_sync_folder(wi_string_with_cstring(folder));
}



/* Where links lead to, or NULL */
wi_string_t * wd_storage_resolved_path(wi_string_t *path) {
	char		target[MAXPATHLEN];
	
	return wd_storage_resolve_link(path, target, sizeof(target)) ? wi_string_with_cstring(target) : NULL;
}



/* Write protection counts for root as well. A file on another volume than its folder is mounted there, as in a container,
   and nothing can take its place. The new file would belong to this user, so one of somebody else stays as it is. */
wi_boolean_t wd_storage_can_replace_file(wi_string_t *path) {
	struct stat		sb, folder_sb;
	char			target[MAXPATHLEN], folder[MAXPATHLEN];
	
	return (wd_storage_resolve_link(path, target, sizeof(target)) && wd_storage_resolve_folder(path, folder, sizeof(folder)) &&
			stat(target, &sb) == 0 && stat(folder, &folder_sb) == 0 &&
			S_ISREG(sb.st_mode) && (sb.st_mode & (S_IWUSR | S_IWGRP | S_IWOTH)) && (folder_sb.st_mode & (S_IWUSR | S_IWGRP | S_IWOTH)) &&
			sb.st_dev == folder_sb.st_dev && (sb.st_uid == geteuid() || geteuid() == 0) &&
			faccessat(AT_FDCWD, target, W_OK, AT_EACCESS) == 0 && faccessat(AT_FDCWD, folder, W_OK, AT_EACCESS) == 0);
}


/* Other programs that change the same files, like Wired Classic Server.app, lock the folder as well. The lock belongs to the
   descriptor, so a thread must not lock a folder twice. Returns false if the lock isn't available: then nothing in the
   folder may be changed. Where the file system has no locks, the descriptor is -1. */
wi_boolean_t wd_storage_lock_folder(wi_string_t *path, int *descriptor) {
	char				target[MAXPATHLEN];
	wi_time_interval_t	interval;
	int					fd = -1;
	
	*descriptor = -1;
	
	if(!wd_storage_resolve_folder(path, target, sizeof(target)))
		goto error;
	
#ifdef _WIN32
	/* only files can be locked there */
	if(wi_strlcat(target, "/.lock", sizeof(target)) >= sizeof(target)) {
		errno = ENAMETOOLONG;
		goto error;
	}
	
	fd = open(target, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
#else
	fd = open(target, O_RDONLY | O_CLOEXEC);
#endif
	
	if(fd < 0)
		goto error;
	
	interval = wi_monotonic_time_interval();
	
	while(flock(fd, LOCK_EX | LOCK_NB) < 0) {
		if(errno == ENOTSUP || errno == EOPNOTSUPP || errno == ENOSYS || errno == ENOLCK || errno == EINVAL) {
			close(fd);
			
			return true;
		}
		
		if((errno != EWOULDBLOCK && errno != EINTR) || wi_monotonic_time_interval() - interval > WD_STORAGE_LOCK_TIMEOUT)
			goto error;
		
		wi_thread_sleep(0.01);
	}
	
	*descriptor = fd;
	
	return true;

error:
	wi_log_error(WI_STR("Could not lock the folder of %@: %s"), path, strerror(errno));
	
	if(fd >= 0)
		close(fd);
	
	return false;
}



void wd_storage_unlock_folder(int fd) {
	if(fd >= 0)
		close(fd);
}



wi_boolean_t wd_storage_folder_is_same(wi_string_t *path1, wi_string_t *path2) {
	struct stat		sb1, sb2;
	char			target1[MAXPATHLEN], target2[MAXPATHLEN];
	
	return (wd_storage_resolve_folder(path1, target1, sizeof(target1)) &&
			wd_storage_resolve_folder(path2, target2, sizeof(target2)) &&
			stat(target1, &sb1) == 0 && stat(target2, &sb2) == 0 &&
			sb1.st_dev == sb2.st_dev && sb1.st_ino == sb2.st_ino);
}



/* A link must stay a link, so what gets replaced is the file it leads to. Unlike realpath(), also works if there is
   none yet. */
static wi_boolean_t wd_storage_resolve_link(wi_string_t *path, char *target, size_t size) {
	char		link[MAXPATHLEN], *slash;
	size_t		folder;
	ssize_t		length;
	int			i;
	
	if(wi_strlcpy(target, wi_string_cstring(path), size) >= size) {
		errno = ENAMETOOLONG;
		
		return false;
	}
	
	for(i = 0; i < MAXSYMLINKS; i++) {
		length = readlink(target, link, sizeof(link) - 1);
		
		/* not a link, or nothing there */
		if(length < 0)
			return true;
		
		link[length] = '\0';
		slash = strrchr(target, '/');
		folder = (link[0] != '/' && slash) ? (size_t) (slash - target) + 1 : 0;
		
		if(wi_strlcpy(target + folder, link, size - folder) >= size - folder) {
			errno = ENAMETOOLONG;
			
			return false;
		}
	}
	
	errno = ELOOP;
	
	return false;
}



/* The folder of the file that the path leads to */
static wi_boolean_t wd_storage_resolve_folder(wi_string_t *path, char *folder, size_t size) {
	char		*slash;
	
	if(!wd_storage_resolve_link(path, folder, size))
		return false;
	
	slash = strrchr(folder, '/');
	
	if(!slash)
		wi_strlcpy(folder, ".", size);
	else if(slash == folder)
		folder[1] = '\0';
	else
		*slash = '\0';
	
	return true;
}



/* On the disk when it returns, except for its name in the folder. Never replaces a file; if it fails, there is none, and errno
   is set. */
wi_boolean_t wd_storage_copy_file(wi_string_t *source, wi_string_t *path, mode_t mode) {
	char			buffer[65536];
	struct stat		sb, copy_sb;
	ssize_t			length = -1;
	int				in, out, error;
	
	in	= open(wi_string_cstring(source), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
	out	= (in >= 0) ? open(wi_string_cstring(path), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode) : -1;
	
	if(out >= 0) {
		while((length = read(in, buffer, sizeof(buffer))) > 0) {
			if(!wd_storage_write_descriptor(out, buffer, length)) {
				length = -1;
				
				break;
			}
		}
		
		if(length == 0 && (fsync(out) < 0 || fstat(in, &sb) < 0 || fstat(out, &copy_sb) < 0)) {
			length = -1;
		}
		else if(length == 0 && sb.st_size != copy_sb.st_size) {
			length = -1;
			errno = EIO;
		}
	}
	
	error = errno;
	
	if(in >= 0)
		close(in);
	
	if(out >= 0) {
		close(out);
		
		if(length < 0)
			unlink(wi_string_cstring(path));
	}
	
	errno = error;
	
	return (length == 0);
}



/* Whether both are files with the same content. False also if this can't be found out. */
wi_boolean_t wd_storage_files_are_equal(wi_string_t *path, wi_string_t *other_path) {
	char			buffer[16384], other_buffer[16384];
	struct stat		sb, other_sb;
	ssize_t			length, other_length;
	int				fd, other_fd;
	wi_boolean_t	equal;
	
	fd			= open(wi_string_cstring(path), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
	other_fd	= open(wi_string_cstring(other_path), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
	equal		= (fd >= 0 && other_fd >= 0 && fstat(fd, &sb) == 0 && fstat(other_fd, &other_sb) == 0 &&
				   S_ISREG(sb.st_mode) && S_ISREG(other_sb.st_mode) && sb.st_size == other_sb.st_size);
	
	while(equal) {
		length			= wd_storage_read_block(fd, buffer, sizeof(buffer));
		other_length	= wd_storage_read_block(other_fd, other_buffer, sizeof(other_buffer));
		equal			= (length >= 0 && length == other_length && memcmp(buffer, other_buffer, length) == 0);
		
		if(length == 0)
			break;
	}
	
	if(fd >= 0)
		close(fd);
	
	if(other_fd >= 0)
		close(other_fd);
	
	return equal;
}



/* Less than the size only at the end of the file */
static ssize_t wd_storage_read_block(int fd, char *buffer, size_t size) {
	size_t		length = 0;
	ssize_t		bytes;
	
	while(length < size) {
		bytes = read(fd, buffer + length, size - length);
		
		if(bytes < 0 && errno == EINTR)
			continue;
		
		if(bytes < 0)
			return -1;
		
		if(bytes == 0)
			break;
		
		length += bytes;
	}
	
	return length;
}



/* Sets errno if it fails; a part may have been written then */
wi_boolean_t wd_storage_write_descriptor(int fd, const char *bytes, size_t length) {
	ssize_t		written;
	
	while(length > 0) {
		written = write(fd, bytes, length);
		
		if(written < 0) {
			if(errno == EINTR)
				continue;
			
			return false;
		}
		
		bytes += written;
		length -= written;
	}
	
	return true;
}



#pragma mark -

/* The flat files separate fields with colons and records with newlines */
wi_boolean_t wd_storage_field_is_valid(wi_string_t *field) {
	const unsigned char		*p;
	
	if(!field)
		return true;
	
	for(p = (const unsigned char *) wi_string_cstring(field); *p; p++) {
		if(*p < 32 || *p == 127 || *p == ':')
			return false;
	}
	
	return true;
}



/* Replaces control characters, with which a client could forge lines in the log */
wi_string_t * wd_storage_printable_string(wi_string_t *string) {
	wi_mutable_data_t		*data;
	const char				*bytes = wi_string_cstring(string);
	wi_uinteger_t			i, length = wi_string_length(string);
	char					byte;
	
	data = wi_mutable_data();
	
	for(i = 0; i < length; i++) {
		byte = ((unsigned char) bytes[i] < 32 || bytes[i] == 127) ? ' ' : bytes[i];
		wi_mutable_data_append_bytes(data, &byte, 1);
	}
	
	return wi_string_with_data(data);
}



wi_string_t * wd_storage_replace_separator(wi_string_t *string, wi_string_t *separator) {
	return wi_array_components_joined_by_string(wi_string_components_separated_by_string(string, separator), WI_STR(" "));
}
