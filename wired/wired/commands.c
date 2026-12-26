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

#include <string.h>
#include <wired/wired.h>

#include "accounts.h"
#include "banlist.h"
#include "chats.h"
#include "commands.h"
#include "connections.h"
#include "extensions.h"
#include "files.h"
#include "logins.h"
#include "main.h"
#include "messages.h"
#include "news.h"
#include "passwords.h"
#include "server.h"
#include "settings.h"
#include "text.h"
#include "trackers.h"
#include "transfers.h"
#include "users.h"
#include "version.h"

/* time for sending a single command */
#define WD_COMMANDS_TIMEOUT		120.0

/* times that a password is checked if the account changes meanwhile */
#define WD_COMMANDS_LOGIN_CHECKS	3

/* digits */
#define WD_COMMANDS_MAX_TAG		9


struct _wd_commands {
	const char					*name;

	/* minimum state required */
	wd_user_state_t				state;

	/* minimum number of arguments required */
	wi_uinteger_t				args;

	/* what extended sessions may send as each argument */
	const char					*types;

	/* activates idle users? */
	wi_boolean_t				activate;

	void						(*action)(wi_array_t *);
};
typedef struct _wd_commands		wd_commands_t;

/* the types of arguments; numbers and paths have checks of their own */
#define WD_ARGUMENT_ANY			'-'
#define WD_ARGUMENT_LINE		'l'
#define WD_ARGUMENT_NAME		'n'
#define WD_ARGUMENT_TOPIC		'o'
#define WD_ARGUMENT_TEXT		't'
#define WD_ARGUMENT_CHAT		'c'


struct _wd_tagged_command {
	wi_string_t					*tag;
	uint32_t					code;
	wd_message_t				*result;
};
typedef struct _wd_tagged_command	wd_tagged_command_t;


static void						wd_parse_command(wi_string_t *);
static void						wd_execute_command(wi_string_t *);
static wi_uinteger_t			wd_command_index(wi_string_t *);
static wi_boolean_t				wd_command_arguments_are_valid(const char *, wi_array_t *);
static wi_string_t *			wd_command_split_tag(wi_string_t *, wi_string_t **);

static wi_string_t *			wd_path_argument(wi_string_t *);
static wi_string_t *			wd_visible_path_argument(wi_string_t *);
static void						wd_reply_accounts_result(wd_accounts_result_t);
static wi_boolean_t				wd_account_is_member(wd_account_t *);
static void						wd_refuse_login(wd_user_t *, wi_string_t *);

static void						wd_cmd_ban(wi_array_t *);
static void						wd_cmd_banner(wi_array_t *);
static void						wd_cmd_broadcast(wi_array_t *);
static void						wd_cmd_clearnews(wi_array_t *);
static void						wd_cmd_client(wi_array_t *);
static void						wd_cmd_comment(wi_array_t *);
static void						wd_cmd_creategroup(wi_array_t *);
static void						wd_cmd_createuser(wi_array_t *);
static void						wd_cmd_decline(wi_array_t *);
static void						wd_cmd_delete(wi_array_t *);
static void						wd_cmd_deletegroup(wi_array_t *);
static void						wd_cmd_deleteuser(wi_array_t *);
static void						wd_cmd_editgroup(wi_array_t *);
static void						wd_cmd_edituser(wi_array_t *);
static void						wd_cmd_folder(wi_array_t *);
static void						wd_cmd_get(wi_array_t *);
static void						wd_cmd_groups(wi_array_t *);
static void						wd_cmd_hello(wi_array_t *);
static void						wd_cmd_icon(wi_array_t *);
static void						wd_cmd_info(wi_array_t *);
static void						wd_cmd_invite(wi_array_t *);
static void						wd_cmd_join(wi_array_t *);
static void						wd_cmd_kick(wi_array_t *);
static void						wd_cmd_leave(wi_array_t *);
static void						wd_cmd_list(wi_array_t *);
static void						wd_cmd_listrecursive(wi_array_t *);
static void						wd_cmd_me(wi_array_t *);
static void						wd_cmd_move(wi_array_t *);
static void						wd_cmd_msg(wi_array_t *);
static void						wd_cmd_news(wi_array_t *);
static void						wd_cmd_nick(wi_array_t *);
static void						wd_cmd_pass(wi_array_t *);
static void						wd_cmd_ping(wi_array_t *);
static void						wd_cmd_post(wi_array_t *);
static void						wd_cmd_privchat(wi_array_t *);
static void						wd_cmd_privileges(wi_array_t *);
static void						wd_cmd_put(wi_array_t *);
static void						wd_cmd_readgroup(wi_array_t *);
static void						wd_cmd_readuser(wi_array_t *);
static void						wd_cmd_say(wi_array_t *);
static void						wd_cmd_search(wi_array_t *);
static void						wd_cmd_stat(wi_array_t *);
static void						wd_cmd_status(wi_array_t *);
static void						wd_cmd_topic(wi_array_t *);
static void						wd_cmd_type(wi_array_t *);
static void						wd_cmd_user(wi_array_t *);
static void						wd_cmd_users(wi_array_t *);
static void						wd_cmd_who(wi_array_t *);

static wi_boolean_t				wd_chat_text_is_accepted(wi_string_t *);
static void						wd_chat_broadcast_lines(wd_chat_t *, uint32_t, wi_string_t *);


static _Thread_local wd_tagged_command_t	wd_tagged_command;

static wd_commands_t			wd_commands[] = {
 { "BAN",
   WD_USER_LOGGED_IN,		2,	"-t",	true,		wd_cmd_ban },
 { "BANNER",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_banner },
 { "BROADCAST",
   WD_USER_LOGGED_IN,		1,	"t",	true,		wd_cmd_broadcast },
 { "CLEARNEWS",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_clearnews },
 { "CLIENT",
   WD_USER_SAID_HELLO,		1,	"l",	true,		wd_cmd_client },
 { "COMMENT",
   WD_USER_LOGGED_IN,		2,	"-t",	true,		wd_cmd_comment },
 { "CREATEGROUP",
   WD_USER_LOGGED_IN,		1,	"n",	true,		wd_cmd_creategroup },
 { "CREATEUSER",
   WD_USER_LOGGED_IN,		1,	"nln",	true,		wd_cmd_createuser },
 { "DECLINE",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_decline },
 { "DELETE",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_delete },
 { "DELETEGROUP",
   WD_USER_LOGGED_IN,		1,	"n",	true,		wd_cmd_deletegroup },
 { "DELETEUSER",
   WD_USER_LOGGED_IN,		1,	"n",	true,		wd_cmd_deleteuser },
 { "EDITGROUP",
   WD_USER_LOGGED_IN,		1,	"n",	true,		wd_cmd_editgroup },
 { "EDITUSER",
   WD_USER_LOGGED_IN,		1,	"nln",	true,		wd_cmd_edituser },
 { "FOLDER",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_folder },
 { "GET",
   WD_USER_LOGGED_IN,		2,	"--",	true,		wd_cmd_get },
 { "GROUPS",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_groups },
 { "HELLO",
   WD_USER_CONNECTED,		0,	"",	true,		wd_cmd_hello },
 { "ICON",
   WD_USER_SAID_HELLO,		1,	"-l",	true,		wd_cmd_icon },
 { "INFO",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_info },
 { "INVITE",
   WD_USER_LOGGED_IN,		2,	"--",	true,		wd_cmd_invite },
 { "JOIN",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_join },
 { "KICK",
   WD_USER_LOGGED_IN,		2,	"-t",	true,		wd_cmd_kick },
 { "LEAVE",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_leave },
 { "LIST",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_list },
 { "LISTRECURSIVE",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_listrecursive },
 { "ME",
   WD_USER_LOGGED_IN,		2,	"-c",	true,		wd_cmd_me },
 { "MOVE",
   WD_USER_LOGGED_IN,		2,	"--",	true,		wd_cmd_move },
 { "MSG",
   WD_USER_LOGGED_IN,		2,	"-c",	true,		wd_cmd_msg },
 { "NEWS",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_news },
 { "NICK",
   WD_USER_SAID_HELLO,		1,	"n",	true,		wd_cmd_nick },
 { "PASS",
   WD_USER_GAVE_USER,		1,	"l",	true,		wd_cmd_pass },
 { "PING",
   WD_USER_CONNECTED,		0,	"",	false,		wd_cmd_ping },
 { "POST",
   WD_USER_LOGGED_IN,		1,	"t",	true,		wd_cmd_post },
 { "PRIVCHAT",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_privchat },
 { "PRIVILEGES",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_privileges },
 { "PUT",
   WD_USER_LOGGED_IN,		3,	"--l",	true,		wd_cmd_put },
 { "READGROUP",
   WD_USER_LOGGED_IN,		1,	"n",	true,		wd_cmd_readgroup },
 { "READUSER",
   WD_USER_LOGGED_IN,		1,	"n",	true,		wd_cmd_readuser },
 { "SAY",
   WD_USER_LOGGED_IN,		2,	"-c",	true,		wd_cmd_say },
 { "SEARCH",
   WD_USER_LOGGED_IN,		1,	"l",	true,		wd_cmd_search },
 { "STAT",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_stat },
 { "STATUS",
   WD_USER_SAID_HELLO,		1,	"n",	true,		wd_cmd_status },
 { "TOPIC",
   WD_USER_LOGGED_IN,		2,	"-o",	true,		wd_cmd_topic },
 { "TYPE",
   WD_USER_LOGGED_IN,		2,	"--",	true,		wd_cmd_type },
 { "USER",
   WD_USER_SAID_HELLO,		1,	"n",	true,		wd_cmd_user },
 { "USERS",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_users },
 { "WHO",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_who },
};


void wd_command_loop_for_user(wd_user_t *user) {
	wi_pool_t			*pool;
	wd_input_t			*input;
	wi_string_t			*string;
	wd_user_state_t		state;
	
	pool = wi_pool_init(wi_pool_alloc());
	input = wi_retain(wd_input_with_socket(wd_user_socket(user)));

	while((state = wd_user_state(user)) <= WD_USER_LOGGED_IN) {
		if(state < WD_USER_LOGGED_IN && wi_time_interval() - wd_user_login_time(user) > wd_settings->logintimeout) {
			wi_log_info(WI_STR("Disconnecting %@: Login timed out"), wd_user_ip(user));
			
			break;
		}
		
		if(wd_input_message_time(input) > WD_COMMANDS_TIMEOUT) {
			wi_log_info(WI_STR("Disconnecting %@: Command timed out"), wd_user_ip(user));
			
			break;
		}
		
		if(!wd_input_read_message(input, 0.1, &string)) {
			wi_log_info(WI_STR("Could not read command from %@: %@"), wd_user_ip(user), wd_input_error(input));
			
			break;
		}
		
		/* others must not get it as it is, and it is longer now */
		if(string && !(wd_user_features(user) & WD_FEATURE_EXTENDED)) {
			string = wi_string_by_replacing_invalid_utf8(string);
			
			if(wi_string_length(string) > WD_INPUT_MAX_SIZE) {
				wi_log_info(WI_STR("Disconnecting %@: Command too long"), wd_user_ip(user));
				
				break;
			}
		}
		
		if(string) {
			wd_parse_command(string);
			wd_user_wait_for_recipients(user);
			
			wi_pool_set_context(pool, string);
		}
		
		wi_pool_drain(pool);
	}
	
	wi_release(input);
	
	/* announce parting, which has not been done yet if the user disconnected by itself or the account was deleted */
	state = wd_user_state(user);
	
	if(state == WD_USER_LOGGED_IN || state == WD_USER_ACCOUNT_DELETED) {
		wd_user_set_state(user, WD_USER_DISCONNECTED);

		wd_chat_broadcast_user_leave(wd_public_chat, user);
	}

	/* only a successful login sets the account */
	if(wd_user_account(user)) {
		wi_lock_lock(wd_status_lock);
		wd_current_users--;
		wd_write_status(true);
		wi_lock_unlock(wd_status_lock);
	}

	wi_log_info(WI_STR("Disconnect from %@"), wd_user_ip(user));
	
	wd_users_remove_user(user);
	
	wi_release(pool);
}



#pragma mark -

/* Ends each command that has a tag with exactly one 211 */
static void wd_parse_command(wi_string_t *buffer) {
	wi_string_t		*tag, *command;
	wd_message_t	*result;
	
	if(!(wd_user_features(wd_users_user_for_thread()) & WD_FEATURE_EXTENDED) || !wi_string_has_prefix(buffer, WI_STR("@"))) {
		wd_execute_command(buffer);
		
		return;
	}
	
	command = wd_command_split_tag(buffer, &tag);
	
	if(!command) {
		wd_reply(503, WI_STR("Syntax Error"));
		
		return;
	}
	
	wd_tagged_command.tag		= tag;
	wd_tagged_command.code		= 0;
	wd_tagged_command.result	= result = wd_message_with_number(211);
	
	wd_message_add_string(result, tag);
	wd_execute_command(command);
	
	wd_message_add_field(result, WI_STR("%u"), wd_tagged_command.code);
	
	memset(&wd_tagged_command, 0, sizeof(wd_tagged_command));
	
	wd_reply_message(result);
}



static void wd_execute_command(wi_string_t *buffer) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_array_t		*arguments;
	wi_string_t		*command;
	wi_uinteger_t	index;
	wd_user_state_t	state;
	
	/* only possible in an extended session */
	if(!wi_string_is_utf8(buffer)) {
		wd_reply(503, WI_STR("Syntax Error"));
		
		return;
	}
	
	wi_parse_wired_command(buffer, &command, &arguments);

	index = wd_command_index(command);

	if(index == WI_NOT_FOUND) {
		wd_reply(501, WI_STR("Command Not Recognized"));

		return;
	}

	/* the account may have been deleted while the command was read */
	state = wd_user_state(user);
	
	if(state < wd_commands[index].state || state > WD_USER_LOGGED_IN) {
		wd_command_fail(516);
		
		return;
	}

	if(wi_array_count(arguments) < wd_commands[index].args) {
		wd_reply(503, WI_STR("Syntax Error"));

		return;
	}
	
	if((wd_user_features(user) & WD_FEATURE_EXTENDED) && !wd_command_arguments_are_valid(wd_commands[index].types, arguments)) {
		wd_reply(542, WI_STR("Content Refused"));
		
		return;
	}

	if(wd_commands[index].activate) {
		wd_user_set_idle_time(user, wi_time_interval());

		if(wd_user_is_idle(user)) {
			wd_user_set_idle(user, false);

			wd_user_broadcast_status(user);
		}
	}
	
	((*wd_commands[index].action) (arguments));
}



static wi_uinteger_t wd_command_index(wi_string_t *command) {
	const char		*cstring;
	wi_uinteger_t	i, min, max;
	int				cmp;

	cstring = wi_string_cstring(command);
	min = 0;
	max = WI_ARRAY_SIZE(wd_commands) - 1;

	do {
		i = (min + max) / 2;
		cmp = strcasecmp(cstring, wd_commands[i].name);

		if(cmp == 0)
			return i;
		else if(cmp < 0 && i > 0)
			max = i - 1;
		else if(cmp > 0)
			min = i + 1;
		else
			break;
	} while(min <= max);

	return WI_NOT_FOUND;
}



static wi_boolean_t wd_command_arguments_are_valid(const char *types, wi_array_t *arguments) {
	wi_string_t		*argument;
	wi_uinteger_t	i, count, length;
	wi_boolean_t	valid = true;
	
	count = wi_array_count(arguments);
	
	for(i = 0; valid && types[i] && i < count; i++) {
		argument	= WI_ARRAY(arguments, i);
		length		= wi_string_length(argument);
		
		switch(types[i]) {
			case WD_ARGUMENT_LINE:
				valid = wd_text_is_valid(argument, false);
				break;
			
			case WD_ARGUMENT_NAME:
				valid = (length <= WD_TEXT_NAME_LIMIT && wd_text_is_valid(argument, false));
				break;
			
			case WD_ARGUMENT_TOPIC:
				valid = (length <= WD_TEXT_LIMIT && wd_text_is_valid(argument, false));
				break;
			
			case WD_ARGUMENT_TEXT:
				valid = wd_text_is_valid(argument, true);
				break;
			
			/* must have something to say */
			case WD_ARGUMENT_CHAT:
				valid = (length <= WD_TEXT_LIMIT && strspn(wi_string_cstring(argument), "\n") < length && wd_text_is_valid(argument, true));
				break;
		}
	}
	
	return valid;
}



/* Returns what follows after "@" and the tag, or NULL if the tag is malformed */
static wi_string_t * wd_command_split_tag(wi_string_t *buffer, wi_string_t **tag) {
	const char		*string = wi_string_cstring(buffer) + 1;
	size_t			length;
	
	length = strspn(string, "0123456789");
	
	if(length == 0 || length > WD_COMMANDS_MAX_TAG || string[length] != ' ')
		return NULL;
	
	*tag = wi_string_with_bytes(string, length);
	
	return wi_string_substring_from_index(buffer, length + 2);
}



#pragma mark -

/* Returns NULL if the command that this thread executes has none */
wi_string_t * wd_command_tag(void) {
	return wd_tagged_command.tag;
}



/* The first error is the result of a tagged command. Returns false if there is none: then the client gets an error as
   in Wired 1.1, or nothing at all where that ignores a command. */
wi_boolean_t wd_command_fail(uint32_t code) {
	if(!wd_tagged_command.tag)
		return false;
	
	if(wd_tagged_command.code == 0)
		wd_tagged_command.code = code;
	
	return true;
}



/* For attributes of the 211; NULL if the command has no tag */
wd_message_t * wd_command_result(void) {
	return wd_tagged_command.result;
}



#pragma mark -

/* Returns a path in canonical form, or replies with an error */
static wi_string_t * wd_path_argument(wi_string_t *path) {
	if(!wd_files_path_is_valid(path)) {
		wd_reply(520, WI_STR("File or Directory Not Found"));
		
		return NULL;
	}
	
	return wd_files_canonical_path(path);
}



/* The same for commands that must not reach into drop boxes */
static wi_string_t * wd_visible_path_argument(wi_string_t *path) {
	path = wd_path_argument(path);
	
	if(path && !wd_user_account(wd_users_user_for_thread())->view_dropboxes && wd_files_path_is_dropbox(path)) {
		wd_reply(520, WI_STR("File or Directory Not Found"));
		
		return NULL;
	}
	
	return path;
}



static void wd_reply_accounts_result(wd_accounts_result_t result) {
	switch(result) {
		case WD_ACCOUNTS_OK:
			break;
		
		case WD_ACCOUNTS_EXISTS:
			wd_reply(514, WI_STR("Account Exists"));
			break;
		
		case WD_ACCOUNTS_NOT_FOUND:
			wd_reply(513, WI_STR("Account Not Found"));
			break;
		
		case WD_ACCOUNTS_INVALID:
			wd_reply(503, WI_STR("Syntax Error"));
			break;
		
		case WD_ACCOUNTS_DENIED:
			wd_reply(516, WI_STR("Permission Denied"));
			break;
		
		case WD_ACCOUNTS_FAILED:
			wd_reply(500, WI_STR("Command Failed"));
			break;
	}
}



#pragma mark -

/*
	BAN <uid> <reason>
*/

/* Others have to receive it, so it must not be as long as a command may be */
static wi_boolean_t wd_chat_text_is_accepted(wi_string_t *text) {
	if(wi_string_length(text) <= WD_TEXT_LIMIT)
		return true;
	
	wd_reply(500, WI_STR("Command Failed"));
	
	return false;
}



/* A message for each line that is not empty */
static void wd_chat_broadcast_lines(wd_chat_t *chat, uint32_t number, wi_string_t *text) {
	wi_array_t		*array;
	wi_string_t		*string;
	wd_message_t	*message;
	wi_uinteger_t	i, count;
	
	array = wi_string_components_separated_by_string(text, WI_STR("\n\r"));
	count = wi_array_count(array);
	
	for(i = 0; i < count; i++) {
		string = WI_ARRAY(array, i);
		
		if(wi_string_length(string) > 0) {
			message = wd_message_with_number(number);
			wd_message_add_field(message, WI_STR("%u"), wd_chat_cid(chat));
			wd_message_add_field(message, WI_STR("%u"), wd_user_uid(wd_users_user_for_thread()));
			wd_message_add_text(message, string);
			wd_broadcast_message(chat, message);
		}
	}
}



static void wd_cmd_ban(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_user_t		*other_user;
	wd_uid_t		uid;
	
	if(!wd_user_account(user)->ban_users) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}

	uid = wi_string_uint32(WI_ARRAY(arguments, 0));
	other_user = wd_users_user_with_uid(uid);

	if(!other_user) {
		wd_reply(512, WI_STR("Client Not Found"));

		return;
	}

	if(wd_user_account(other_user)->cannot_be_kicked) {
		wd_reply(515, WI_STR("Cannot Be Disconnected"));

		return;
	}

	wd_broadcast(wd_public_chat, 307, WI_STR("%u%c%u%c%#@"),
				 wd_user_uid(other_user),	WD_FIELD_SEPARATOR,
				 wd_user_uid(user),			WD_FIELD_SEPARATOR,
				 WI_ARRAY(arguments, 1));

	wi_log_info(WI_STR("%@ banned %@"),
		wd_user_identifier(user),
		wd_user_identifier(other_user));

	wd_banlist_add_temporary_ban_for_ip(wd_user_ip(other_user));

	wd_user_set_state(other_user, WD_USER_DISCONNECTED);
}



/*
	BANNER
*/

static void wd_cmd_banner(wi_array_t *arguments) {
	wd_reply(203, WI_STR("%#@"), wd_server_banner());
}




/*
	BROADCAST <message>
*/

static void wd_cmd_broadcast(wi_array_t *arguments) {
	wd_user_t	*user = wd_users_user_for_thread();

	if(!wd_user_account(user)->broadcast) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}

	wd_broadcast(wd_public_chat, 309, WI_STR("%u%c%#@"),
				 wd_user_uid(user),		WD_FIELD_SEPARATOR,
				 WI_ARRAY(arguments, 0));
}



/*
	CLEARNEWS
*/

static void wd_cmd_clearnews(wi_array_t *arguments) {
	wd_user_t	*user = wd_users_user_for_thread();

	if(!wd_user_account(user)->clear_news) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}

	wd_news_clear_news();
}



/*
	CLIENT <application-version> [<extension>]
*/

static void wd_cmd_client(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();

	if(wd_user_state(user) != WD_USER_SAID_HELLO) {
		wd_command_fail(516);
		
		return;
	}

	wd_user_set_version(user, WI_ARRAY(arguments, 0));
	
	if(wi_array_count(arguments) > 1)
		wd_extensions_negotiate(user, WI_ARRAY(arguments, 1));
}



/*
	COMMENT <path> <comment>
*/

static void wd_cmd_comment(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_string_t		*path;
	
	if(!wd_user_account(user)->alter_files) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	path = wd_visible_path_argument(WI_ARRAY(arguments, 0));
	
	if(path && !wd_files_set_comment(path, WI_ARRAY(arguments, 1)))
		wd_reply(500, WI_STR("Command Failed"));
}



/*
	CREATEGROUP <...>
*/

static void wd_cmd_creategroup(wi_array_t *arguments) {
	wd_user_t				*user = wd_users_user_for_thread();
	wd_account_t			*account;
	wd_accounts_result_t	result;

	if(!wd_user_account(user)->create_accounts) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	account = wi_autorelease(wd_account_init_group_with_array(wd_account_alloc(), arguments));
	
	result = wd_accounts_create_group(account);
	
	if(result == WD_ACCOUNTS_OK) {
		wi_log_info(WI_STR("%@ created the group \"%@\""),
			wd_user_identifier(user),
			account->name);
	}
	
	wd_reply_accounts_result(result);
}



/*
	CREATEUSER <...>
*/

static void wd_cmd_createuser(wi_array_t *arguments) {
	wd_user_t				*user = wd_users_user_for_thread();
	wd_account_t			*account;
	wd_accounts_result_t	result;

	if(!wd_user_account(user)->create_accounts) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	account = wi_autorelease(wd_account_init_user_with_array(wd_account_alloc(), arguments));
	
	result = wd_accounts_create_user(account);
	
	if(result == WD_ACCOUNTS_OK) {
		wi_log_info(WI_STR("%@ created the user \"%@\""),
			wd_user_identifier(user),
			account->name);
	}
	
	wd_reply_accounts_result(result);
}



/*
	DECLINE <cid>
*/

static void wd_cmd_decline(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_chat_t		*chat;
	wd_cid_t		cid;
	
	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	chat = wd_chats_chat_with_cid(cid);
	
	if(!chat)
		wd_command_fail(540);
	
	if(!chat || wd_chat_contains_user(chat, user))
		return;

	wd_broadcast(chat, 332, WI_STR("%u%c%u"),
				 wd_chat_cid(chat),		WD_FIELD_SEPARATOR,
				 wd_user_uid(user));
}



/*
	DELETE <path>
*/

static void wd_cmd_delete(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_string_t		*path;
	
	if(!wd_user_account(user)->delete_files) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	path = wd_visible_path_argument(WI_ARRAY(arguments, 0));
	
	if(!path)
		return;
	
	if(wi_is_equal(path, WI_STR("/"))) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	if(wd_files_delete_path(path)) {
		wi_log_info(WI_STR("%@ deleted \"%@\""),
			wd_user_identifier(user),
			path);
	}
}



/*
	DELETEGROUP <name>
*/

static void wd_cmd_deletegroup(wi_array_t *arguments) {
	wd_user_t				*user = wd_users_user_for_thread();
	wi_string_t				*name;
	wd_accounts_result_t	result;

	if(!wd_user_account(user)->delete_accounts) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	name = WI_ARRAY(arguments, 0);
	result = wd_accounts_delete_group(name);

	if(result == WD_ACCOUNTS_OK) {
		wi_log_info(WI_STR("%@ deleted the group \"%@\""),
			wd_user_identifier(user),
			name);
	}
	
	wd_reply_accounts_result(result);
}



/*
	DELETEUSER <name>
*/

static void wd_cmd_deleteuser(wi_array_t *arguments) {
	wd_user_t				*user = wd_users_user_for_thread();
	wi_string_t				*name;
	wd_accounts_result_t	result;

	if(!wd_user_account(user)->delete_accounts) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	name = WI_ARRAY(arguments, 0);
	result = wd_accounts_delete_user(name);

	if(result == WD_ACCOUNTS_OK) {
		wi_log_info(WI_STR("%@ deleted the user \"%@\""),
			wd_user_identifier(user),
			name);
	}
	
	wd_reply_accounts_result(result);
}



/*
	EDITGROUP <...>
*/

static void wd_cmd_editgroup(wi_array_t *arguments) {
	wd_user_t				*user = wd_users_user_for_thread();
	wd_account_t			*account;
	wd_accounts_result_t	result;

	if(!wd_user_account(user)->edit_accounts) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	account = wi_autorelease(wd_account_init_group_with_array(wd_account_alloc(), arguments));
	
	result = wd_accounts_edit_group(account);
	
	if(result == WD_ACCOUNTS_OK) {
		wi_log_info(WI_STR("%@ modified the group \"%@\""),
			wd_user_identifier(user),
			account->name);
	}
	
	wd_reply_accounts_result(result);
}



/*
	EDITUSER <...>
*/

static void wd_cmd_edituser(wi_array_t *arguments) {
	wd_user_t				*user = wd_users_user_for_thread();
	wd_account_t			*account;
	wd_accounts_result_t	result;

	if(!wd_user_account(user)->edit_accounts) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	account = wi_autorelease(wd_account_init_user_with_array(wd_account_alloc(), arguments));
	
	result = wd_accounts_edit_user(account);
	
	if(result == WD_ACCOUNTS_OK) {
		wi_log_info(WI_STR("%@ modified the user \"%@\""),
			wd_user_identifier(user),
			account->name);
	}
	
	wd_reply_accounts_result(result);
}



/*
	FOLDER <path>
*/

static void wd_cmd_folder(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_string_t		*path, *parentpath, *realpath;
	wd_account_t	*account;
	wd_file_type_t	type;
	
	path = wd_visible_path_argument(WI_ARRAY(arguments, 0));
	account = wd_user_account(user);
	
	if(!path)
		return;
	
	realpath	= wi_string_by_resolving_aliases_in_path(wd_files_real_path(path));
	parentpath	= wi_string_by_deleting_last_path_component(realpath);
	type		= wd_files_type(parentpath);

	if(type == WD_FILE_TYPE_UPLOADS || type == WD_FILE_TYPE_DROPBOX) {
		if(!account->upload) {
			wd_reply(516, WI_STR("Permission Denied"));

			return;
		}
	} else {
		if(!account->upload_anywhere &&
		   !account->create_folders) {
			wd_reply(516, WI_STR("Permission Denied"));
			
			return;
		}
	}

	if(wd_files_create_path(path, type)) {
		wi_log_info(WI_STR("%@ created \"%@\""),
			wd_user_identifier(user),
			path);
	}
}



/*
	GET <path> <offset>
*/

static void wd_cmd_get(wi_array_t *arguments) {
	wd_user_t			*user = wd_users_user_for_thread();
	wi_string_t			*path;
	wi_file_offset_t	offset;
	
	if(!wd_user_account(user)->download) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	path = wd_visible_path_argument(WI_ARRAY(arguments, 0));
	
	if(!path)
		return;

	offset = wi_string_uint64(WI_ARRAY(arguments, 1));

	wd_transfers_queue_download(path, offset);
}



/*
	GROUPS
*/

static void wd_cmd_groups(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();

	if(!wd_user_account(user)->edit_accounts) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}

	wd_accounts_reply_group_list();
}



/*
	HELLO
*/

static void wd_cmd_hello(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_string_t		*ip;

	if(wd_user_state(user) != WD_USER_CONNECTED) {
		wd_command_fail(516);
		
		return;
	}
	
	ip = wd_user_ip(user);

	if(wd_banlist_ip_is_banned(ip)) {
		wd_reply(511, WI_STR("Banned"));
		wi_log_info(WI_STR("Connection from %@ denied, host is banned"),
			ip);

		wd_user_set_state(user, WD_USER_DISCONNECTED);
		
		return;
	}
	
	wd_server_send_server_info(false);
	
	wd_user_set_state(user, WD_USER_SAID_HELLO);
}



/*
	ICON <icon> <image>
*/

static void wd_cmd_icon(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_string_t		*image;
	wd_icon_t		icon;

	icon = wi_string_uint32(WI_ARRAY(arguments, 0));
	
	/* set icon if changed */
	if(icon != wd_user_icon(user)) {
		wd_user_set_icon(user, icon);

		if(wd_user_state(user) == WD_USER_LOGGED_IN)
			wd_user_broadcast_status(user);
	}

	/* copy custom icon if changed */
	if(wi_array_count(arguments) > 1) {
		image = WI_ARRAY(arguments, 1);
		
		if(!wi_is_equal(image, wd_user_image(user))) {
			wd_user_set_image(user, image);

			if(wd_user_state(user) == WD_USER_LOGGED_IN) {
				wd_broadcast(wd_public_chat, 340, WI_STR("%u%c%#@"),
							 wd_user_uid(user),		WD_FIELD_SEPARATOR,
							 image);
			}
		}
	}
}



/*
	INFO <uid>
*/

static void wd_cmd_info(wi_array_t *arguments) {
	wd_user_t				*user = wd_users_user_for_thread();
	wi_enumerator_t			*enumerator;
	wi_mutable_string_t		*downloads, *uploads;
	wi_string_t				*info, *login, *idle;
	wd_user_t				*other_user;
	wd_account_t			*account;
	wd_transfer_t			*transfer;
	wd_uid_t				uid;
	
	account = wd_user_account(user);

	if(!account->get_user_info) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}

	uid = wi_string_uint32(WI_ARRAY(arguments, 0));
	other_user = wd_users_user_with_uid(uid);

	if(!other_user) {
		wd_reply(512, WI_STR("Client Not Found"));

		return;
	}
	
	downloads	= wi_mutable_string();
	uploads		= wi_mutable_string();

	wi_array_rdlock(wd_transfers);
	
	enumerator = wi_array_data_enumerator(wd_transfers);
	
	while((transfer = wi_enumerator_next_data(enumerator))) {
		if(transfer->user == other_user && transfer->state == WD_TRANSFER_RUNNING) {
			if(!account->view_dropboxes) {
				if(wd_files_path_is_dropbox(transfer->path))
					continue;
			}
			
			info = wi_string_with_format(WI_STR("%#@%c%llu%c%llu%c%u"),
										 transfer->path,		WD_RECORD_SEPARATOR,
										 transfer->transferred,	WD_RECORD_SEPARATOR,
										 transfer->size,		WD_RECORD_SEPARATOR,
										 transfer->speed);
			
			if(transfer->type == WD_TRANSFER_DOWNLOAD) {
				if(wi_string_length(downloads) > 0)
					wi_mutable_string_append_format(downloads, WI_STR("%c"), WD_GROUP_SEPARATOR);

				wi_mutable_string_append_string(downloads, info);
			} else {
				if(wi_string_length(uploads) > 0)
					wi_mutable_string_append_format(uploads, WI_STR("%c"), WD_GROUP_SEPARATOR);

				wi_mutable_string_append_string(uploads, info);
			}
		}
	}
	
	wi_array_unlock(wd_transfers);
	
	login	= wi_date_rfc3339_string(wi_date_with_time_interval(wd_user_login_time(other_user)));
	idle	= wi_date_rfc3339_string(wi_date_with_time_interval(wd_user_idle_time(other_user)));

	wd_reply(308, WI_STR("%u%c%u%c%u%c%u%c%#@%c%#@%c%#@%c%#@%c%#@%c%#@%c%u%c%#@%c%#@%c%#@%c%#@%c%#@%c%#@"),
			 wd_user_uid(other_user),			WD_FIELD_SEPARATOR,
			 wd_user_is_idle(other_user),		WD_FIELD_SEPARATOR,
			 wd_user_is_admin(other_user),		WD_FIELD_SEPARATOR,
			 wd_user_icon(other_user),			WD_FIELD_SEPARATOR,
			 wd_user_nick(other_user),			WD_FIELD_SEPARATOR,
			 wd_user_login(other_user),			WD_FIELD_SEPARATOR,
			 wd_user_ip(other_user),			WD_FIELD_SEPARATOR,
			 wd_user_host(other_user),			WD_FIELD_SEPARATOR,
			 wd_user_version(other_user),		WD_FIELD_SEPARATOR,
			 wd_user_cipher_name(other_user),	WD_FIELD_SEPARATOR,
			 wd_user_cipher_bits(other_user),	WD_FIELD_SEPARATOR,
			 login,								WD_FIELD_SEPARATOR,
			 idle,								WD_FIELD_SEPARATOR,
			 downloads,							WD_FIELD_SEPARATOR,
			 uploads,							WD_FIELD_SEPARATOR,
			 wd_user_status(other_user),		WD_FIELD_SEPARATOR,
			 wd_user_image(other_user));
}



/*
	INVITE <uid> <cid>
*/

static void wd_cmd_invite(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_user_t		*other_user;
	wd_chat_t		*chat;
	wd_uid_t		uid;
	wd_cid_t		cid;

	uid = wi_string_uint32(WI_ARRAY(arguments, 0));
	other_user = wd_users_user_with_uid(uid);

	if(!other_user) {
		wd_reply(512, WI_STR("Client Not Found"));

		return;
	}

	cid = wi_string_uint32(WI_ARRAY(arguments, 1));
	chat = wd_chats_chat_with_cid(cid);

	if(!chat || !wd_chat_contains_user(chat, user)) {
		wd_command_fail(540);
		
		return;
	}
	
	if(wd_chat_contains_user(chat, other_user))
		return;

	wd_sreply(other_user, 331, WI_STR("%u%c%u"),
			  cid,		WD_FIELD_SEPARATOR,
			  wd_user_uid(user));
}



/*
	JOIN <cid>
*/

static void wd_cmd_join(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_chat_t		*chat;
	wd_cid_t		cid;

	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	chat = wd_chats_chat_with_cid(cid);

	if(!chat)
		wd_command_fail(540);
	
	if(!chat || wd_chat_contains_user(chat, user))
		return;

	if(chat != wd_public_chat && !wd_chats_user_may_enter_private_chat(user)) {
		wd_reply(500, WI_STR("Command Failed"));

		return;
	}

	wd_chat_add_user_and_broadcast(chat, user);
	wd_chat_reply_topic(chat);
}



/*
	KICK <uid> <reason>
*/

static void wd_cmd_kick(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_user_t		*other_user;
	wd_uid_t		uid;

	if(!wd_user_account(user)->kick_users) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}

	uid = wi_string_uint32(WI_ARRAY(arguments, 0));
	other_user = wd_users_user_with_uid(uid);

	if(!other_user) {
		wd_reply(512, WI_STR("Client Not Found"));

		return;
	}

	if(wd_user_account(other_user)->cannot_be_kicked) {
		wd_reply(515, WI_STR("Cannot Be Disconnected"));

		return;
	}

	wd_broadcast(wd_public_chat, 306, WI_STR("%u%c%u%c%#@"),
				 wd_user_uid(other_user),	WD_FIELD_SEPARATOR,
				 wd_user_uid(user),			WD_FIELD_SEPARATOR,
				 WI_ARRAY(arguments, 1));

	wi_log_info(WI_STR("%@ kicked %@"),
		wd_user_identifier(user),
		wd_user_identifier(other_user));

	wd_user_set_state(other_user, WD_USER_DISCONNECTED);
}



/*
	LEAVE <cid>
*/

static void wd_cmd_leave(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_chat_t		*chat;
	wd_cid_t		cid;

	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	chat = wd_chats_chat_with_cid(cid);

	if(!chat || !wd_chat_contains_user(chat, user)) {
		wd_command_fail(540);
		
		return;
	}
	
	if(chat == wd_public_chat) {
		wd_command_fail(516);
		
		return;
	}

	wd_chat_remove_user(chat, user);
	wd_chat_broadcast_user_leave(chat, user);
}



/*
	LIST <path>
*/

static void wd_cmd_list(wi_array_t *arguments) {
	wi_string_t		*path;
	
	path = wd_path_argument(WI_ARRAY(arguments, 0));
	
	if(path)
		wd_files_list_path(path, false);
}



/*
	LISTRECURSIVE <path>
*/

static void wd_cmd_listrecursive(wi_array_t *arguments) {
	wi_string_t		*path;
	
	path = wd_path_argument(WI_ARRAY(arguments, 0));
	
	if(path)
		wd_files_list_path(path, true);
}



/*
	ME <cid> <chat>
*/

static void wd_cmd_me(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_chat_t		*chat;
	wd_cid_t		cid;

	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	chat = wd_chats_chat_with_cid(cid);
	
	if(!chat || !wd_chat_contains_user(chat, user)) {
		wd_command_fail(540);
		
		return;
	}

	if(!wd_chat_text_is_accepted(WI_ARRAY(arguments, 1)))
		return;

	wd_chat_broadcast_lines(chat, 301, WI_ARRAY(arguments, 1));
}



/*
	MOVE <path> <path>
*/

static void wd_cmd_move(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_string_t		*frompath, *topath;
	
	if(!wd_user_account(user)->alter_files) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	frompath = wd_visible_path_argument(WI_ARRAY(arguments, 0));
	
	if(!frompath)
		return;
	
	topath = wd_path_argument(WI_ARRAY(arguments, 1));
	
	if(!topath)
		return;
	
	if(wi_is_equal(frompath, WI_STR("/"))) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}

	if(wd_files_move_path(frompath, topath)) {
		wi_log_info(WI_STR("%@ moved \"%@\" to \"%@\""),
			wd_user_identifier(user),
			frompath, topath);
	}
}



/*
	MSG <uid> <message>
*/

static void wd_cmd_msg(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_user_t		*other_user;
	wd_message_t	*message;
	wd_uid_t		uid;

	uid = wi_string_uint32(WI_ARRAY(arguments, 0));
	other_user = wd_users_user_with_uid(uid);

	if(!other_user) {
		wd_reply(512, WI_STR("Client Not Found"));

		return;
	}

	if(!wd_chat_text_is_accepted(WI_ARRAY(arguments, 1)))
		return;

	message = wd_message_with_number(305);
	wd_message_add_field(message, WI_STR("%u"), wd_user_uid(user));
	wd_message_add_text(message, WI_ARRAY(arguments, 1));
	
	wd_sreply_message(other_user, message);
}



/*
	NEWS
*/

static void wd_cmd_news(wi_array_t *arguments) {
	wd_news_reply_news();
}



/*
	NICK <nick>
*/

static void wd_cmd_nick(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_string_t		*nick;

	nick = WI_ARRAY(arguments, 0);

	if(!wi_is_equal(nick, wd_user_nick(user))) {
		wd_user_set_nick(user, nick);

		if(wd_user_state(user) == WD_USER_LOGGED_IN)
			wd_user_broadcast_status(user);
	}
}



/*
	PASS <password>
*/

static void wd_cmd_pass(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_string_t		*ip, *password, *version, *tls = WI_STR("");
	wd_account_t	*account;
	wi_uinteger_t	count = 0;

	if(wd_user_state(user) != WD_USER_GAVE_USER) {
		wd_command_fail(516);
		
		return;
	}
	
	ip = wd_user_ip(user);
	password = WI_ARRAY(arguments, 0);
	
	/* repeated if the account changes meanwhile, also because another login with it converts the password */
	do {
		if(count++ == WD_COMMANDS_LOGIN_CHECKS) {
			wd_refuse_login(user, WI_STR("The account keeps changing"));
			
			return;
		}
		
		account = wd_accounts_read_user_and_group(wd_user_login(user));
		
		if(!wd_logins_check_password(account ? account->password : NULL, password, ip)) {
			wd_refuse_login(user, account ? WI_STR("Wrong password") : WI_STR("No such account"));
			
			return;
		}
		
		if(!wd_accounts_allow_login_from_ip(account, ip)) {
			wd_refuse_login(user, WI_STR("An account that can administer the server needs a password"));
			
			return;
		}
		
		if(!wd_password_is_empty(account->password) && !wd_password_is_hashed(account->password))
			wd_accounts_upgrade_password(account, password);
	} while(!wd_accounts_set_account_for_login(account));
	
	wd_user_set_member(user, wd_account_is_member(account));
	
	version = wd_user_human_readable_version(user);
	
	if(wi_socket_is_legacy(wd_user_socket(user))) {
		tls = wi_string_with_format(WI_STR(" over the outdated %@%s"),
			wi_socket_cipher_version(wd_user_socket(user)),
			wd_accounts_has_admin_privileges(wd_user_account(user)) ? ", the account can administer the server" : "");
	}
	
	if(version) {
		wi_log_info(WI_STR("Login from %@ using %@ succeeded%@"),
			wd_user_identifier(user), version, tls);
	} else {
		wi_log_info(WI_STR("Login from %@ succeeded%@"),
			wd_user_identifier(user), tls);
	}
	
	wd_connections_establish_ip(ip);

	wi_lock_lock(wd_status_lock);
	wd_current_users++;
	wd_total_users++;
	wd_write_status(true);
	wi_lock_unlock(wd_status_lock);

	wd_reply(201, WI_STR("%u"), wd_user_uid(user));
	
	wd_chat_add_user_and_broadcast(wd_public_chat, user);
	wd_chat_reply_topic(wd_public_chat);
}



/* Accounts without a password are shared by people who don't know each other */
static wi_boolean_t wd_account_is_member(wd_account_t *account) {
	return (!wd_password_is_empty(account->password) && !wi_is_equal(account->name, WI_STR("guest")));
}



/* The client can't tell the reasons apart */
static void wd_refuse_login(wd_user_t *user, wi_string_t *reason) {
	wd_reply(510, WI_STR("Login Failed"));
	
	if(wd_logins_ip_is_refused(wd_user_ip(user))) {
		reason = WI_STR("Too many failures");
		wd_user_set_state(user, WD_USER_DISCONNECTED);
	}
	
	wi_log_info(WI_STR("Login from %@ failed: %@"),
		wd_user_identifier(user), reason);
}



/*
	PING
*/

static void wd_cmd_ping(wi_array_t *arguments) {
	wd_reply(202, WI_STR("Pong"));
}



/*
	POST <message>
*/

static void wd_cmd_post(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();

	if(!wd_user_account(user)->post_news) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}

	wd_news_post_news(WI_ARRAY(arguments, 0));
}



/*
	PRIVCHAT
*/

static void wd_cmd_privchat(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_chat_t		*chat;

	if(!wd_chats_user_may_enter_private_chat(user)) {
		wd_reply(500, WI_STR("Command Failed"));

		return;
	}

	chat = wd_chat_private_chat();

	wd_chats_add_chat(chat);
	wd_chat_add_user_and_broadcast(chat, user);

	wd_reply(330, WI_STR("%u"), wd_chat_cid(chat));
}



/*
	PRIVILEGES
*/

static void wd_cmd_privileges(wi_array_t *arguments) {
	wd_accounts_reply_privileges();
}



/*
	PUT <path> <size> <checksum>
*/

static void wd_cmd_put(wi_array_t *arguments) {
	wd_user_t			*user = wd_users_user_for_thread();
	wi_string_t			*path, *realpath, *parentpath;
	wi_file_offset_t	size;
	
	path = wd_path_argument(WI_ARRAY(arguments, 0));

	if(!path)
		return;
	
	if(!wd_transfers_upload_path_is_valid(path)) {
		wd_reply(520, WI_STR("File or Directory Not Found"));

		return;
	}
	
	realpath	= wi_string_by_resolving_aliases_in_path(wd_files_real_path(path));
	parentpath	= wi_string_by_deleting_last_path_component(realpath);

	switch(wd_files_type(parentpath)) {
		case WD_FILE_TYPE_UPLOADS:
		case WD_FILE_TYPE_DROPBOX:
			if(!wd_user_account(user)->upload) {
				wd_reply(516, WI_STR("Permission Denied"));

				return;
			}
			break;

		default:
			if(!wd_user_account(user)->upload_anywhere) {
				wd_reply(516, WI_STR("Permission Denied"));

				return;
			}
			break;
	}

	size = wi_string_uint64(WI_ARRAY(arguments, 1));
	
	wd_transfers_queue_upload(path, size, WI_ARRAY(arguments, 2));
}



/*
	READGROUP <name>
*/

static void wd_cmd_readgroup(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();

	if(!wd_user_account(user)->edit_accounts) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}

	wd_accounts_reply_group_account(WI_ARRAY(arguments, 0));
}



/*
	READUSER <name>
*/

static void wd_cmd_readuser(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();

	if(!wd_user_account(user)->edit_accounts) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}

	wd_accounts_reply_user_account(WI_ARRAY(arguments, 0));
}



/*
	SAY <cid> <message>
*/

static void wd_cmd_say(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_chat_t		*chat;
	wd_cid_t		cid;

	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	chat = wd_chats_chat_with_cid(cid);
	
	if(!chat || !wd_chat_contains_user(chat, user)) {
		wd_command_fail(540);
		
		return;
	}

	if(!wd_chat_text_is_accepted(WI_ARRAY(arguments, 1)))
		return;

	wd_chat_broadcast_lines(chat, 300, WI_ARRAY(arguments, 1));
}



/*
	SEARCH <query>
*/

static void wd_cmd_search(wi_array_t *arguments) {
	wd_files_search(WI_ARRAY(arguments, 0));
}



/*
	STAT <path>
*/

static void wd_cmd_stat(wi_array_t *arguments) {
	wi_string_t		*path;
	
	path = wd_visible_path_argument(WI_ARRAY(arguments, 0));

	if(path)
		wd_files_stat_path(path);
}



/*
	STATUS <status>
*/

static void wd_cmd_status(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_string_t		*status;

	status = WI_ARRAY(arguments, 0);
	
	if(!wi_is_equal(status, wd_user_status(user))) {
		wd_user_set_status(user, status);

		if(wd_user_state(user) == WD_USER_LOGGED_IN)
			wd_user_broadcast_status(user);
	}
}



/*
	TOPIC <cid> <topic>
*/

static void wd_cmd_topic(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_chat_t		*chat;
	wd_cid_t		cid;

	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	chat = wd_chats_chat_with_cid(cid);

	if(!chat) {
		wd_command_fail(540);
		
		return;
	}

	if(chat == wd_public_chat) {
		if(!wd_user_account(user)->set_topic) {
			wd_reply(516, WI_STR("Permission Denied"));

			return;
		}
	} else {
		if(!wd_chat_contains_user(chat, user)) {
			wd_command_fail(540);
			
			return;
		}
	}

	wd_chat_set_topic(chat, wd_topic_with_string(WI_ARRAY(arguments, 1)));

	wd_chat_broadcast_topic(chat);
}



/*
	TYPE <path> <type>
*/

static void wd_cmd_type(wi_array_t *arguments) {
	wd_user_t			*user = wd_users_user_for_thread();
	wi_string_t			*path, *realpath;
	wd_account_t		*account;
	wd_file_type_t		type;
	
	account = wd_user_account(user);

	if(!account->alter_files) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}

	path = wd_visible_path_argument(WI_ARRAY(arguments, 0));
	
	if(!path)
		return;
	
	type = wi_string_uint32(WI_ARRAY(arguments, 1));
	
	if(type < WD_FILE_TYPE_DIR || type > WD_FILE_TYPE_DROPBOX) {
		wd_reply(503, WI_STR("Syntax Error"));
		
		return;
	}
	
	realpath = wi_string_by_resolving_aliases_in_path(wd_files_real_path(path));
	
	/* opening a drop box needs the same privilege as looking into it */
	if(!account->view_dropboxes && wd_files_type(realpath) == WD_FILE_TYPE_DROPBOX) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}

	if(!wd_files_set_type(path, type))
		wd_reply_error();
}



/*
	USER <user>
*/

static void wd_cmd_user(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_string_t		*login;

	if(wd_user_state(user) != WD_USER_SAID_HELLO) {
		wd_command_fail(516);
		
		return;
	}

	login = WI_ARRAY(arguments, 0);
	
	wd_user_set_login(user, login);
	
	if(!wd_user_nick(user))
		wd_user_set_nick(user, login);

	wd_user_set_state(user, WD_USER_GAVE_USER);
}



/*
	USERS
*/

static void wd_cmd_users(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();

	if(!wd_user_account(user)->edit_accounts) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	wd_accounts_reply_user_list();
}



/*
	WHO <cid>
*/

static void wd_cmd_who(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_chat_t		*chat;
	wd_cid_t		cid;

	cid = wi_string_uint32(WI_ARRAY(arguments, 0));
	chat = wd_chats_chat_with_cid(cid);
	
	if(!chat || !wd_chat_contains_user(chat, user)) {
		wd_command_fail(540);
		
		return;
	}

	wd_chat_reply_user_list(chat);
}
