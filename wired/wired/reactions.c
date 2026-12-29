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

#include "boards.h"
#include "emojis.h"
#include "history.h"
#include "reactions.h"
#include "rights.h"
#include "server.h"
#include "store.h"
#include "text.h"
#include "users.h"

static uint32_t							wd_reactions_find_entry(uint64_t, uint64_t *);
static wd_message_t *					wd_reactions_message(wd_store_reaction_t *, wi_boolean_t);


/* Adds or removes the emoji for the user of this thread */
uint32_t wd_reactions_change(uint64_t number, wi_string_t *emoji, wi_boolean_t add) {
	wd_user_t				*user = wd_users_user_for_thread();
	wd_store_reaction_t		*reaction;
	wd_message_t			*message;
	uint64_t				board;
	uint32_t				code;
	
	/* one that was allowed once can still be taken back */
	if(add && !wd_emojis_is_emoji(emoji))
		return 542;
	
	wd_server_lock_publishing();
	
	if(!wd_user_is_member(user) || !(wd_user_rights(user) & WD_RIGHT_REACT))
		code = 516;
	else
		code = wd_reactions_find_entry(number, &board);
	
	if(code == 0 && !wd_user_identity(user))
		code = 500;
	
	if(code == 0) {
		reaction			= wd_store_reaction();
		reaction->entry		= number;
		reaction->emoji		= wi_retain(emoji);
		reaction->identity	= wi_retain(wd_user_identity(user));
		reaction->nick		= wi_retain(wd_text_line(wd_user_nick(user), WD_TEXT_NAME_LIMIT));
		reaction->login		= wi_retain(wd_text_line(wd_user_login(user), WD_TEXT_NAME_LIMIT));
		
		switch(wd_store_change_reaction(reaction, add, WD_REACTIONS_LIMIT, WD_REACTIONS_ACCOUNT_LIMIT)) {
			case WD_STORE_DONE:
				message = wd_reactions_message(reaction, add);
				
				if(board > 0)
					wd_boards_publish_entry_message(board, message, WD_FEATURE_REPLIES);
				else
					wd_publish_entry_message(message, WD_FEATURE_REPLIES, number);
				break;
			
			/* it is like that already */
			case WD_STORE_NOT_FOUND:
				break;
			
			case WD_STORE_NO_ROOM:
				code = 542;
				break;
			
			case WD_STORE_FAILED:
				code = 500;
				break;
		}
	}
	
	wd_server_unlock_publishing();
	
	return code;
}



/* Everybody who has reacted to the entry. No change can come in between. */
uint32_t wd_reactions_reply(uint64_t number) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_array_t		*reactions;
	wi_uinteger_t	i;
	uint64_t		board;
	uint32_t		code;
	
	wd_user_wait_for_output(user);
	wd_server_lock_publishing();
	
	code = wd_reactions_find_entry(number, &board);
	
	if(code == 0) {
		reactions = wd_store_reactions(number);
		
		if(!reactions)
			code = 500;
		
		for(i = 0; code == 0 && i < wi_array_count(reactions); i++)
			wd_sreply_message(user, wd_reactions_message(WI_ARRAY(reactions, i), true));
	}
	
	wd_server_unlock_publishing();
	
	return code;
}



/* Finds one that exists for the user of this thread and is no placeholder. The board is 0 for the public chat. Must be called
   with the publishing lock held. */
static uint32_t wd_reactions_find_entry(uint64_t number, uint64_t *board) {
	uint32_t		code = 540;
	
	*board = 0;
	
	if(wd_user_features(wd_users_user_for_thread()) & WD_FEATURE_BOARDS)
		code = wd_boards_check_entry(number, board);
	
	return (code == 540) ? wd_history_check_entry(number) : code;
}



static wd_message_t * wd_reactions_message(wd_store_reaction_t *reaction, wi_boolean_t add) {
	wd_message_t	*message;
	
	message = wd_message_with_number(355);
	wd_message_add_field(message, WI_STR("%llu"), reaction->entry);
	wd_message_add_string(message, reaction->emoji);
	wd_message_add_field(message, WI_STR("%u"), add);
	wd_message_add_string(message, reaction->nick);
	wd_message_add_string(message, reaction->login);
	wd_message_add_field(message, WI_STR("%llu"), reaction->count);
	
	return message;
}



/* A summary for the user of this thread, if its client knows reactions. Returns false if it can't be read. */
wi_boolean_t wd_reactions_add_to_message(wd_message_t *message, uint64_t number) {
	wd_user_t				*user = wd_users_user_for_thread();
	wi_mutable_string_t		*string;
	wi_array_t				*reactions;
	wd_store_reaction_t		*reaction;
	wi_uinteger_t			i;
	
	if(!(wd_user_features(user) & WD_FEATURE_REPLIES))
		return true;
	
	reactions = wd_store_reaction_counts(number, wd_user_is_member(user) ? wd_user_identity(user) : NULL);
	
	if(!reactions)
		return false;
	
	string = wi_mutable_string();
	
	for(i = 0; i < wi_array_count(reactions); i++) {
		reaction = WI_ARRAY(reactions, i);
		
		wi_mutable_string_append_format(string, WI_STR("%s%@:%llu%s"),
			(i > 0) ? " " : "", reaction->emoji, reaction->count, reaction->identity ? ":1" : "");
	}
	
	if(wi_string_length(string) > 0)
		wd_message_add_attribute(message, WD_FEATURE_REPLIES, WI_STR("reactions=%@"), string);
	
	return true;
}



/* After those of an account were deleted, with the numbers of the boards, and 0 for the public chat */
void wd_reactions_publish_out_of_date(wi_array_t *boards) {
	wi_uinteger_t	i;
	uint64_t		board;
	
	wd_server_lock_publishing();
	
	for(i = 0; i < wi_array_count(boards); i++) {
		board = wi_number_int64(WI_ARRAY(boards, i));
		
		if(board > 0)
			wd_boards_publish_out_of_date(board, WD_FEATURE_REPLIES);
		else
			wd_history_publish_out_of_date(WD_FEATURE_REPLIES);
	}
	
	wd_server_unlock_publishing();
}
