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
#include "store-sqlite.h"

/* between attempts to open the database again */
#define WD_STORE_RETRY_INTERVAL		5.0

/* seconds that an account stays known without a line in its file */
#define WD_STORE_MISSING_TIME		(90 * 86400)

/* numbers that the disk must know about at the same time, before the first one is used */
#define WD_STORE_NUMBERS			1000

/* bytes of an entry apart from its strings, and what a sender and all guests together may have of the history */
#define WD_STORE_ENTRY_SIZE			200
#define WD_STORE_SENDER_SHARE(size)	((size) / 10)
#define WD_STORE_GUESTS_SHARE(size)	((size) / 2)

/* names in the table of sizes for what is no sender */
#define WD_STORE_ALL				""
#define WD_STORE_GUESTS				"guests"

/* free pages that the file keeps, and how many are given back at the same time */
#define WD_STORE_FREE_PAGES			1024
#define WD_STORE_VACUUM_PAGES		"2000"

#define WD_STORE_CODE_COLUMNS		"number, hash, creator, created, expires, note"

#define WD_STORE_ENTRY_COLUMNS		"number, type, time, nick, login, text, member, identity, session, address, edited, style, reply, deleted"

/* the current topic, which stays whatever its age is */
#define WD_STORE_TOPIC_NUMBER		"(SELECT MAX(number) FROM entries WHERE type = 3)"



/* only the identity stays of an account that was deleted, so that it is never taken for that of another one */
#define WD_STORE_NOTHING_OF_ACCOUNT		"name = '', fields = '', login = NULL, password = NULL, since = NULL, logout = NULL, hidden = 0"

/* from each version to the next one */
static const char					*wd_store_changes[WD_STORE_VERSION] = {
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
	");",
	
	/* "reserved" is the highest number that an entry may have had, and "entry" the one when the account was new */
	"ALTER TABLE store ADD COLUMN reserved INTEGER NOT NULL DEFAULT 0;"
	"ALTER TABLE accounts ADD COLUMN entry INTEGER NOT NULL DEFAULT 0;"
	"CREATE TABLE entries ("
		"number INTEGER PRIMARY KEY,"
		"type INTEGER NOT NULL,"
		"time INTEGER NOT NULL,"
		"size INTEGER NOT NULL,"
		"member INTEGER NOT NULL,"
		"identity TEXT,"
		"session TEXT,"
		"address TEXT,"
		"edited INTEGER NOT NULL DEFAULT 0,"
		"nick TEXT NOT NULL,"
		"login TEXT NOT NULL,"
		"text TEXT NOT NULL,"
		"sender TEXT AS (CASE WHEN type = 3 THEN NULL WHEN member THEN COALESCE(identity, session) ELSE address END)"
	");"
	"CREATE INDEX entries_by_time ON entries (time);"
	"CREATE INDEX entries_by_identity ON entries (identity);"
	"CREATE INDEX entries_topics ON entries (number) WHERE type = 3;"
	"CREATE TABLE sizes (name TEXT PRIMARY KEY, size INTEGER NOT NULL) WITHOUT ROWID;"
	"CREATE TRIGGER entry_added AFTER INSERT ON entries BEGIN "
		"INSERT INTO sizes SELECT name, NEW.size FROM (SELECT '' AS name UNION ALL SELECT NEW.sender UNION ALL "
			"SELECT 'guests' WHERE NOT NEW.member AND NEW.sender IS NOT NULL) WHERE name IS NOT NULL "
			"ON CONFLICT (name) DO UPDATE SET size = size + excluded.size;"
	"END;"
	"CREATE TRIGGER entry_changed AFTER UPDATE OF size ON entries BEGIN "
		"UPDATE sizes SET size = size + NEW.size - OLD.size WHERE name = '' OR name = OLD.sender OR "
			"(name = 'guests' AND NOT OLD.member AND OLD.sender IS NOT NULL);"
	"END;"
	"CREATE TRIGGER entry_deleted AFTER DELETE ON entries BEGIN "
		"UPDATE sizes SET size = size - OLD.size WHERE name = '' OR name = OLD.sender OR "
			"(name = 'guests' AND NOT OLD.member AND OLD.sender IS NOT NULL);"
		"DELETE FROM sizes WHERE name = OLD.sender AND size <= 0;"
	"END;"
	"CREATE TABLE markers ("
		"identity TEXT NOT NULL,"
		"conversation TEXT NOT NULL,"
		"entry INTEGER NOT NULL,"
		"PRIMARY KEY (identity, conversation)"
	") WITHOUT ROWID;",
	
	"ALTER TABLE entries ADD COLUMN style TEXT;",
	
	/* the "account" of a code is the identity that a registration has reserved it for */
	"ALTER TABLE accounts ADD COLUMN inviter TEXT;"
	"CREATE TABLE codes ("
		"number INTEGER PRIMARY KEY AUTOINCREMENT,"
		"hash TEXT NOT NULL UNIQUE,"
		"creator TEXT NOT NULL,"
		"created INTEGER NOT NULL,"
		"expires INTEGER NOT NULL,"
		"note TEXT NOT NULL,"
		"account TEXT UNIQUE"
	");"
	"CREATE TABLE pages ("
		"number INTEGER PRIMARY KEY AUTOINCREMENT,"
		"time INTEGER NOT NULL,"
		"sender TEXT NOT NULL,"
		"nick TEXT NOT NULL,"
		"login TEXT NOT NULL,"
		"text TEXT NOT NULL,"
		"member INTEGER NOT NULL"
	");",
	
	/* "news" of the store tells that the news have had their board once. A board is there as "deleted" until its entries are
	   gone. The news file is known by the keys of its posts, with the numbers in the file that was written last, and in the
	   one that was noted before it is written. */
	"ALTER TABLE store ADD COLUMN news INTEGER NOT NULL DEFAULT 0;"
	"CREATE TABLE boards ("
		"number INTEGER PRIMARY KEY AUTOINCREMENT,"
		"name TEXT NOT NULL,"
		"about TEXT NOT NULL,"
		"closed INTEGER NOT NULL,"
		"bulletin INTEGER NOT NULL,"
		"news INTEGER NOT NULL,"
		"position INTEGER NOT NULL,"
		"topics INTEGER NOT NULL DEFAULT 0,"
		"deleted INTEGER NOT NULL DEFAULT 0"
	");"
	"CREATE UNIQUE INDEX boards_news ON boards (news) WHERE news;"
	"CREATE TABLE access ("
		"board INTEGER NOT NULL,"
		"type INTEGER NOT NULL,"
		"identity TEXT NOT NULL,"
		"read INTEGER NOT NULL,"
		"topics INTEGER NOT NULL,"
		"replies INTEGER NOT NULL,"
		"PRIMARY KEY (board, type, identity)"
	") WITHOUT ROWID;"
	"CREATE TABLE posts ("
		"number INTEGER PRIMARY KEY,"
		"board INTEGER NOT NULL,"
		"topic INTEGER NOT NULL,"
		"reply INTEGER,"
		"time INTEGER NOT NULL,"
		"member INTEGER NOT NULL,"
		"identity TEXT,"
		"session TEXT,"
		"edited INTEGER NOT NULL,"
		"deleted INTEGER NOT NULL DEFAULT 0,"
		"old INTEGER NOT NULL,"
		"listed INTEGER NOT NULL DEFAULT 1,"
		"replies INTEGER NOT NULL DEFAULT 0,"
		"last INTEGER,"
		"nick TEXT NOT NULL,"
		"login TEXT NOT NULL,"
		"title TEXT,"
		"text TEXT NOT NULL,"
		"style TEXT,"
		"news TEXT"
	");"
	"CREATE INDEX posts_by_board ON posts (board, number, deleted, old, member, identity);"
	"CREATE INDEX posts_by_topic ON posts (topic, number, deleted, old, member, identity);"
	"CREATE INDEX posts_topics ON posts (board, number) WHERE reply IS NULL;"
	"CREATE INDEX posts_topics_by_last ON posts (board, last) WHERE reply IS NULL;"
	"CREATE INDEX posts_news ON posts (board, number) WHERE reply IS NULL AND listed AND NOT deleted;"
	"CREATE INDEX posts_by_reply ON posts (reply) WHERE reply IS NOT NULL;"
	"CREATE INDEX posts_by_identity ON posts (identity) WHERE identity IS NOT NULL;"
	"CREATE INDEX posts_deleted ON posts (number) WHERE deleted;"
	"CREATE TRIGGER topic_added AFTER INSERT ON posts WHEN NEW.reply IS NULL BEGIN "
		"UPDATE boards SET topics = topics + 1 WHERE number = NEW.board;"
	"END;"
	"CREATE TRIGGER topic_deleted AFTER DELETE ON posts WHEN OLD.reply IS NULL BEGIN "
		"UPDATE boards SET topics = topics - 1 WHERE number = OLD.board;"
		"DELETE FROM topicmarkers WHERE topic = OLD.number;"
	"END;"
	"CREATE TRIGGER reply_added AFTER INSERT ON posts WHEN NEW.reply IS NOT NULL BEGIN "
		"UPDATE posts SET replies = replies + 1, last = NEW.number WHERE number = NEW.topic;"
	"END;"
	"CREATE TRIGGER post_cleared AFTER UPDATE OF deleted ON posts WHEN NEW.deleted AND NOT OLD.deleted BEGIN "
		"UPDATE posts SET replies = replies - (NEW.reply IS NOT NULL), "
			"last = (SELECT number FROM posts WHERE topic = NEW.topic AND NOT deleted ORDER BY number DESC LIMIT 1) WHERE number = NEW.topic;"
	"END;"
	"CREATE TRIGGER reply_deleted AFTER DELETE ON posts WHEN OLD.reply IS NOT NULL AND NOT OLD.deleted BEGIN "
		"UPDATE posts SET replies = replies - 1, "
			"last = (SELECT number FROM posts WHERE topic = OLD.topic AND NOT deleted ORDER BY number DESC LIMIT 1) WHERE number = OLD.topic;"
	"END;"
	"CREATE TABLE topicmarkers ("
		"identity TEXT NOT NULL,"
		"topic INTEGER NOT NULL,"
		"board INTEGER NOT NULL,"
		"entry INTEGER NOT NULL,"
		"PRIMARY KEY (identity, topic)"
	") WITHOUT ROWID;"
	"CREATE INDEX topicmarkers_by_topic ON topicmarkers (topic);"
	"CREATE TABLE newsfile (key TEXT PRIMARY KEY, written INTEGER NOT NULL, noted INTEGER NOT NULL) WITHOUT ROWID;",
	
	/* "unwanted" of an account that is deleted or missing tells that its entries have to go as well, and "password" changes with the
	   password */
	"ALTER TABLE accounts ADD COLUMN unwanted INTEGER NOT NULL DEFAULT 0;"
	"ALTER TABLE accounts ADD COLUMN password TEXT;",
	
	/* An entry that is "deleted" keeps the place that others have answered. It counts for nobody. */
	"ALTER TABLE entries ADD COLUMN reply INTEGER;"
	"ALTER TABLE entries ADD COLUMN deleted INTEGER NOT NULL DEFAULT 0;"
	"CREATE INDEX entries_by_reply ON entries (reply) WHERE reply IS NOT NULL;"
	"DROP TRIGGER entry_changed;"
	"CREATE TRIGGER entry_changed AFTER UPDATE OF size ON entries BEGIN "
		"UPDATE sizes SET size = size + NEW.size - OLD.size WHERE name = '';"
		"UPDATE sizes SET size = size + CASE WHEN NEW.deleted THEN 0 ELSE NEW.size END - OLD.size WHERE name = OLD.sender OR "
			"(name = 'guests' AND NOT OLD.member AND OLD.sender IS NOT NULL);"
		"DELETE FROM sizes WHERE name = OLD.sender AND size <= 0;"
	"END;"
	
	/* to entries of the chat and of boards, which never have the same number */
	"CREATE TABLE reactions ("
		"number INTEGER PRIMARY KEY,"
		"entry INTEGER NOT NULL,"
		"emoji TEXT NOT NULL,"
		"position INTEGER NOT NULL,"
		"identity TEXT NOT NULL,"
		"nick TEXT NOT NULL,"
		"login TEXT NOT NULL,"
		"UNIQUE (entry, emoji, identity)"
	");"
	"CREATE INDEX reactions_by_identity ON reactions (identity);"
	"CREATE TRIGGER entry_with_reactions_deleted AFTER DELETE ON entries BEGIN DELETE FROM reactions WHERE entry = OLD.number; END;"
	"CREATE TRIGGER entry_with_reactions_cleared AFTER UPDATE OF deleted ON entries BEGIN DELETE FROM reactions WHERE entry = OLD.number; END;"
	"CREATE TRIGGER post_with_reactions_deleted AFTER DELETE ON posts BEGIN DELETE FROM reactions WHERE entry = OLD.number; END;"
	"CREATE TRIGGER post_with_reactions_cleared AFTER UPDATE OF deleted ON posts BEGIN DELETE FROM reactions WHERE entry = OLD.number; END;"
	
	/* "created" of an account is only when the store has seen it for the first time, and "since" is when it was really new */
	"ALTER TABLE accounts ADD COLUMN since INTEGER;"
	"ALTER TABLE accounts ADD COLUMN logout INTEGER;"
	"ALTER TABLE accounts ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0;"
	"CREATE TABLE profiles (identity TEXT PRIMARY KEY, text TEXT, style TEXT, image TEXT, links TEXT);"
	"CREATE TABLE connects ("
		"number INTEGER PRIMARY KEY AUTOINCREMENT,"
		"time INTEGER NOT NULL,"
		"nick TEXT NOT NULL,"
		"login TEXT NOT NULL,"
		"member INTEGER NOT NULL,"
		"identity TEXT"
	");"
	"CREATE INDEX connects_by_time ON connects (time);"
	
	"ALTER TABLE store ADD COLUMN files TEXT;"
	"ALTER TABLE store ADD COLUMN indexed INTEGER NOT NULL DEFAULT 0;"
	"CREATE TABLE files ("
		"number INTEGER PRIMARY KEY AUTOINCREMENT,"
		"path TEXT NOT NULL UNIQUE,"
		"inode INTEGER NOT NULL,"
		"size INTEGER NOT NULL,"
		"modified INTEGER NOT NULL,"
		"found INTEGER,"
		"missing INTEGER"
	");"
	"CREATE INDEX files_by_inode ON files (inode);"
	"CREATE INDEX files_by_time ON files (found, number) WHERE found IS NOT NULL;"
	
	/* "client" is the address that counts for limits */
	"CREATE TABLE applications ("
		"number INTEGER PRIMARY KEY,"
		"login TEXT NOT NULL UNIQUE COLLATE NOCASE,"
		"password TEXT NOT NULL,"
		"text TEXT NOT NULL,"
		"ip TEXT NOT NULL,"
		"client TEXT NOT NULL,"
		"time INTEGER NOT NULL"
	");"
	
	"CREATE TRIGGER account_deleted AFTER UPDATE OF deleted ON accounts WHEN NEW.deleted IS NOT NULL BEGIN "
		"DELETE FROM reactions WHERE identity = NEW.identity;"
		"DELETE FROM profiles WHERE identity = NEW.identity;"
		"DELETE FROM connects WHERE identity = NEW.identity;"
	"END;",
	
	wd_store_pictures_change,
	
	/* "client" is the address that counts for limits */
	"CREATE TABLE bans ("
		"number INTEGER PRIMARY KEY,"
		"client TEXT NOT NULL UNIQUE,"
		"time INTEGER NOT NULL,"
		"expires INTEGER NOT NULL,"
		"user TEXT NOT NULL,"
		"user_nick TEXT NOT NULL,"
		"member INTEGER NOT NULL,"
		"login TEXT NOT NULL,"
		"nick TEXT NOT NULL,"
		"reason TEXT NOT NULL"
	");"
	
	/* "sender" is an identity or a client, and "dropbox" what a path was in at that time. "member" is 0 for failed logins,
	   registrations and what guests do, and NULL for what was changed in the config file. Which of the others have a value depends
	   on the event, see events.c. */
	"CREATE TABLE events ("
		"number INTEGER PRIMARY KEY AUTOINCREMENT,"
		"time INTEGER NOT NULL,"
		"event TEXT NOT NULL,"
		"sender TEXT,"
		"nick TEXT,"
		"login TEXT,"
		"member INTEGER,"
		"user TEXT,"
		"user_nick TEXT,"
		"ip TEXT,"
		"subject TEXT,"
		"board INTEGER,"
		"path TEXT,"
		"target TEXT,"
		"dropbox INTEGER NOT NULL DEFAULT 0,"
		"old TEXT,"
		"new TEXT,"
		"shortened INTEGER NOT NULL DEFAULT 0,"
		"text TEXT,"
		"amount INTEGER,"
		"flag INTEGER,"
		"last INTEGER"
	");"
	"CREATE INDEX events_by_time ON events (time);"
	"CREATE INDEX events_by_sender ON events (sender, event);"
	"CREATE INDEX events_from_outside ON events (number) WHERE member = 0;"
};


static wi_boolean_t					wd_store_open_database(wi_boolean_t);
static wi_boolean_t					wd_store_create_file(void);
static wi_boolean_t					wd_store_prepare_database(void);
static void							wd_store_close_database(void);
static wi_boolean_t					wd_store_change_database(int64_t);
static wi_boolean_t					wd_store_delete_accounts(void);
static wi_array_t *					wd_store_read_strings(const char *);
static wi_boolean_t					wd_store_fail_with_reason(wi_string_t *);

static void							wd_store_entry_dealloc(wi_runtime_instance_t *);
static wi_boolean_t					wd_store_insert_entry(wd_store_entry_t *);
static wi_boolean_t					wd_store_has_room(wd_store_entry_t *, int64_t, wi_boolean_t *);
static wi_boolean_t					wd_store_delete_excess(int *);
static wi_boolean_t					wd_store_remove_entry(uint64_t, wi_mutable_array_t *);
static int64_t						wd_store_entry_size(wd_store_entry_t *);
static wi_boolean_t					wd_store_clean_up(void);
static wd_store_entry_t *			wd_store_read_entry(wd_store_result_t *, const char *, int64_t);
static wi_mutable_array_t *			wd_store_read_entries(wi_boolean_t *, const char *, const char *, ...);

static void							wd_store_code_dealloc(wi_runtime_instance_t *);
static wi_array_t *					wd_store_read_codes(const char *, const char *, ...);
static wd_store_code_t *			wd_store_read_code(wi_array_t *, wd_store_result_t *);

static void							wd_store_page_dealloc(wi_runtime_instance_t *);


wi_lock_t							*wd_store_lock;
sqlite3								*wd_store_database;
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

/* those of them whose entries have to go as well */
static wi_mutable_set_t				*wd_store_unwanted_accounts;

/* The highest number that was assigned, and the one up to which the disk knows about them. They only get higher while the
   server runs. */
static int64_t						wd_store_last_number;
static int64_t						wd_store_reserved_number;

/* seconds and bytes */
static int64_t						wd_store_history_time;
static int64_t						wd_store_history_size;

wi_boolean_t						wd_store_has_remains;

static wi_runtime_id_t				wd_store_entry_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wd_store_entry_runtime_class = {
	"wd_store_entry_t",
	wd_store_entry_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};

static wi_runtime_id_t				wd_store_code_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wd_store_code_runtime_class = {
	"wd_store_code_t",
	wd_store_code_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};

static wi_runtime_id_t				wd_store_page_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wd_store_page_runtime_class = {
	"wd_store_page_t",
	wd_store_page_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_store_init(void) {
	wd_store_entry_runtime_id	= wi_runtime_register_class(&wd_store_entry_runtime_class);
	wd_store_code_runtime_id	= wi_runtime_register_class(&wd_store_code_runtime_class);
	wd_store_page_runtime_id	= wi_runtime_register_class(&wd_store_page_runtime_class);
	wd_store_boards_init();
	wd_store_reactions_init();
	wd_store_profiles_init();
	wd_store_newfiles_init();
	wd_store_applications_init();
	wd_store_bans_init();
	wd_store_events_init();
	wd_store_pictures_init();
	
	wd_store_lock				= wi_lock_init(wi_lock_alloc());
	wd_store_deleted_accounts	= wi_dictionary_init(wi_mutable_dictionary_alloc());
	wd_store_unwanted_accounts	= wi_set_init(wi_mutable_set_alloc());
}



/* If it fails, each operation tries again */
void wd_store_open(wi_string_t *path) {
	wi_lock_lock(wd_store_lock);
	
	wi_release(wd_store_path);
	wd_store_path				= wi_retain(path);
	wd_store_attempt_time		= 0.0;
	wd_store_was_open			= false;
	wd_store_is_busy			= false;
	wd_store_is_failing			= false;
	wd_store_last_number		= 0;
	
	wd_store_connect();
	
	wi_lock_unlock(wd_store_lock);
}



/* Operations fail from now on */
void wd_store_close(void) {
	wi_lock_lock(wd_store_lock);
	
	/* the last chance for them */
	if(wi_dictionary_count(wd_store_deleted_accounts) > 0) {
		wd_store_attempt_time = 0.0;
		
		if(wd_store_begin(WD_STORE_SAFE))
			wd_store_end(true);
	}
	
	if(wd_store_database) {
		/* without a crash, no number is left out */
		if(wd_store_last_number < wd_store_reserved_number && wd_store_begin(WD_STORE_SAFE))
			wd_store_end(wd_store_execute(NULL, "UPDATE store SET reserved = ?", "n", wd_store_last_number) == SQLITE_DONE);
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
wi_boolean_t wd_store_connect(void) {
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



/* The file must exist. On Windows, SQLite would give the files that it creates next to it the rights of the folder. */
int wd_store_open_connection(wi_string_t *path, sqlite3 **database) {
#ifdef _WIN32
	sqlite3_vfs		*vfs;
	int				result;
	
	*database	= NULL;
	vfs			= sqlite3_vfs_find(NULL);
	result		= vfs ? vfs->xSetSystemCall(vfs, "CreateFileW", (sqlite3_syscall_ptr) wi_windows_create_private_file) : SQLITE_ERROR;
	
	if(result != SQLITE_OK)
		return result;
#endif
	
	return sqlite3_open_v2(wi_string_cstring(path), database, SQLITE_OPEN_READWRITE, NULL);
}



static wi_boolean_t wd_store_open_database(wi_boolean_t create) {
	if(create && !wd_store_create_file())
		return false;
	
	if(wd_store_open_connection(wd_store_path, &wd_store_database) != SQLITE_OK)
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
	wi_string_t		*identifier;
	int64_t			version, tables, reserved;
	int				result, persistent = 0;
	
	if(!wd_store_read_number(&version, "PRAGMA user_version", ""))
		return wd_store_fail();
	
	if(version > WD_STORE_VERSION)
		return wd_store_fail_with_reason(WI_STR("The file belongs to a newer version"));
	
	if(version <= 0) {
		if(!wd_store_read_number(&tables, "SELECT COUNT(*) FROM sqlite_master", ""))
			return wd_store_fail();
		
		if(version < 0 || tables > 0)
			return wd_store_fail_with_reason(WI_STR("The file belongs to another program"));
		
		if(!wd_store_change_database(version))
			return wd_store_fail();
		
		version = WD_STORE_VERSION;
	}
	
	/* until it is certain that this is the right file, it must stay as it is */
	result = wd_store_execute(&identifier, "SELECT identifier FROM store", "");
	
	if(result == SQLITE_DONE)
		return wd_store_fail_with_reason(WI_STR("The file is incomplete"));
	else if(result != SQLITE_ROW)
		return wd_store_fail();
	
	/* clients keep numbers of the other one */
	if(wd_store_was_open && !wi_is_equal(identifier, wd_store_current_identifier))
		return wd_store_fail_with_reason(WI_STR("Another file has taken its place, which needs a restart"));
	
	if((version < WD_STORE_VERSION && !wd_store_change_database(version)) ||
	   !wd_store_read_number(&reserved, "SELECT reserved FROM store", ""))
		return wd_store_fail();
	
	/* not every volume can have a log beside the database, which works without it. What is deleted is overwritten. */
	if(wd_store_execute(NULL, "PRAGMA journal_mode = WAL", "") != SQLITE_ROW ||
	   wd_store_execute(NULL, "PRAGMA secure_delete = ON", "") != SQLITE_ROW ||
	   wd_store_execute(NULL, "PRAGMA temp_store = MEMORY", "") != SQLITE_DONE)
		return wd_store_fail();
	
	/* the SQLite of macOS would leave it there when the database is closed */
	sqlite3_file_control(wd_store_database, "main", SQLITE_FCNTL_PERSIST_WAL, &persistent);
	
	wi_release(wd_store_current_identifier);
	wd_store_current_identifier	= wi_retain(identifier);
	wd_store_reserved_number	= reserved;
	wd_store_last_number		= WI_MAX(wd_store_last_number, reserved);
	
	/* a crash can have left something there */
	wd_store_has_remains		= true;
	
	return true;
}



/* The file can get smaller again only if this was set before the first table, or if everything is written again */
static wi_boolean_t wd_store_change_database(int64_t version) {
	int64_t		i;
	
	if(sqlite3_exec(wd_store_database, "PRAGMA auto_vacuum = INCREMENTAL", NULL, NULL, NULL) != SQLITE_OK ||
	   (version == 1 && sqlite3_exec(wd_store_database, "VACUUM", NULL, NULL, NULL) != SQLITE_OK) ||
	   sqlite3_exec(wd_store_database, "BEGIN IMMEDIATE", NULL, NULL, NULL) != SQLITE_OK)
		return false;
	
	for(i = version; i < WD_STORE_VERSION; i++) {
		if(sqlite3_exec(wd_store_database, wd_store_changes[i], NULL, NULL, NULL) != SQLITE_OK)
			return false;
	}
	
	if(version == 0 && wd_store_execute(NULL, "INSERT INTO store (identifier) VALUES (?)", "s", wd_identity_random()) != SQLITE_DONE)
		return false;
	
	return (wd_store_execute(NULL, wi_string_cstring(wi_string_with_format(WI_STR("PRAGMA user_version = %d"), WD_STORE_VERSION)), "") == SQLITE_DONE &&
			wd_store_execute(NULL, "COMMIT", "") == SQLITE_DONE);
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

/* The types of the values are "s" for a string, which can be NULL, and "n" for a number of 64 bits */
int wd_store_prepare(sqlite3_stmt **statement, const char *sql, const char *types, va_list ap) {
	wi_string_t		*value;
	int				i, result;
	
	result = sqlite3_prepare_v2(wd_store_database, sql, -1, statement, NULL);
	
	if(result != SQLITE_OK)
		return result;
	
	for(i = 0; types[i]; i++) {
		if(types[i] == 's') {
			value = va_arg(ap, wi_string_t *);
			
			if(value)
				sqlite3_bind_text(*statement, i + 1, wi_string_cstring(value), wi_string_length(value), SQLITE_TRANSIENT);
		} else {
			sqlite3_bind_int64(*statement, i + 1, va_arg(ap, int64_t));
		}
	}
	
	return SQLITE_OK;
}



/* Runs a statement up to its first row, whose first column becomes the result */
int wd_store_execute(wi_string_t **string, const char *sql, const char *types, ...) {
	sqlite3_stmt	*statement;
	va_list			ap;
	int				result;
	
	if(string)
		*string = NULL;
	
	va_start(ap, types);
	result = wd_store_prepare(&statement, sql, types, ap);
	va_end(ap);
	
	if(result != SQLITE_OK)
		return result;
	
	result = sqlite3_step(statement);
	
	if(result == SQLITE_ROW && string)
		*string = wd_store_string_in_column(statement, 0);
	
	sqlite3_finalize(statement);
	
	return result;
}



/* For several rows. The result is the one of the first step, and the statement has to be finalized. */
int wd_store_query(sqlite3_stmt **statement, const char *sql, const char *types, ...) {
	va_list		ap;
	int			result;
	
	va_start(ap, types);
	result = wd_store_prepare(statement, sql, types, ap);
	va_end(ap);
	
	return (result == SQLITE_OK) ? sqlite3_step(*statement) : result;
}



/* The numbers in all rows, or NULL if there is an error */
wi_mutable_array_t * wd_store_read_numbers(const char *sql, const char *types, ...) {
	wi_mutable_array_t	*numbers;
	sqlite3_stmt		*statement;
	va_list				ap;
	int					result;
	
	va_start(ap, types);
	result = wd_store_prepare(&statement, sql, types, ap);
	va_end(ap);
	
	if(result != SQLITE_OK)
		return NULL;
	
	numbers = wi_mutable_array();
	
	while(sqlite3_step(statement) == SQLITE_ROW)
		wi_mutable_array_add_data(numbers, wi_number_with_int64(sqlite3_column_int64(statement, 0)));
	
	return (sqlite3_finalize(statement) == SQLITE_OK) ? numbers : NULL;
}



/* The number in the only row, or 0 if this is NULL. Returns false if there is an error or no row. */
wi_boolean_t wd_store_read_number(int64_t *number, const char *sql, const char *types, ...) {
	sqlite3_stmt	*statement;
	va_list			ap;
	int				result;
	
	va_start(ap, types);
	result = wd_store_prepare(&statement, sql, types, ap);
	va_end(ap);
	
	if(result != SQLITE_OK)
		return false;
	
	result	= sqlite3_step(statement);
	*number	= (result == SQLITE_ROW) ? sqlite3_column_int64(statement, 0) : 0;
	
	sqlite3_finalize(statement);
	
	return (result == SQLITE_ROW);
}



wi_string_t * wd_store_string_in_column(sqlite3_stmt *statement, int column) {
	if(sqlite3_column_type(statement, column) == SQLITE_NULL)
		return NULL;
	
	return wi_string_with_bytes(sqlite3_column_text(statement, column), sqlite3_column_bytes(statement, column));
}



wi_boolean_t wd_store_begin(wd_store_safety_t safety) {
	if(!wd_store_connect())
		return false;
	
	if(wd_store_execute(NULL, (safety == WD_STORE_SAFE) ? "PRAGMA synchronous = FULL" : "PRAGMA synchronous = NORMAL", "") != SQLITE_DONE ||
	   wd_store_execute(NULL, "BEGIN IMMEDIATE", "") != SQLITE_DONE ||
	   !wd_store_delete_accounts())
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
				"INSERT INTO accounts (type, identity, name, fields, created, deleted, unwanted) VALUES (?1, ?2, '', '', ?3, ?3, ?4) "
				"ON CONFLICT (type, identity) DO UPDATE SET " WD_STORE_NOTHING_OF_ACCOUNT ", deleted = ?3, unwanted = ?4 "
				"WHERE deleted IS NULL", "nsnn",
				(int64_t) wi_number_int32(wi_dictionary_data_for_key(wd_store_deleted_accounts, identity)), identity,
				(int64_t) time(NULL), (int64_t) wi_set_contains_data(wd_store_unwanted_accounts, identity)) != SQLITE_DONE ||
		   wd_store_execute(NULL, "DELETE FROM markers WHERE identity = ?", "s", identity) != SQLITE_DONE ||
		   wd_store_execute(NULL, "DELETE FROM topicmarkers WHERE identity = ?", "s", identity) != SQLITE_DONE ||
		   wd_store_execute(NULL, "DELETE FROM access WHERE identity = ?", "s", identity) != SQLITE_DONE ||
		   wd_store_execute(NULL, "DELETE FROM codes WHERE creator = ?1 OR account = ?1", "s", identity) != SQLITE_DONE)
			return false;
	}
	
	return true;
}



wi_boolean_t wd_store_end(wi_boolean_t success) {
	if(!success || wd_store_execute(NULL, "COMMIT", "") != SQLITE_DONE)
		return wd_store_fail();
	
	wi_mutable_dictionary_remove_all_data(wd_store_deleted_accounts);
	wi_mutable_set_remove_all_data(wd_store_unwanted_accounts);
	
	if(wd_store_is_failing) {
		wd_store_is_failing = false;
		
		wi_log_info(WI_STR("The database %@ works again"), wd_store_path);
	}
	
	return true;
}



/* Undoes the step that has just failed. Always returns false. */
wi_boolean_t wd_store_fail(void) {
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



/* A step of a single statement, which finds nothing if it changes no row */
wd_store_result_t wd_store_change_row(const char *sql, const char *types, ...) {
	wd_store_result_t	result = WD_STORE_FAILED;
	sqlite3_stmt		*statement;
	va_list				ap;
	wi_boolean_t		done;
	int					changes;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_SAFE)) {
		va_start(ap, types);
		done = (wd_store_prepare(&statement, sql, types, ap) == SQLITE_OK);
		va_end(ap);
		
		if(done) {
			done = (sqlite3_step(statement) == SQLITE_DONE);
			sqlite3_finalize(statement);
		}
		
		changes = done ? sqlite3_changes(wd_store_database) : 0;
		
		if(wd_store_end(done))
			result = (changes > 0) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
		
		wd_store_has_remains = true;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



#pragma mark -

wi_boolean_t wd_store_is_available(void) {
	wi_boolean_t	available;
	
	wi_lock_lock(wd_store_lock);
	available = wd_store_connect();
	wi_lock_unlock(wd_store_lock);
	
	return available;
}



/* Another one for each database, or NULL */
wi_string_t * wd_store_identifier(void) {
	wi_string_t		*identifier = NULL;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect())
		identifier = wi_autorelease(wi_retain(wd_store_current_identifier));
	
	wi_lock_unlock(wd_store_lock);
	
	return identifier;
}



/* Also while the database can't be used; NULL if it never could */
wi_string_t * wd_store_last_identifier(void) {
	wi_string_t		*identifier;
	
	wi_lock_lock(wd_store_lock);
	identifier = wi_autorelease(wi_retain(wd_store_current_identifier));
	wi_lock_unlock(wd_store_lock);
	
	return identifier;
}



/* The name is the one that the account had when it was last seen, and NULL unless it is known */
wd_store_state_t wd_store_account_state(wd_store_type_t type, wi_string_t *identity, wi_string_t **name) {
	wd_store_state_t	state = WD_STORE_UNAVAILABLE;
	
	*name = NULL;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_account_is_deleted(identity)) {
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
	int64_t			now = time(NULL), known = 0;
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_begin(WD_STORE_SAFE);
	
	if(result) {
		/* all others were there before */
		result = (wd_store_read_number(&known, "SELECT EXISTS (SELECT 1 FROM accounts WHERE type = ?)", "n", (int64_t) type) &&
				  wd_store_execute(NULL, "UPDATE accounts SET " WD_STORE_NOTHING_OF_ACCOUNT ", deleted = ? "
								   "WHERE type = ? AND deleted IS NULL AND missing <= ?", "nnn",
								   now, (int64_t) type, now - WD_STORE_MISSING_TIME) == SQLITE_DONE &&
				  wd_store_execute(NULL, "DELETE FROM markers WHERE identity IN (SELECT identity FROM accounts WHERE deleted IS NOT NULL)",
								   "") == SQLITE_DONE &&
				  wd_store_execute(NULL, "DELETE FROM topicmarkers WHERE identity IN (SELECT identity FROM accounts WHERE deleted IS NOT NULL)",
								   "") == SQLITE_DONE &&
				  wd_store_execute(NULL, "DELETE FROM access WHERE identity IN (SELECT identity FROM accounts WHERE deleted IS NOT NULL)",
								   "") == SQLITE_DONE &&
				  wd_store_execute(NULL, "DELETE FROM codes WHERE creator IN (SELECT identity FROM accounts WHERE deleted IS NOT NULL)",
								   "") == SQLITE_DONE &&
				  wd_store_execute(NULL, "CREATE TEMP TABLE present (identity TEXT PRIMARY KEY)", "") == SQLITE_DONE);
		
		for(i = 0; result && i < count; i++) {
			result = (wd_store_execute(NULL, "INSERT OR IGNORE INTO present (identity) VALUES (?)", "s",
									   accounts[i].identity) == SQLITE_DONE &&
					  wd_store_execute(NULL,
						"INSERT INTO accounts (type, identity, name, fields, created, entry, password, since) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, NULLIF(?8, 0)) "
						"ON CONFLICT (type, identity) DO UPDATE SET name = ?3, fields = ?4, missing = NULL, password = ?7, "
							"unwanted = unwanted AND deleted IS NOT NULL "
						"WHERE name != ?3 OR fields != ?4 OR missing IS NOT NULL OR password IS NOT ?7 OR unwanted", "nsssnnsn",
						(int64_t) type, accounts[i].identity, accounts[i].name, accounts[i].fields, now,
						wd_store_last_number, accounts[i].password, known ? now : (int64_t) 0) == SQLITE_DONE);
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



/* Also if the database doesn't know it yet */
wi_boolean_t wd_store_account_is_deleted(wi_string_t *identity) {
	return wi_dictionary_contains_key(wd_store_deleted_accounts, identity);
}



/* Its identity never counts again. If this fails, it takes effect at once all the same, and the database gets it later. With
   its entries, it is one of the unfinished deletions from then on. */
wi_boolean_t wd_store_delete_account(wd_store_type_t type, wi_string_t *identity, wi_boolean_t entries) {
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	wi_mutable_dictionary_set_data_for_key(wd_store_deleted_accounts, wi_number_with_int32(type), identity);
	
	if(entries)
		wi_mutable_set_add_data(wd_store_unwanted_accounts, identity);
	
	result = wd_store_begin(WD_STORE_SAFE) && wd_store_end(true);
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* A note that the user, who is in the file, is going to be deleted with its entries. It counts as soon as the user is missing
   there, and not at all if the file is found with it again. */
wi_boolean_t wd_store_begin_deletion(wi_string_t *identity) {
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_begin(WD_STORE_SAFE);
	
	/* the account may be so new that the database has never seen it */
	if(result) {
		result = wd_store_end(wd_store_execute(NULL,
			"INSERT INTO accounts (type, identity, name, fields, created, unwanted) VALUES (?, ?, '', '', ?, 1) "
			"ON CONFLICT (type, identity) DO UPDATE SET unwanted = 1, missing = NULL", "nsn",
			(int64_t) WD_STORE_USER, identity, (int64_t) time(NULL)) == SQLITE_DONE);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* The identities of accounts that are gone and whose entries have to go, or NULL if it fails */
wi_array_t * wd_store_unfinished_deletions(void) {
	return wd_store_read_strings("SELECT identity FROM accounts WHERE unwanted AND (deleted IS NOT NULL OR missing IS NOT NULL)");
}



/* There are no entries left, or the user was not deleted */
wi_boolean_t wd_store_finish_deletion(wi_string_t *identity) {
	return (wd_store_change_row("UPDATE accounts SET unwanted = 0 WHERE identity = ?", "s", identity) != WD_STORE_FAILED);
}



/* The latest account that had this name before the one with the given identity, or before a line that has none. It is none of
   the others, whose identities are in the lines that there are now. None is found before an identity that the store does not
   know. Also returns its last login, or 0. */
wd_store_result_t wd_store_lost_account(wd_store_type_t type, wi_string_t *name, wi_string_t *identity, wi_set_t *others, wd_store_account_t *account, int64_t *login) {
	sqlite3_stmt		*statement = NULL;
	wd_store_result_t	result = WD_STORE_FAILED;
	int					status = SQLITE_ERROR;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		status = sqlite3_prepare_v2(wd_store_database,
			"SELECT identity, name, fields, password, login FROM accounts "
			"WHERE type = ?1 AND name = ?2 AND deleted IS NULL AND NOT unwanted AND "
				"(?3 IS NULL OR number < (SELECT number FROM accounts WHERE type = ?1 AND identity = ?3)) "
			"ORDER BY missing IS NOT NULL, missing DESC, number", -1, &statement, NULL);
		
		if(status == SQLITE_OK) {
			sqlite3_bind_int64(statement, 1, type);
			sqlite3_bind_text(statement, 2, wi_string_cstring(name), -1, SQLITE_TRANSIENT);
			
			if(identity)
				sqlite3_bind_text(statement, 3, wi_string_cstring(identity), -1, SQLITE_TRANSIENT);
			
			do {
				status = sqlite3_step(statement);
				
				if(status == SQLITE_ROW)
					account->identity = wd_store_string_in_column(statement, 0);
			} while(status == SQLITE_ROW && wi_set_contains_data(others, account->identity));
		}
		
		if(status == SQLITE_ROW) {
			account->name		= wd_store_string_in_column(statement, 1);
			account->fields		= wd_store_string_in_column(statement, 2);
			account->password	= wd_store_string_in_column(statement, 3);
			*login				= sqlite3_column_int64(statement, 4);
			
			result = WD_STORE_DONE;
		}
		else if(status == SQLITE_DONE) {
			result = WD_STORE_NOT_FOUND;
		}
		else {
			wd_store_fail();
		}
		
		sqlite3_finalize(statement);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



#pragma mark -

/* The most seconds and bytes of the history. Without a time, only the current topic is stored. */
void wd_store_set_history_limits(int64_t seconds, int64_t bytes) {
	wi_lock_lock(wd_store_lock);
	wd_store_history_time = seconds;
	wd_store_history_size = bytes;
	wi_lock_unlock(wd_store_lock);
}



/* A new one with the time of now */
wd_store_entry_t * wd_store_entry_with_type(wd_store_entry_type_t type) {
	wd_store_entry_t	*entry;
	
	entry		= wi_runtime_create_instance(wd_store_entry_runtime_id, sizeof(wd_store_entry_t));
	entry->type	= type;
	entry->time	= time(NULL);
	
	return wi_autorelease(entry);
}



static void wd_store_entry_dealloc(wi_runtime_instance_t *instance) {
	wd_store_entry_t	*entry = instance;
	
	wi_release(entry->nick);
	wi_release(entry->login);
	wi_release(entry->text);
	wi_release(entry->style);
	wi_release(entry->pictures);
	wi_release(entry->identity);
	wi_release(entry->session);
	wi_release(entry->address);
}



/* Gives it the next number, unless this fails or the sender has no room left. Without a history, it gets a number and is
   not stored, unless it is a topic. */
wd_store_result_t wd_store_add_entry(wd_store_entry_t *entry) {
	wd_store_result_t	result = WD_STORE_FAILED;
	wi_boolean_t		has_room = true;
	int					deleted;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_reserve_numbers(1)) {
		if(wd_store_history_time == 0 && entry->type != WD_STORE_TOPIC) {
			entry->number	= wd_store_next_number();
			result			= WD_STORE_DONE;
		}
		else if(wd_store_begin(WD_STORE_FAST)) {
			if(wd_store_end(wd_store_has_room(entry, wd_store_entry_size(entry), &has_room) &&
							(!has_room || (wd_store_insert_entry(entry) && wd_store_delete_excess(&deleted))))) {
				result				= has_room ? WD_STORE_DONE : WD_STORE_NO_ROOM;
				entry->is_stored	= has_room;
			} else {
				entry->number = 0;
			}
		}
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* No number is used before the disk knows that it can be. So the entries themselves need not wait for the disk, and yet no
   number is used twice, whatever happens to the computer. */
wi_boolean_t wd_store_reserve_numbers(wi_uinteger_t count) {
	int64_t		number;
	
	if(!wd_store_connect())
		return false;
	
	if(wd_store_last_number + (int64_t) count <= wd_store_reserved_number)
		return true;
	
	number = wd_store_last_number + WI_MAX((int64_t) count, WD_STORE_NUMBERS);
	
	if(!wd_store_begin(WD_STORE_SAFE) ||
	   !wd_store_end(wd_store_execute(NULL, "UPDATE store SET reserved = ?", "n", number) == SQLITE_DONE))
		return false;
	
	wd_store_reserved_number = number;
	
	return true;
}



/* If files have higher numbers than the database knows, as this is an older copy of it */
wi_boolean_t wd_store_skip_numbers(uint64_t number) {
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_connect();
	
	if(result && (int64_t) number > wd_store_last_number) {
		wd_store_last_number	= number;
		result					= wd_store_reserve_numbers(1);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* After it was reserved. It is used up also if the step fails. */
uint64_t wd_store_next_number(void) {
	return ++wd_store_last_number;
}



/* Must be called within a step, after a number was reserved */
static wi_boolean_t wd_store_insert_entry(wd_store_entry_t *entry) {
	entry->number = wd_store_next_number();
	
	/* only the current topic is still sent with its address */
	if(entry->type == WD_STORE_TOPIC) {
		if(wd_store_execute(NULL, "UPDATE entries SET address = NULL WHERE type = 3 AND address IS NOT NULL", "") != SQLITE_DONE)
			return false;
		
		wd_store_has_remains = true;
	}
	
	return (wd_store_execute(NULL,
		"INSERT INTO entries (" WD_STORE_ENTRY_COLUMNS ", size) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULLIF(?, 0), 0, ?)", "nnnsssnsssnsnn",
		(int64_t) entry->number, (int64_t) entry->type, entry->time, entry->nick, entry->login, entry->text,
		(int64_t) entry->member, entry->identity, entry->session, entry->address, entry->edited, entry->style, (int64_t) entry->reply,
		wd_store_entry_size(entry)) == SQLITE_DONE &&
		wd_store_insert_pictures(entry->pictures, entry->number));
}



/* Whether so many more bytes are within the shares of the sender, so that nobody can push out what all others have said.
   A topic has no such limit. Returns false if there is an error. */
static wi_boolean_t wd_store_has_room(wd_store_entry_t *entry, int64_t size, wi_boolean_t *has_room) {
	wi_string_t		*sender;
	int64_t			sender_size, guests_size = 0;
	
	if(entry->type == WD_STORE_TOPIC)
		return true;
	
	sender = !entry->member ? entry->address : (entry->identity ? entry->identity : entry->session);
	
	if(!wd_store_read_number(&sender_size, "SELECT (SELECT size FROM sizes WHERE name = ?)", "s", sender) ||
	   (!entry->member && !wd_store_read_number(&guests_size, "SELECT (SELECT size FROM sizes WHERE name = '" WD_STORE_GUESTS "')", "")))
		return false;
	
	*has_room = (size <= 0 || (sender_size + size <= WD_STORE_SENDER_SHARE(wd_store_history_size) &&
							   guests_size + size <= WD_STORE_GUESTS_SHARE(wd_store_history_size)));
	
	return true;
}



/* The oldest entries go until all others fit, but not too many at the same time */
static wi_boolean_t wd_store_delete_excess(int *deleted) {
	int64_t		size;
	int			changes = 1;
	
	for(*deleted = 0; *deleted < WD_STORE_EXPIRE_COUNT && changes > 0; *deleted += changes) {
		if(!wd_store_read_number(&size, "SELECT (SELECT size FROM sizes WHERE name = '" WD_STORE_ALL "')", ""))
			return false;
		
		if(size <= wd_store_history_size)
			break;
		
		if(wd_store_execute(NULL,
				"DELETE FROM entries WHERE number = (SELECT number FROM entries WHERE number IS NOT " WD_STORE_TOPIC_NUMBER " "
				"ORDER BY number LIMIT 1)", "") != SQLITE_DONE)
			return false;
		
		changes = sqlite3_changes(wd_store_database);
		wd_store_has_remains = true;
	}
	
	return true;
}



static int64_t wd_store_entry_size(wd_store_entry_t *entry) {
	return ((int64_t) WD_STORE_ENTRY_SIZE + wi_string_length(entry->nick) + wi_string_length(entry->login) + wi_string_length(entry->text) +
			(entry->style ? wi_string_length(entry->style) : 0));
}



/* Stores the text, its formatting and the time of the edit */
wd_store_result_t wd_store_edit_entry(wd_store_entry_t *entry) {
	wd_store_result_t	result = WD_STORE_FAILED;
	wi_boolean_t		has_room = true;
	int64_t				size;
	int					changes = 0, deleted;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_SAFE)) {
		if(wd_store_read_number(&size, "SELECT (SELECT size FROM entries WHERE number = ?)", "n", (int64_t) entry->number) &&
		   wd_store_has_room(entry, wd_store_entry_size(entry) - size, &has_room) &&
		   (!has_room ||
			(wd_store_execute(NULL, "UPDATE entries SET text = ?, style = ?, edited = ?, size = ? WHERE number = ?", "ssnnn",
							  entry->text, entry->style, entry->edited, wd_store_entry_size(entry), (int64_t) entry->number) == SQLITE_DONE &&
			 (changes = sqlite3_changes(wd_store_database)) >= 0 &&
			 wd_store_forget_deleted_pictures(entry->number) &&
			 wd_store_delete_excess(&deleted)))) {
			if(wd_store_end(true))
				result = !has_room ? WD_STORE_NO_ROOM : (changes > 0) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
		} else {
			wd_store_end(false);
		}
		
		wd_store_has_remains = true;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* Leaves a placeholder if somebody has answered it. Returns the numbers of what is gone: the entry, and the placeholders that
   disappear with it, in this order. If there is a topic, it takes the place of the current one in the same step. */
wi_array_t * wd_store_delete_entry(uint64_t number, wd_store_entry_t *topic, wd_store_result_t *result) {
	wi_mutable_array_t	*numbers;
	int64_t				found = 0;
	
	*result	= WD_STORE_FAILED;
	numbers	= wi_mutable_array();
	
	wi_lock_lock(wd_store_lock);
	
	if((!topic || wd_store_reserve_numbers(1)) && wd_store_begin(WD_STORE_SAFE)) {
		if(wd_store_end(wd_store_read_number(&found, "SELECT EXISTS (SELECT 1 FROM entries WHERE number = ? AND NOT deleted)", "n",
											 (int64_t) number) &&
						(!found || (wd_store_remove_entry(number, numbers) && (!topic || wd_store_insert_entry(topic))))))
			*result = found ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
		
		wd_store_has_remains = true;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return numbers;
}



/* From the entry up to the first one that is still needed, like that of a board */
static wi_boolean_t wd_store_remove_entry(uint64_t number, wi_mutable_array_t *numbers) {
	int64_t			value = number, reply = 0, answered;
	wi_boolean_t	first = true;
	
	while(value > 0) {
		if(!wd_store_read_number(&answered, "SELECT EXISTS (SELECT 1 FROM entries WHERE reply = ?)", "n", value))
			return false;
		
		if(answered) {
			return (!first || wd_store_execute(NULL,
				"UPDATE entries SET deleted = 1, nick = '', login = '', text = '', style = NULL, member = 0, identity = NULL, session = NULL, "
				"address = NULL, edited = 0, size = ? WHERE number = ?", "nn", (int64_t) WD_STORE_ENTRY_SIZE, value) == SQLITE_DONE);
		}
		
		if(!wd_store_read_number(&reply, "SELECT (SELECT p.number FROM entries e JOIN entries p ON p.number = e.reply WHERE e.number = ? AND p.deleted)", "n", value) ||
		   wd_store_execute(NULL, "DELETE FROM entries WHERE number = ?", "n", value) != SQLITE_DONE)
			return false;
		
		wi_mutable_array_add_data(numbers, wi_number_with_value(WI_NUMBER_INT64, &value));
		
		value = reply;
		first = false;
	}
	
	return true;
}



/* The latest ones of an account, as many as go at the same time. Nothing is found if there are none left. */
wd_store_result_t wd_store_delete_entries_of_account(wi_string_t *identity) {
	wi_mutable_array_t	*numbers;
	wd_store_result_t	result = WD_STORE_FAILED;
	int64_t				number = 1;
	wi_uinteger_t		i;
	wi_boolean_t		done = true;
	
	numbers = wi_mutable_array();
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_FAST)) {
		/* a reply always has a higher number than what it answers */
		for(i = 0; done && number > 0 && i < WD_STORE_DELETE_COUNT; i++) {
			done = (wd_store_read_number(&number, "SELECT (SELECT number FROM entries WHERE identity = ? ORDER BY number DESC LIMIT 1)", "s", identity) &&
					(number == 0 || wd_store_remove_entry(number, numbers)));
		}
		
		if(wd_store_end(done))
			result = (i > 1 || number > 0) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
		
		wd_store_has_remains = true;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* Deletes what is too old or too much, a part at a time so that the chat need not wait, and then what is left of it in the
   files */
wi_boolean_t wd_store_expire_entries(void) {
	int				deleted, excess;
	wi_boolean_t	result, finished;
	
	do {
		deleted = excess = 0;
		
		wi_lock_lock(wd_store_lock);
		
		result = wd_store_begin(WD_STORE_FAST);
		
		if(result) {
			result = wd_store_end(
				wd_store_execute(NULL,
					"DELETE FROM entries WHERE number IN (SELECT number FROM entries WHERE time <= ? AND "
					"number IS NOT " WD_STORE_TOPIC_NUMBER " LIMIT ?)", "nn",
					(int64_t) time(NULL) - wd_store_history_time, (int64_t) WD_STORE_EXPIRE_COUNT) == SQLITE_DONE &&
				(deleted = sqlite3_changes(wd_store_database)) >= 0 &&
				wd_store_delete_excess(&excess));
			
			if(deleted > 0)
				wd_store_has_remains = true;
		}
		
		finished = (!result || (deleted < WD_STORE_EXPIRE_COUNT && excess < WD_STORE_EXPIRE_COUNT));
		
		if(result && finished && wd_store_has_remains)
			result = wd_store_clean_up();
		
		wi_lock_unlock(wd_store_lock);
		
		/* without it, this thread would often have the lock again before one that waits for it */
		if(!finished)
			wi_thread_sleep(WD_STORE_PAUSE);
	} while(!finished);
	
	return result;
}



/* Makes the file smaller if much of it is empty, and overwrites the log. Pages that are free are overwritten already. */
static wi_boolean_t wd_store_clean_up(void) {
	int64_t		pages, busy;
	
	if(!wd_store_read_number(&pages, "PRAGMA freelist_count", "") ||
	   (pages > WD_STORE_FREE_PAGES &&
		sqlite3_exec(wd_store_database, "PRAGMA incremental_vacuum(" WD_STORE_VACUUM_PAGES ")", NULL, NULL, NULL) != SQLITE_OK) ||
	   !wd_store_read_number(&busy, "PRAGMA wal_checkpoint(TRUNCATE)", ""))
		return wd_store_fail();
	
	/* another program that reads needs the log until the next time */
	wd_store_has_remains = (busy != 0 || pages > WD_STORE_FREE_PAGES);
	
	return true;
}



#pragma mark -

/* Returns NULL if there is no such entry, or if this can't be found out */
wd_store_entry_t * wd_store_entry(uint64_t number, wd_store_result_t *result) {
	return wd_store_read_entry(result, "SELECT " WD_STORE_ENTRY_COLUMNS " FROM entries WHERE number = ?", number);
}



/* The latest one */
wd_store_entry_t * wd_store_topic(wd_store_result_t *result) {
	return wd_store_read_entry(result, "SELECT " WD_STORE_ENTRY_COLUMNS " FROM entries WHERE number = " WD_STORE_TOPIC_NUMBER " OR number = ?", 0);
}



static wd_store_entry_t * wd_store_read_entry(wd_store_result_t *result, const char *sql, int64_t number) {
	wi_array_t		*entries;
	wi_boolean_t	more;
	
	wi_lock_lock(wd_store_lock);
	entries = wd_store_connect() ? wd_store_read_entries(&more, sql, "n", number) : NULL;
	wi_lock_unlock(wd_store_lock);
	
	*result = !entries ? WD_STORE_FAILED : (wi_array_count(entries) > 0) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
	
	return (*result == WD_STORE_DONE) ? wi_array_first_data(entries) : NULL;
}



/* Those between the numbers, from the first or up to the last one, always with the lowest number first. There can be fewer
   than the limit although there are more, if they are long. Returns NULL if it fails. */
wi_array_t * wd_store_entries(uint64_t after, uint64_t before, wi_uinteger_t limit, wi_boolean_t from_start, wi_boolean_t *more) {
	wi_mutable_array_t	*entries = NULL;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		entries = wd_store_read_entries(more, from_start
			? "SELECT " WD_STORE_ENTRY_COLUMNS " FROM entries WHERE number > ? AND number < ? ORDER BY number LIMIT ?"
			: "SELECT " WD_STORE_ENTRY_COLUMNS " FROM entries WHERE number > ? AND number < ? ORDER BY number DESC LIMIT ?",
			"nnn", (int64_t) after, (int64_t) before, (int64_t) limit + 1);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	if(entries && wi_array_count(entries) > limit) {
		wi_mutable_array_remove_data_at_index(entries, limit);
		*more = true;
	}
	
	if(entries && !from_start)
		wi_mutable_array_reverse(entries);
	
	return entries;
}



/* Must be called with the lock held. There are more if they would be too long together. */
static wi_mutable_array_t * wd_store_read_entries(wi_boolean_t *more, const char *sql, const char *types, ...) {
	wi_mutable_array_t	*entries;
	wi_array_t			*pictures;
	wd_store_entry_t	*entry;
	sqlite3_stmt		*statement;
	va_list				ap;
	int64_t				size = 0;
	int					result;
	
	*more	= false;
	entries	= wi_mutable_array();
	
	va_start(ap, types);
	result = wd_store_prepare(&statement, sql, types, ap);
	va_end(ap);
	
	if(result != SQLITE_OK) {
		wd_store_fail();
		
		return NULL;
	}
	
	while((result = sqlite3_step(statement)) == SQLITE_ROW) {
		entry			= wd_store_entry_with_type(sqlite3_column_int(statement, 1));
		entry->number	= sqlite3_column_int64(statement, 0);
		entry->time		= sqlite3_column_int64(statement, 2);
		entry->nick		= wi_retain(wd_store_string_in_column(statement, 3));
		entry->login	= wi_retain(wd_store_string_in_column(statement, 4));
		entry->text		= wi_retain(wd_store_string_in_column(statement, 5));
		entry->member	= (sqlite3_column_int(statement, 6) != 0);
		entry->identity	= wi_retain(wd_store_string_in_column(statement, 7));
		entry->session	= wi_retain(wd_store_string_in_column(statement, 8));
		entry->address	= wi_retain(wd_store_string_in_column(statement, 9));
		entry->edited	= sqlite3_column_int64(statement, 10);
		entry->style	= wi_retain(wd_store_string_in_column(statement, 11));
		entry->reply	= sqlite3_column_int64(statement, 12);
		entry->deleted	= (sqlite3_column_int(statement, 13) != 0);
		
		if(!wd_store_read_pictures_of_entry(entry->number, &pictures))
			break;
		
		entry->pictures	= wi_retain(pictures);
		size			+= wd_store_entry_size(entry);
		
		if(size > WD_STORE_READ_SIZE && wi_array_count(entries) > 0) {
			*more	= true;
			result	= SQLITE_DONE;
			
			break;
		}
		
		wi_mutable_array_add_data(entries, entry);
	}
	
	sqlite3_finalize(statement);
	
	if(result != SQLITE_DONE) {
		wd_store_fail();
		
		return NULL;
	}
	
	return entries;
}



/* That was assigned to any entry, also to those that are gone. Known even while the database can't be used, unless it never
   could. */
wi_boolean_t wd_store_highest_number(uint64_t *number) {
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result	= (wd_store_was_open || wd_store_connect());
	*number	= wd_store_last_number;
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* The lowest number of so many that are the latest ones, or 0 if there are fewer */
wi_boolean_t wd_store_number_of_latest(wi_uinteger_t count, uint64_t *number) {
	int64_t			value = 0;
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = (wd_store_connect() &&
			  (wd_store_read_number(&value, "SELECT (SELECT number FROM entries ORDER BY number DESC LIMIT 1 OFFSET ?)", "n",
									(int64_t) count - 1) || wd_store_fail()));
	
	wi_lock_unlock(wd_store_lock);
	
	*number = value;
	
	return result;
}



#pragma mark -

/* Moves the marker forward, but not beyond the latest entry. If it was there already, nothing is found that is new. The
   number is the one of the marker afterwards. */
wd_store_result_t wd_store_set_marker(wi_string_t *identity, wi_string_t *conversation, uint64_t *number) {
	wd_store_result_t	result = WD_STORE_FAILED;
	int64_t				marker = 0, latest = 0, value = 0;
	wi_boolean_t		done;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_FAST)) {
		done = (wd_store_read_number(&latest, "SELECT MAX(number) FROM entries", "") &&
				wd_store_read_marker(identity, conversation, &marker));
		value = WI_MIN(*number, (uint64_t) latest);
		
		if(done && value > marker) {
			done = (wd_store_execute(NULL,
				"INSERT INTO markers (identity, conversation, entry) VALUES (?, ?, ?) "
				"ON CONFLICT (identity, conversation) DO UPDATE SET entry = excluded.entry", "ssn",
				identity, conversation, value) == SQLITE_DONE);
		}
		
		if(wd_store_end(done))
			result = (value > marker) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	*number = WI_MAX(value, marker);
	
	return result;
}



wi_boolean_t wd_store_marker(wi_string_t *identity, wi_string_t *conversation, uint64_t *number) {
	int64_t			value = 0;
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	result = (wd_store_connect() && (wd_store_read_marker(identity, conversation, &value) || wd_store_fail()));
	wi_lock_unlock(wd_store_lock);
	
	*number = value;
	
	return result;
}



/* One that was never set stands where the account began */
wi_boolean_t wd_store_read_marker(wi_string_t *identity, wi_string_t *conversation, int64_t *number) {
	return wd_store_read_number(number,
		"SELECT COALESCE((SELECT entry FROM markers WHERE identity = ?1 AND conversation = ?2), "
		"(SELECT entry FROM accounts WHERE type = 1 AND identity = ?1))", "ss", identity, conversation);
}



/* What was said with a higher number, except by the member itself. A topic is shown to everybody anyway. */
wi_boolean_t wd_store_count_unread(wi_string_t *identity, uint64_t number, uint64_t *count) {
	int64_t			value = 0;
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = (wd_store_connect() &&
			  (wd_store_read_number(&value, "SELECT COUNT(*) FROM entries WHERE number > ? AND type != 3 AND NOT deleted AND NOT (member AND identity IS ?)", "ns",
									(int64_t) number, identity) || wd_store_fail()));
	
	wi_lock_unlock(wd_store_lock);
	
	*count = value;
	
	return result;
}



#pragma mark -

wd_store_code_t * wd_store_code(void) {
	return wi_autorelease(wi_runtime_create_instance(wd_store_code_runtime_id, sizeof(wd_store_code_t)));
}



static void wd_store_code_dealloc(wi_runtime_instance_t *instance) {
	wd_store_code_t		*code = instance;
	
	wi_release(code->hash);
	wi_release(code->creator);
	wi_release(code->note);
}



/* Gives it a number, unless its creator has as many already */
wd_store_result_t wd_store_add_code(wd_store_code_t *code, wi_uinteger_t limit) {
	wd_store_result_t	result = WD_STORE_FAILED;
	int64_t				count;
	wi_boolean_t		has_room = false, done;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_SAFE)) {
		done = wd_store_read_number(&count, "SELECT COUNT(*) FROM codes WHERE creator = ? AND expires > ?", "sn",
									code->creator, (int64_t) time(NULL));
		has_room = (done && count < limit);
		
		if(has_room) {
			done = (wd_store_execute(NULL, "INSERT INTO codes (hash, creator, created, expires, note) VALUES (?, ?, ?, ?, ?)", "ssnns",
									 code->hash, code->creator, code->created, code->expires, code->note) == SQLITE_DONE);
			code->number = sqlite3_last_insert_rowid(wd_store_database);
		}
		
		if(wd_store_end(done))
			result = has_room ? WD_STORE_DONE : WD_STORE_NO_ROOM;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* That can be used, of an account or of all if this is NULL. Returns NULL if it fails, as the following. */
wi_array_t * wd_store_codes(wi_string_t *creator) {
	return wd_store_read_codes(
		"SELECT " WD_STORE_CODE_COLUMNS " FROM codes WHERE (?1 IS NULL OR creator = ?1) AND account IS NULL AND expires > ?2 "
		"ORDER BY number", "sn", creator, (int64_t) time(NULL));
}



wd_store_code_t * wd_store_code_with_number(uint64_t number, wd_store_result_t *result) {
	return wd_store_read_code(wd_store_read_codes(
		"SELECT " WD_STORE_CODE_COLUMNS " FROM codes WHERE number = ? AND account IS NULL AND expires > ?", "nn",
		(int64_t) number, (int64_t) time(NULL)), result);
}



wd_store_code_t * wd_store_code_with_hash(wi_string_t *hash, wd_store_result_t *result) {
	return wd_store_read_code(wd_store_read_codes(
		"SELECT " WD_STORE_CODE_COLUMNS " FROM codes WHERE hash = ? AND account IS NULL AND expires > ?", "sn",
		hash, (int64_t) time(NULL)), result);
}



static wd_store_code_t * wd_store_read_code(wi_array_t *codes, wd_store_result_t *result) {
	if(!codes)
		*result = WD_STORE_FAILED;
	else
		*result = (wi_array_count(codes) > 0) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
	
	return (*result == WD_STORE_DONE) ? WI_ARRAY(codes, 0) : NULL;
}



static wi_array_t * wd_store_read_codes(const char *sql, const char *types, ...) {
	wi_mutable_array_t	*codes = NULL;
	wd_store_code_t		*code;
	sqlite3_stmt		*statement;
	va_list				ap;
	int					result;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		va_start(ap, types);
		result = wd_store_prepare(&statement, sql, types, ap);
		va_end(ap);
		
		if(result == SQLITE_OK) {
			codes = wi_mutable_array();
			
			while((result = sqlite3_step(statement)) == SQLITE_ROW) {
				code			= wd_store_code();
				code->number	= sqlite3_column_int64(statement, 0);
				code->hash		= wi_retain(wd_store_string_in_column(statement, 1));
				code->creator	= wi_retain(wd_store_string_in_column(statement, 2));
				code->created	= sqlite3_column_int64(statement, 3);
				code->expires	= sqlite3_column_int64(statement, 4);
				code->note		= wi_retain(wd_store_string_in_column(statement, 5));
				
				wi_mutable_array_add_data(codes, code);
			}
			
			sqlite3_finalize(statement);
		}
		
		if(result != SQLITE_DONE) {
			wd_store_fail();
			codes = NULL;
		}
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return codes;
}



wd_store_result_t wd_store_delete_code(uint64_t number) {
	return wd_store_change_row("DELETE FROM codes WHERE number = ? AND account IS NULL", "n", (int64_t) number);
}



/* For a new account that will get this identity. From now on nobody else can use the code. */
wd_store_result_t wd_store_reserve_code(uint64_t number, wi_string_t *identity) {
	return wd_store_change_row("UPDATE codes SET account = ? WHERE number = ? AND account IS NULL AND expires > ?", "snn",
								identity, (int64_t) number, (int64_t) time(NULL));
}



/* The account was not created */
wd_store_result_t wd_store_release_code(wi_string_t *identity) {
	return wd_store_change_row("UPDATE codes SET account = NULL WHERE account = ?", "s", identity);
}



/* The account was created. It keeps who has invited it, and the code is gone. */
wi_boolean_t wd_store_use_code(wi_string_t *identity, wi_string_t *name) {
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_begin(WD_STORE_SAFE);
	
	if(result) {
		/* the store may not have seen the account yet */
		result = wd_store_end(
			wd_store_execute(NULL,
				"INSERT INTO accounts (type, identity, name, fields, created, entry, inviter, since) "
				"SELECT 1, ?1, ?2, '', ?3, ?4, creator, ?3 FROM codes WHERE account = ?1 "
				"ON CONFLICT (type, identity) DO UPDATE SET inviter = excluded.inviter", "ssnn",
				identity, name, (int64_t) time(NULL), wd_store_last_number) == SQLITE_DONE &&
			wd_store_execute(NULL, "DELETE FROM codes WHERE account = ?", "s", identity) == SQLITE_DONE);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* The identities of accounts for which codes are reserved, or NULL if it fails */
wi_array_t * wd_store_reservations(void) {
	return wd_store_read_strings("SELECT account FROM codes WHERE account IS NOT NULL");
}



/* The first column of all rows, or NULL if it fails */
static wi_array_t * wd_store_read_strings(const char *sql) {
	wi_mutable_array_t	*strings = NULL;
	sqlite3_stmt		*statement;
	int					result;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		result = sqlite3_prepare_v2(wd_store_database, sql, -1, &statement, NULL);
		
		if(result == SQLITE_OK) {
			strings = wi_mutable_array();
			
			while((result = sqlite3_step(statement)) == SQLITE_ROW)
				wi_mutable_array_add_data(strings, wd_store_string_in_column(statement, 0));
			
			sqlite3_finalize(statement);
		}
		
		if(result != SQLITE_DONE) {
			wd_store_fail();
			strings = NULL;
		}
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return strings;
}



wi_boolean_t wd_store_expire_codes(void) {
	int64_t			count, now = time(NULL);
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = (wd_store_connect() &&
			  (wd_store_read_number(&count, "SELECT COUNT(*) FROM codes WHERE account IS NULL AND expires <= ?", "n", now) || wd_store_fail()));
	
	if(result && count > 0) {
		result = (wd_store_begin(WD_STORE_FAST) &&
				  wd_store_end(wd_store_execute(NULL, "DELETE FROM codes WHERE account IS NULL AND expires <= ?", "n", now) == SQLITE_DONE));
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* The last known name of the account whose code was used to create this one, or NULL */
wi_string_t * wd_store_inviter(wi_string_t *identity) {
	wi_string_t		*name = NULL;
	int				result;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		result = wd_store_execute(&name,
			"SELECT NULLIF(inviter.name, '') FROM accounts JOIN accounts AS inviter "
			"ON inviter.type = accounts.type AND inviter.identity = accounts.inviter "
			"WHERE accounts.type = 1 AND accounts.identity = ?", "s", identity);
		
		if(result != SQLITE_ROW && result != SQLITE_DONE)
			wd_store_fail();
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return name;
}



/* Whether there are entries that were written with this login, in upper or lower case */
wd_store_result_t wd_store_find_login_in_entries(wi_string_t *login) {
	wd_store_result_t	result = WD_STORE_FAILED;
	int64_t				found;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		if(wd_store_read_number(&found, "SELECT EXISTS (SELECT 1 FROM entries WHERE login = ?1 COLLATE NOCASE) OR "
				"EXISTS (SELECT 1 FROM posts WHERE login = ?1 COLLATE NOCASE)", "s", login))
			result = found ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
		else
			wd_store_fail();
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



#pragma mark -

wd_store_page_t * wd_store_page(void) {
	return wi_autorelease(wi_runtime_create_instance(wd_store_page_runtime_id, sizeof(wd_store_page_t)));
}



static void wd_store_page_dealloc(wi_runtime_instance_t *instance) {
	wd_store_page_t		*page = instance;
	
	wi_release(page->sender);
	wi_release(page->nick);
	wi_release(page->login);
	wi_release(page->text);
}



/* Unless there are as many of the sender, or of all */
wd_store_result_t wd_store_add_page(wd_store_page_t *page, wi_uinteger_t sender_limit, wi_uinteger_t limit) {
	wd_store_result_t	result = WD_STORE_FAILED;
	int64_t				count, sender_count;
	wi_boolean_t		has_room = false, done;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_SAFE)) {
		done = (wd_store_read_number(&count, "SELECT COUNT(*) FROM pages", "") &&
				wd_store_read_number(&sender_count, "SELECT COUNT(*) FROM pages WHERE sender = ?", "s", page->sender));
		has_room = (done && count < limit && sender_count < sender_limit);
		
		if(has_room) {
			done = (wd_store_execute(NULL, "INSERT INTO pages (time, sender, nick, login, text, member) VALUES (?, ?, ?, ?, ?, ?)", "nssssn",
									 page->time, page->sender, page->nick, page->login, page->text, (int64_t) page->member) == SQLITE_DONE);
			page->number = sqlite3_last_insert_rowid(wd_store_database);
		}
		
		if(wd_store_end(done))
			result = has_room ? WD_STORE_DONE : WD_STORE_NO_ROOM;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* Returns NULL if it fails */
wi_array_t * wd_store_pages(void) {
	wi_mutable_array_t	*pages = NULL;
	wd_store_page_t		*page;
	sqlite3_stmt		*statement;
	int					result;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		result = sqlite3_prepare_v2(wd_store_database, "SELECT number, time, sender, nick, login, text, member FROM pages ORDER BY number", -1,
									&statement, NULL);
		
		if(result == SQLITE_OK) {
			pages = wi_mutable_array();
			
			while((result = sqlite3_step(statement)) == SQLITE_ROW) {
				page			= wd_store_page();
				page->number	= sqlite3_column_int64(statement, 0);
				page->time		= sqlite3_column_int64(statement, 1);
				page->sender	= wi_retain(wd_store_string_in_column(statement, 2));
				page->nick		= wi_retain(wd_store_string_in_column(statement, 3));
				page->login		= wi_retain(wd_store_string_in_column(statement, 4));
				page->text		= wi_retain(wd_store_string_in_column(statement, 5));
				page->member	= (sqlite3_column_int(statement, 6) != 0);
				
				wi_mutable_array_add_data(pages, page);
			}
			
			sqlite3_finalize(statement);
		}
		
		if(result != SQLITE_DONE) {
			wd_store_fail();
			pages = NULL;
		}
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return pages;
}



wd_store_result_t wd_store_delete_page(uint64_t number) {
	return wd_store_change_row("DELETE FROM pages WHERE number = ?", "n", (int64_t) number);
}



/* Those that were stored until then */
wi_boolean_t wd_store_expire_pages(int64_t time) {
	int64_t			count;
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = (wd_store_connect() &&
			  (wd_store_read_number(&count, "SELECT COUNT(*) FROM pages WHERE time <= ?", "n", time) || wd_store_fail()));
	
	if(result && count > 0) {
		result = (wd_store_begin(WD_STORE_FAST) &&
				  wd_store_end(wd_store_execute(NULL, "DELETE FROM pages WHERE time <= ?", "n", time) == SQLITE_DONE));
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}
