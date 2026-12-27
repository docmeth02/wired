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

#include "messages.h"
#include "pages.h"
#include "ratelimits.h"
#include "rights.h"
#include "server.h"
#include "store.h"
#include "text.h"

#define WD_PAGES_LENGTH					1000

/* that are stored at the same time */
#define WD_PAGES_MAX_PAGES_OF_SENDER	2
#define WD_PAGES_MAX_PAGES				50


/* To all who answer pages. If nobody is there to read it, it is stored as well. Returns 0 or the number of the error, with
   the seconds until the next attempt if they are known. */
uint32_t wd_pages_send(wd_user_t *user, wi_string_t *text, wi_boolean_t *stored, wi_uinteger_t *retry) {
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*receivers;
	wd_user_t				*receiver;
	wd_store_page_t			*page;
	wd_store_result_t		result = WD_STORE_FAILED;
	wd_message_t			*message;
	wi_boolean_t			active = false;
	
	*stored = false;
	
	if(!(wd_user_rights(user) & WD_RIGHT_PAGE_SYSOP))
		return 516;
	
	if(wi_string_length(text) > WD_PAGES_LENGTH)
		return 542;
	
	if(!wd_ratelimits_count(WD_RATELIMIT_PAGES, user, retry))
		return 541;
	
	page			= wd_store_page();
	page->time		= time(NULL);
	page->sender	= wi_retain(wd_user_sender(user));
	page->nick		= wi_retain(wd_text_line(wd_user_nick(user), WD_TEXT_NAME_LIMIT));
	page->login		= wi_retain(wd_text_line(wd_user_login(user), WD_TEXT_NAME_LIMIT));
	page->text		= wi_retain(text);
	page->member	= wd_user_is_member(user);
	
	message = wd_message_with_number(305);
	wd_message_add_field(message, WI_STR("%u"), wd_user_uid(user));
	wd_message_add_text(message, text);
	wd_message_add_attribute(message, WD_FEATURE_ENTRIES, WI_STR("time=%@"), wi_time_interval_rfc3339_string(page->time));
	wd_message_add_attribute(message, WD_FEATURE_PAGE, WI_STR("page=1"));
	
	receivers = wi_mutable_array();
	
	wd_server_lock_publishing();
	
	enumerator = wi_array_data_enumerator(wd_users_all_users());
	
	while((receiver = wi_enumerator_next_data(enumerator))) {
		if(receiver != user && wd_user_state(receiver) == WD_USER_LOGGED_IN && (wd_user_rights(receiver) & WD_RIGHT_ANSWER_PAGES)) {
			wi_mutable_array_add_data(receivers, receiver);
			
			if(!wd_user_is_idle(receiver))
				active = true;
		}
	}
	
	if(!active) {
		result	= wd_store_add_page(page, WD_PAGES_MAX_PAGES_OF_SENDER, WD_PAGES_MAX_PAGES);
		*stored	= (result == WD_STORE_DONE);
	}
	
	enumerator = wi_array_data_enumerator(receivers);
	
	while((receiver = wi_enumerator_next_data(enumerator)))
		wd_sreply_message(receiver, message);
	
	wd_server_unlock_publishing();
	
	if(*stored || wi_array_count(receivers) > 0)
		return 0;
	
	if(result != WD_STORE_NO_ROOM)
		return 500;
	
	wi_log_warn(WI_STR("Could not store a page from %@: Too many are waiting for an answer"), wd_user_identifier(user));
	
	return 541;
}



uint32_t wd_pages_reply_pages(wd_user_t *user) {
	wi_enumerator_t		*enumerator;
	wi_array_t			*pages;
	wd_store_page_t		*page;
	wd_message_t		*message;
	
	if(!(wd_user_rights(user) & WD_RIGHT_ANSWER_PAGES))
		return 516;
	
	pages = wd_store_pages();
	
	if(!pages)
		return 500;
	
	enumerator = wi_array_data_enumerator(pages);
	
	while((page = wi_enumerator_next_data(enumerator))) {
		message = wd_message_with_number(380);
		wd_message_add_field(message, WI_STR("%llu"), page->number);
		wd_message_add_field(message, WI_STR("%@"), wi_time_interval_rfc3339_string(page->time));
		wd_message_add_line(message, page->nick, WD_TEXT_NAME_LIMIT);
		wd_message_add_line(message, page->login, WD_TEXT_NAME_LIMIT);
		wd_message_add_text(message, page->text);
		wd_message_add_attribute(message, WD_FEATURE_PAGE, WI_STR("member=%u"), page->member);
		
		wd_reply_message(message);
	}
	
	return 0;
}



uint32_t wd_pages_delete_page(wd_user_t *user, uint64_t number) {
	if(!(wd_user_rights(user) & WD_RIGHT_ANSWER_PAGES))
		return 516;
	
	switch(wd_store_delete_page(number)) {
		case WD_STORE_DONE:			return 0;
		case WD_STORE_NOT_FOUND:	return 540;
		default:					return 500;
	}
}
