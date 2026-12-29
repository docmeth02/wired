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

#include <wired/wired.h>

#include "identities.h"
#include "store.h"
#include "store-sqlite.h"

/* The part of the store for pictures that belong to an entry of the chat or of a board. What is in them is in files. */

/* the board is 0 for the chat */
#define WD_STORE_PICTURE_COLUMNS \
	"number, COALESCE(entry, 0), type, size, width, height, name, sender, file, deleted, " \
	"COALESCE((SELECT board FROM posts WHERE posts.number = pictures.entry), 0)"

/* the content of these has to go */
#define WD_STORE_PICTURE_IS_USELESS		"stored AND (deleted OR entry IS NULL)"


static void							wd_store_picture_dealloc(wi_runtime_instance_t *);
static wi_mutable_array_t *			wd_store_read_pictures(const char *, const char *, ...);
static wi_boolean_t					wd_store_change_pictures(const char *, int64_t);


/* "pictures" of the store is the mark of the folders that belong to it.
   
   A picture can lose its entry in many ways, but its row stays until its files are gone. "stored" tells that there may be
   some, and "deleted" that the entry has lost the picture. */
const char							wd_store_pictures_change[] =
	"ALTER TABLE store ADD COLUMN pictures TEXT;"
	"CREATE TABLE pictures ("
		"number INTEGER PRIMARY KEY,"
		"entry INTEGER,"
		"position INTEGER NOT NULL,"
		"type INTEGER NOT NULL,"
		"size INTEGER NOT NULL,"
		"width INTEGER NOT NULL,"
		"height INTEGER NOT NULL,"
		"name TEXT NOT NULL,"
		"sender TEXT NOT NULL,"
		"file TEXT,"
		"stored INTEGER NOT NULL DEFAULT 1,"
		"deleted INTEGER NOT NULL DEFAULT 0"
	");"
	"CREATE INDEX pictures_by_entry ON pictures (entry, position);"
	"CREATE INDEX pictures_by_sender ON pictures (sender, number, size) WHERE stored;"
	"CREATE INDEX pictures_with_file ON pictures (number) WHERE file IS NOT NULL;"
	"CREATE INDEX pictures_useless ON pictures (number) WHERE " WD_STORE_PICTURE_IS_USELESS ";"
	"CREATE TRIGGER entry_pictures AFTER DELETE ON entries BEGIN "
		"UPDATE pictures SET entry = NULL WHERE entry = OLD.number;"
	"END;"
	"CREATE TRIGGER entry_pictures_cleared AFTER UPDATE OF deleted ON entries WHEN NEW.deleted AND NOT OLD.deleted BEGIN "
		"UPDATE pictures SET entry = NULL WHERE entry = NEW.number;"
	"END;"
	"CREATE TRIGGER post_pictures AFTER DELETE ON posts BEGIN "
		"UPDATE pictures SET entry = NULL WHERE entry = OLD.number;"
	"END;"
	"CREATE TRIGGER post_pictures_cleared AFTER UPDATE OF deleted ON posts WHEN NEW.deleted AND NOT OLD.deleted BEGIN "
		"UPDATE pictures SET entry = NULL WHERE entry = NEW.number;"
	"END;";

static wi_runtime_id_t				wd_store_picture_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wd_store_picture_runtime_class = {
	"wd_store_picture_t",
	wd_store_picture_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_store_pictures_init(void) {
	wd_store_picture_runtime_id = wi_runtime_register_class(&wd_store_picture_runtime_class);
}



wd_store_picture_t * wd_store_new_picture(void) {
	return wi_autorelease(wi_runtime_create_instance(wd_store_picture_runtime_id, sizeof(wd_store_picture_t)));
}



static void wd_store_picture_dealloc(wi_runtime_instance_t *instance) {
	wd_store_picture_t	*picture = instance;
	
	wi_release(picture->name);
	wi_release(picture->sender);
	wi_release(picture->file);
}



#pragma mark -

/* What the folders with the files of these pictures are marked with, so that none is mistaken for another. Unlike the
   identifier of the store, a copy keeps it. Returns NULL if it fails. */
wi_string_t * wd_store_mark_of_pictures(void) {
	wi_string_t		*mark = NULL;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_SAFE)) {
		if(!wd_store_end(wd_store_execute(NULL, "UPDATE store SET pictures = ? WHERE pictures IS NULL", "s", wd_identity_random()) == SQLITE_DONE &&
						 wd_store_execute(&mark, "SELECT pictures FROM store", "") == SQLITE_ROW))
			mark = NULL;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return mark;
}



/* One that no entry and no other picture has, also after a crash */
wi_boolean_t wd_store_take_number(uint64_t *number) {
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_reserve_numbers(1);
	
	if(result)
		*number = wd_store_next_number();
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* Must be called within the step that stores the entry. There can be no pictures. */
wi_boolean_t wd_store_insert_pictures(wi_array_t *pictures, uint64_t entry) {
	wd_store_picture_t	*picture;
	wi_uinteger_t		i, count = pictures ? wi_array_count(pictures) : 0;
	
	for(i = 0; i < count; i++) {
		picture = WI_ARRAY(pictures, i);
		
		if(wd_store_execute(NULL,
				"INSERT INTO pictures (number, entry, position, type, size, width, height, name, sender, file) "
				"VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", "nnnnnnnsss",
				(int64_t) picture->number, (int64_t) entry, (int64_t) i, (int64_t) picture->type, (int64_t) picture->size,
				(int64_t) picture->width, (int64_t) picture->height, picture->name, picture->sender, picture->file) != SQLITE_DONE)
			return false;
	}
	
	return true;
}



/* Must be called with the lock held. The result is NULL if there are none. */
wi_boolean_t wd_store_read_pictures_of_entry(uint64_t entry, wi_array_t **pictures) {
	*pictures = wd_store_read_pictures("SELECT " WD_STORE_PICTURE_COLUMNS " FROM pictures WHERE entry = ? ORDER BY position", "n", (int64_t) entry);
	
	if(!*pictures)
		return false;
	
	if(wi_array_count(*pictures) == 0)
		*pictures = NULL;
	
	return true;
}



/* An entry that is changed forgets the pictures that it has lost. Must be called within a step. */
wi_boolean_t wd_store_forget_deleted_pictures(uint64_t entry) {
	return (wd_store_execute(NULL, "UPDATE pictures SET entry = NULL WHERE entry = ? AND deleted", "n", (int64_t) entry) == SQLITE_DONE &&
			wd_store_execute(NULL, "DELETE FROM pictures WHERE entry IS NULL AND NOT stored", "") == SQLITE_DONE);
}



#pragma mark -

/* Returns NULL if there is none, or if this can't be found out */
wd_store_picture_t * wd_store_picture(uint64_t number, wd_store_result_t *result) {
	wi_array_t		*pictures;
	
	wi_lock_lock(wd_store_lock);
	
	pictures = wd_store_connect()
		? wd_store_read_pictures("SELECT " WD_STORE_PICTURE_COLUMNS " FROM pictures WHERE number = ?", "n", (int64_t) number)
		: NULL;
	
	wi_lock_unlock(wd_store_lock);
	
	*result = !pictures ? WD_STORE_FAILED : (wi_array_count(pictures) > 0) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
	
	return (*result == WD_STORE_DONE) ? wi_array_first_data(pictures) : NULL;
}



/* Those that have a file in the attachments, with the lowest number first. Returns NULL if it fails. */
wi_array_t * wd_store_pictures_with_file(uint64_t after, wi_uinteger_t limit) {
	wi_array_t		*pictures;
	
	wi_lock_lock(wd_store_lock);
	
	pictures = wd_store_connect()
		? wd_store_read_pictures("SELECT " WD_STORE_PICTURE_COLUMNS " FROM pictures WHERE file IS NOT NULL AND number > ? ORDER BY number LIMIT ?",
								 "nn", (int64_t) after, (int64_t) limit)
		: NULL;
	
	wi_lock_unlock(wd_store_lock);
	
	return pictures;
}



/* Those whose files have to be deleted. Returns NULL if it fails. */
wi_array_t * wd_store_useless_pictures(uint64_t after, wi_uinteger_t limit) {
	wi_array_t		*pictures;
	
	wi_lock_lock(wd_store_lock);
	
	pictures = wd_store_connect()
		? wd_store_read_pictures("SELECT " WD_STORE_PICTURE_COLUMNS " FROM pictures WHERE " WD_STORE_PICTURE_IS_USELESS " AND number > ? "
								 "ORDER BY number LIMIT ?", "nn", (int64_t) after, (int64_t) limit)
		: NULL;
	
	wi_lock_unlock(wd_store_lock);
	
	return pictures;
}



/* The bytes of all pictures, or of those of a sender, and the number of the oldest one that can still be deleted, or 0 */
wi_boolean_t wd_store_space_of_pictures(wi_string_t *sender, int64_t *size, uint64_t *oldest) {
	int64_t			number = 0;
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = (wd_store_connect() &&
			  ((wd_store_read_number(size, "SELECT SUM(size) FROM pictures WHERE stored AND (?1 IS NULL OR sender = ?1)", "s", sender) &&
				wd_store_read_number(&number, "SELECT MIN(number) FROM pictures WHERE stored AND NOT deleted AND entry IS NOT NULL AND "
									 "(?1 IS NULL OR sender = ?1)", "s", sender)) ||
			   wd_store_fail()));
	
	wi_lock_unlock(wd_store_lock);
	
	*oldest = number;
	
	return result;
}



/* The bytes of the pictures of each sender, or NULL if it fails */
wi_mutable_dictionary_t * wd_store_space_of_senders(void) {
	wi_mutable_dictionary_t	*sizes = NULL;
	sqlite3_stmt			*statement = NULL;
	int						result;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		sizes	= wi_mutable_dictionary();
		result	= sqlite3_prepare_v2(wd_store_database, "SELECT sender, SUM(size) FROM pictures WHERE stored GROUP BY sender", -1, &statement, NULL);
		
		while(result == SQLITE_OK || result == SQLITE_ROW) {
			result = sqlite3_step(statement);
			
			if(result == SQLITE_ROW) {
				wi_mutable_dictionary_set_data_for_key(sizes, wi_number_with_int64(sqlite3_column_int64(statement, 1)),
					wd_store_string_in_column(statement, 0));
			}
		}
		
		sqlite3_finalize(statement);
		
		if(result != SQLITE_DONE) {
			wd_store_fail();
			sizes = NULL;
		}
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return sizes;
}



#pragma mark -

/* The entry stays, and so do the name and the kind of the picture */
wi_boolean_t wd_store_delete_picture(uint64_t number) {
	return wd_store_change_pictures("UPDATE pictures SET deleted = 1 WHERE number = ?", (int64_t) number);
}



/* When it has no file in the attachments any more */
wi_boolean_t wd_store_clear_file_of_picture(uint64_t number) {
	return wd_store_change_pictures("UPDATE pictures SET file = NULL WHERE number = ?", (int64_t) number);
}



/* When it has no files at all any more */
wi_boolean_t wd_store_finish_picture(uint64_t number) {
	return wd_store_change_pictures("UPDATE pictures SET file = NULL, stored = 0 WHERE number = ?", (int64_t) number);
}



static wi_boolean_t wd_store_change_pictures(const char *sql, int64_t number) {
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = (wd_store_begin(WD_STORE_FAST) &&
			  wd_store_end(wd_store_execute(NULL, sql, "n", number) == SQLITE_DONE &&
						   wd_store_execute(NULL, "DELETE FROM pictures WHERE number = ? AND entry IS NULL AND NOT stored", "n", number) == SQLITE_DONE));
	
	wd_store_has_remains = true;
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



#pragma mark -

/* Must be called with the lock held. Returns NULL if it fails. */
static wi_mutable_array_t * wd_store_read_pictures(const char *sql, const char *types, ...) {
	wi_mutable_array_t	*pictures;
	wd_store_picture_t	*picture;
	sqlite3_stmt		*statement;
	va_list				ap;
	int					result;
	
	va_start(ap, types);
	result = wd_store_prepare(&statement, sql, types, ap);
	va_end(ap);
	
	if(result != SQLITE_OK) {
		wd_store_fail();
		
		return NULL;
	}
	
	pictures = wi_mutable_array();
	
	while((result = sqlite3_step(statement)) == SQLITE_ROW) {
		picture				= wd_store_new_picture();
		picture->number		= sqlite3_column_int64(statement, 0);
		picture->entry		= sqlite3_column_int64(statement, 1);
		picture->type		= sqlite3_column_int(statement, 2);
		picture->size		= sqlite3_column_int64(statement, 3);
		picture->width		= sqlite3_column_int(statement, 4);
		picture->height		= sqlite3_column_int(statement, 5);
		picture->name		= wi_retain(wd_store_string_in_column(statement, 6));
		picture->sender		= wi_retain(wd_store_string_in_column(statement, 7));
		picture->file		= wi_retain(wd_store_string_in_column(statement, 8));
		picture->deleted	= (sqlite3_column_int(statement, 9) != 0);
		picture->board		= sqlite3_column_int64(statement, 10);
		
		wi_mutable_array_add_data(pictures, picture);
	}
	
	sqlite3_finalize(statement);
	
	if(result != SQLITE_DONE) {
		wd_store_fail();
		
		return NULL;
	}
	
	return pictures;
}
