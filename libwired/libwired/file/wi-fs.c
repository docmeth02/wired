/* $Id$ */

/*
 *  Copyright (c) 2005-2009 Axel Andersson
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

#ifdef HAVE_CARBON_CARBON_H
#include <Carbon/Carbon.h>
#endif

#include <sys/param.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/mount.h>

#ifdef HAVE_SYS_ATTR_H
#include <sys/attr.h>
#endif

#ifdef HAVE_SYS_STATVFS_H
#include <sys/statvfs.h>
#endif

#ifdef HAVE_SYS_STATFS_H
#include <sys/statfs.h>
#endif

#include <stdlib.h>
#include <unistd.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <dirent.h>

#include <wired/wi-array.h>
#include <wired/wi-assert.h>
#include <wired/wi-byteorder.h>
#include <wired/wi-compat.h>
#include <wired/wi-digest.h>
#include <wired/wi-fts.h>
#include <wired/wi-lock.h>
#include <wired/wi-fs.h>
#include <wired/wi-pool.h>
#include <wired/wi-private.h>
#include <wired/wi-random.h>
#include <wired/wi-runtime.h>
#include <wired/wi-string.h>
#include <wired/wi-system.h>

#define _WI_FS_TEMPORARY_PATH_ATTEMPTS	100

#ifdef HAVE_CARBON_CARBON_H

struct _wi_fs_finderinfo {
    u_int32_t							length;
	u_int32_t							data[8];
};
typedef struct _wi_fs_finderinfo		_wi_fs_finderinfo_t;

#endif


#ifdef HAVE_CARBON_CARBON_H
static wi_boolean_t						_wi_fs_set_finder_info_for_cpath(wi_data_t *, const char *);
static wi_data_t *						_wi_fs_finder_info_for_cpath(const char *);
static wi_boolean_t						_wi_fs_set_finder_flags_for_cpath(uint16_t, const char *);
static int32_t							_wi_fs_finder_flags_for_cpath(const char *);
#endif

static wi_boolean_t						_wi_fs_delete_file(wi_string_t *, wi_fs_delete_path_callback_t *);
static wi_boolean_t						_wi_fs_delete_directory(wi_string_t *, wi_fs_delete_path_callback_t *);

static wi_boolean_t						_wi_fs_rename_path_over_placeholder(wi_string_t *, wi_string_t *);

static wi_boolean_t						_wi_fs_copy_file(wi_string_t *, wi_string_t *);
static wi_boolean_t						_wi_fs_copy_directory(wi_string_t *, wi_string_t *, wi_string_t *, wi_fs_copy_path_callback_t);
static wi_boolean_t						_wi_fs_write(int, const char *, size_t);

static wi_boolean_t						_wi_fs_stat_path(wi_string_t *, wi_fs_stat_t *, wi_boolean_t);


/* replaces each X at the end; the path does not exist yet, but another process could create it at any time */

wi_string_t * wi_fs_temporary_path_with_template(wi_string_t *template) {
	static const char		characters[] = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
	wi_mutable_string_t		*path;
	wi_string_t				*prefix;
	unsigned char			byte;
	wi_uinteger_t			i, length, attempt;
	
	length = wi_string_length(template);
	
	while(length > 0 && wi_string_character_at_index(template, length - 1) == 'X')
		length--;
	
	prefix = wi_string_substring_to_index(template, length);
	
	for(attempt = 0; attempt < _WI_FS_TEMPORARY_PATH_ATTEMPTS; attempt++) {
		path = wi_autorelease(wi_mutable_copy(prefix));
		
		for(i = length; i < wi_string_length(template); i++) {
			wi_random_get_bytes(&byte, sizeof(byte));
			wi_mutable_string_append_bytes(path, &characters[byte % (sizeof(characters) - 1)], 1);
		}
		
		if(!wi_fs_lstat_path(path, NULL)) {
			if(wi_error_domain() != WI_ERROR_DOMAIN_ERRNO || wi_error_code() != ENOENT)
				return NULL;
			
			wi_runtime_make_immutable(path);
			
			return path;
		}
	}
	
	wi_error_set_errno(EEXIST);
	
	return NULL;
}



#pragma mark -

wi_boolean_t wi_fs_create_directory(wi_string_t *path, uint32_t mode) {
	if(mkdir(wi_string_cstring(path), mode) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	return true;
}



wi_boolean_t wi_fs_change_directory(wi_string_t *path) {
	if(chdir(wi_string_cstring(path)) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	return true;
}



#pragma mark -

wi_boolean_t wi_fs_delete_path(wi_string_t *path) {
	return wi_fs_delete_path_with_callback(path, NULL);
}



wi_boolean_t wi_fs_delete_path_with_callback(wi_string_t *path, wi_fs_delete_path_callback_t *callback) {
	wi_fs_stat_t	sb;
	
	if(!wi_fs_lstat_path(path, &sb))
		return false;
	
	if(S_ISDIR(sb.mode))
		return _wi_fs_delete_directory(path, callback);
	else
		return _wi_fs_delete_file(path, callback);
}



static wi_boolean_t _wi_fs_delete_file(wi_string_t *path, wi_fs_delete_path_callback_t *callback) {
	if(unlink(wi_string_cstring(path)) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	} else {
		if(callback)
			(*callback)(path);
		
		return true;
	}
}



static wi_boolean_t _wi_fs_delete_directory(wi_string_t *path, wi_fs_delete_path_callback_t *callback) {
	WI_FTS			*fts;
	WI_FTSENT		*p;
	char			*paths[2];
	wi_boolean_t	result = true;
	int				err = 0;
	
	paths[0] = (char *) wi_string_cstring(path);
	paths[1] = NULL;
	
	/* delete symbolic links, not what they point to, and keep the working directory, which all threads share */
	fts = wi_fts_open(paths, WI_FTS_PHYSICAL | WI_FTS_NOCHDIR, NULL);

	if(!fts) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	while((p = wi_fts_read(fts))) {
		switch(p->fts_info) {
			case WI_FTS_NS:
			case WI_FTS_ERR:
			case WI_FTS_DNR:
				err = p->fts_errno;
				result = false;
				break;
				
			case WI_FTS_DC:
				err = ELOOP;
				
				result = false;
				break;

			case WI_FTS_D:
				break;

			case WI_FTS_DP:
				if(rmdir(p->fts_path) < 0) {
					err = errno;

					result = false;
				} else {
					if(callback)
						(*callback)(wi_string_with_cstring(p->fts_path));
				}
				break;

			default:
				if(unlink(p->fts_path) < 0) {
					err = errno;

					result = false;
				} else {
					if(callback)
						(*callback)(wi_string_with_cstring(p->fts_path));
				}
				break;
		}
	}
	
	wi_fts_close(fts);
	
	if(err > 0)
		wi_error_set_errno(err);

	return result;
}



wi_boolean_t wi_fs_clear_path(wi_string_t *path) {
	if(truncate(wi_string_cstring(path), 0) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	return true;
}



wi_boolean_t wi_fs_rename_path(wi_string_t *path, wi_string_t *newpath) {
	if(rename(wi_string_cstring(path), wi_string_cstring(newpath)) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	return true;
}



/* fails with EEXIST if something has the new name, even if that appears at the same time */

wi_boolean_t wi_fs_rename_path_without_replacing(wi_string_t *path, wi_string_t *newpath) {
#ifdef RENAME_EXCL
	if(renamex_np(wi_string_cstring(path), wi_string_cstring(newpath), RENAME_EXCL) == 0)
		return true;
	
	if(errno != ENOTSUP) {
		wi_error_set_errno(errno);
		
		return false;
	}
#endif
	
	return _wi_fs_rename_path_over_placeholder(path, newpath);
}



/* for file systems that can't do it in one step: only one process can create the placeholder */

static wi_boolean_t _wi_fs_rename_path_over_placeholder(wi_string_t *path, wi_string_t *newpath) {
	wi_fs_stat_t	sb;
	int				fd, err;
	
	if(!wi_fs_lstat_path(path, &sb))
		return false;
	
	if(S_ISDIR(sb.mode)) {
		if(!wi_fs_create_directory(newpath, 0700))
			return false;
	} else {
		fd = open(wi_string_cstring(newpath), O_WRONLY | O_CREAT | O_EXCL, 0600);
		
		if(fd < 0) {
			wi_error_set_errno(errno);
			
			return false;
		}
		
		close(fd);
	}
	
	if(rename(wi_string_cstring(path), wi_string_cstring(newpath)) < 0) {
		err = errno;
		
		if(S_ISDIR(sb.mode))
			rmdir(wi_string_cstring(newpath));
		else
			unlink(wi_string_cstring(newpath));
		
		wi_error_set_errno(err);
		
		return false;
	}
	
	return true;
}



wi_boolean_t wi_fs_symlink_path(wi_string_t *frompath, wi_string_t *topath) {
	if(symlink(wi_string_cstring(frompath), wi_string_cstring(topath)) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	return true;
}



wi_boolean_t wi_fs_copy_path(wi_string_t *frompath, wi_string_t *topath) {
	return wi_fs_copy_path_with_callback(frompath, topath, NULL);
}



/* the copy appears under its name when it is complete, and never replaces anything */

wi_boolean_t wi_fs_copy_path_with_callback(wi_string_t *frompath, wi_string_t *topath, wi_fs_copy_path_callback_t callback) {
	wi_string_t		*folder, *path;
	wi_fs_stat_t	sb;
	int				err;
	wi_boolean_t	result;
	
	if(!wi_fs_lstat_path(frompath, &sb))
		return false;
	
	if(wi_fs_lstat_path(topath, NULL)) {
		wi_error_set_errno(EEXIST);
		
		return false;
	}
	
	/* everything in this folder is ours and can be deleted */
	folder = wi_fs_temporary_path_with_template(wi_string_by_appending_path_component(
		wi_string_by_deleting_last_path_component(topath), WI_STR(".copy.XXXXXXXXXXXX")));
	
	if(!folder || !wi_fs_create_directory(folder, 0700))
		return false;
	
	path = wi_string_by_appending_path_component(folder, WI_STR("copy"));
	
	if(S_ISDIR(sb.mode)) {
		result = _wi_fs_copy_directory(frompath, path, topath, callback);
	} else {
		result = _wi_fs_copy_file(frompath, path);
		
		if(result && callback)
			(*callback)(frompath, topath);
	}
	
	if(result)
		result = wi_fs_rename_path_without_replacing(path, topath);
	
	err = wi_error_code();
	
	wi_fs_delete_path(folder);
	
	if(!result)
		wi_error_set_errno(err);
	
	return result;
}



static wi_boolean_t _wi_fs_copy_file(wi_string_t *frompath, wi_string_t *topath) {
	char			buffer[8192];
	ssize_t			bytes;
	int				fromfd, tofd = -1, err = 0;
	
	fromfd = open(wi_string_cstring(frompath), O_RDONLY, 0);
	
	if(fromfd >= 0)
		tofd = open(wi_string_cstring(topath), O_WRONLY | O_CREAT | O_EXCL, 0666);
	
	if(fromfd < 0 || tofd < 0)
		err = errno;
	
	while(err == 0) {
		bytes = read(fromfd, buffer, sizeof(buffer));
		
		if(bytes == 0)
			break;
		
		if(bytes < 0) {
			if(errno != EINTR)
				err = errno;
		}
		else if(!_wi_fs_write(tofd, buffer, bytes)) {
			err = errno;
		}
	}
	
	/* some file systems report only now that data could not be written */
	if(tofd >= 0 && close(tofd) < 0 && err == 0)
		err = errno;
	
	if(fromfd >= 0)
		close(fromfd);
	
	if(err != 0) {
		wi_error_set_errno(err);
		
		return false;
	}
	
	return true;
}



/* finalpath is where the copy at topath will be in the end, which is what the callback wants to know */

static wi_boolean_t _wi_fs_copy_directory(wi_string_t *frompath, wi_string_t *topath, wi_string_t *finalpath, wi_fs_copy_path_callback_t callback) {
	WI_FTS					*fts;
	WI_FTSENT				*p;
	wi_string_t				*path, *subpath, *newpath, *newfinalpath;
	char					*paths[2];
	wi_uinteger_t			pathlength;
	wi_boolean_t			result = true;

	paths[0] = (char *) wi_string_cstring(frompath);
	paths[1] = NULL;

	fts = wi_fts_open(paths, WI_FTS_LOGICAL | WI_FTS_NOSTAT, NULL);

	if(!fts) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	pathlength = wi_string_length(frompath);

	while(result) {
		p = wi_fts_read(fts);
		
		if(!p) {
			/* 0 at the end */
			if(errno != 0) {
				wi_error_set_errno(errno);
				result = false;
			}
			break;
		}
		
		path			= wi_string_init_with_cstring(wi_string_alloc(), p->fts_path);
		subpath			= wi_string_init_with_cstring(wi_string_alloc(), p->fts_path + pathlength);
		newpath			= wi_string_init_with_format(wi_string_alloc(), WI_STR("%@%@"), topath, subpath);
		newfinalpath	= wi_string_init_with_format(wi_string_alloc(), WI_STR("%@%@"), finalpath, subpath);

		switch(p->fts_info) {
			case WI_FTS_NS:
			case WI_FTS_ERR:
			case WI_FTS_DNR:
				wi_error_set_errno(p->fts_errno);
				result = false;
				break;
			
			case WI_FTS_DC:
				wi_error_set_errno(ELOOP);
				result = false;
				break;
			
			case WI_FTS_DP:
				break;
				
			default:
				if(p->fts_info == WI_FTS_D)
					result = wi_fs_create_directory(newpath, 0777);
				else
					result = _wi_fs_copy_file(path, newpath);
				
				if(result && callback)
					(*callback)(path, newfinalpath);
				break;
		}

		wi_release(newfinalpath);
		wi_release(newpath);
		wi_release(subpath);
		wi_release(path);
	}

	wi_fts_close(fts);
	
	return result;
}



/* sets errno if it fails */

static wi_boolean_t _wi_fs_write(int fd, const char *buffer, size_t length) {
	ssize_t		bytes;
	
	while(length > 0) {
		bytes = write(fd, buffer, length);
		
		if(bytes < 0) {
			if(errno == EINTR)
				continue;
			
			return false;
		}
		
		buffer += bytes;
		length -= bytes;
	}
	
	return true;
}



wi_boolean_t wi_fs_set_mode_for_path(wi_string_t *path, uint32_t mode) {
	if(chmod(wi_string_cstring(path), mode) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	return true;
}



#pragma mark -

static wi_boolean_t _wi_fs_stat_path(wi_string_t *path, wi_fs_stat_t *sp, wi_boolean_t link) {
#if defined(HAVE_STAT64) && !defined(_DARWIN_FEATURE_64_BIT_INODE)
	struct stat64		sb;
	
	if((link && lstat64(wi_string_cstring(path), &sb) < 0) ||
	   (!link && stat64(wi_string_cstring(path), &sb) < 0)) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	if(sp) {
		sp->dev			= sb.st_dev;
		sp->ino			= sb.st_ino;
		sp->mode		= sb.st_mode;
		sp->nlink		= sb.st_nlink;
		sp->uid			= sb.st_uid;
		sp->gid			= sb.st_gid;
		sp->rdev		= sb.st_rdev;
		sp->atime		= sb.st_atime;
		sp->mtime		= sb.st_mtime;
		sp->ctime		= sb.st_ctime;
		
#ifdef HAVE_STRUCT_STAT64_ST_BIRTHTIME
		sp->birthtime	= sb.st_birthtime;
#else
		sp->birthtime	= sb.st_ctime;
#endif
		
		sp->size		= sb.st_size;
		sp->blocks		= sb.st_blocks;
		sp->blksize		= sb.st_blksize;
	}
		
	return true;
#else
	struct stat		sb;
	
	if((link && lstat(wi_string_cstring(path), &sb) < 0) ||
	   (!link && stat(wi_string_cstring(path), &sb) < 0)) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	if(sp) {
		sp->dev			= sb.st_dev;
		sp->ino			= sb.st_ino;
		sp->mode		= sb.st_mode;
		sp->nlink		= sb.st_nlink;
		sp->uid			= sb.st_uid;
		sp->gid			= sb.st_gid;
		sp->rdev		= sb.st_rdev;
		sp->atime		= sb.st_atime;
		sp->mtime		= sb.st_mtime;
		sp->ctime		= sb.st_ctime;
		
#ifdef HAVE_STRUCT_STAT_ST_BIRTHTIME
		sp->birthtime	= sb.st_birthtime;
#else
		sp->birthtime	= sb.st_ctime;
#endif
		
		sp->size		= sb.st_size;
		sp->blocks		= sb.st_blocks;
		sp->blksize		= sb.st_blksize;
	}
		
	return true;
#endif
}



wi_boolean_t wi_fs_stat_path(wi_string_t *path, wi_fs_stat_t *sp) {
	return _wi_fs_stat_path(path, sp, false);
}



wi_boolean_t wi_fs_lstat_path(wi_string_t *path, wi_fs_stat_t *sp) {
	return _wi_fs_stat_path(path, sp, true);
}



wi_boolean_t wi_fs_statfs_path(wi_string_t *path, wi_fs_statfs_t *sfp) {
#ifdef HAVE_STATVFS
	struct statvfs		sfvb;

	if(statvfs(wi_string_cstring(path), &sfvb) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}

	sfp->bsize		= sfvb.f_bsize;
	sfp->frsize		= sfvb.f_frsize;
	sfp->blocks		= sfvb.f_blocks;
	sfp->bfree		= sfvb.f_bfree;
	sfp->bavail		= sfvb.f_bavail;
	sfp->files		= sfvb.f_files;
	sfp->ffree		= sfvb.f_ffree;
	sfp->favail		= sfvb.f_favail;
	sfp->fsid		= sfvb.f_fsid;
	sfp->flag		= sfvb.f_flag;
	sfp->namemax	= sfvb.f_namemax;
#else
	struct statfs		sfb;

	if(statfs(wi_string_cstring(path), &sfb) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}

	sfp->bsize		= sfb.f_iosize;
	sfp->frsize		= sfb.f_bsize;
	sfp->blocks		= sfb.f_blocks;
	sfp->bfree		= sfb.f_bfree;
	sfp->bavail		= sfb.f_bavail;
	sfp->files		= sfb.f_files;
	sfp->ffree		= sfb.f_ffree;
	sfp->favail		= sfb.f_ffree;
	sfp->fsid		= sfb.f_fsid.val[0];
	sfp->flag		= 0;
	sfp->namemax	= 0;
#endif
	
	return true;
}



wi_boolean_t wi_fs_path_exists(wi_string_t *path, wi_boolean_t *is_directory) {
	wi_fs_stat_t	sb;
	
	if(!wi_fs_stat_path(path, &sb))
		return false;
		
	if(is_directory)
		*is_directory = S_ISDIR(sb.mode);
	
	return true;
}



wi_string_t * wi_fs_real_path_for_path(wi_string_t *path) {
	char	buffer[WI_PATH_SIZE];
	
	if(!realpath(wi_string_cstring(path), buffer)) {
		wi_error_set_errno(errno);
		
		return NULL;
	}
	
	return wi_string_with_cstring(buffer);
}



#pragma mark -

wi_array_t * wi_fs_directory_contents_at_path(wi_string_t *path) {
	wi_mutable_array_t		*contents;
	wi_string_t				*name;
	DIR						*dir;
	struct dirent			*de, *dep;
	
	dir = opendir(wi_string_cstring(path));
	
	if(!dir) {
		wi_error_set_errno(errno);
		
		return NULL;
	}
	
	contents = wi_array_init_with_capacity(wi_mutable_array_alloc(), 100);
	
	de = wi_malloc(sizeof(struct dirent) + WI_PATH_SIZE);
	
	while(readdir_r(dir, de, &dep) == 0 && dep) {
		if(strcmp(dep->d_name, ".") != 0 && strcmp(dep->d_name, "..") != 0) {
			name = wi_string_init_with_cstring(wi_string_alloc(), dep->d_name);
			wi_mutable_array_add_data(contents, name);
			wi_release(name);
		}
	}
	
	wi_free(de);
	
	closedir(dir);
	
	wi_runtime_make_immutable(contents);
	
	return wi_autorelease(contents);
}



wi_fsenumerator_t * wi_fs_enumerator_at_path(wi_string_t *path) {
	return wi_autorelease(wi_fsenumerator_init_with_path(wi_fsenumerator_alloc(), path));
}



#pragma mark -

#ifdef WI_DIGESTS

wi_string_t * wi_fs_sha1_for_path(wi_string_t *path, wi_file_offset_t offset) {
	FILE				*fp;
	wi_sha1_t			*sha1;
	char				buffer[WI_FILE_BUFFER_SIZE];
	size_t				bytes;
	wi_boolean_t		all;
	
	fp = fopen(wi_string_cstring(path), "r");
	
	if(!fp) {
		wi_error_set_errno(errno);
		
		return NULL;
	}
	
	all = (offset == 0);
	
	sha1 = wi_sha1();
	
	while((bytes = fread(buffer, 1, sizeof(buffer), fp)) > 0) {
		if(!all)
			bytes = bytes > offset ? offset : bytes;
		
		wi_sha1_update(sha1, buffer, bytes);
		
		if(!all) {
			offset -= bytes;
			
			if(offset == 0)
				break;
		}
	}
	
	fclose(fp);
	
	wi_sha1_close(sha1);
	
	return wi_sha1_string(sha1);
}

#endif



#pragma mark -

#ifdef HAVE_CARBON_CARBON_H

static wi_boolean_t _wi_fs_set_finder_info_for_cpath(wi_data_t *info, const char *cpath) {
	struct attrlist			attrs;
	_wi_fs_finderinfo_t		finderinfo;
	
	memset(&finderinfo, 0, sizeof(finderinfo));
	wi_data_get_bytes(info, finderinfo.data, sizeof(finderinfo.data));
	
	attrs.bitmapcount		= ATTR_BIT_MAP_COUNT;
	attrs.reserved			= 0;
	attrs.commonattr		= ATTR_CMN_FNDRINFO;
	attrs.volattr			= 0;
	attrs.dirattr			= 0;
	attrs.fileattr			= 0;
	attrs.forkattr			= 0;

	if(setattrlist(cpath, &attrs, finderinfo.data, sizeof(finderinfo.data), FSOPT_NOFOLLOW) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	return true;
}



static wi_data_t * _wi_fs_finder_info_for_cpath(const char *cpath) {
	struct attrlist			attrs;
	_wi_fs_finderinfo_t		finderinfo;
	
	attrs.bitmapcount		= ATTR_BIT_MAP_COUNT;
	attrs.reserved			= 0;
	attrs.commonattr		= ATTR_CMN_FNDRINFO;
	attrs.volattr			= 0;
	attrs.dirattr			= 0;
	attrs.fileattr			= 0;
	attrs.forkattr			= 0;
	
	if(getattrlist(cpath, &attrs, &finderinfo, sizeof(finderinfo), FSOPT_NOFOLLOW) < 0) {
		wi_error_set_errno(errno);
		
		return NULL;
	}
	
	return wi_data_with_bytes(finderinfo.data, sizeof(finderinfo.data));
}



static wi_boolean_t _wi_fs_set_finder_flags_for_cpath(uint16_t flags, const char *cpath) {
	wi_data_t				*info;
	_wi_fs_finderinfo_t		finderinfo;
	
	info = _wi_fs_finder_info_for_cpath(cpath);
	
	if(!info)
		return false;
	
	wi_data_get_bytes(info, finderinfo.data, sizeof(finderinfo.data));
	
	wi_write_swap_host_to_big_int16(finderinfo.data, 8, flags);
	
	info = wi_data_with_bytes_no_copy(finderinfo.data, sizeof(finderinfo.data), false);
	
	return _wi_fs_set_finder_info_for_cpath(info, cpath);
}



static int32_t _wi_fs_finder_flags_for_cpath(const char *cpath) {
	wi_data_t				*info;
	_wi_fs_finderinfo_t		finderinfo;
	
	info = _wi_fs_finder_info_for_cpath(cpath);
	
	if(!info)
		return -1;
	
	wi_data_get_bytes(info, finderinfo.data, sizeof(finderinfo.data));
	
	return wi_read_swap_big_to_host_int16(finderinfo.data, 8);
}

#endif



#pragma mark -

wi_string_t * wi_fs_resource_fork_path_for_path(wi_string_t *path) {
#ifdef HAVE_CARBON_CARBON_H
	return wi_string_by_appending_path_components(path,
		wi_array_with_data(WI_STR("..namedfork"), WI_STR("rsrc"), NULL));
#else
	wi_error_set_libwired_error(WI_ERROR_FILE_NOCARBON);
	
	return NULL;
#endif
}



wi_file_offset_t wi_fs_resource_fork_size_for_path(wi_string_t *path) {
#ifdef HAVE_CARBON_CARBON_H
	FSRef			fileRef;
	FSCatalogInfo	fileInfo;
	
	if(FSPathMakeRef((unsigned char *) wi_string_cstring(path), &fileRef, NULL) == noErr) {
		if(FSGetCatalogInfo(&fileRef, kFSCatInfoRsrcSizes, &fileInfo, NULL, NULL, NULL) == noErr)
			return fileInfo.rsrcLogicalSize;
	}
	
	return 0;
#else
	return 0;
#endif
}



#pragma mark -

wi_boolean_t wi_fs_path_is_alias(wi_string_t *path) {
	return wi_fs_cpath_is_alias(wi_string_cstring(path));
}



wi_boolean_t wi_fs_cpath_is_alias(const char *cpath) {
#ifdef HAVE_CARBON_CARBON_H
	int32_t		flags;
	
	flags = _wi_fs_finder_flags_for_cpath(cpath);
	
	return (flags < 0) ? false : flags & kIsAlias;
#else
	wi_error_set_libwired_error(WI_ERROR_FILE_NOCARBON);
	
	return false;
#endif
}



#pragma mark -

wi_boolean_t wi_fs_path_is_invisible(wi_string_t *path) {
	return wi_fs_cpath_is_invisible(wi_string_cstring(path));
}



wi_boolean_t wi_fs_cpath_is_invisible(const char *cpath) {
#ifdef HAVE_CARBON_CARBON_H
	int32_t		flags;
	
	flags = _wi_fs_finder_flags_for_cpath(cpath);
	
	return (flags < 0) ? false : flags & kIsInvisible;
#else
	wi_error_set_libwired_error(WI_ERROR_FILE_NOCARBON);
	
	return false;
#endif
}




#pragma mark -

wi_boolean_t wi_fs_set_finder_comment_for_path(wi_string_t *comment, wi_string_t *path) {
#ifdef HAVE_CARBON_CARBON_H
	FSRef			fileRef;
	AEDesc			fileDesc, commentDesc, builtEvent, replyEvent;
	OSType			finderSignature = 'MACS';
	OSErr			err;
	const char		*event =
		"'----': 'obj '{ "
		"  form: enum(prop), "
		"  seld: type(comt), "
		"  want: type(prop), "
		"  from: 'obj '{ "
		"      form: enum(indx), "
		"      want: type(file), "
		"      seld: @,"
		"      from: null() "
		"      }"
		"  }, "
		"data: @";
	
	err = FSPathMakeRef((UInt8 *) wi_string_cstring(path), &fileRef, NULL);
	
	if(err != noErr) {
		wi_error_set_carbon_error(err);
	
		return false;
	}

	AEInitializeDesc(&fileDesc);

	err = AECoercePtr(typeFSRef, &fileRef, sizeof(fileRef), typeAlias, &fileDesc);
	
	if(err != noErr) {
		wi_error_set_carbon_error(err);
	
		return false;
	}

	err = AECreateDesc(typeUTF8Text, wi_string_cstring(comment), wi_string_length(comment), &commentDesc);
	
	if(err != noErr) {
		wi_error_set_carbon_error(err);
	
		return false;
	}
	
	AEInitializeDesc(&builtEvent);
	AEInitializeDesc(&replyEvent);
	
	err = AEBuildAppleEvent(kAECoreSuite,
							kAESetData,
							typeApplSignature,
							&finderSignature,
							sizeof(finderSignature),
							kAutoGenerateReturnID,
							kAnyTransactionID,
							&builtEvent,
							NULL,
							event,
							&fileDesc,
							&commentDesc);

	AEDisposeDesc(&fileDesc);
	AEDisposeDesc(&commentDesc);

	if(err != noErr) {
		wi_error_set_carbon_error(err);

		return false;
	}
	
	err = AESendMessage(&builtEvent, &replyEvent, kAENoReply, kAEDefaultTimeout);

	AEDisposeDesc(&builtEvent);
	AEDisposeDesc(&replyEvent);

	if(err != noErr) {
		wi_error_set_carbon_error(err);

		return false;
	}
	
	return true;
#else
	wi_error_set_libwired_error(WI_ERROR_FILE_NOCARBON);
	
	return false;
#endif
}



wi_string_t * wi_fs_finder_comment_for_path(wi_string_t *path) {
#if defined(HAVE_CARBON_CARBON_H) && defined(HAVE_MDITEMCREATE)
	MDItemRef		item;
	CFStringRef		cfPath, cfComment = NULL;
	wi_string_t		*comment = NULL;
	char			buffer[1024];
	
	cfPath = CFStringCreateWithCString(NULL, wi_string_cstring(path), kCFStringEncodingUTF8);
	item = MDItemCreate(NULL, cfPath);
	
	if(!item) {
		wi_error_set_carbon_error(0);
		
		goto end;
	}
	
	cfComment = MDItemCopyAttribute(item, kMDItemFinderComment);
	
	if(!cfComment)
		goto end;
	
	if(!CFStringGetCString(cfComment, buffer, sizeof(buffer), kCFStringEncodingUTF8)) {
		wi_error_set_carbon_error(0);
		
		goto end;
	}
	
	comment = wi_string_with_cstring(buffer);
	
end:
	if(cfPath)
		CFRelease(cfPath);
	
	if(cfComment)
		CFRelease(cfComment);
	
	if(item)
		CFRelease(item);
	
	return comment;
#else
	wi_error_set_libwired_error(WI_ERROR_FILE_NOCARBON);
	
	return NULL;
#endif
}



#pragma mark -

wi_boolean_t wi_fs_set_finder_label_for_path(wi_fs_finder_label_t label, wi_string_t *path) {
#ifdef HAVE_CARBON_CARBON_H
	int32_t		flags;
	
	flags = _wi_fs_finder_flags_for_cpath(wi_string_cstring(path));
	
	if(flags < 0)
		return false;
	
	flags &= ~kColor;
	
	switch(label) {
		case WI_FS_FINDER_LABEL_NONE:		flags |= (0) << kIsOnDesk;		break;
		case WI_FS_FINDER_LABEL_GRAY:		flags |= (1) << kIsOnDesk;		break;
		case WI_FS_FINDER_LABEL_GREEN:		flags |= (2) << kIsOnDesk;		break;
		case WI_FS_FINDER_LABEL_PURPLE:		flags |= (3) << kIsOnDesk;		break;
		case WI_FS_FINDER_LABEL_BLUE:		flags |= (4) << kIsOnDesk;		break;
		case WI_FS_FINDER_LABEL_YELLOW:		flags |= (5) << kIsOnDesk;		break;
		case WI_FS_FINDER_LABEL_RED:		flags |= (6) << kIsOnDesk;		break;
		case WI_FS_FINDER_LABEL_ORANGE:		flags |= (7) << kIsOnDesk;		break;
	}
	
	return _wi_fs_set_finder_flags_for_cpath(flags, wi_string_cstring(path));
#else
	wi_error_set_libwired_error(WI_ERROR_FILE_NOCARBON);

	return false;
#endif
}



wi_fs_finder_label_t wi_fs_finder_label_for_path(wi_string_t *path) {
#ifdef HAVE_CARBON_CARBON_H
	int32_t		flags;
	
	flags = _wi_fs_finder_flags_for_cpath(wi_string_cstring(path));
	
	if(flags >= 0) {
		switch((flags & kColor) >> kIsOnDesk) {
			case 0:		return WI_FS_FINDER_LABEL_NONE;		break;
			case 1:		return WI_FS_FINDER_LABEL_GRAY;		break;
			case 2:		return WI_FS_FINDER_LABEL_GREEN;	break;
			case 3:		return WI_FS_FINDER_LABEL_PURPLE;	break;
			case 4:		return WI_FS_FINDER_LABEL_BLUE;		break;
			case 5:		return WI_FS_FINDER_LABEL_YELLOW;	break;
			case 6:		return WI_FS_FINDER_LABEL_RED;		break;
			case 7:		return WI_FS_FINDER_LABEL_ORANGE;	break;
		}
	}
	
	return WI_FS_FINDER_LABEL_NONE;
#else
	return WI_FS_FINDER_LABEL_NONE;
#endif
}



wi_boolean_t wi_fs_set_finder_info_for_path(wi_data_t *info, wi_string_t *path) {
#ifdef HAVE_CARBON_CARBON_H
	return _wi_fs_set_finder_info_for_cpath(info, wi_string_cstring(path));
#else
	wi_error_set_libwired_error(WI_ERROR_FILE_NOCARBON);
	
	return false;
#endif
}



wi_data_t * wi_fs_finder_info_for_path(wi_string_t *path) {
#ifdef HAVE_CARBON_CARBON_H
	return _wi_fs_finder_info_for_cpath(wi_string_cstring(path));
#else
	wi_error_set_libwired_error(WI_ERROR_FILE_NOCARBON);
	
	return NULL;
#endif
}
