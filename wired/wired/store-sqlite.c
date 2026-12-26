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

#include <sys/stat.h>
#include <errno.h>
#include <fcntl.h>
#include <sqlite3.h>
#include <stdarg.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <wired/wired.h>

#include "identities.h"
#include "store.h"

/* of the tables, in "user_version" of the database */
#define WD_STORE_VERSION			1

/* milliseconds to wait for other programs that use the database, such as a backup */
#define WD_STORE_BUSY_TIMEOUT		2000

/* between attempts to open the database again */
#define WD_STORE_RETRY_INTERVAL		5.0

/* seconds that an account stays known without a line in its file */
#define WD_STORE_MISSING_TIME		(90 * 86400)


static wi_boolean_t					wd_store_connect(void);
static wi_boolean_t					wd_store_open_database(wi_boolean_t);
static wi_boolean_t					wd_store_create_file(void);
static wi_boolean_t					wd_store_prepare_database(void);
static void							wd_store_close_database(void);
static int							wd_store_execute(wi_string_t **, const char *, const char *, ...);
static wi_boolean_t					wd_store_begin(void);
static wi_boolean_t					wd_store_delete_accounts(void);
static wi_boolean_t					wd_store_end(wi_boolean_t);
static wi_boolean_t					wd_store_fail(void);
static wi_boolean_t					wd_store_fail_with_reason(wi_string_t *);


static wi_lock_t					*wd_store_lock;
static sqlite3						*wd_store_database;
static wi_string_t					*wd_store_path;
static wi_string_t					*wd_store_current_identifier;
static wi_time_interval_t			wd_store_attempt_time;

/* a file that vanishes while the server runs is not replaced by an empty one */
static wi_boolean_t					wd_store_was_open;

/* another program keeps the database locked, for which only one operation at a time should wait */
static wi_boolean_t					wd_store_is_busy;

/* each failure is logged once */
static wi_boolean_t					wd_store_is_failing;

/* the types of accounts that were deleted, by identity, until the database has them */
static wi_mutable_dictionary_t		*wd_store_deleted_accounts;


void wd_store_init(void) {
	wd_store_lock				= wi_lock_init(wi_lock_alloc());
	wd_store_deleted_accounts	= wi_dictionary_init(wi_mutable_dictionary_alloc());
}



/* If it fails, each operation tries again */
void wd_store_open(wi_string_t *path) {
	wi_lock_lock(wd_store_lock);
	
	wi_release(wd_store_path);
	wd_store_path			= wi_retain(path);
	wd_store_attempt_time	= 0.0;
	wd_store_was_open		= false;
	wd_store_is_busy		= false;
	wd_store_is_failing		= false;
	
	wd_store_connect();
	
	wi_lock_unlock(wd_store_lock);
}



/* Operations fail from now on */
void wd_store_close(void) {
	wi_lock_lock(wd_store_lock);
	
	/* the last chance for them */
	if(wi_dictionary_count(wd_store_deleted_accounts) > 0) {
		wd_store_attempt_time = 0.0;
		
		if(wd_store_begin())
			wd_store_end(true);
	}
	
	if(wd_store_database) {
		sqlite3_close_v2(wd_store_database);
		wd_store_database = NULL;
	}
	
	wi_release(wd_store_path);
	wd_store_path = NULL;
	
	wi_lock_unlock(wd_store_lock);
}



#pragma mark -

/* Must be called with the lock held, as all of the following. Returns false if the database can't be used now. */
static wi_boolean_t wd_store_connect(void) {
	wi_time_interval_t	interval;
	int					moved = 0;
	
	interval = wi_time_interval() - wd_store_attempt_time;
	
	if(wd_store_database) {
		if(wd_store_is_busy && interval >= 0.0 && interval < WD_STORE_RETRY_INTERVAL)
			return false;
		
		wd_store_is_busy = false;
		sqlite3_file_control(wd_store_database, "main", SQLITE_FCNTL_HAS_MOVED, &moved);
		
		if(!moved)
			return true;
		
		wd_store_close_database();
		
		return wd_store_fail_with_reason(WI_STR("The file was moved or deleted"));
	}
	
	if(!wd_store_path || (interval >= 0.0 && interval < WD_STORE_RETRY_INTERVAL))
		return false;
	
	wd_store_attempt_time = wi_time_interval();
	
	if(!wd_store_open_database(!wd_store_was_open)) {
		wd_store_close_database();
		
		return false;
	}
	
	wd_store_was_open	= true;
	wd_store_is_busy	= false;
	
	return true;
}



static wi_boolean_t wd_store_open_database(wi_boolean_t create) {
	if(create && !wd_store_create_file())
		return false;
	
	if(sqlite3_open_v2(wi_string_cstring(wd_store_path), &wd_store_database, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK)
		return wd_store_fail();
	
	sqlite3_busy_timeout(wd_store_database, WD_STORE_BUSY_TIMEOUT);
	
	if(sqlite3_db_readonly(wd_store_database, "main"))
		return wd_store_fail_with_reason(WI_STR("The file can't be written"));
	
	return wd_store_prepare_database();
}



/* SQLite would let others read it. The files that it creates next to this one get the same mode. */
static wi_boolean_t wd_store_create_file(void) {
	struct stat		sb;
	int				fd;
	wi_boolean_t	result;
	
	fd		= open(wi_string_cstring(wd_store_path), O_RDWR | O_CREAT | O_CLOEXEC, 0600);
	result	= (fd >= 0 && fstat(fd, &sb) == 0 && ((sb.st_mode & 077) == 0 || fchmod(fd, sb.st_mode & 0700) == 0));
	
	if(!result)
		wd_store_fail_with_reason(wi_string_with_cstring(strerror(errno)));
	
	if(fd >= 0)
		close(fd);
	
	return result;
}



static wi_boolean_t wd_store_prepare_database(void) {
	wi_string_t		*version, *identifier;
	int				result, persistent = 0;
	
	if(wd_store_execute(&version, "PRAGMA user_version", "") != SQLITE_ROW)
		return wd_store_fail();
	
	if(wi_string_uint32(version) > WD_STORE_VERSION)
		return wd_store_fail_with_reason(WI_STR("The file belongs to a newer version"));
	
	if(wi_string_uint32(version) == 0) {
		result = sqlite3_exec(wd_store_database,
			"BEGIN IMMEDIATE;"
			"CREATE TABLE store (identifier TEXT NOT NULL);"
			"CREATE TABLE accounts ("
				"number INTEGER PRIMARY KEY AUTOINCREMENT,"
				"type INTEGER NOT NULL,"
				"identity TEXT NOT NULL,"
				"name TEXT NOT NULL,"
				"fields TEXT NOT NULL,"
				"created INTEGER NOT NULL,"
				"login INTEGER,"
				"missing INTEGER,"
				"deleted INTEGER,"
				"UNIQUE (type, identity)"
			");"
			"PRAGMA user_version = 1;", NULL, NULL, NULL);
		
		if(result != SQLITE_OK ||
		   wd_store_execute(NULL, "INSERT INTO store (identifier) VALUES (?)", "s", wd_identity_random()) != SQLITE_DONE ||
		   wd_store_execute(NULL, "COMMIT", "") != SQLITE_DONE)
			return wd_store_fail();
	}
	
	result = wd_store_execute(&identifier, "SELECT identifier FROM store", "");
	
	if(result == SQLITE_DONE)
		return wd_store_fail_with_reason(WI_STR("The file is incomplete"));
	else if(result != SQLITE_ROW)
		return wd_store_fail();
	
	/* not every volume can have a log beside the database, which works without it */
	if(wd_store_execute(NULL, "PRAGMA journal_mode = WAL", "") != SQLITE_ROW ||
	   wd_store_execute(NULL, "PRAGMA synchronous = FULL", "") != SQLITE_DONE ||
	   wd_store_execute(NULL, "PRAGMA temp_store = MEMORY", "") != SQLITE_DONE)
		return wd_store_fail();
	
	/* the SQLite of macOS would leave it there when the database is closed */
	sqlite3_file_control(wd_store_database, "main", SQLITE_FCNTL_PERSIST_WAL, &persistent);
	
	wi_release(wd_store_current_identifier);
	wd_store_current_identifier = wi_retain(identifier);
	
	return true;
}



/* After an error. The log beside the database stays, as another file may have taken the place of the database. */
static void wd_store_close_database(void) {
	if(wd_store_database) {
		sqlite3_db_config(wd_store_database, SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE, 1, NULL);
		sqlite3_close_v2(wd_store_database);
		wd_store_database = NULL;
	}
}



#pragma mark -

/* Runs a statement up to its first row, whose first column becomes the result. The types of the values are "s" for a
   string and "n" for a number of 64 bits. */
static int wd_store_execute(wi_string_t **string, const char *sql, const char *types, ...) {
	sqlite3_stmt	*statement;
	wi_string_t		*value;
	va_list			ap;
	int				i, result;
	
	if(string)
		*string = NULL;
	
	result = sqlite3_prepare_v2(wd_store_database, sql, -1, &statement, NULL);
	
	if(result != SQLITE_OK)
		return result;
	
	va_start(ap, types);
	
	for(i = 0; types[i]; i++) {
		if(types[i] == 's') {
			value = va_arg(ap, wi_string_t *);
			sqlite3_bind_text(statement, i + 1, wi_string_cstring(value), wi_string_length(value), SQLITE_TRANSIENT);
		} else {
			sqlite3_bind_int64(statement, i + 1, va_arg(ap, int64_t));
		}
	}
	
	va_end(ap);
	
	result = sqlite3_step(statement);
	
	if(result == SQLITE_ROW && string && sqlite3_column_type(statement, 0) != SQLITE_NULL)
		*string = wi_string_with_bytes(sqlite3_column_text(statement, 0), sqlite3_column_bytes(statement, 0));
	
	sqlite3_finalize(statement);
	
	return result;
}



static wi_boolean_t wd_store_begin(void) {
	if(!wd_store_connect())
		return false;
	
	if(wd_store_execute(NULL, "BEGIN IMMEDIATE", "") != SQLITE_DONE || !wd_store_delete_accounts())
		return wd_store_fail();
	
	return true;
}



/* Those that were deleted while the database could not be used, too */
static wi_boolean_t wd_store_delete_accounts(void) {
	wi_enumerator_t		*enumerator;
	wi_string_t			*identity;
	
	enumerator = wi_dictionary_key_enumerator(wd_store_deleted_accounts);
	
	while((identity = wi_enumerator_next_data(enumerator))) {
		/* the account may be so new that the database has never seen it */
		if(wd_store_execute(NULL,
				"INSERT INTO accounts (type, identity, name, fields, created, deleted) VALUES (?1, ?2, '', '', ?3, ?3) "
				"ON CONFLICT (type, identity) DO UPDATE SET deleted = ?3 WHERE deleted IS NULL", "nsn",
				(int64_t) wi_number_int32(wi_dictionary_data_for_key(wd_store_deleted_accounts, identity)), identity,
				(int64_t) time(NULL)) != SQLITE_DONE)
			return false;
	}
	
	return true;
}



static wi_boolean_t wd_store_end(wi_boolean_t success) {
	if(!success || wd_store_execute(NULL, "COMMIT", "") != SQLITE_DONE)
		return wd_store_fail();
	
	wi_mutable_dictionary_remove_all_data(wd_store_deleted_accounts);
	
	if(wd_store_is_failing) {
		wd_store_is_failing = false;
		
		wi_log_info(WI_STR("The database %@ works again"), wd_store_path);
	}
	
	return true;
}



/* Undoes the step that has just failed. Always returns false. */
static wi_boolean_t wd_store_fail(void) {
	int		error;
	
	error = sqlite3_errcode(wd_store_database) & 0xff;
	wd_store_fail_with_reason(wi_string_with_cstring(sqlite3_errmsg(wd_store_database)));
	
	if(wd_store_database && !sqlite3_get_autocommit(wd_store_database))
		wd_store_execute(NULL, "ROLLBACK", "");
	
	if(error == SQLITE_BUSY) {
		wd_store_is_busy = true;
		wd_store_attempt_time = wi_time_interval();
	}
	else if(error != SQLITE_FULL) {
		/* nothing that the next step could survive */
		wd_store_close_database();
	}
	
	return false;
}



static wi_boolean_t wd_store_fail_with_reason(wi_string_t *reason) {
	if(!wd_store_is_failing) {
		wd_store_is_failing = true;
		
		wi_log_error(WI_STR("Could not use the database %@, going on without it: %@"), wd_store_path, reason);
	}
	
	return false;
}



#pragma mark -

/* Another one for each database, or NULL */
wi_string_t * wd_store_identifier(void) {
	wi_string_t		*identifier = NULL;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect())
		identifier = wi_autorelease(wi_retain(wd_store_current_identifier));
	
	wi_lock_unlock(wd_store_lock);
	
	return identifier;
}



/* The name is the one that the account had when it was last seen, and NULL unless it is known */
wd_store_state_t wd_store_account_state(wd_store_type_t type, wi_string_t *identity, wi_string_t **name) {
	wd_store_state_t	state = WD_STORE_UNAVAILABLE;
	
	*name = NULL;
	
	wi_lock_lock(wd_store_lock);
	
	if(wi_dictionary_contains_key(wd_store_deleted_accounts, identity)) {
		state = WD_STORE_DELETED;
	}
	else if(wd_store_connect()) {
		switch(wd_store_execute(name,
				"SELECT CASE WHEN deleted IS NULL AND (missing IS NULL OR missing > ?) THEN name END FROM accounts "
				"WHERE type = ? AND identity = ?", "nns",
				(int64_t) time(NULL) - WD_STORE_MISSING_TIME, (int64_t) type, identity)) {
			case SQLITE_ROW:
				state = *name ? WD_STORE_KNOWN : WD_STORE_DELETED;
				break;
			
			case SQLITE_DONE:
				state = WD_STORE_UNKNOWN;
				break;
			
			default:
				wd_store_fail();
				break;
		}
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return state;
}



/* All accounts that the file has now. Others are missing from now on, and count as deleted after some time. */
wi_boolean_t wd_store_set_accounts(wd_store_type_t type, const wd_store_account_t *accounts, wi_uinteger_t count) {
	wi_uinteger_t	i;
	int64_t			now = time(NULL);
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_begin();
	
	if(result) {
		result = (wd_store_execute(NULL, "UPDATE accounts SET deleted = ? WHERE type = ? AND deleted IS NULL AND missing <= ?", "nnn",
								   now, (int64_t) type, now - WD_STORE_MISSING_TIME) == SQLITE_DONE &&
				  wd_store_execute(NULL, "CREATE TEMP TABLE present (identity TEXT PRIMARY KEY)", "") == SQLITE_DONE);
		
		for(i = 0; result && i < count; i++) {
			result = (wd_store_execute(NULL, "INSERT OR IGNORE INTO present (identity) VALUES (?)", "s",
									   accounts[i].identity) == SQLITE_DONE &&
					  wd_store_execute(NULL,
						"INSERT INTO accounts (type, identity, name, fields, created) VALUES (?1, ?2, ?3, ?4, ?5) "
						"ON CONFLICT (type, identity) DO UPDATE SET name = ?3, fields = ?4, missing = NULL "
						"WHERE name != ?3 OR fields != ?4 OR missing IS NOT NULL", "nsssn",
						(int64_t) type, accounts[i].identity, accounts[i].name, accounts[i].fields, now) == SQLITE_DONE);
		}
		
		result = wd_store_end(result &&
			wd_store_execute(NULL,
				"UPDATE accounts SET missing = ? WHERE type = ? AND missing IS NULL AND deleted IS NULL "
				"AND identity NOT IN (SELECT identity FROM present)", "nn", now, (int64_t) type) == SQLITE_DONE &&
			wd_store_execute(NULL, "DROP TABLE present", "") == SQLITE_DONE);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* Its identity never counts again. If this fails, it takes effect at once all the same, and the database gets it later. */
wi_boolean_t wd_store_delete_account(wd_store_type_t type, wi_string_t *identity) {
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	wi_mutable_dictionary_set_data_for_key(wd_store_deleted_accounts, wi_number_with_int32(type), identity);
	
	result = wd_store_begin() && wd_store_end(true);
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* Now, for a user */
wi_boolean_t wd_store_set_login_time(wi_string_t *identity) {
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_begin();
	
	if(result) {
		result = wd_store_end(wd_store_execute(NULL, "UPDATE accounts SET login = ? WHERE type = ? AND identity = ?", "nns",
											   (int64_t) time(NULL), (int64_t) WD_STORE_USER, identity) == SQLITE_DONE);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}
