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
#include <errno.h>
#include <sqlite3.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <wired/wired.h>

#include "identities.h"
#include "storage.h"
#include "store.h"
#include "store-sqlite.h"

/* Copies of the database, for commands that run beside the server or in its place. They change neither a file that is no
   database of this server, nor one that is in use. */

/* fails while others use the database, and brings all of it into one file */
#define WD_STORE_CLAIM				"PRAGMA locking_mode = EXCLUSIVE; PRAGMA journal_mode = DELETE"

/* milliseconds, for which a server that starts, ends or checks its log can lock the database, also if the computer is busy */
#define WD_STORE_FILE_BUSY_TIMEOUT	10000


static wi_string_t *				wd_store_copy_file(wi_string_t *, wi_string_t *);
static wi_boolean_t					wd_store_write_copy(wi_string_t *, wi_string_t *);
static wi_boolean_t					wd_store_renew_file(wi_string_t *);
static wi_boolean_t					wd_store_replace_file(wi_string_t *, wi_string_t *, wi_string_t *);
static wi_boolean_t					wd_store_hold_file(wi_string_t *, int *);
static wi_boolean_t					wd_store_keep_file(wi_string_t *, wi_string_t *);

static wi_boolean_t					wd_store_open_file(wi_string_t *);
static wi_boolean_t					wd_store_connect_to_file(wi_string_t *);
static wi_boolean_t					wd_store_claim_file(wi_string_t *);
static void							wd_store_close_file(void);
static wi_boolean_t					wd_store_file_fails(wi_string_t *);

static wi_string_t *				wd_store_real_path(wi_string_t *);
static wi_boolean_t					wd_store_move_file(wi_string_t *, wi_string_t *);


/* Also while the server uses the database: it goes on */
wi_boolean_t wd_store_back_up(wi_string_t *path, wi_string_t *copy) {
	wi_string_t		*temporary;
	wi_boolean_t	result;
	
	if(!wd_storage_is_missing(copy)) {
		wi_log_error(WI_STR("There is already a file %@"), copy);
		
		return false;
	}
	
	temporary	= wd_store_copy_file(path, copy);
	result		= (temporary && wd_store_move_file(temporary, copy));
	
	if(temporary && !result)
		wd_storage_discard_file(temporary);
	
	return result;
}



/* Puts a copy in the place of the database, and keeps what was there as "<path>.old" */
wi_boolean_t wd_store_restore(wi_string_t *path, wi_string_t *copy) {
	wi_string_t		*temporary, *old_path;
	wi_boolean_t	result;
	
	path		= wd_store_real_path(path);
	old_path	= wi_string_by_appending_string(path, WI_STR(".old"));
	temporary	= wd_store_copy_file(copy, path);
	result		= (temporary && wd_store_renew_file(temporary) && wd_store_replace_file(path, temporary, old_path));
	
	if(temporary && !result)
		wd_storage_discard_file(temporary);
	
	return result;
}



/* The same for a database that is already in its place */
wi_boolean_t wd_store_renew(wi_string_t *path) {
	return wd_store_renew_file(path);
}



#pragma mark -

/* Returns the path of a temporary file beside the target, that nobody else can read, or NULL */
static wi_string_t * wd_store_copy_file(wi_string_t *path, wi_string_t *target) {
	wi_string_t		*temporary;
	
	temporary = wd_storage_prepare_file(target, "", 0, 0600);
	
	if(!temporary)
		return NULL;
	
	if(!wd_store_write_copy(path, temporary)) {
		wd_storage_discard_file(temporary);
		
		return NULL;
	}
	
	return temporary;
}



/* Unlike a copy of the file, this has what is still in the log. It takes one state of the database, whatever others write
   meanwhile, and needs no other file later. */
static wi_boolean_t wd_store_write_copy(wi_string_t *path, wi_string_t *copy) {
	sqlite3				*database;
	sqlite3_backup		*backup = NULL;
	wi_string_t			*problem;
	wi_boolean_t		result;
	
	if(!wd_store_open_file(path)) {
		wd_store_close_file();
		
		return false;
	}
	
	if(wd_store_open_connection(copy, &database) == SQLITE_OK)
		backup = sqlite3_backup_init(database, "main", wd_store_database, "main");
	
	if(backup) {
		sqlite3_backup_step(backup, -1);
		sqlite3_backup_finish(backup);
	}
	
	result = (backup && sqlite3_errcode(database) == SQLITE_OK &&
			  sqlite3_exec(database, WD_STORE_CLAIM, NULL, NULL, NULL) == SQLITE_OK);
	
	if(!result)
		wi_log_error(WI_STR("Could not copy the database %@: %s"), path, sqlite3_errmsg(database));
	
	sqlite3_close_v2(database);
	wd_store_close_file();
	
	if(result) {
		result = (wd_store_open_file(copy) &&
				  (wd_store_execute(&problem, "PRAGMA integrity_check(1)", "") == SQLITE_ROW || wd_store_file_fails(copy)));
		wd_store_close_file();
	}
	
	if(result && !wi_is_equal(problem, WI_STR("ok"))) {
		wi_log_error(WI_STR("The database %@ is damaged: %@"), path, problem);
		
		return false;
	}
	
	return result;
}



/* Clients may know numbers that were assigned after a copy was made. With another identifier, they forget them. */
static wi_boolean_t wd_store_renew_file(wi_string_t *path) {
	wi_boolean_t	result;
	
	result = (wd_store_open_file(path) && wd_store_claim_file(path) &&
			  (wd_store_execute(NULL, "UPDATE store SET identifier = ?", "s", wd_identity_random()) == SQLITE_DONE || wd_store_file_fails(path)));
	wd_store_close_file();
	
	return result;
}



/* The old one stays claimed until the new one is there, and there is always one of them */
static wi_boolean_t wd_store_replace_file(wi_string_t *path, wi_string_t *new_path, wi_string_t *old_path) {
	static const char	*suffixes[] = { "-wal", "-journal", "-shm" };
	wi_string_t			*file;
	wi_uinteger_t		i;
	wi_boolean_t		existed[WI_ARRAY_SIZE(suffixes)], kept = false, result = true;
	int					fd = -1;
	
	/* claiming it creates files as well, which disappear again */
	for(i = 0; i < WI_ARRAY_SIZE(suffixes); i++)
		existed[i] = !wd_storage_is_missing(wi_string_with_format(WI_STR("%@%s"), path, suffixes[i]));
	
	if(!wd_storage_is_missing(path)) {
		kept	= ((wd_store_connect_to_file(path) || wd_store_file_fails(path)) && wd_store_claim_file(path) &&
				   wd_store_hold_file(path, &fd) && wd_store_keep_file(path, old_path));
		result	= kept;
	}
	
	/* a log that could not be read is still there, and would damage the new one */
	for(i = 0; result && i < WI_ARRAY_SIZE(suffixes); i++) {
		file = wi_string_with_format(WI_STR("%@%s"), path, suffixes[i]);
		
		if(existed[i] && !wd_storage_is_missing(file))
			result = wd_store_move_file(file, wi_string_with_format(WI_STR("%@%s"), old_path, suffixes[i]));
	}
	
	result = (result && wd_store_move_file(new_path, path));
	
	if(!result && kept) {
		if(wd_storage_is_missing(path))
			wd_store_move_file(old_path, path);
		else
			unlink(wi_string_cstring(old_path));
	}
	
	wd_store_close_file();
	
	if(fd >= 0)
		close(fd);
	
	return result;
}



/* On Windows, a file that SQLite has open can't be moved. Then the descriptor keeps others away in its place. */
static wi_boolean_t wd_store_hold_file(wi_string_t *path, int *fd) {
#ifdef _WIN32
	wd_store_close_file();
	
	*fd = wi_windows_hold(wi_string_cstring(path));
	
	if(*fd < 0) {
		wi_log_error(WI_STR("Could not claim the database %@: %s"), path, strerror(errno));
		
		return false;
	}
#endif
	
	return true;
}



/* The file has both names until a new one takes its place. Never replaces what another attempt has kept. */
static wi_boolean_t wd_store_keep_file(wi_string_t *path, wi_string_t *old_path) {
	if(link(wi_string_cstring(path), wi_string_cstring(old_path)) == 0)
		return true;
	
	if(errno == EEXIST || !wd_storage_is_missing(old_path)) {
		wi_log_error(WI_STR("There is already a file %@, which has to be moved or deleted first"), old_path);
		
		return false;
	}
	
	/* not every volume has links */
	return wd_store_move_file(path, old_path);
}



#pragma mark -

/* Only a database of this version or an older one. Its tables stay as they are. */
static wi_boolean_t wd_store_open_file(wi_string_t *path) {
	wi_string_t		*identifier;
	int64_t			version;
	
	/* SQLite does not tell this from other errors */
	if(wd_storage_is_missing(path)) {
		wi_log_error(WI_STR("There is no file %@"), path);
		
		return false;
	}
	
	if(!wd_store_connect_to_file(path) || !wd_store_read_number(&version, "PRAGMA user_version", ""))
		return wd_store_file_fails(path);
	
	if(version > WD_STORE_VERSION) {
		wi_log_error(WI_STR("The database %@ belongs to a newer version"), path);
		
		return false;
	}
	
	if(version < 1 || wd_store_execute(&identifier, "SELECT identifier FROM store", "") != SQLITE_ROW) {
		wi_log_error(WI_STR("%@ is not a database of the server"), path);
		
		return false;
	}
	
	return true;
}



static wi_boolean_t wd_store_connect_to_file(wi_string_t *path) {
	int		persistent = 0;
	
	if(wd_store_open_connection(path, &wd_store_database) != SQLITE_OK)
		return false;
	
	sqlite3_busy_timeout(wd_store_database, WD_STORE_FILE_BUSY_TIMEOUT);
	
	/* that of macOS leaves the log and its index there otherwise */
	sqlite3_file_control(wd_store_database, "main", SQLITE_FCNTL_PERSIST_WAL, &persistent);
	
	return true;
}



/* Nobody else can use the open file until it is closed. Every server that has opened it keeps a lock. One that is so damaged
   that no server could open it is nobody's. */
static wi_boolean_t wd_store_claim_file(wi_string_t *path) {
	/* a server keeps it as long as it runs */
	sqlite3_busy_timeout(wd_store_database, WD_STORE_BUSY_TIMEOUT);
	
	if((sqlite3_exec(wd_store_database, WD_STORE_CLAIM, NULL, NULL, NULL) & 0xff) != SQLITE_BUSY)
		return true;
	
	wi_log_error(WI_STR("The database %@ is in use: The server has to be stopped first"), path);
	
	return false;
}



static void wd_store_close_file(void) {
	sqlite3_close_v2(wd_store_database);
	wd_store_database = NULL;
}



/* Always returns false */
static wi_boolean_t wd_store_file_fails(wi_string_t *path) {
	wi_log_error(WI_STR("Could not use the database %@: %s"), path, sqlite3_errmsg(wd_store_database));
	
	return false;
}



#pragma mark -

/* A link must stay a link */
static wi_string_t * wd_store_real_path(wi_string_t *path) {
	char	real_path[MAXPATHLEN];
	
	return realpath(wi_string_cstring(path), real_path) ? wi_string_with_cstring(real_path) : path;
}



/* On the disk when it returns, so that a crash of the system can't undo it, or keep only what was moved later */
static wi_boolean_t wd_store_move_file(wi_string_t *path, wi_string_t *new_path) {
	if(rename(wi_string_cstring(path), wi_string_cstring(new_path)) == 0) {
		wd_storage_sync_folder_of_file(new_path);
		
		return true;
	}
	
	wi_log_error(WI_STR("Could not write to %@: %s"), new_path, strerror(errno));
	
	return false;
}
