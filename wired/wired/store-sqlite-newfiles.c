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

#include <time.h>
#include <wired/wired.h>

#include "store.h"
#include "store-sqlite.h"

/* rows that are changed or read at a time, so that others need not wait for long */
#define WD_STORE_FILES_COUNT			1000

/* for which a file that is missing keeps its number */
#define WD_STORE_FILES_MISSING_TIME		(30 * 86400)

/* a folder with all that is in it */
#define WD_STORE_FILES_AT_PATH			"(path = ?1 OR (path > ?1 || '/' AND path < ?1 || '0'))"

/* The part of the store for the record of the files. "files" of the store is the folder that it is about, and "indexed" tells
   that the index has gone through it once: what it finds until then was there before. */


static void							wd_store_file_dealloc(wi_runtime_instance_t *);
static wi_boolean_t					wd_store_find_file(wd_store_file_t *);
static wi_boolean_t					wd_store_change_file(wd_store_file_t *);
static wi_boolean_t					wd_store_insert_file(wd_store_file_t *, wi_boolean_t);


static wi_runtime_id_t				wd_store_file_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wd_store_file_runtime_class = {
	"wd_store_file_t",
	wd_store_file_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_store_newfiles_init(void) {
	wd_store_file_runtime_id = wi_runtime_register_class(&wd_store_file_runtime_class);
}



wd_store_file_t * wd_store_file(wi_string_t *path, uint64_t inode, uint64_t size, uint64_t modified) {
	wd_store_file_t		*file;
	
	file			= wi_runtime_create_instance(wd_store_file_runtime_id, sizeof(wd_store_file_t));
	file->path		= wi_retain(path);
	file->inode		= inode;
	file->size		= size;
	file->modified	= modified;
	
	return wi_autorelease(file);
}



static void wd_store_file_dealloc(wi_runtime_instance_t *instance) {
	wd_store_file_t		*file = instance;
	
	wi_release(file->path);
	wi_release(file->old_path);
}



#pragma mark -

/* The record begins anew if it is about another folder. Sets the highest number, unless that is NULL. */
wi_boolean_t wd_store_begin_files(wi_string_t *folder, uint64_t *number) {
	wi_boolean_t	result;
	int64_t			is_same = 0, count = 0, last = 0;
	
	do {
		wi_lock_lock(wd_store_lock);
		
		result = (wd_store_connect() &&
				  (wd_store_read_number(&is_same, "SELECT files IS ? FROM store", "s", folder) || wd_store_fail()));
		
		if(result && !is_same) {
			result = wd_store_begin(WD_STORE_FAST);
			
			if(result) {
				result = (wd_store_execute(NULL, "DELETE FROM files WHERE number IN (SELECT number FROM files LIMIT ?)", "n",
										   (int64_t) WD_STORE_FILES_COUNT) == SQLITE_DONE);
				count = sqlite3_changes(wd_store_database);
				
				if(result && count == 0)
					result = (wd_store_execute(NULL, "UPDATE store SET files = ?, indexed = 0", "s", folder) == SQLITE_DONE);
				
				result = wd_store_end(result);
			}
		}
		
		if(result && number)
			result = (wd_store_read_number(&last, "SELECT COALESCE(MAX(number), 0) FROM files", "") || wd_store_fail());
		
		wi_lock_unlock(wd_store_lock);
	} while(result && !is_same && count > 0);
	
	if(number)
		*number = last;
	
	return result;
}



/* The index has gone through all */
wi_boolean_t wd_store_end_files(void) {
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_begin(WD_STORE_FAST);
	
	if(result) {
		result = wd_store_end(wd_store_execute(NULL, "UPDATE store SET indexed = 1 WHERE NOT indexed", "") == SQLITE_DONE &&
							  wd_store_execute(NULL, "DELETE FROM files WHERE missing < ?", "n",
											   (int64_t) time(NULL) - WD_STORE_FILES_MISSING_TIME) == SQLITE_DONE);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



#pragma mark -

/* Sets the state of each, and the number of those that are known. Nothing is changed. */
wi_boolean_t wd_store_find_files(wi_array_t *files) {
	wi_uinteger_t	i;
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_connect();
	
	for(i = 0; result && i < wi_array_count(files); i++)
		result = (wd_store_find_file(WI_ARRAY(files, i)) || wd_store_fail());
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



static wi_boolean_t wd_store_find_file(wd_store_file_t *file) {
	sqlite3_stmt	*statement;
	int				result;
	wi_boolean_t	is_same, is_missing;
	
	file->state = WD_STORE_FILE_NEW;
	
	result = wd_store_query(&statement, "SELECT number, inode = ? AND size = ? AND modified = ?, missing IS NOT NULL, size = ?2 AND modified = ?3 "
							"FROM files WHERE path = ?", "nnns",
							(int64_t) file->inode, (int64_t) file->size, (int64_t) file->modified, file->path);
	
	if(result == SQLITE_ROW) {
		is_same		= sqlite3_column_int(statement, 1);
		is_missing	= sqlite3_column_int(statement, 2);
		
		/* another one in the place of one that was gone is new, but the volume with it may have come back */
		if(!is_missing || sqlite3_column_int(statement, 3)) {
			file->number	= sqlite3_column_int64(statement, 0);
			file->state		= (is_same && !is_missing) ? WD_STORE_FILE_KNOWN : WD_STORE_FILE_CHANGED;
		}
	}
	
	sqlite3_finalize(statement);
	
	if(result != SQLITE_DONE)
		return (result == SQLITE_ROW);
	
	/* numbers of files are used again on some volumes, so the number is not enough */
	result = wd_store_query(&statement, "SELECT number, path FROM files WHERE inode = ? AND size = ? AND modified = ? LIMIT 1", "nnn",
							(int64_t) file->inode, (int64_t) file->size, (int64_t) file->modified);
	
	if(result == SQLITE_ROW) {
		file->number	= sqlite3_column_int64(statement, 0);
		file->old_path	= wi_retain(wd_store_string_in_column(statement, 1));
		file->state		= WD_STORE_FILE_CHANGED;
	}
	
	sqlite3_finalize(statement);
	
	return (result == SQLITE_ROW || result == SQLITE_DONE);
}



/* What the index has found. Those that are new get their number. */
wi_boolean_t wd_store_change_files(wi_array_t *files) {
	wd_store_file_t		*file;
	wi_uinteger_t		i, count = 0;
	wi_boolean_t		result = true;
	
	for(i = 0; i < wi_array_count(files); i++) {
		file = WI_ARRAY(files, i);
		
		if(file->state != WD_STORE_FILE_KNOWN)
			count++;
	}
	
	if(count == 0)
		return true;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_begin(WD_STORE_FAST);
	
	if(result) {
		for(i = 0; result && i < wi_array_count(files); i++)
			result = wd_store_change_file(WI_ARRAY(files, i));
		
		result = wd_store_end(result);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



static wi_boolean_t wd_store_change_file(wd_store_file_t *file) {
	switch(file->state) {
		case WD_STORE_FILE_KNOWN:
			return true;
		
		case WD_STORE_FILE_CHANGED:
			return (wd_store_execute(NULL,
				"UPDATE OR REPLACE files SET path = ?, inode = ?, size = ?, modified = ?, missing = NULL WHERE number = ?", "snnnn",
				file->path, (int64_t) file->inode, (int64_t) file->size, (int64_t) file->modified, (int64_t) file->number) == SQLITE_DONE);
		
		case WD_STORE_FILE_NEW:
			return wd_store_insert_file(file, false);
	}
	
	return false;
}



/* The time never goes back, so that the numbers have the same order. An upload is new also before the index knows the others. */
static wi_boolean_t wd_store_insert_file(wd_store_file_t *file, wi_boolean_t is_upload) {
	if(wd_store_execute(NULL,
			"INSERT OR REPLACE INTO files (path, inode, size, modified, found) SELECT ?1, ?2, ?3, ?4, "
			"CASE WHEN ?6 OR indexed THEN MAX(?5, COALESCE((SELECT MAX(found) FROM files WHERE found IS NOT NULL), 0)) END FROM store", "snnnnn",
			file->path, (int64_t) file->inode, (int64_t) file->size, (int64_t) file->modified, (int64_t) time(NULL), (int64_t) is_upload) != SQLITE_DONE)
		return false;
	
	file->number = sqlite3_last_insert_rowid(wd_store_database);
	
	return true;
}



/* Those after the first number up to the last one, in parts, or NULL if it fails */
wi_mutable_array_t * wd_store_numbers_of_files(uint64_t first, uint64_t last) {
	wi_mutable_array_t	*numbers = NULL;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		numbers = wd_store_read_numbers("SELECT number FROM files WHERE number > ? AND number <= ? AND missing IS NULL ORDER BY number LIMIT ?", "nnn",
										(int64_t) first, (int64_t) last, (int64_t) WD_STORE_FILES_COUNT);
		
		if(!numbers)
			wd_store_fail();
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return numbers;
}



wi_boolean_t wd_store_set_files_missing(wi_array_t *numbers) {
	wi_uinteger_t	i;
	int64_t			now = time(NULL);
	wi_boolean_t	result;
	
	if(wi_array_count(numbers) == 0)
		return true;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_begin(WD_STORE_FAST);
	
	if(result) {
		for(i = 0; result && i < wi_array_count(numbers); i++) {
			result = (wd_store_execute(NULL, "UPDATE files SET missing = ? WHERE number = ?", "nn",
									   now, wi_number_int64(WI_ARRAY(numbers, i))) == SQLITE_DONE);
		}
		
		result = wd_store_end(result);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



#pragma mark -

/* One that is new now, unless the index was faster */
wi_boolean_t wd_store_add_file(wd_store_file_t *file) {
	wi_boolean_t	result;
	int64_t			exists;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_begin(WD_STORE_FAST);
	
	if(result) {
		result = wd_store_read_number(&exists,
			"SELECT EXISTS (SELECT 1 FROM files WHERE path = ? AND inode = ? AND size = ? AND modified = ? AND found IS NOT NULL AND missing IS NULL)",
			"snnn", file->path, (int64_t) file->inode, (int64_t) file->size, (int64_t) file->modified);
		
		if(result && !exists)
			result = wd_store_insert_file(file, true);
		
		result = wd_store_end(result);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* A file or a folder */
wi_boolean_t wd_store_move_files(wi_string_t *path, wi_string_t *new_path) {
	return (wd_store_change_row("UPDATE OR REPLACE files SET path = ?2 || substr(path, length(?1) + 1) WHERE " WD_STORE_FILES_AT_PATH, "ss",
								path, new_path) != WD_STORE_FAILED);
}



wi_boolean_t wd_store_delete_files(wi_string_t *path) {
	return (wd_store_change_row("DELETE FROM files WHERE " WD_STORE_FILES_AT_PATH, "s", path) != WD_STORE_FAILED);
}



#pragma mark -

/* Those that were found since the time and have a lower number, with the highest one first, or NULL if it fails */
wi_array_t * wd_store_files(uint64_t since, uint64_t before, wi_uinteger_t limit) {
	wi_mutable_array_t		*files = NULL;
	wd_store_file_t			*file;
	sqlite3_stmt			*statement;
	int						result;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		files	= wi_mutable_array();
		result	= wd_store_query(&statement,
			"SELECT path, number, found FROM files WHERE number < ?1 AND "
			"number >= (SELECT number FROM files WHERE found >= ?2 ORDER BY found, number LIMIT 1) AND found IS NOT NULL AND missing IS NULL "
			"ORDER BY number DESC LIMIT ?3", "nnn", (int64_t) before, (int64_t) since, (int64_t) limit);
		
		for(; result == SQLITE_ROW; result = sqlite3_step(statement)) {
			file			= wd_store_file(wd_store_string_in_column(statement, 0), 0, 0, 0);
			file->number	= sqlite3_column_int64(statement, 1);
			file->found		= sqlite3_column_int64(statement, 2);
			
			wi_mutable_array_add_data(files, file);
		}
		
		sqlite3_finalize(statement);
		
		if(result != SQLITE_DONE) {
			wd_store_fail();
			files = NULL;
		}
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return files;
}
