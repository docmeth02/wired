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

#include <wired/wired.h>

#include "commands.h"
#include "news.h"
#include "server.h"
#include "settings.h"
#include "storage.h"

#define WD_NEWS_SEPARATOR		"\35"


static wi_array_t *				wd_news_posts(wi_string_t *);


static wi_rwlock_t				*wd_news_lock;


void wd_news_init(void) {
	wd_news_lock = wi_rwlock_init(wi_rwlock_alloc());
}



#pragma mark -

void wd_news_reply_news(void) {
	wi_enumerator_t		*enumerator;
	wi_array_t			*posts;
	wi_string_t			*string;
	
	wi_rwlock_rdlock(wd_news_lock);
	posts = wd_news_posts(wd_settings->news);
	wi_rwlock_unlock(wd_news_lock);
	
	if(posts) {
		enumerator = wi_array_data_enumerator(posts);
		
		while((string = wi_enumerator_next_data(enumerator)))
			wd_reply(320, WI_STR("%@"), string);
	} else {
		wd_command_fail(500);
	}

	wd_reply(321, WI_STR("Done"));
}



/* Returns NULL if there is a file but it can't be read. Must be called with the lock held. */
static wi_array_t * wd_news_posts(wi_string_t *path) {
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*posts;
	wi_string_t				*contents, *post;
	
	posts = wi_mutable_array();
	
	if(!wi_fs_path_exists(path, NULL))
		return posts;
	
	contents = wd_storage_read_file(path);
	
	if(!contents)
		return NULL;
	
	enumerator = wi_array_data_enumerator(wi_string_components_separated_by_string(contents, WI_STR(WD_NEWS_SEPARATOR)));
	
	while((post = wi_enumerator_next_data(enumerator))) {
		if(wi_string_length(post) > 0)
			wi_mutable_array_add_data(posts, post);
	}
	
	return posts;
}



void wd_news_post_news(wi_string_t *news) {
	wd_user_t				*user = wd_users_user_for_thread();
	wd_settings_t			*settings = wd_settings;
	wi_string_t				*post;
	wi_mutable_array_t		*posts;
	wi_array_t				*old_posts;
	wi_uinteger_t			count;
	wi_boolean_t			result = false;
	
	post = wi_string_with_format(WI_STR("%#@%c%#@%c%#@"),
								 wd_user_nick(user),					WD_FIELD_SEPARATOR,
								 wi_date_rfc3339_string(wi_date()),		WD_FIELD_SEPARATOR,
								 news);
	
	/* a separator would begin another post */
	post = wd_storage_replace_separator(post, WI_STR(WD_NEWS_SEPARATOR));
	
	wi_rwlock_wrlock(wd_news_lock);
	
	old_posts = wd_news_posts(settings->news);
	
	if(old_posts) {
		posts = wi_mutable_array();
		wi_mutable_array_add_data(posts, post);
		wi_mutable_array_add_data_from_array(posts, old_posts);
		
		count = wi_array_count(posts);
		
		if(settings->newslimit > 0 && count > settings->newslimit)
			wi_mutable_array_remove_data_in_range(posts, wi_make_range(settings->newslimit, count - settings->newslimit));
		
		result = wd_storage_write_file(settings->news, wi_array_components_joined_by_string(posts, WI_STR(WD_NEWS_SEPARATOR)), 0644);
	}
	
	wi_rwlock_unlock(wd_news_lock);
	
	if(result)
		wd_broadcast(wd_public_chat, 322, WI_STR("%#@"), post);
	else
		wd_reply(500, WI_STR("Command Failed"));
}



void wd_news_clear_news(void) {
	wi_boolean_t	result;
	
	wi_rwlock_wrlock(wd_news_lock);
	result = wd_storage_write_file(wd_settings->news, WI_STR(""), 0644);
	wi_rwlock_unlock(wd_news_lock);
	
	if(!result)
		wd_reply(500, WI_STR("Command Failed"));
}
