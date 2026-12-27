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

/* The part of the store for boards */

#define WD_STORE_BOARD_COLUMNS		"number, name, about, closed, bulletin, news, position"

/* the author of the latest entry is that of a topic */
#define WD_STORE_POST_COLUMNS \
	"p.number, p.board, p.topic, p.reply, p.time, p.nick, p.login, p.text, p.style, p.title, p.member, p.identity, p.session, " \
	"p.edited, p.deleted, p.old, p.news, p.replies, p.last, l.nick, l.time"

#define WD_STORE_POSTS				"posts p LEFT JOIN posts l ON p.reply IS NULL AND l.number = p.last"

/* bytes of an entry apart from its strings */
#define WD_STORE_POST_SIZE			400

/* what remains of an entry whose place is still needed */
#define WD_STORE_CLEAR_POST \
	"UPDATE posts SET deleted = 1, nick = '', login = '', title = NULL, text = '', style = NULL, news = NULL, member = 0, " \
	"identity = NULL, session = NULL, edited = 0, listed = 0 "

/* what counts for an account, which is the parameter, if it has a higher number than the marker */
#define WD_STORE_IS_UNREAD(identity)	"NOT deleted AND NOT old AND NOT (member AND identity IS " identity ")"


static void							wd_store_board_dealloc(wi_runtime_instance_t *);
static void							wd_store_grant_dealloc(wi_runtime_instance_t *);
static void							wd_store_post_dealloc(wi_runtime_instance_t *);
static void							wd_store_news_key_dealloc(wi_runtime_instance_t *);

static wi_boolean_t					wd_store_save_grants(uint64_t, wi_array_t *);
static wi_boolean_t					wd_store_save_news_link(wd_store_board_t *, wi_array_t *, wi_array_t *);

static wi_boolean_t					wd_store_insert_post(wd_store_post_t *);
static wi_boolean_t					wd_store_insert_posts(wi_array_t *);
static wi_boolean_t					wd_store_save_news_keys(wi_array_t *);
static wi_boolean_t					wd_store_remove_post(wd_store_post_t *, wi_mutable_array_t *);
static wi_boolean_t					wd_store_delete_empty_placeholders(void);
static wi_mutable_array_t *			wd_store_read_posts(wi_boolean_t *, const char *, const char *, ...);
static wi_array_t *					wd_store_posts_between(const char *, const char *, wi_string_t *, uint64_t, uint64_t, uint64_t, wi_uinteger_t, wi_boolean_t, wi_boolean_t *);
static wi_mutable_array_t *			wd_store_read_numbers(const char *, const char *, ...);
static wi_string_t *				wd_store_board_conversation(uint64_t);
static int64_t						wd_store_post_size(wd_store_post_t *);


static wi_runtime_id_t				wd_store_board_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wd_store_board_runtime_class = {
	"wd_store_board_t",
	wd_store_board_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};

static wi_runtime_id_t				wd_store_grant_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wd_store_grant_runtime_class = {
	"wd_store_grant_t",
	wd_store_grant_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};

static wi_runtime_id_t				wd_store_post_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wd_store_post_runtime_class = {
	"wd_store_post_t",
	wd_store_post_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};

static wi_runtime_id_t				wd_store_news_key_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wd_store_news_key_runtime_class = {
	"wd_store_news_key_t",
	wd_store_news_key_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_store_boards_init(void) {
	wd_store_board_runtime_id		= wi_runtime_register_class(&wd_store_board_runtime_class);
	wd_store_grant_runtime_id		= wi_runtime_register_class(&wd_store_grant_runtime_class);
	wd_store_post_runtime_id		= wi_runtime_register_class(&wd_store_post_runtime_class);
	wd_store_news_key_runtime_id	= wi_runtime_register_class(&wd_store_news_key_runtime_class);
}



#pragma mark -

wd_store_board_t * wd_store_board(void) {
	return wi_autorelease(wi_runtime_create_instance(wd_store_board_runtime_id, sizeof(wd_store_board_t)));
}



static void wd_store_board_dealloc(wi_runtime_instance_t *instance) {
	wd_store_board_t	*board = instance;
	
	wi_release(board->name);
	wi_release(board->about);
}



/* With nothing set */
wd_store_grant_t * wd_store_grant(wd_store_type_t type, wi_string_t *identity) {
	wd_store_grant_t	*grant;
	
	grant			= wi_runtime_create_instance(wd_store_grant_runtime_id, sizeof(wd_store_grant_t));
	grant->type		= type;
	grant->identity	= wi_retain(identity);
	grant->read		= WD_STORE_UNSET;
	grant->topics	= WD_STORE_UNSET;
	grant->replies	= WD_STORE_UNSET;
	
	return wi_autorelease(grant);
}



static void wd_store_grant_dealloc(wi_runtime_instance_t *instance) {
	wd_store_grant_t	*grant = instance;
	
	wi_release(grant->identity);
	wi_release(grant->name);
}



/* Returns NULL if it fails, as the following */
wi_array_t * wd_store_boards(void) {
	wi_mutable_array_t	*boards;
	wd_store_board_t	*board;
	sqlite3_stmt		*statement;
	int					result;
	
	boards = wi_mutable_array();
	
	wi_lock_lock(wd_store_lock);
	
	if(!wd_store_connect()) {
		boards = NULL;
	} else {
		result = sqlite3_prepare_v2(wd_store_database, "SELECT " WD_STORE_BOARD_COLUMNS " FROM boards WHERE NOT deleted", -1, &statement, NULL);
		
		while(result == SQLITE_OK && sqlite3_step(statement) == SQLITE_ROW) {
			board			= wd_store_board();
			board->number	= sqlite3_column_int64(statement, 0);
			board->name		= wi_retain(wd_store_string_in_column(statement, 1));
			board->about	= wi_retain(wd_store_string_in_column(statement, 2));
			board->closed	= (sqlite3_column_int(statement, 3) != 0);
			board->bulletin	= (sqlite3_column_int(statement, 4) != 0);
			board->news		= (sqlite3_column_int(statement, 5) != 0);
			board->position	= sqlite3_column_int64(statement, 6);
			
			wi_mutable_array_add_data(boards, board);
		}
		
		if(result != SQLITE_OK || sqlite3_finalize(statement) != SQLITE_OK) {
			wd_store_fail();
			boards = NULL;
		}
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return boards;
}



/* Of a board, or of all if the number is 0, with the present names of the accounts and groups */
wi_array_t * wd_store_grants(uint64_t number) {
	wi_mutable_array_t	*grants;
	wd_store_grant_t	*grant;
	sqlite3_stmt		*statement;
	int					result;
	
	grants = wi_mutable_array();
	
	wi_lock_lock(wd_store_lock);
	
	if(!wd_store_connect()) {
		grants = NULL;
	} else {
		result = sqlite3_prepare_v2(wd_store_database,
			"SELECT g.board, g.type, g.identity, g.read, g.topics, g.replies, a.name FROM access g LEFT JOIN accounts a ON "
			"a.type = g.type AND a.identity = g.identity AND a.missing IS NULL AND a.deleted IS NULL WHERE ?1 = 0 OR g.board = ?1 "
			"ORDER BY g.board, g.type DESC, a.name", -1, &statement, NULL);
		
		if(result == SQLITE_OK)
			sqlite3_bind_int64(statement, 1, number);
		
		while(result == SQLITE_OK && sqlite3_step(statement) == SQLITE_ROW) {
			grant			= wd_store_grant(sqlite3_column_int(statement, 1), wd_store_string_in_column(statement, 2));
			grant->board	= sqlite3_column_int64(statement, 0);
			grant->read		= sqlite3_column_int(statement, 3);
			grant->topics	= sqlite3_column_int(statement, 4);
			grant->replies	= sqlite3_column_int(statement, 5);
			grant->name		= wi_retain(wd_store_string_in_column(statement, 6));
			
			if(!wd_store_account_is_deleted(grant->identity))
				wi_mutable_array_add_data(grants, grant);
		}
		
		if(result != SQLITE_OK || sqlite3_finalize(statement) != SQLITE_OK) {
			wd_store_fail();
			grants = NULL;
		}
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return grants;
}



/* Gives it a number, which is never used again */
wd_store_result_t wd_store_add_board(wd_store_board_t *board, wi_array_t *grants, wi_array_t *posts, wi_array_t *keys) {
	wd_store_result_t	result = WD_STORE_FAILED;
	wi_boolean_t		done;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_reserve_numbers(wi_array_count(posts)) && wd_store_begin(WD_STORE_SAFE)) {
		done = (wd_store_execute(NULL, "INSERT INTO boards (name, about, closed, bulletin, news, position) VALUES (?, ?, ?, ?, 0, ?)", "ssnnn",
								 board->name, board->about, (int64_t) board->closed, (int64_t) board->bulletin,
								 (int64_t) board->position) == SQLITE_DONE);
		board->number = sqlite3_last_insert_rowid(wd_store_database);
		
		if(wd_store_end(done && wd_store_save_grants(board->number, grants) && wd_store_save_news_link(board, posts, keys)))
			result = WD_STORE_DONE;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* With what is to be set or removed for accounts and groups. The entries are the posts of the news, which become its topics if
   it is linked to them now, and the keys stand for the file. */
wd_store_result_t wd_store_change_board(wd_store_board_t *board, wi_array_t *grants, wi_array_t *posts, wi_array_t *keys) {
	wd_store_result_t	result = WD_STORE_FAILED;
	int					changes = 0;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_reserve_numbers(wi_array_count(posts)) && wd_store_begin(WD_STORE_SAFE)) {
		if(wd_store_end(wd_store_execute(NULL,
							"UPDATE boards SET name = ?, about = ?, closed = ?, bulletin = ?, position = ? WHERE number = ? AND NOT deleted", "ssnnnn",
							board->name, board->about, (int64_t) board->closed, (int64_t) board->bulletin, (int64_t) board->position,
							(int64_t) board->number) == SQLITE_DONE &&
						(changes = sqlite3_changes(wd_store_database)) >= 0 &&
						(changes == 0 || (wd_store_save_grants(board->number, grants) && wd_store_save_news_link(board, posts, keys)))))
			result = (changes > 0) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
		
		wd_store_has_remains = true;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



static wi_boolean_t wd_store_save_grants(uint64_t board, wi_array_t *grants) {
	wd_store_grant_t	*grant;
	wi_uinteger_t		i, count = wi_array_count(grants);
	int					result = SQLITE_DONE;
	
	for(i = 0; i < count && result == SQLITE_DONE; i++) {
		grant = WI_ARRAY(grants, i);
		
		if(grant->read == WD_STORE_UNSET && grant->topics == WD_STORE_UNSET && grant->replies == WD_STORE_UNSET) {
			result = wd_store_execute(NULL, "DELETE FROM access WHERE board = ? AND type = ? AND identity = ?", "nns",
									  (int64_t) board, (int64_t) grant->type, grant->identity);
		} else {
			result = wd_store_execute(NULL, "INSERT OR REPLACE INTO access (board, type, identity, read, topics, replies) VALUES (?, ?, ?, ?, ?, ?)", "nnsnnn",
									  (int64_t) board, (int64_t) grant->type, grant->identity,
									  (int64_t) grant->read, (int64_t) grant->topics, (int64_t) grant->replies);
		}
	}
	
	return (result == SQLITE_DONE);
}



/* Only if this has changed */
static wi_boolean_t wd_store_save_news_link(wd_store_board_t *board, wi_array_t *posts, wi_array_t *keys) {
	int64_t			linked;
	wi_uinteger_t	i, count = wi_array_count(posts);
	
	if(!wd_store_read_number(&linked, "SELECT news FROM boards WHERE number = ?", "n", (int64_t) board->number))
		return false;
	
	if((linked != 0) == board->news)
		return true;
	
	for(i = 0; i < count; i++)
		((wd_store_post_t *) WI_ARRAY(posts, i))->board = board->number;
	
	return (wd_store_execute(NULL, "UPDATE boards SET news = ? WHERE number = ?", "nn", (int64_t) board->news, (int64_t) board->number) == SQLITE_DONE &&
			wd_store_execute(NULL, "UPDATE store SET news = 1", "") == SQLITE_DONE &&
			wd_store_execute(NULL, "DELETE FROM newsfile", "") == SQLITE_DONE &&
			wd_store_execute(NULL, "UPDATE posts SET news = NULL WHERE board = ? AND news IS NOT NULL", "n", (int64_t) board->number) == SQLITE_DONE &&
			wd_store_insert_posts(posts) &&
			wd_store_save_news_keys(keys));
}



/* Its entries go afterwards, a part at a time, but nobody can find them any more */
wd_store_result_t wd_store_delete_board(uint64_t number) {
	wd_store_result_t	result = WD_STORE_FAILED;
	int					changes = 0;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_SAFE)) {
		if(wd_store_end(wd_store_execute(NULL, "UPDATE boards SET deleted = 1, name = '', about = '' WHERE number = ? AND NOT deleted", "n",
										 (int64_t) number) == SQLITE_DONE &&
						(changes = sqlite3_changes(wd_store_database)) >= 0 &&
						wd_store_execute(NULL, "DELETE FROM access WHERE board = ?", "n", (int64_t) number) == SQLITE_DONE &&
						wd_store_execute(NULL, "DELETE FROM markers WHERE conversation = ?", "s", wd_store_board_conversation(number)) == SQLITE_DONE))
			result = (changes > 0) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
		
		wd_store_has_remains = true;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



wi_boolean_t wd_store_delete_remains_of_boards(void) {
	int64_t			board;
	int				deleted;
	wi_boolean_t	result;
	
	do {
		board	= 0;
		deleted	= 0;
		
		wi_lock_lock(wd_store_lock);
		
		result = (wd_store_connect() && (wd_store_read_number(&board, "SELECT (SELECT number FROM boards WHERE deleted LIMIT 1)", "") || wd_store_fail()));
		
		if(result && board > 0) {
			result = wd_store_begin(WD_STORE_FAST);
			
			if(result) {
				result = wd_store_end(
					wd_store_execute(NULL, "DELETE FROM posts WHERE number IN (SELECT number FROM posts WHERE board = ? ORDER BY number DESC LIMIT ?)", "nn",
									 board, (int64_t) WD_STORE_EXPIRE_COUNT) == SQLITE_DONE &&
					(deleted = sqlite3_changes(wd_store_database)) >= 0 &&
					(deleted == WD_STORE_EXPIRE_COUNT ||
					 wd_store_execute(NULL, "DELETE FROM boards WHERE number = ?", "n", board) == SQLITE_DONE));
				
				wd_store_has_remains = true;
			}
		}
		
		wi_lock_unlock(wd_store_lock);
		
		if(result && board > 0)
			wi_thread_sleep(WD_STORE_EXPIRE_PAUSE);
	} while(result && board > 0);
	
	return result;
}



/* The number of topics, and of the latest entry or 0 */
wi_boolean_t wd_store_board_counts(uint64_t number, uint64_t *topics, uint64_t *last) {
	int64_t			topics_value = 0, last_value = 0;
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = (wd_store_connect() &&
			  ((wd_store_read_number(&topics_value, "SELECT (SELECT topics FROM boards WHERE number = ?)", "n", (int64_t) number) &&
				wd_store_read_number(&last_value, "SELECT (SELECT number FROM posts WHERE board = ? AND NOT deleted ORDER BY number DESC LIMIT 1)",
									 "n", (int64_t) number)) || wd_store_fail()));
	
	wi_lock_unlock(wd_store_lock);
	
	*topics	= topics_value;
	*last	= last_value;
	
	return result;
}



#pragma mark -

/* With the time of now */
wd_store_post_t * wd_store_new_post(uint64_t board) {
	wd_store_post_t		*post;
	
	post		= wi_runtime_create_instance(wd_store_post_runtime_id, sizeof(wd_store_post_t));
	post->board	= board;
	post->time	= time(NULL);
	
	return wi_autorelease(post);
}



static void wd_store_post_dealloc(wi_runtime_instance_t *instance) {
	wd_store_post_t		*post = instance;
	
	wi_release(post->nick);
	wi_release(post->login);
	wi_release(post->text);
	wi_release(post->style);
	wi_release(post->pictures);
	wi_release(post->title);
	wi_release(post->identity);
	wi_release(post->session);
	wi_release(post->news);
	wi_release(post->last_nick);
}



/* Gives it the next number. Without a topic it begins one, and otherwise the topic and the entry that it answers must still be
   there. */
wd_store_result_t wd_store_add_post(wd_store_post_t *post) {
	wd_store_result_t	result = WD_STORE_FAILED;
	int64_t				found = 0;
	wi_boolean_t		done;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_reserve_numbers(1) && wd_store_begin(WD_STORE_SAFE)) {
		done = wd_store_read_number(&found,
			"SELECT EXISTS (SELECT 1 FROM boards WHERE number = ?1 AND NOT deleted) AND "
			"(?2 = 0 OR EXISTS (SELECT 1 FROM posts WHERE number = ?3 AND topic = ?2 AND board = ?1))", "nnn",
			(int64_t) post->board, (int64_t) post->topic, (int64_t) post->reply);
		
		if(done && found)
			done = wd_store_insert_post(post);
		
		if(wd_store_end(done))
			result = found ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* Must be called within a step, after a number was reserved */
static wi_boolean_t wd_store_insert_post(wd_store_post_t *post) {
	post->number	= wd_store_next_number();
	post->last		= post->number;
	
	if(post->topic == 0) {
		post->topic	= post->number;
		post->reply	= 0;
	}
	
	return (wd_store_execute(NULL,
		"INSERT INTO posts (number, board, topic, reply, time, nick, login, text, style, title, member, identity, session, edited, old, news, last) "
		"VALUES (?1, ?2, ?3, NULLIF(?4, 0), ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, 0, ?14, ?15, CASE WHEN ?4 = 0 THEN ?1 END)", "nnnnnsssssnssns",
		(int64_t) post->number, (int64_t) post->board, (int64_t) post->topic, (int64_t) post->reply, post->time, post->nick, post->login,
		post->text, post->style, post->title, (int64_t) post->member, post->identity, post->session, (int64_t) post->old,
		post->news) == SQLITE_DONE &&
		wd_store_insert_pictures(post->pictures, post->number));
}



static wi_boolean_t wd_store_insert_posts(wi_array_t *posts) {
	wi_uinteger_t	i, count = wi_array_count(posts);
	
	for(i = 0; i < count; i++) {
		if(!wd_store_insert_post(WI_ARRAY(posts, i)))
			return false;
	}
	
	return true;
}



/* Returns NULL if there is no such entry, or if this can't be found out */
wd_store_post_t * wd_store_post(uint64_t number, wd_store_result_t *result) {
	wi_array_t		*posts;
	wi_boolean_t	more;
	
	wi_lock_lock(wd_store_lock);
	
	posts = wd_store_connect()
		? wd_store_read_posts(&more, "SELECT " WD_STORE_POST_COLUMNS ", 0 FROM " WD_STORE_POSTS " WHERE p.number = ?", "n", (int64_t) number)
		: NULL;
	
	wi_lock_unlock(wd_store_lock);
	
	*result = !posts ? WD_STORE_FAILED : (wi_array_count(posts) > 0) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
	
	return (*result == WD_STORE_DONE) ? wi_array_first_data(posts) : NULL;
}



/* Stores the text, its formatting, the title and the time of the edit. The news then have it as it is now. */
wd_store_result_t wd_store_edit_post(wd_store_post_t *post) {
	wd_store_result_t	result = WD_STORE_FAILED;
	int					changes = 0;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_SAFE)) {
		if(wd_store_end(wd_store_execute(NULL,
							"UPDATE posts SET text = ?, style = ?, title = ?, edited = ?, news = NULL WHERE number = ? AND NOT deleted", "sssnn",
							post->text, post->style, post->title, post->edited, (int64_t) post->number) == SQLITE_DONE &&
						(changes = sqlite3_changes(wd_store_database)) >= 0 &&
						wd_store_forget_deleted_pictures(post->number)))
			result = (changes > 0) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
		
		wd_store_has_remains = true;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* Leaves a placeholder if there are replies. Returns what has changed: the entry, and the placeholders that disappear with it,
   in this order. */
wi_array_t * wd_store_delete_post(uint64_t number, wd_store_result_t *result) {
	wi_mutable_array_t	*posts = NULL, *changed;
	wd_store_post_t		*post;
	int64_t				replies = 0, last = 0;
	wi_uinteger_t		i, count;
	wi_boolean_t		more, done, found = false;
	
	*result	= WD_STORE_FAILED;
	changed	= wi_mutable_array();
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_SAFE)) {
		posts	= wd_store_read_posts(&more, "SELECT " WD_STORE_POST_COLUMNS ", 0 FROM " WD_STORE_POSTS " WHERE p.number = ? AND NOT p.deleted", "n",
									  (int64_t) number);
		done	= (posts != NULL);
		
		if(done && wi_array_count(posts) > 0) {
			post	= wi_array_first_data(posts);
			found	= true;
			done	= (wd_store_remove_post(post, changed) &&
					   wd_store_read_number(&replies, "SELECT (SELECT replies FROM posts WHERE number = ?)", "n", (int64_t) post->topic) &&
					   wd_store_read_number(&last, "SELECT (SELECT last FROM posts WHERE number = ?)", "n", (int64_t) post->topic));
		}
		
		if(posts && wd_store_end(done))
			*result = found ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
		
		wd_store_has_remains = true;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	count = wi_array_count(changed);
	
	for(i = 0; i < count; i++) {
		post			= WI_ARRAY(changed, i);
		post->replies	= replies;
		post->last		= last;
	}
	
	return changed;
}



/* From the entry up to the first one that is still needed */
static wi_boolean_t wd_store_remove_post(wd_store_post_t *post, wi_mutable_array_t *changed) {
	wi_mutable_array_t	*posts;
	wi_boolean_t		more;
	int64_t				answered;
	
	while(true) {
		if(!wd_store_read_number(&answered, "SELECT EXISTS (SELECT 1 FROM posts WHERE reply = ?)", "n", (int64_t) post->number))
			return false;
		
		if(answered) {
			if(post->deleted)
				return true;
			
			post->deleted = true;
			wi_mutable_array_add_data(changed, post);
			
			return (wd_store_execute(NULL, WD_STORE_CLEAR_POST "WHERE number = ?", "n", (int64_t) post->number) == SQLITE_DONE);
		}
		
		if(wd_store_execute(NULL, "DELETE FROM posts WHERE number = ?", "n", (int64_t) post->number) != SQLITE_DONE)
			return false;
		
		post->removed = true;
		wi_mutable_array_add_data(changed, post);
		
		if(post->reply == 0)
			return true;
		
		posts = wd_store_read_posts(&more, "SELECT " WD_STORE_POST_COLUMNS ", 0 FROM " WD_STORE_POSTS " WHERE p.number = ? AND p.deleted", "n",
									(int64_t) post->reply);
		
		if(!posts)
			return false;
		
		if(wi_array_count(posts) == 0)
			return true;
		
		post = wi_array_first_data(posts);
	}
}



/* With all replies */
wd_store_result_t wd_store_delete_topic(uint64_t number) {
	wd_store_result_t	result = WD_STORE_FAILED;
	int					changes = 0;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_SAFE)) {
		if(wd_store_end(wd_store_execute(NULL, "DELETE FROM posts WHERE topic = ?", "n", (int64_t) number) == SQLITE_DONE &&
						(changes = sqlite3_changes(wd_store_database)) >= 0))
			result = (changes > 0) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
		
		wd_store_has_remains = true;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* Returns the numbers of the boards on which there were some, or NULL if it fails. What has replies of others leaves a
   placeholder. */
wi_array_t * wd_store_delete_posts_of_account(wi_string_t *identity) {
	wi_mutable_array_t	*boards = NULL;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_SAFE)) {
		boards = wd_store_read_numbers("SELECT DISTINCT board FROM posts WHERE identity = ?", "s", identity);
		
		if(!wd_store_end(boards &&
				(wi_array_count(boards) == 0 ||
				 (wd_store_execute(NULL, WD_STORE_CLEAR_POST "WHERE identity = ?", "s", identity) == SQLITE_DONE &&
				  wd_store_delete_empty_placeholders()))))
			boards = NULL;
		
		wd_store_has_remains = true;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return boards;
}



/* The latest ones first, as a reply always has a higher number than what it answers */
static wi_boolean_t wd_store_delete_empty_placeholders(void) {
	wi_mutable_array_t	*numbers;
	sqlite3_stmt		*statement;
	wi_uinteger_t		i, count;
	wi_boolean_t		result = true;
	
	numbers = wd_store_read_numbers("SELECT number FROM posts WHERE deleted ORDER BY number DESC", "");
	
	if(!numbers || sqlite3_prepare_v2(wd_store_database,
			"DELETE FROM posts WHERE number = ?1 AND NOT EXISTS (SELECT 1 FROM posts WHERE reply = ?1)", -1, &statement, NULL) != SQLITE_OK)
		return false;
	
	count = wi_array_count(numbers);
	
	for(i = 0; result && i < count; i++) {
		sqlite3_bind_int64(statement, 1, wi_number_int64(WI_ARRAY(numbers, i)));
		
		result = (sqlite3_step(statement) == SQLITE_DONE && sqlite3_reset(statement) == SQLITE_OK);
	}
	
	sqlite3_finalize(statement);
	
	return result;
}



/* The first entries of the topics, by their number or by the latest entry of each, with the lowest first. As with entries of
   the chat, there can be fewer than the limit although there are more. The unread ones are those of the account, if there is
   one. */
wi_array_t * wd_store_topics(uint64_t board, wi_string_t *identity, wi_boolean_t by_last, uint64_t after, uint64_t before, wi_uinteger_t limit, wi_boolean_t from_start, wi_boolean_t *more) {
	return wd_store_posts_between("p.board = ?2 AND p.reply IS NULL", by_last ? "p.last" : "p.number", identity, board, after, before, limit, from_start, more);
}



/* With the first one */
wi_array_t * wd_store_posts_of_topic(uint64_t topic, wi_string_t *identity, uint64_t after, uint64_t before, wi_uinteger_t limit, wi_boolean_t from_start, wi_boolean_t *more) {
	return wd_store_posts_between("p.topic = ?2", "p.number", identity, topic, after, before, limit, from_start, more);
}



static wi_array_t * wd_store_posts_between(const char *condition, const char *key, wi_string_t *identity, uint64_t conversation, uint64_t after, uint64_t before, wi_uinteger_t limit, wi_boolean_t from_start, wi_boolean_t *more) {
	wi_mutable_array_t	*posts = NULL;
	wi_string_t			*sql;
	
	/* the marker of the board counts in its topics as well */
	sql = wi_string_with_format(WI_STR(
		"SELECT " WD_STORE_POST_COLUMNS ", CASE WHEN ?1 IS NULL OR p.reply IS NOT NULL THEN 0 ELSE "
		"(SELECT COUNT(*) FROM posts WHERE topic = p.number AND number > MAX("
			"COALESCE((SELECT entry FROM markers WHERE identity = ?1 AND conversation = 'b' || p.board), "
				"(SELECT entry FROM accounts WHERE type = 1 AND identity = ?1), 0), "
			"COALESCE((SELECT entry FROM topicmarkers WHERE identity = ?1 AND topic = p.number), 0)) "
		"AND " WD_STORE_IS_UNREAD("?1") ") END "
		"FROM " WD_STORE_POSTS " WHERE %s AND %s > ?3 AND %s < ?4 ORDER BY %s %s LIMIT ?5"),
		condition, key, key, key, from_start ? "ASC" : "DESC");
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		posts = wd_store_read_posts(more, wi_string_cstring(sql), "snnnn", identity, (int64_t) conversation, (int64_t) after,
									(int64_t) before, (int64_t) limit + 1);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	if(posts && wi_array_count(posts) > limit) {
		wi_mutable_array_remove_data_at_index(posts, limit);
		*more = true;
	}
	
	if(posts && !from_start)
		wi_mutable_array_reverse(posts);
	
	return posts;
}



/* Must be called with the lock held. There are more if they would be too long together. */
static wi_mutable_array_t * wd_store_read_posts(wi_boolean_t *more, const char *sql, const char *types, ...) {
	wi_mutable_array_t	*posts;
	wi_array_t			*pictures;
	wd_store_post_t		*post;
	sqlite3_stmt		*statement;
	va_list				ap;
	int64_t				size = 0;
	int					result;
	
	*more	= false;
	posts	= wi_mutable_array();
	
	va_start(ap, types);
	result = wd_store_prepare(&statement, sql, types, ap);
	va_end(ap);
	
	if(result != SQLITE_OK) {
		wd_store_fail();
		
		return NULL;
	}
	
	while((result = sqlite3_step(statement)) == SQLITE_ROW) {
		post			= wd_store_new_post(sqlite3_column_int64(statement, 1));
		post->number	= sqlite3_column_int64(statement, 0);
		post->topic		= sqlite3_column_int64(statement, 2);
		post->reply		= sqlite3_column_int64(statement, 3);
		post->time		= sqlite3_column_int64(statement, 4);
		post->nick		= wi_retain(wd_store_string_in_column(statement, 5));
		post->login		= wi_retain(wd_store_string_in_column(statement, 6));
		post->text		= wi_retain(wd_store_string_in_column(statement, 7));
		post->style		= wi_retain(wd_store_string_in_column(statement, 8));
		post->title		= wi_retain(wd_store_string_in_column(statement, 9));
		post->member	= (sqlite3_column_int(statement, 10) != 0);
		post->identity	= wi_retain(wd_store_string_in_column(statement, 11));
		post->session	= wi_retain(wd_store_string_in_column(statement, 12));
		post->edited	= sqlite3_column_int64(statement, 13);
		post->deleted	= (sqlite3_column_int(statement, 14) != 0);
		post->old		= (sqlite3_column_int(statement, 15) != 0);
		post->news		= wi_retain(wd_store_string_in_column(statement, 16));
		post->replies	= sqlite3_column_int64(statement, 17);
		post->last		= sqlite3_column_int64(statement, 18);
		post->last_nick	= wi_retain(wd_store_string_in_column(statement, 19));
		post->last_time	= sqlite3_column_int64(statement, 20);
		post->unread	= sqlite3_column_int64(statement, 21);
		
		if(!wd_store_read_pictures_of_entry(post->number, &pictures))
			break;
		
		post->pictures	= wi_retain(pictures);
		size			+= wd_store_post_size(post);
		
		if(size > WD_STORE_READ_SIZE && wi_array_count(posts) > 0) {
			*more	= true;
			result	= SQLITE_DONE;
			
			break;
		}
		
		wi_mutable_array_add_data(posts, post);
	}
	
	sqlite3_finalize(statement);
	
	if(result != SQLITE_DONE) {
		wd_store_fail();
		
		return NULL;
	}
	
	return posts;
}



static int64_t wd_store_post_size(wd_store_post_t *post) {
	return ((int64_t) WD_STORE_POST_SIZE + wi_string_length(post->nick) + wi_string_length(post->login) + wi_string_length(post->text) +
			(post->style ? wi_string_length(post->style) : 0) + (post->title ? wi_string_length(post->title) : 0) +
			(post->news ? wi_string_length(post->news) : 0));
}



/* Must be called within a step */
static wi_mutable_array_t * wd_store_read_numbers(const char *sql, const char *types, ...) {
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



#pragma mark -

static wi_string_t * wd_store_board_conversation(uint64_t board) {
	return wi_string_with_format(WI_STR("b%llu"), board);
}



/* As wd_store_set_marker() */
wd_store_result_t wd_store_set_board_marker(wi_string_t *identity, uint64_t board, uint64_t *number) {
	wd_store_result_t	result = WD_STORE_FAILED;
	int64_t				marker = 0, latest = 0, value = 0;
	wi_boolean_t		done;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_FAST)) {
		done	= (wd_store_read_number(&latest, "SELECT MAX(number) FROM posts WHERE board = ?", "n", (int64_t) board) &&
				   wd_store_read_marker(identity, wd_store_board_conversation(board), &marker));
		value	= WI_MIN(*number, (uint64_t) latest);
		
		if(done && value > marker) {
			done = (wd_store_execute(NULL, "INSERT OR REPLACE INTO markers (identity, conversation, entry) VALUES (?, ?, ?)", "ssn",
									 identity, wd_store_board_conversation(board), value) == SQLITE_DONE);
		}
		
		if(wd_store_end(done))
			result = (value > marker) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	*number = WI_MAX(value, marker);
	
	return result;
}



/* The same for a topic. What the marker of its board includes is read already. */
wd_store_result_t wd_store_set_topic_marker(wi_string_t *identity, uint64_t topic, uint64_t *number) {
	wd_store_result_t	result = WD_STORE_FAILED;
	int64_t				marker = 0, board = 0, board_marker = 0, latest = 0, value = 0;
	wi_boolean_t		done;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_FAST)) {
		done	= (wd_store_read_number(&latest, "SELECT MAX(number) FROM posts WHERE topic = ?", "n", (int64_t) topic) &&
				   wd_store_read_number(&marker, "SELECT (SELECT entry FROM topicmarkers WHERE identity = ? AND topic = ?)", "sn",
										identity, (int64_t) topic) &&
				   wd_store_read_number(&board, "SELECT (SELECT board FROM posts WHERE number = ?)", "n", (int64_t) topic) &&
				   wd_store_read_marker(identity, wd_store_board_conversation(board), &board_marker));
		marker	= WI_MAX(marker, board_marker);
		value	= WI_MIN(*number, (uint64_t) latest);
		
		if(done && value > marker) {
			done = (wd_store_execute(NULL,
				"INSERT OR REPLACE INTO topicmarkers (identity, topic, board, entry) SELECT ?1, number, board, ?3 FROM posts WHERE number = ?2", "snn",
				identity, (int64_t) topic, value) == SQLITE_DONE);
		}
		
		if(wd_store_end(done))
			result = (value > marker) ? WD_STORE_DONE : WD_STORE_NOT_FOUND;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	*number = WI_MAX(value, marker);
	
	return result;
}



wi_boolean_t wd_store_board_marker(wi_string_t *identity, uint64_t board, uint64_t *number) {
	return wd_store_marker(identity, wd_store_board_conversation(board), number);
}



/* Of all its topics: what is above the marker of the board, without what is not above that of its topic */
wi_boolean_t wd_store_count_unread_on_board(wi_string_t *identity, uint64_t board, uint64_t *count) {
	int64_t			marker = 0, value = 0;
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = (wd_store_connect() &&
			  ((wd_store_read_marker(identity, wd_store_board_conversation(board), &marker) &&
				wd_store_read_number(&value,
					"SELECT (SELECT COUNT(*) FROM posts WHERE board = ?1 AND number > ?2 AND " WD_STORE_IS_UNREAD("?3") ") - "
					"COALESCE((SELECT SUM((SELECT COUNT(*) FROM posts WHERE topic = m.topic AND number > ?2 AND number <= m.entry AND " WD_STORE_IS_UNREAD("?3") ")) "
						"FROM topicmarkers m WHERE m.identity = ?3 AND m.board = ?1 AND m.entry > ?2), 0)", "nns",
					(int64_t) board, marker, identity)) || wd_store_fail()));
	
	wi_lock_unlock(wd_store_lock);
	
	*count = value;
	
	return result;
}



wi_boolean_t wd_store_count_unread_in_topic(wi_string_t *identity, uint64_t topic, uint64_t *count) {
	wi_array_t		*posts;
	wi_boolean_t	more;
	
	posts	= wd_store_posts_of_topic(topic, identity, topic - 1, topic + 1, 1, true, &more);
	*count	= (posts && wi_array_count(posts) > 0) ? ((wd_store_post_t *) wi_array_first_data(posts))->unread : 0;
	
	return (posts != NULL);
}



#pragma mark -

/* Whether the news have had a board once, also if there is none any more */
wi_boolean_t wd_store_news_were_linked(wi_boolean_t *linked) {
	int64_t			value = 0;
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	result = (wd_store_connect() && (wd_store_read_number(&value, "SELECT news FROM store", "") || wd_store_fail()));
	wi_lock_unlock(wd_store_lock);
	
	*linked = (value != 0);
	
	return result;
}



/* The topics that are listed as news, with the latest first, before the one with this number */
wi_array_t * wd_store_news(uint64_t before, wi_uinteger_t limit, wi_boolean_t *more) {
	wi_array_t		*posts;
	
	wi_lock_lock(wd_store_lock);
	
	posts = wd_store_connect()
		? wd_store_read_posts(more,
			"SELECT " WD_STORE_POST_COLUMNS ", 0 FROM " WD_STORE_POSTS " WHERE p.board = (SELECT number FROM boards WHERE news) AND "
			"p.reply IS NULL AND p.listed AND NOT p.deleted AND p.number < ? ORDER BY p.number DESC LIMIT ?", "nn", (int64_t) before, (int64_t) limit)
		: NULL;
	
	wi_lock_unlock(wd_store_lock);
	
	return posts;
}



/* The topics stay */
wd_store_result_t wd_store_clear_news(void) {
	wd_store_result_t	result = WD_STORE_FAILED;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_begin(WD_STORE_SAFE)) {
		if(wd_store_end(wd_store_execute(NULL,
				"UPDATE posts SET listed = 0, news = NULL WHERE board = (SELECT number FROM boards WHERE news) AND reply IS NULL AND listed AND NOT deleted",
				"") == SQLITE_DONE))
			result = WD_STORE_DONE;
		
		wd_store_has_remains = true;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



wd_store_news_key_t * wd_store_news_key(wi_string_t *string) {
	wd_store_news_key_t		*key;
	
	key			= wi_runtime_create_instance(wd_store_news_key_runtime_id, sizeof(wd_store_news_key_t));
	key->key	= wi_retain(string);
	
	return wi_autorelease(key);
}



static void wd_store_news_key_dealloc(wi_runtime_instance_t *instance) {
	wd_store_news_key_t		*key = instance;
	
	wi_release(key->key);
	wi_release(key->post);
}



wi_array_t * wd_store_news_keys(void) {
	wi_mutable_array_t		*keys;
	wd_store_news_key_t		*key;
	sqlite3_stmt			*statement;
	int						result;
	
	keys = wi_mutable_array();
	
	wi_lock_lock(wd_store_lock);
	
	if(!wd_store_connect()) {
		keys = NULL;
	} else {
		result = sqlite3_prepare_v2(wd_store_database, "SELECT key, written, noted FROM newsfile", -1, &statement, NULL);
		
		while(result == SQLITE_OK && sqlite3_step(statement) == SQLITE_ROW) {
			key				= wd_store_news_key(wd_store_string_in_column(statement, 0));
			key->written	= sqlite3_column_int64(statement, 1);
			key->noted		= sqlite3_column_int64(statement, 2);
			
			wi_mutable_array_add_data(keys, key);
		}
		
		if(result != SQLITE_OK || sqlite3_finalize(statement) != SQLITE_OK) {
			wd_store_fail();
			keys = NULL;
		}
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return keys;
}



/* In a single step: adds posts as topics of the board for the news, stores the keys that have changed, and no longer lists the
   topics with the numbers */
wd_store_result_t wd_store_change_news(wi_array_t *posts, wi_array_t *keys, wi_array_t *numbers) {
	wd_store_result_t	result = WD_STORE_FAILED;
	wi_uinteger_t		i, count = wi_array_count(numbers);
	wi_boolean_t		done;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_reserve_numbers(wi_array_count(posts)) && wd_store_begin(WD_STORE_SAFE)) {
		done = (wd_store_insert_posts(posts) && wd_store_save_news_keys(keys));
		
		for(i = 0; done && i < count; i++) {
			done = (wd_store_execute(NULL, "UPDATE posts SET listed = 0, news = NULL WHERE number = ?", "n",
									 wi_number_int64(WI_ARRAY(numbers, i))) == SQLITE_DONE);
		}
		
		if(wd_store_end(done))
			result = WD_STORE_DONE;
		
		wd_store_has_remains = true;
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



static wi_boolean_t wd_store_save_news_keys(wi_array_t *keys) {
	wd_store_news_key_t		*key;
	wi_uinteger_t			i, count = wi_array_count(keys);
	int						result = SQLITE_DONE;
	
	for(i = 0; i < count && result == SQLITE_DONE; i++) {
		key = WI_ARRAY(keys, i);
		
		if(key->post)
			key->written = key->noted = key->post->number;
		
		if(key->written == 0 && key->noted == 0) {
			result = wd_store_execute(NULL, "DELETE FROM newsfile WHERE key = ?", "s", key->key);
		} else {
			result = wd_store_execute(NULL, "INSERT OR REPLACE INTO newsfile (key, written, noted) VALUES (?, ?, ?)", "snn",
									  key->key, (int64_t) key->written, (int64_t) key->noted);
		}
	}
	
	return (result == SQLITE_DONE);
}
