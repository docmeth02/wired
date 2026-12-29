/* $Id$ */

/*
 *  Copyright (c) 2003-2007 Axel Andersson
 *  Copyright (c) 2026 docmeth02 et al.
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
#include <stdatomic.h>
#include <string.h>
#include <time.h>
#include <wired/wired.h>

#include "boards.h"
#include "events.h"
#include "commands.h"
#include "messages.h"
#include "news.h"
#include "pictures.h"
#include "server.h"
#include "settings.h"
#include "storage.h"
#include "store.h"
#include "style.h"
#include "text.h"
#include "users.h"

/* As long as a board is linked to the news, its topics are the original, and the file is written from them, for older versions
   and in case the store fails. Then the news are what is in the file, and the difference is taken over later. */

#define WD_NEWS_SEPARATOR				"\35"

/* next to the file: the original before a board was made from it, and who has written the posts of which only the file knows */
#define WD_NEWS_ORIGINAL_SUFFIX			".original"
#define WD_NEWS_AUTHORS_SUFFIX			".authors"

/* lines there about the file itself: it was cleared, or it was missing, so that what it lacks was not removed by anybody */
#define WD_NEWS_AUTHORS_CLEARED			"cleared"
#define WD_NEWS_AUTHORS_MISSING			"missing"

/* attempts to write the file while others go on changing the news */
#define WD_NEWS_MAX_ATTEMPTS			5


enum _wd_news_source {
	/* nobody knows yet whether there is a board for them */
	WD_NEWS_UNKNOWN,
	
	WD_NEWS_FILE,
	WD_NEWS_BOARD
};
typedef enum _wd_news_source			wd_news_source_t;

/* tells whether the file is still the one that is known */
struct _wd_news_signature {
	wi_boolean_t						known;
	dev_t								device;
	ino_t								inode;
	off_t								size;
	time_t								seconds;
	long								nanoseconds;
};
typedef struct _wd_news_signature		wd_news_signature_t;


static wd_news_source_t					wd_news_source(void);
static wi_boolean_t						wd_news_prepare(void);
static wi_boolean_t						wd_news_create_board(void);

static wi_array_t *						wd_news_strings(wi_string_t *);
static wi_boolean_t						wd_news_reply_from_board(wi_uinteger_t *, wi_string_t **);
static void								wd_news_reply_result(uint32_t);
static uint32_t							wd_news_post(wd_store_post_t *, wi_string_t *);
static uint32_t							wd_news_post_to_board(wd_store_post_t *);
static wi_boolean_t						wd_news_post_to_file(wi_string_t *, wi_uinteger_t);
static wi_boolean_t						wd_news_clear_file(void);
static uint32_t							wd_news_clear_board(void);

static wi_boolean_t						wd_news_check_file(void);
static wi_boolean_t						wd_news_take_over(wi_array_t *);
static wi_boolean_t						wd_news_add_older_numbers(wi_mutable_array_t *);
static wi_boolean_t						wd_news_write(void);
static wi_boolean_t						wd_news_write_strings(wi_string_t *, wi_mutable_dictionary_t *, wi_boolean_t *);
static wi_boolean_t						wd_news_strings_on_board(wi_string_t **, wi_mutable_dictionary_t **);
static wi_boolean_t						wd_news_load_keys(void);
static wi_boolean_t						wd_news_save_keys(wi_array_t *, wi_array_t *, wi_array_t *);
static wi_boolean_t						wd_news_get_signature(wi_string_t *, wd_news_signature_t *);
static wi_boolean_t						wd_news_signature_is_equal(const wd_news_signature_t *, const wd_news_signature_t *);

static wi_array_t *						wd_news_keys_for_strings(wi_array_t *);
static wi_string_t *					wd_news_string_with_post(wd_store_post_t *, wi_boolean_t);
static wd_store_post_t *				wd_news_post_with_string(wi_string_t *, int64_t);
static wi_string_t *					wd_news_utf8_string(wi_string_t *);
static wi_boolean_t						wd_news_get_posts(wi_mutable_array_t **, wi_mutable_array_t **);

static wi_string_t *					wd_news_authors_path(void);
static wi_boolean_t						wd_news_add_author(wi_string_t *);
static wi_dictionary_t *				wd_news_authors(void);
static wi_boolean_t						wd_news_are_cleared(void);
static void								wd_news_set_authors(wi_array_t *, wi_array_t *, wi_dictionary_t *);
static void								wd_news_set_author(wd_store_post_t *, wi_array_t *);


/* Held while the file is read or replaced, and as long as the news must keep their source. Comes after the one of the accounts
   and before the one of publishing. */
static wi_lock_t						*wd_news_lock;

/* the rest needs the lock */
static wi_boolean_t						wd_news_are_prepared;

/* what is in the file, by key, or NULL if it has to be read from the store */
static wi_mutable_dictionary_t			*wd_news_keys;
static wd_news_signature_t				wd_news_signature;
static wi_boolean_t						wd_news_file_is_unreadable;

/* what a board gets if it is linked now, or whether its link can be removed, for the thread that does so */
static wi_mutable_array_t				*wd_news_link_posts;
static wi_mutable_array_t				*wd_news_link_keys;
static wi_boolean_t						wd_news_link_file_is_complete;

/* counts the changes of the news on the board, and tells up to which the file has them */
static _Atomic uint64_t					wd_news_changes = 1;
static _Atomic uint64_t					wd_news_written_changes;


void wd_news_init(void) {
	wd_news_lock = wi_lock_init(wi_lock_alloc());
}



/* At the start, and from time to time: another program may have changed the file, or the store works again */
void wd_news_update(void) {
	wi_lock_lock(wd_news_lock);
	
	if(wd_news_source() == WD_NEWS_BOARD)
		wd_news_write();
	
	wi_lock_unlock(wd_news_lock);
}



#pragma mark -

/* Must be called with the lock held, as all of the following */
static wd_news_source_t wd_news_source(void) {
	uint64_t		number;
	
	if(!wd_news_prepare())
		return WD_NEWS_UNKNOWN;
	
	wd_server_lock_publishing();
	number = wd_boards_news_board();
	wd_server_unlock_publishing();
	
	return (number > 0) ? WD_NEWS_BOARD : WD_NEWS_FILE;
}



/* The first time that a server has boards, the news become one of them */
static wi_boolean_t wd_news_prepare(void) {
	wi_boolean_t	linked;
	
	if(wd_news_are_prepared)
		return true;
	
	if(!wd_boards_load() || !wd_store_news_were_linked(&linked))
		return false;
	
	wd_news_are_prepared = (linked || wd_news_create_board());
	
	return wd_news_are_prepared;
}



static wi_boolean_t wd_news_create_board(void) {
	wi_mutable_array_t		*posts, *keys;
	wi_string_t				*path = wd_settings->news, *original, *contents;
	wd_store_result_t		result;
	
	if(!wd_news_get_posts(&posts, &keys))
		return false;
	
	original = wi_string_by_appending_string(path, WI_STR(WD_NEWS_ORIGINAL_SUFFIX));
	
	/* after a crash it may be there already */
	if(wi_array_count(posts) > 0 && wd_storage_is_missing(original)) {
		contents = wd_storage_read_file(path);
		
		if(!contents || !wd_storage_write_file(original, contents, 0600))
			return false;
	}
	
	wd_server_lock_publishing();
	result = wd_boards_add_news_board(posts, keys);
	wd_server_unlock_publishing();
	
	if(result == WD_STORE_DONE) {
		wi_fs_delete_path(wd_news_authors_path());
		wi_log_info(WI_STR("The news have a board of their own now, with %u %s"),
			wi_array_count(posts), (wi_array_count(posts) == 1) ? "post" : "posts");
	}
	
	return (result == WD_STORE_DONE);
}



#pragma mark -

void wd_news_reply_news(void) {
	wi_array_t			*strings;
	wi_string_t			*last = NULL;
	wi_uinteger_t		i = 0, count, sent = 0, limit = 0;
	wi_boolean_t		linked;
	
	wi_lock_lock(wd_news_lock);
	linked = (wd_news_source() == WD_NEWS_BOARD && wd_news_check_file());
	
	if(linked)
		wd_news_write();
	
	wi_lock_unlock(wd_news_lock);
	
	if(!linked || !wd_news_reply_from_board(&sent, &last)) {
		wi_lock_lock(wd_news_lock);
		
		/* it can have more as long as the store fails */
		if(wd_news_source() != WD_NEWS_FILE)
			limit = wd_settings->newslimit;
		
		strings = wd_news_strings(wd_settings->news);
		
		wi_lock_unlock(wd_news_lock);
		
		if(strings) {
			count = wi_array_count(strings);
			
			/* others may have been posted since */
			if(last) {
				i = wi_array_index_of_data(strings, last);
				i = (i == WI_NOT_FOUND) ? count : i + 1;
			}
			
			for(; i < count && (limit == 0 || sent < limit); i++, sent++)
				wd_reply(320, WI_STR("%@"), WI_ARRAY(strings, i));
		} else {
			wd_command_fail(500);
		}
	}
	
	wd_reply(321, WI_STR("Done"));
}



/* The posts in the file, with the latest first. Returns NULL if there is a file but it can't be read. */
static wi_array_t * wd_news_strings(wi_string_t *path) {
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*strings;
	wi_string_t				*contents, *string;
	
	strings = wi_mutable_array();
	
	if(!wi_fs_path_exists(path, NULL))
		return strings;
	
	contents = wd_storage_read_file(path);
	
	if(!contents)
		return NULL;
	
	enumerator = wi_array_data_enumerator(wi_string_components_separated_by_string(contents, WI_STR(WD_NEWS_SEPARATOR)));
	
	while((string = wi_enumerator_next_data(enumerator))) {
		if(wi_string_length(string) > 0)
			wi_mutable_array_add_data(strings, string);
	}
	
	return strings;
}



/* Must be called without the lock, as it waits for the user. Returns false if the file has to be used after the last post,
   because the store fails or the link was removed. */
static wi_boolean_t wd_news_reply_from_board(wi_uinteger_t *sent, wi_string_t **last) {
	wi_pool_t			*pool;
	wi_enumerator_t		*enumerator;
	wi_array_t			*posts;
	wi_string_t			*string = NULL;
	wd_store_post_t		*post;
	wi_uinteger_t		count = 0, limit = wd_settings->newslimit;
	uint64_t			board, before = INT64_MAX;
	wi_boolean_t		more = true, complete = true, paths;
	
	paths = ((wd_user_features(wd_users_user_for_thread()) & WD_FEATURE_ALL_FILES) != 0);
	
	wd_server_lock_publishing();
	board = wd_boards_news_board();
	wd_server_unlock_publishing();
	
	pool = wi_pool_init(wi_pool_alloc());
	
	while(more && (limit == 0 || count < limit)) {
		posts = wd_store_news(before, (limit > 0) ? limit - count : INT32_MAX, &more);
		
		if(!posts) {
			complete = false;
			
			break;
		}
		
		enumerator = wi_array_data_enumerator(posts);
		
		while((post = wi_enumerator_next_data(enumerator))) {
			wi_release(string);
			string = wi_retain(wd_news_string_with_post(post, true));
			
			wd_reply(320, WI_STR("%@"), paths ? string : wd_news_string_with_post(post, false));
			before = post->number;
			count++;
		}
		
		wi_pool_drain(pool);
	}
	
	wi_release(pool);
	
	wd_server_lock_publishing();
	
	if(board == 0 || board != wd_boards_news_board())
		complete = false;
	
	wd_server_unlock_publishing();
	
	*sent = count;
	*last = wi_autorelease(string);
	
	return complete;
}



void wd_news_post_news(wi_string_t *text) {
	wd_store_post_t		*post;
	wi_string_t			*string;
	uint32_t			code;
	
	post = wd_boards_post_from_user(wd_text_by_cutting(wd_text_lines(text), WD_TEXT_LIMIT), NULL);
	
	/* a separator would begin another post */
	string = wd_storage_replace_separator(wi_string_with_format(WI_STR("%#@%c%#@%c%#@"),
		wd_user_nick(wd_users_user_for_thread()),			WD_FIELD_SEPARATOR,
		wi_time_interval_rfc3339_string(post->time),		WD_FIELD_SEPARATOR,
		text), WI_STR(WD_NEWS_SEPARATOR));
	
	/* others can have sent what boards don't have */
	if(!wi_is_equal(string, wd_news_string_with_post(post, true)))
		post->news = wi_retain(string);
	
	wi_lock_lock(wd_news_lock);
	code = wd_news_post(post, string);
	wi_lock_unlock(wd_news_lock);
	
	wd_news_reply_result(code);
}



static uint32_t wd_news_post(wd_store_post_t *post, wi_string_t *string) {
	wd_news_source_t	source = wd_news_source();
	wd_message_t		*message;
	uint32_t			code;
	
	if(source == WD_NEWS_BOARD && wd_news_check_file()) {
		code = wd_news_post_to_board(post);
		
		if(code == 0)
			wd_news_write();
		
		if(code != 500)
			return code;
	}
	
	/* without the limit, as nobody could tell later whether something was removed */
	if(source == WD_NEWS_FILE ? !wd_news_post_to_file(string, wd_settings->newslimit)
							  : (!wd_news_add_author(string) || !wd_news_post_to_file(string, 0)))
		return 500;
	
	message = wd_message_with_number(322);
	wd_message_add_string(message, string);
	
	wd_server_lock_publishing();
	
	if(source == WD_NEWS_FILE)
		wd_publish_message(wd_public_chat, message);
	else
		wd_publish_news_message(message);
	
	wd_server_unlock_publishing();
	
	return 0;
}



/* Returns the number of an error, which is 500 if the store fails. What the user may do can have changed since the command
   was read. */
static uint32_t wd_news_post_to_board(wd_store_post_t *post) {
	wd_user_t		*user = wd_users_user_for_thread();
	uint32_t		code = 0;
	
	wd_server_lock_publishing();
	
	if(wd_user_state(user) != WD_USER_LOGGED_IN || !wd_user_account(user)->post_news) {
		code = 516;
	} else {
		post->board = wd_boards_news_board();
		
		if(wd_store_add_post(post) == WD_STORE_DONE) {
			wd_boards_publish_news_posts(wi_array_with_data(post, NULL));
			wd_news_publish_post(post);
		} else {
			code = 500;
		}
	}
	
	wd_server_unlock_publishing();
	
	return code;
}



static void wd_news_reply_result(uint32_t code) {
	if(code == 516)
		wd_reply(516, WI_STR("Permission Denied"));
	else if(code != 0)
		wd_reply(500, WI_STR("Command Failed"));
}



/* As the servers for Wired 1.1 do */
static wi_boolean_t wd_news_post_to_file(wi_string_t *string, wi_uinteger_t limit) {
	wi_string_t				*path = wd_settings->news;
	wi_mutable_array_t		*strings;
	wi_array_t				*old_strings;
	wi_uinteger_t			count;
	
	old_strings = wd_news_strings(path);
	
	if(!old_strings)
		return false;
	
	strings = wi_mutable_array();
	wi_mutable_array_add_data(strings, string);
	wi_mutable_array_add_data_from_array(strings, old_strings);
	
	count = wi_array_count(strings);
	
	if(limit > 0 && count > limit)
		wi_mutable_array_remove_data_in_range(strings, wi_make_range(limit, count - limit));
	
	return wd_storage_write_file(path, wi_array_components_joined_by_string(strings, WI_STR(WD_NEWS_SEPARATOR)), 0644);
}



/* Topics on a board stay there */
void wd_news_clear_news(void) {
	wd_news_source_t	source;
	uint32_t			code = 500;
	
	wi_lock_lock(wd_news_lock);
	
	source = wd_news_source();
	
	if(source == WD_NEWS_BOARD && wd_news_check_file())
		code = wd_news_clear_board();
	
	if(code == 0)
		wd_news_write();
	else if(code == 500 && (source == WD_NEWS_FILE ? wd_storage_write_file(wd_settings->news, WI_STR(""), 0644) : wd_news_clear_file()))
		code = 0;
	
	wi_lock_unlock(wd_news_lock);
	
	if(code == 0)
		wd_events_add(wd_events_event("news-cleared", wd_users_user_for_thread()));
	
	wd_news_reply_result(code);
}



/* While the store fails, and with a note, as there can be other posts before it works again */
static wi_boolean_t wd_news_clear_file(void) {
	wi_string_t		*path = wd_news_authors_path(), *contents = NULL;
	
	if(!wd_storage_is_missing(path)) {
		contents = wd_storage_read_file(path);
		
		if(!contents)
			return false;
	}
	
	if(!wd_storage_write_file(path, WI_STR(WD_NEWS_AUTHORS_CLEARED "\n"), 0600))
		return false;
	
	if(!wd_storage_write_file(wd_settings->news, WI_STR(""), 0644)) {
		if(!contents || !wd_storage_write_file(path, contents, 0600))
			wi_fs_delete_path(path);
		
		return false;
	}
	
	return true;
}



static uint32_t wd_news_clear_board(void) {
	wd_user_t		*user = wd_users_user_for_thread();
	uint32_t		code = 0;
	
	wd_server_lock_publishing();
	
	if(wd_user_state(user) != WD_USER_LOGGED_IN || !wd_user_account(user)->clear_news)
		code = 516;
	else if(wd_store_clear_news() == WD_STORE_DONE)
		wd_news_have_changed();
	else
		code = 500;
	
	wd_server_unlock_publishing();
	
	return code;
}



#pragma mark -

/* About a new topic on the board. Must be called with the publishing lock held. */
void wd_news_publish_post(wd_store_post_t *post) {
	wd_message_t	*message;
	
	message = wd_message_with_number(322);
	wd_message_add_string_with_paths(message, wd_news_string_with_post(post, true), wd_news_string_with_post(post, false));
	wd_publish_news_message(message);
	
	wd_news_have_changed();
}



/* The same without telling anybody, after the board was changed. wd_news_write_file() has to follow without this lock. */
void wd_news_have_changed(void) {
	wd_news_changes++;
}



void wd_news_write_file(void) {
	wi_lock_lock(wd_news_lock);
	
	if(wd_news_written_changes != wd_news_changes && wd_news_source() == WD_NEWS_BOARD)
		wd_news_write();
	
	wi_lock_unlock(wd_news_lock);
}



/* Until the end, the news stay where they are, unless a board is linked to them or no longer is */
void wd_news_begin_link(void) {
	wi_lock_lock(wd_news_lock);
}



/* Between both, before each attempt: reads what a board gets, or completes the file that is all that is left without one */
void wd_news_prepare_link(void) {
	switch(wd_news_source()) {
		case WD_NEWS_UNKNOWN:
			break;
		
		case WD_NEWS_FILE:
			wd_news_get_posts(&wd_news_link_posts, &wd_news_link_keys);
			break;
		
		case WD_NEWS_BOARD:
			wd_news_link_file_is_complete = wd_news_write();
			break;
	}
}



void wd_news_end_link(void) {
	wi_boolean_t	linked;
	
	linked = (wd_news_link_posts && wd_news_source() == WD_NEWS_BOARD);
	
	wi_release(wd_news_keys);
	
	wd_news_keys		= NULL;
	wd_news_link_posts	= NULL;
	wd_news_link_keys	= NULL;
	
	/* the board has them now */
	if(linked)
		wi_fs_delete_path(wd_news_authors_path());
	
	wd_news_have_changed();
	
	if(wd_news_source() == WD_NEWS_BOARD)
		wd_news_write();
	
	wi_lock_unlock(wd_news_lock);
}



/* Between wd_news_begin_link() and wd_news_end_link(). Returns false if the file can't be read. */
wi_boolean_t wd_news_get_posts_for_link(wi_array_t **posts, wi_array_t **keys) {
	if(!wd_news_link_posts)
		return false;
	
	*posts	= wd_news_link_posts;
	*keys	= wd_news_link_keys;
	
	return true;
}



/* The same: whether the news can go on with the file alone */
wi_boolean_t wd_news_file_is_complete(void) {
	return (wd_news_link_file_is_complete && wd_news_written_changes == wd_news_changes);
}



#pragma mark -

/* Takes over what somebody else has changed in the file, if there is something. Returns false if the store fails. A file that
   is missing or can't be read is no change: nobody clears the news in this way. */
static wi_boolean_t wd_news_check_file(void) {
	wd_news_signature_t		signature;
	wi_string_t				*path = wd_settings->news;
	wi_array_t				*strings;
	
	if(!wd_news_get_signature(path, &signature)) {
		wd_news_file_is_unreadable = false;
		
		/* they were cleared before it was gone */
		if(wd_news_are_cleared() && (!wd_news_load_keys() || !wd_news_take_over(wi_array())))
			return false;
		
		/* what they have written is gone with it */
		wi_fs_delete_path(wd_news_authors_path());
		
		if(wd_news_signature.known) {
			wd_news_signature.known = false;
			wd_news_have_changed();
		}
		
		return true;
	}
	
	if(wd_news_signature_is_equal(&signature, &wd_news_signature)) {
		wd_news_file_is_unreadable = false;
		
		return true;
	}
	
	strings = wd_news_strings(path);
	
	/* nobody knows what would be lost if it was written again */
	wd_news_file_is_unreadable = (strings == NULL);
	
	if(!strings)
		return true;
	
	if(!wd_news_load_keys() || !wd_news_take_over(strings))
		return false;
	
	wd_news_signature = signature;
	
	return true;
}



/* A post that is new becomes a topic, and one that is missing is no longer listed. The latest ones come first. */
static wi_boolean_t wd_news_take_over(wi_array_t *strings) {
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*posts, *post_strings, *changed_keys, *missing;
	wi_mutable_set_t		*present_keys, *present, *written, *noted;
	wi_array_t				*keys;
	wi_dictionary_t			*authors;
	wi_string_t				*string;
	wd_store_news_key_t		*key, *changed_key;
	wd_store_post_t			*post;
	wi_number_t				*number;
	wi_uinteger_t			i;
	wi_boolean_t			cleared;
	int64_t					now = time(NULL);
	
	keys			= wd_news_keys_for_strings(strings);
	authors			= wd_news_authors();
	cleared			= (wi_array_count(strings) == 0 || (authors && wi_dictionary_contains_key(authors, WI_STR(WD_NEWS_AUTHORS_CLEARED))));
	posts			= wi_mutable_array();
	post_strings	= wi_mutable_array();
	changed_keys	= wi_mutable_array();
	missing			= wi_mutable_array();
	present_keys	= wi_mutable_set();
	present			= wi_mutable_set();
	written			= wi_mutable_set();
	noted			= wi_mutable_set();
	
	/* the oldest one gets the lowest number */
	for(i = wi_array_count(strings); i > 0; i--) {
		string	= WI_ARRAY(keys, i - 1);
		key		= wi_dictionary_data_for_key(wd_news_keys, string);
		
		wi_mutable_set_add_data(present_keys, string);
		
		if(key) {
			wi_mutable_set_add_data(present, wi_number_with_int64(key->written));
			wi_mutable_set_add_data(present, wi_number_with_int64(key->noted));
		} else {
			post			= wd_news_post_with_string(WI_ARRAY(strings, i - 1), now);
			key				= wd_store_news_key(string);
			key->post		= wi_retain(post);
			
			wi_mutable_array_add_data(posts, post);
			wi_mutable_array_add_data(post_strings, WI_ARRAY(strings, i - 1));
			wi_mutable_array_add_data(changed_keys, key);
		}
	}
	
	wd_news_set_authors(posts, post_strings, authors);
	
	enumerator = wi_dictionary_data_enumerator(wd_news_keys);
	
	while((key = wi_enumerator_next_data(enumerator))) {
		wi_mutable_set_add_data(written, wi_number_with_int64(key->written));
		wi_mutable_set_add_data(noted, wi_number_with_int64(key->noted));
		
		changed_key = wd_store_news_key(key->key);
		
		if(wi_set_contains_data(present_keys, key->key))
			changed_key->written = changed_key->noted = key->noted ? key->noted : key->written;
		
		if(changed_key->written != key->written || changed_key->noted != key->noted)
			wi_mutable_array_add_data(changed_keys, changed_key);
	}
	
	enumerator = wi_set_data_enumerator(written);
	
	/* what was in one of both files only may never have been in this one */
	while((number = wi_enumerator_next_data(enumerator))) {
		if(wi_number_int64(number) > 0 && wi_set_contains_data(noted, number) && !wi_set_contains_data(present, number))
			wi_mutable_array_add_data(missing, number);
	}
	
	/* also those that the file did not have because of the limit */
	if(cleared && wi_array_count(missing) > 0 && !wd_news_add_older_numbers(missing))
		return false;
	
	/* somebody has posted into a new file */
	if(!cleared && authors && wi_dictionary_contains_key(authors, WI_STR(WD_NEWS_AUTHORS_MISSING)))
		wi_mutable_array_remove_all_data(missing);
	
	if(!wd_news_save_keys(posts, changed_keys, missing))
		return false;
	
	if(wi_array_count(posts) > 0 || wi_array_count(missing) > 0) {
		wi_log_info(WI_STR("The news were changed by another program: %u new, %u removed"), wi_array_count(posts), wi_array_count(missing));
		
		wd_news_have_changed();
	}
	
	if(authors)
		wi_fs_delete_path(wd_news_authors_path());
	
	return true;
}



/* Adds those of all topics that are listed after the ones with these numbers */
static wi_boolean_t wd_news_add_older_numbers(wi_mutable_array_t *numbers) {
	wi_enumerator_t		*enumerator;
	wi_array_t			*posts;
	wi_number_t			*number;
	wd_store_post_t		*post;
	uint64_t			before = 0;
	wi_boolean_t		more = true;
	
	enumerator = wi_array_data_enumerator(numbers);
	
	while((number = wi_enumerator_next_data(enumerator)))
		before = WI_MAX(before, (uint64_t) wi_number_int64(number));
	
	while(more) {
		posts = wd_store_news(before, INT32_MAX, &more);
		
		if(!posts)
			return false;
		
		enumerator = wi_array_data_enumerator(posts);
		
		while((post = wi_enumerator_next_data(enumerator))) {
			before = post->number;
			wi_mutable_array_add_data(numbers, wi_number_with_int64(before));
		}
	}
	
	return true;
}



/* Writes the news of the board to the file, unless it has them already. If this fails, it is tried again later. */
static wi_boolean_t wd_news_write(void) {
	wi_mutable_dictionary_t		*numbers;
	wi_string_t					*contents;
	uint64_t					changes;
	wi_uinteger_t				i;
	wi_boolean_t				outdated;
	
	for(i = 0; i < WD_NEWS_MAX_ATTEMPTS; i++) {
		if(!wd_news_check_file() || wd_news_file_is_unreadable)
			return false;
		
		changes = wd_news_changes;
		
		if(changes == wd_news_written_changes)
			return true;
		
		if(!wd_news_load_keys() || !wd_news_strings_on_board(&contents, &numbers))
			return false;
		
		if(wd_news_write_strings(contents, numbers, &outdated))
			wd_news_written_changes = changes;
		else if(!outdated)
			return false;
	}
	
	return true;
}



/* The store knows what is going to be written before it is. So after a crash, neither the old nor the new file is taken for one
   that somebody else has changed. If somebody just does so, they are outdated. */
static wi_boolean_t wd_news_write_strings(wi_string_t *contents, wi_mutable_dictionary_t *numbers, wi_boolean_t *outdated) {
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*keys;
	wi_string_t				*string, *temporary, *path = wd_settings->news;
	wd_store_news_key_t		*key, *noted_key;
	wd_news_signature_t		signature, present_signature;
	wi_number_t				*number;
	wi_boolean_t			same = true;
	
	*outdated	= false;
	keys		= wi_mutable_array();
	enumerator	= wi_dictionary_data_enumerator(wd_news_keys);
	
	while((key = wi_enumerator_next_data(enumerator))) {
		number				= wi_dictionary_data_for_key(numbers, key->key);
		noted_key			= wd_store_news_key(key->key);
		noted_key->written	= key->written;
		noted_key->noted	= number ? wi_number_int64(number) : 0;
		
		if(noted_key->noted != key->noted)
			wi_mutable_array_add_data(keys, noted_key);
		
		if(noted_key->noted != key->written)
			same = false;
	}
	
	enumerator = wi_dictionary_key_enumerator(numbers);
	
	while((string = wi_enumerator_next_data(enumerator))) {
		if(!wi_dictionary_contains_key(wd_news_keys, string)) {
			noted_key			= wd_store_news_key(string);
			noted_key->noted	= wi_number_int64(wi_dictionary_data_for_key(numbers, string));
			same				= false;
			wi_mutable_array_add_data(keys, noted_key);
		}
	}
	
	if(!wd_news_save_keys(wi_array(), keys, wi_array()))
		return false;
	
	if(same && wd_news_signature.known)
		return true;
	
	temporary = wd_storage_prepare_file(path, wi_string_cstring(contents), wi_string_length(contents), 0644);
	
	if(!temporary)
		return false;
	
	wd_news_get_signature(path, &present_signature);
	
	if(present_signature.known != wd_news_signature.known ||
	   (present_signature.known && !wd_news_signature_is_equal(&present_signature, &wd_news_signature))) {
		wd_storage_discard_file(temporary);
		*outdated = true;
		
		return false;
	}
	
	if(!wd_news_get_signature(temporary, &signature) || !wd_storage_commit_file(path, temporary))
		return false;
	
	wd_news_signature	= signature;
	keys				= wi_mutable_array();
	enumerator			= wi_dictionary_data_enumerator(wd_news_keys);
	
	while((key = wi_enumerator_next_data(enumerator))) {
		if(key->written != key->noted) {
			noted_key			= wd_store_news_key(key->key);
			noted_key->written	= key->noted;
			noted_key->noted	= key->noted;
			wi_mutable_array_add_data(keys, noted_key);
		}
	}
	
	return wd_news_save_keys(wi_array(), keys, wi_array());
}



/* The contents of the file as it should be, and the numbers of the topics by key */
static wi_boolean_t wd_news_strings_on_board(wi_string_t **contents, wi_mutable_dictionary_t **numbers) {
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*strings, *posts_numbers;
	wi_array_t				*posts, *keys;
	wd_store_post_t			*post;
	wi_uinteger_t			i, limit = wd_settings->newslimit;
	uint64_t				before = INT64_MAX;
	wi_boolean_t			more = true;
	
	strings			= wi_mutable_array();
	posts_numbers	= wi_mutable_array();
	
	while(more && (limit == 0 || wi_array_count(strings) < limit)) {
		posts = wd_store_news(before, (limit > 0) ? limit - wi_array_count(strings) : INT32_MAX, &more);
		
		if(!posts)
			return false;
		
		enumerator = wi_array_data_enumerator(posts);
		
		while((post = wi_enumerator_next_data(enumerator))) {
			before = post->number;
			wi_mutable_array_add_data(strings, wd_news_string_with_post(post, true));
			wi_mutable_array_add_data(posts_numbers, wi_number_with_int64(post->number));
		}
	}
	
	keys		= wd_news_keys_for_strings(strings);
	*contents	= wi_array_components_joined_by_string(strings, WI_STR(WD_NEWS_SEPARATOR));
	*numbers	= wi_mutable_dictionary();
	
	for(i = 0; i < wi_array_count(keys); i++)
		wi_mutable_dictionary_set_data_for_key(*numbers, WI_ARRAY(posts_numbers, i), WI_ARRAY(keys, i));
	
	return true;
}



static wi_boolean_t wd_news_load_keys(void) {
	wi_enumerator_t			*enumerator;
	wi_array_t				*keys;
	wd_store_news_key_t		*key;
	
	if(wd_news_keys)
		return true;
	
	keys = wd_store_news_keys();
	
	if(!keys)
		return false;
	
	wd_news_keys	= wi_dictionary_init(wi_mutable_dictionary_alloc());
	enumerator		= wi_array_data_enumerator(keys);
	
	while((key = wi_enumerator_next_data(enumerator)))
		wi_mutable_dictionary_set_data_for_key(wd_news_keys, key, key->key);
	
	return true;
}



/* Adds the posts to the board, which everybody gets to know, and takes those with the numbers out of the news */
static wi_boolean_t wd_news_save_keys(wi_array_t *posts, wi_array_t *keys, wi_array_t *numbers) {
	wi_enumerator_t			*enumerator;
	wd_store_post_t			*post;
	wd_store_news_key_t		*key;
	wd_store_result_t		result;
	
	if(wi_array_count(keys) == 0)
		return true;
	
	wd_server_lock_publishing();
	
	enumerator = wi_array_data_enumerator(posts);
	
	while((post = wi_enumerator_next_data(enumerator)))
		post->board = wd_boards_news_board();
	
	result = wd_store_change_news(posts, keys, numbers);
	
	if(result == WD_STORE_DONE)
		wd_boards_publish_news_posts(posts);
	
	wd_server_unlock_publishing();
	
	if(result != WD_STORE_DONE)
		return false;
	
	enumerator = wi_array_data_enumerator(keys);
	
	while((key = wi_enumerator_next_data(enumerator))) {
		if(key->written == 0 && key->noted == 0)
			wi_mutable_dictionary_remove_data_for_key(wd_news_keys, key->key);
		else
			wi_mutable_dictionary_set_data_for_key(wd_news_keys, key, key->key);
	}
	
	return true;
}



static wi_boolean_t wd_news_get_signature(wi_string_t *path, wd_news_signature_t *signature) {
	struct stat		sb;
	
	memset(signature, 0, sizeof(*signature));
	
	if(stat(wi_string_cstring(path), &sb) != 0)
		return false;
	
	signature->known		= true;
	signature->device		= sb.st_dev;
	signature->inode		= sb.st_ino;
	signature->size			= sb.st_size;
	signature->seconds		= sb.st_mtime;
#ifdef __APPLE__
	signature->nanoseconds	= sb.st_mtimespec.tv_nsec;
#else
	signature->nanoseconds	= sb.st_mtim.tv_nsec;
#endif
	
	return true;
}



static wi_boolean_t wd_news_signature_is_equal(const wd_news_signature_t *signature1, const wd_news_signature_t *signature2) {
	return (signature1->known == signature2->known && signature1->device == signature2->device && signature1->inode == signature2->inode &&
			signature1->size == signature2->size && signature1->seconds == signature2->seconds &&
			signature1->nanoseconds == signature2->nanoseconds);
}



#pragma mark -

/* One for each post, which tells equal ones apart. The latest ones come first, so an old one keeps its key. */
static wi_array_t * wd_news_keys_for_strings(wi_array_t *strings) {
	wi_mutable_array_t			*keys;
	wi_mutable_dictionary_t		*counts;
	wi_string_t					*key;
	wi_uinteger_t				i;
	int32_t						count;
	
	keys	= wi_mutable_array();
	counts	= wi_mutable_dictionary();
	
	for(i = wi_array_count(strings); i > 0; i--) {
		key		= wi_string_sha1(WI_ARRAY(strings, i - 1));
		count	= wi_dictionary_contains_key(counts, key) ? wi_number_int32(wi_dictionary_data_for_key(counts, key)) + 1 : 1;
		
		wi_mutable_dictionary_set_data_for_key(counts, wi_number_with_int32(count), key);
		wi_mutable_array_add_data(keys, (count > 1) ? wi_string_with_format(WI_STR("%@ %d"), key, count) : key);
	}
	
	wi_mutable_array_reverse(keys);
	
	return keys;
}



/* In the form of Wired 1.1, with everything that boards have in addition as text */
/* Everybody gets the pictures as lines here, with paths only if the reader can reach the files */
static wi_string_t * wd_news_string_with_post(wd_store_post_t *post, wi_boolean_t paths) {
	wi_string_t		*text;
	
	if(post->news)
		return post->news;
	
	text = post->style ? wd_style_fallback_text(post->style, post->text) : post->text;
	text = wd_pictures_fallback_text(text, post->pictures, paths);
	
	return wi_string_with_format(WI_STR("%#@%c%@%c%#@%s%#@"),
		post->nick,										WD_FIELD_SEPARATOR,
		wi_time_interval_rfc3339_string(post->time),	WD_FIELD_SEPARATOR,
		post->title,
		post->title ? "\n" : "",
		text);
}



/* The other way, for a post that nobody has written on a board. Whatever it looks like, it stays as it is in the news. The time
   is for one that has none. */
static wd_store_post_t * wd_news_post_with_string(wi_string_t *string, int64_t time) {
	wi_array_t			*fields;
	wi_string_t			*nick, *text;
	wi_date_t			*date;
	wd_store_post_t		*post;
	wi_uinteger_t		count;
	
	fields	= wi_string_components_separated_by_string(string, WI_STR(WD_FIELD_SEPARATOR_STR));
	count	= wi_array_count(fields);
	date	= (count > 1) ? wi_date_with_rfc3339_string(WI_ARRAY(fields, 1)) : NULL;
	nick	= (count > 1) ? WI_ARRAY(fields, 0) : WI_STR("");
	
	if(count > 2)
		text = wi_array_components_joined_by_string(wi_array_subarray_with_range(fields, wi_make_range(2, count - 2)), WI_STR(" "));
	else
		text = date ? WI_STR("") : wi_array_last_data(fields);
	
	post		= wd_store_new_post(0);
	post->time	= date ? (int64_t) wi_date_time_interval(date) : time;
	post->nick	= wi_retain(wd_text_line(wd_news_utf8_string(nick), WD_TEXT_NAME_LIMIT));
	post->login	= wi_retain(WI_STR(""));
	post->text	= wi_retain(wd_text_by_cutting(wd_text_lines(wd_news_utf8_string(text)), WD_TEXT_LIMIT));
	
	if(!wi_is_equal(string, wd_news_string_with_post(post, true)))
		post->news = wi_retain(string);
	
	return post;
}



/* The oldest programs did not write UTF-8, but in the encoding of the classic Mac OS */
static wi_string_t * wd_news_utf8_string(wi_string_t *string) {
	wi_string_encoding_t	*mac, *utf8;
	wi_string_t				*converted = NULL;
	
	if(strlen(wi_string_cstring(string)) < wi_string_length(string))
		string = wi_array_components_joined_by_string(wi_string_components_separated_by_string(string, wi_string_with_bytes("\0", 1)), WI_STR(" "));
	
	if(wi_string_is_utf8(string))
		return string;
	
	mac		= wi_autorelease(wi_string_encoding_init_with_charset(wi_string_encoding_alloc(), WI_STR("MACINTOSH"), 0));
	utf8	= wi_autorelease(wi_string_encoding_init_with_charset(wi_string_encoding_alloc(), WI_STR("UTF-8"), 0));
	
	if(mac && utf8)
		converted = wi_string_by_converting_encoding(string, mac, utf8);
	
	return (converted && wi_string_length(converted) > 0) ? converted : wi_string_by_replacing_invalid_utf8(string);
}



/* All in the file, with the oldest first. They count as read, as they were there before. */
static wi_boolean_t wd_news_get_posts(wi_mutable_array_t **posts, wi_mutable_array_t **news_keys) {
	wi_array_t				*strings, *keys;
	wi_mutable_array_t		*post_strings = wi_mutable_array();
	wd_store_post_t			*post;
	wd_store_news_key_t		*key;
	wd_news_signature_t		signature;
	wi_uinteger_t			i;
	int64_t					time;
	
	*posts		= wi_mutable_array();
	*news_keys	= wi_mutable_array();
	
	/* the best guess for those without a time is that of the one before */
	time	= wd_news_get_signature(wd_settings->news, &signature) ? signature.seconds : 0;
	strings	= wd_news_strings(wd_settings->news);
	
	if(!strings) {
		*posts = *news_keys = NULL;
		
		return false;
	}
	
	keys = wd_news_keys_for_strings(strings);
	
	for(i = wi_array_count(strings); i > 0; i--) {
		post		= wd_news_post_with_string(WI_ARRAY(strings, i - 1), time);
		post->old	= true;
		time		= post->time;
		key			= wd_store_news_key(WI_ARRAY(keys, i - 1));
		key->post	= wi_retain(post);
		
		wi_mutable_array_add_data(*posts, post);
		wi_mutable_array_add_data(post_strings, WI_ARRAY(strings, i - 1));
		wi_mutable_array_add_data(*news_keys, key);
	}
	
	wd_news_set_authors(*posts, post_strings, wd_news_authors());
	
	return true;
}



#pragma mark -

static wi_string_t * wd_news_authors_path(void) {
	return wi_string_by_appending_string(wd_settings->news, WI_STR(WD_NEWS_AUTHORS_SUFFIX));
}



/* Of the post that the user of this thread is writing into the file. Each line belongs to one post. */
static wi_boolean_t wd_news_add_author(wi_string_t *string) {
	wd_user_t			*user = wd_users_user_for_thread();
	wi_string_t			*path = wd_news_authors_path(), *contents = WI_STR("");
	
	if(wd_storage_is_missing(wd_settings->news))
		contents = wd_news_are_cleared() ? WI_STR(WD_NEWS_AUTHORS_CLEARED "\n") : WI_STR(WD_NEWS_AUTHORS_MISSING "\n");
	else if(!wd_storage_is_missing(path))
		contents = wd_storage_read_file(path);
	
	return (contents && wd_storage_write_file(path, wi_string_with_format(WI_STR("%@%@%c%u%c%#@%c%#@\n"),
		contents,
		wi_string_sha1(string),		WD_FIELD_SEPARATOR,
		wd_user_is_member(user),	WD_FIELD_SEPARATOR,
		wd_user_is_member(user) ? wd_user_identity(user) : NULL,
									WD_FIELD_SEPARATOR,
		wd_text_line(wd_user_login(user), WD_TEXT_NAME_LIMIT)), 0600));
}



/* For each post an array with the fields of its lines, the first one first, as several posts can be the same. Returns NULL if
   there are none. */
static wi_dictionary_t * wd_news_authors(void) {
	wi_enumerator_t				*enumerator;
	wi_mutable_dictionary_t		*authors;
	wi_string_t					*path = wd_news_authors_path(), *contents, *line;
	wi_array_t					*fields;
	wi_mutable_array_t			*lines;
	
	if(wd_storage_is_missing(path))
		return NULL;
	
	contents = wd_storage_read_file(path);
	
	if(!contents)
		return NULL;
	
	authors		= wi_mutable_dictionary();
	enumerator	= wi_array_data_enumerator(wi_string_components_separated_by_string(contents, WI_STR("\n")));
	
	while((line = wi_enumerator_next_data(enumerator))) {
		fields = wi_string_components_separated_by_string(line, WI_STR(WD_FIELD_SEPARATOR_STR));
		
		if(wi_array_count(fields) != 4 && !wi_is_equal(line, WI_STR(WD_NEWS_AUTHORS_CLEARED)) && !wi_is_equal(line, WI_STR(WD_NEWS_AUTHORS_MISSING)))
			continue;
		
		lines = wi_dictionary_data_for_key(authors, WI_ARRAY(fields, 0));
		
		if(!lines) {
			lines = wi_mutable_array();
			wi_mutable_dictionary_set_data_for_key(authors, lines, WI_ARRAY(fields, 0));
		}
		
		wi_mutable_array_add_data(lines, fields);
	}
	
	return authors;
}



/* While the store failed */
static wi_boolean_t wd_news_are_cleared(void) {
	wi_dictionary_t		*authors = wd_news_authors();
	
	return (authors && wi_dictionary_contains_key(authors, WI_STR(WD_NEWS_AUTHORS_CLEARED)));
}



/* Both arrays have the oldest one first. If there are not as many of the same posts as lines for them, nobody knows which one
   is whose. */
static void wd_news_set_authors(wi_array_t *posts, wi_array_t *strings, wi_dictionary_t *authors) {
	wi_enumerator_t				*enumerator;
	wi_mutable_dictionary_t		*same_posts;
	wi_mutable_array_t			*same;
	wi_array_t					*lines;
	wi_string_t					*key;
	wi_uinteger_t				i;
	
	if(!authors)
		return;
	
	same_posts = wi_mutable_dictionary();
	
	for(i = 0; i < wi_array_count(posts); i++) {
		key		= wi_string_sha1(WI_ARRAY(strings, i));
		same	= wi_dictionary_data_for_key(same_posts, key);
		
		if(!same) {
			same = wi_mutable_array();
			wi_mutable_dictionary_set_data_for_key(same_posts, same, key);
		}
		
		wi_mutable_array_add_data(same, WI_ARRAY(posts, i));
	}
	
	enumerator = wi_dictionary_key_enumerator(same_posts);
	
	while((key = wi_enumerator_next_data(enumerator))) {
		same	= wi_dictionary_data_for_key(same_posts, key);
		lines	= wi_dictionary_data_for_key(authors, key);
		
		if(!lines || wi_array_count(lines) != wi_array_count(same))
			continue;
		
		for(i = 0; i < wi_array_count(same); i++)
			wd_news_set_author(WI_ARRAY(same, i), WI_ARRAY(lines, i));
	}
}



/* The connection is gone, or can't be found any more, so what a guest has written is nobody's */
static void wd_news_set_author(wd_store_post_t *post, wi_array_t *fields) {
	wi_release(post->login);
	post->login		= wi_retain(WI_ARRAY(fields, 3));
	post->member	= wi_string_bool(WI_ARRAY(fields, 1));
	
	if(wi_string_length(WI_ARRAY(fields, 2)) > 0)
		post->identity = wi_retain(WI_ARRAY(fields, 2));
	else
		post->session = wi_retain(WI_STR("-"));
}
