/* $Id$ */

#ifndef WD_STORE_SQLITE_H
#define WD_STORE_SQLITE_H 1

#include <sqlite3.h>
#include <stdarg.h>
#include <wired/wired.h>

#include "store.h"

/* What the parts of the store share. All of it needs the lock. */

/* of the tables, in "user_version" of the database */
#define WD_STORE_VERSION			9

/* milliseconds to wait for other programs that write to the database. The chat waits, too. */
#define WD_STORE_BUSY_TIMEOUT		250

/* bytes that are read, before others get their turn */
#define WD_STORE_READ_SIZE			1048576

/* entries that are deleted at the same time */
#define WD_STORE_EXPIRE_COUNT		500

/* the same for those of an account, as each can take others with it */
#define WD_STORE_DELETE_COUNT		100


/* how much of a step must be on the disk when it is done */
enum _wd_store_safety {
	/* everything, also if the computer loses its power right after it */
	WD_STORE_SAFE,
	
	/* the last steps may be missing then, but not after a crash of the server */
	WD_STORE_FAST
};
typedef enum _wd_store_safety		wd_store_safety_t;


extern wi_lock_t					*wd_store_lock;
extern sqlite3						*wd_store_database;

/* the log beside the database may still have what was deleted or replaced */
extern wi_boolean_t					wd_store_has_remains;


wi_boolean_t						wd_store_connect(void);
int									wd_store_open_connection(wi_string_t *, sqlite3 **);
int									wd_store_prepare(sqlite3_stmt **, const char *, const char *, va_list);
int									wd_store_query(sqlite3_stmt **, const char *, const char *, ...);
int									wd_store_execute(wi_string_t **, const char *, const char *, ...);
wi_boolean_t						wd_store_read_number(int64_t *, const char *, const char *, ...);
wi_string_t *						wd_store_string_in_column(sqlite3_stmt *, int);
wi_boolean_t						wd_store_begin(wd_store_safety_t);
wi_boolean_t						wd_store_end(wi_boolean_t);
wi_boolean_t						wd_store_fail(void);
wi_boolean_t						wd_store_account_is_deleted(wi_string_t *);
wi_boolean_t						wd_store_reserve_numbers(wi_uinteger_t);
uint64_t							wd_store_next_number(void);
wd_store_result_t					wd_store_change_row(const char *, const char *, ...);
wi_mutable_array_t *				wd_store_read_numbers(const char *, const char *, ...);
wi_boolean_t						wd_store_read_marker(wi_string_t *, wi_string_t *, int64_t *);

void								wd_store_boards_init(void);
void								wd_store_reactions_init(void);
void								wd_store_profiles_init(void);
void								wd_store_newfiles_init(void);
void								wd_store_applications_init(void);
void								wd_store_bans_init(void);
void								wd_store_events_init(void);

extern const char					wd_store_pictures_change[];

void								wd_store_pictures_init(void);
wi_boolean_t						wd_store_insert_pictures(wi_array_t *, uint64_t);
wi_boolean_t						wd_store_read_pictures_of_entry(uint64_t, wi_array_t **);
wi_boolean_t						wd_store_forget_deleted_pictures(uint64_t);

#endif /* WD_STORE_SQLITE_H */
