/* $Id$ */

#include "config.h"

#include <time.h>
#include <wired/wired.h>

#include "store.h"
#include "store-sqlite.h"

/* The part of the store for bans that end by themselves. There is one for each client at most. */


static void								wd_store_ban_dealloc(wi_runtime_instance_t *);


static wi_runtime_id_t					wd_store_ban_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				wd_store_ban_runtime_class = {
	"wd_store_ban_t",
	wd_store_ban_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_store_bans_init(void) {
	wd_store_ban_runtime_id = wi_runtime_register_class(&wd_store_ban_runtime_class);
}



wd_store_ban_t * wd_store_ban(void) {
	return wi_autorelease(wi_runtime_create_instance(wd_store_ban_runtime_id, sizeof(wd_store_ban_t)));
}



static void wd_store_ban_dealloc(wi_runtime_instance_t *instance) {
	wd_store_ban_t		*ban = instance;
	
	wi_release(ban->client);
	wi_release(ban->user);
	wi_release(ban->user_nick);
	wi_release(ban->login);
	wi_release(ban->nick);
	wi_release(ban->reason);
}



#pragma mark -

/* Those that have not ended, or NULL if it fails */
wi_array_t * wd_store_bans(void) {
	wi_mutable_array_t	*bans = NULL;
	wd_store_ban_t		*ban;
	sqlite3_stmt		*statement;
	int					result;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		bans	= wi_mutable_array();
		result	= wd_store_query(&statement,
			"SELECT number, client, time, expires, user, user_nick, member, login, nick, reason FROM bans WHERE expires > ? ORDER BY number", "n",
			(int64_t) time(NULL));
		
		for(; result == SQLITE_ROW; result = sqlite3_step(statement)) {
			ban				= wd_store_ban();
			ban->number		= sqlite3_column_int64(statement, 0);
			ban->client		= wi_retain(wd_store_string_in_column(statement, 1));
			ban->time		= sqlite3_column_int64(statement, 2);
			ban->end		= sqlite3_column_int64(statement, 3);
			ban->user		= wi_retain(wd_store_string_in_column(statement, 4));
			ban->user_nick	= wi_retain(wd_store_string_in_column(statement, 5));
			ban->is_member	= (sqlite3_column_int(statement, 6) != 0);
			ban->login		= wi_retain(wd_store_string_in_column(statement, 7));
			ban->nick		= wi_retain(wd_store_string_in_column(statement, 8));
			ban->reason		= wi_retain(wd_store_string_in_column(statement, 9));
			
			wi_mutable_array_add_data(bans, ban);
		}
		
		sqlite3_finalize(statement);
		
		if(result != SQLITE_DONE) {
			wd_store_fail();
			bans = NULL;
		}
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return bans;
}



/* Takes the place of another one for the same client */
wi_boolean_t wd_store_add_ban(wd_store_ban_t *ban) {
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_begin(WD_STORE_SAFE);
	
	if(result) {
		result = wd_store_end(wd_store_execute(NULL,
			"INSERT OR REPLACE INTO bans (number, client, time, expires, user, user_nick, member, login, nick, reason) "
			"VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", "nsnnssnsss",
			(int64_t) ban->number, ban->client, ban->time, ban->end, ban->user, ban->user_nick, (int64_t) ban->is_member,
			ban->login, ban->nick, ban->reason) == SQLITE_DONE);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* Whatever its number is */
wd_store_result_t wd_store_delete_ban(wi_string_t *client) {
	return wd_store_change_row("DELETE FROM bans WHERE client = ?", "s", client);
}



wi_boolean_t wd_store_expire_bans(void) {
	int64_t			count, now = time(NULL);
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = (wd_store_connect() &&
			  (wd_store_read_number(&count, "SELECT COUNT(*) FROM bans WHERE expires <= ?", "n", now) || wd_store_fail()));
	
	if(result && count > 0) {
		result = (wd_store_begin(WD_STORE_FAST) &&
				  wd_store_end(wd_store_execute(NULL, "DELETE FROM bans WHERE expires <= ?", "n", now) == SQLITE_DONE));
		wd_store_has_remains = true;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}
