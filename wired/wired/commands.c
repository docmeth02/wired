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

#include <errno.h>
#include <math.h>
#include <string.h>
#include <wired/wired.h>

#include "accounts.h"
#include "attachments.h"
#include "banlist.h"
#include "boards.h"
#include "chats.h"
#include "commands.h"
#include "connections.h"
#include "events.h"
#include "extensions.h"
#include "files.h"
#include "history.h"
#include "logins.h"
#include "main.h"
#include "messages.h"
#include "monitor.h"
#include "newfiles.h"
#include "news.h"
#include "pictures.h"
#include "passwords.h"
#include "pages.h"
#include "profiles.h"
#include "ratelimits.h"
#include "reactions.h"
#include "registration.h"
#include "remotesettings.h"
#include "rights.h"
#include "server.h"
#include "settings.h"
#include "store.h"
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

	/* the capability that it belongs to, if it is one of Wired 1.2 */
	wd_features_t				feature;
};
typedef struct _wd_commands		wd_commands_t;

/* the types of arguments; numbers and paths have checks of their own */
#define WD_ARGUMENT_ANY			'-'
#define WD_ARGUMENT_LINE		'l'
#define WD_ARGUMENT_NAME		'n'
#define WD_ARGUMENT_TOPIC		'o'
#define WD_ARGUMENT_TEXT		't'
#define WD_ARGUMENT_COMMENT		'm'
#define WD_ARGUMENT_CHAT		'c'
#define WD_ARGUMENT_MESSAGE		'p'
#define WD_ARGUMENT_ENTRY		'e'


/* what has entries */
enum _wd_conversation_type {
	WD_CONVERSATION_CHAT,
	WD_CONVERSATION_BOARD,
	WD_CONVERSATION_TOPIC
};
typedef enum _wd_conversation_type	wd_conversation_type_t;

struct _wd_conversation {
	wd_conversation_type_t		type;
	uint64_t					number;
};
typedef struct _wd_conversation	wd_conversation_t;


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
static wi_boolean_t				wd_number_argument(wi_string_t *, uint64_t *);
static wi_boolean_t				wd_boolean_argument(wi_string_t *, uint64_t *);
static wi_boolean_t				wd_conversation_argument(wi_string_t *, wd_conversation_t *);
static wi_string_t *			wd_style_attribute(wi_array_t *, wi_uinteger_t);
static wi_string_t *			wd_pictures_attribute(wi_array_t *, wi_uinteger_t);
static wi_boolean_t				wd_take_pictures(wi_array_t *, wi_uinteger_t, wi_array_t **);
static wi_boolean_t				wd_attachments_are_protected(wi_string_t *);
static wi_boolean_t				wd_line_attribute(wi_array_t *, wi_uinteger_t, const char *, wi_uinteger_t, wi_string_t **);
static wi_boolean_t				wd_flag_attribute(wi_array_t *, wi_uinteger_t, const char *, int *);
static wi_boolean_t				wd_board_attributes(wi_array_t *, wd_boards_changes_t *);
static wi_boolean_t				wd_rights_attribute(wi_array_t **, wi_uinteger_t, wi_string_t **);
static wi_boolean_t				wd_number_attribute(wi_array_t *, wi_uinteger_t, const char *, uint64_t, uint64_t, uint64_t *);
static void						wd_reply_code(uint32_t, wi_uinteger_t);
static wi_boolean_t				wd_command_is_within_limit(wd_ratelimit_t);
static void						wd_group_has_changed(wi_string_t *);
static void						wd_reply_accounts_result(wd_accounts_result_t);
static void						wd_reply_refusal(uint32_t);
static void						wd_refuse_login(wd_user_t *, wi_string_t *, wi_string_t *);
static wi_boolean_t				wd_refuse_banned_user(wd_user_t *);
static void						wd_kick_user(wd_user_t *, wd_user_t *, wi_string_t *);

static void						wd_cmd_applications(wi_array_t *);
static void						wd_cmd_attach(wi_array_t *);
static void						wd_cmd_ban(wi_array_t *);
static void						wd_cmd_banner(wi_array_t *);
static void						wd_cmd_bans(wi_array_t *);
static void						wd_cmd_boards(wi_array_t *);
static void						wd_cmd_broadcast(wi_array_t *);
static void						wd_cmd_clearnews(wi_array_t *);
static void						wd_cmd_client(wi_array_t *);
static void						wd_cmd_codes(wi_array_t *);
static void						wd_cmd_comment(wi_array_t *);
static void						wd_cmd_connects(wi_array_t *);
static void						wd_cmd_createboard(wi_array_t *);
static void						wd_cmd_createcode(wi_array_t *);
static void						wd_cmd_creategroup(wi_array_t *);
static void						wd_cmd_createuser(wi_array_t *);
static void						wd_cmd_decide(wi_array_t *);
static void						wd_cmd_decline(wi_array_t *);
static void						wd_cmd_delete(wi_array_t *);
static void						wd_cmd_deleteboard(wi_array_t *);
static void						wd_cmd_deletecode(wi_array_t *);
static void						wd_cmd_deleteentry(wi_array_t *);
static void						wd_cmd_deletegroup(wi_array_t *);
static void						wd_cmd_deletepage(wi_array_t *);
static void						wd_cmd_deleteuser(wi_array_t *);
static void						wd_cmd_edit(wi_array_t *);
static void						wd_cmd_editboard(wi_array_t *);
static void						wd_cmd_editgroup(wi_array_t *);
static void						wd_cmd_edituser(wi_array_t *);
static void						wd_cmd_entries(wi_array_t *);
static void						wd_cmd_events(wi_array_t *);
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
static void						wd_cmd_liftban(wi_array_t *);
static void						wd_cmd_list(wi_array_t *);
static void						wd_cmd_listrecursive(wi_array_t *);
static void						wd_cmd_markers(wi_array_t *);
static void						wd_cmd_me(wi_array_t *);
static void						wd_cmd_monitor(wi_array_t *);
static void						wd_cmd_move(wi_array_t *);
static void						wd_cmd_msg(wi_array_t *);
static void						wd_cmd_newfiles(wi_array_t *);
static void						wd_cmd_news(wi_array_t *);
static void						wd_cmd_nick(wi_array_t *);
static void						wd_cmd_page(wi_array_t *);
static void						wd_cmd_pages(wi_array_t *);
static void						wd_cmd_pass(wi_array_t *);
static void						wd_cmd_password(wi_array_t *);
static void						wd_cmd_picture(wi_array_t *);
static void						wd_cmd_ping(wi_array_t *);
static void						wd_cmd_post(wi_array_t *);
static void						wd_cmd_privchat(wi_array_t *);
static void						wd_cmd_privileges(wi_array_t *);
static void						wd_cmd_put(wi_array_t *);
static void						wd_cmd_profile(wi_array_t *);
static void						wd_cmd_react(wi_array_t *);
static void						wd_cmd_reactions(wi_array_t *);
static void						wd_cmd_readgroup(wi_array_t *);
static void						wd_cmd_readuser(wi_array_t *);
static void						wd_cmd_register(wi_array_t *);
static void						wd_cmd_say(wi_array_t *);
static void						wd_cmd_search(wi_array_t *);
static void						wd_cmd_seen(wi_array_t *);
static void						wd_cmd_setprofile(wi_array_t *);
static void						wd_cmd_setsettings(wi_array_t *);
static void						wd_cmd_settings(wi_array_t *);
static void						wd_cmd_stat(wi_array_t *);
static void						wd_cmd_status(wi_array_t *);
static void						wd_cmd_topic(wi_array_t *);
static void						wd_cmd_type(wi_array_t *);
static void						wd_cmd_user(wi_array_t *);
static void						wd_cmd_users(wi_array_t *);
static void						wd_cmd_who(wi_array_t *);
static void						wd_cmd_write(wi_array_t *);

static wi_boolean_t				wd_chat_text_is_accepted(wi_string_t *);
static void						wd_chat_say(wi_array_t *, wd_store_entry_type_t);
static void						wd_chat_publish_text(wd_chat_t *, wd_store_entry_type_t, wi_string_t *, wi_string_t *, uint64_t, wi_array_t *);


static _Thread_local wd_tagged_command_t	wd_tagged_command;

static wd_commands_t			wd_commands[] = {
 { "APPLICATIONS",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_applications,	WD_FEATURE_APPLICATIONS },
 { "ATTACH",
   WD_USER_LOGGED_IN,		2,	"--",	true,		wd_cmd_attach,		WD_FEATURE_PICTURES },
 { "BAN",
   WD_USER_LOGGED_IN,		2,	"-t",	true,		wd_cmd_ban },
 { "BANNER",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_banner },
 { "BANS",
   WD_USER_LOGGED_IN,		0,	"",	false,		wd_cmd_bans,		WD_FEATURE_MONITOR },
 { "BOARDS",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_boards,		WD_FEATURE_BOARDS },
 { "BROADCAST",
   WD_USER_LOGGED_IN,		1,	"t",	true,		wd_cmd_broadcast },
 { "CLEARNEWS",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_clearnews },
 { "CLIENT",
   WD_USER_SAID_HELLO,		1,	"l",	true,		wd_cmd_client },
 { "CODES",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_codes,		WD_FEATURE_ACCOUNT },
 { "COMMENT",
   WD_USER_LOGGED_IN,		2,	"-m",	true,		wd_cmd_comment },
 { "CONNECTS",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_connects,	WD_FEATURE_PROFILE },
 { "CREATEBOARD",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_createboard,	WD_FEATURE_BOARDS },
 { "CREATECODE",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_createcode,	WD_FEATURE_ACCOUNT },
 { "CREATEGROUP",
   WD_USER_LOGGED_IN,		1,	"n",	true,		wd_cmd_creategroup },
 { "CREATEUSER",
   WD_USER_LOGGED_IN,		1,	"nln",	true,		wd_cmd_createuser },
 { "DECIDE",
   WD_USER_LOGGED_IN,		2,	"l-",	true,		wd_cmd_decide,		WD_FEATURE_APPLICATIONS },
 { "DECLINE",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_decline },
 { "DELETE",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_delete },
 { "DELETEBOARD",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_deleteboard,	WD_FEATURE_BOARDS },
 { "DELETECODE",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_deletecode,	WD_FEATURE_ACCOUNT },
 { "DELETEENTRY",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_deleteentry,	WD_FEATURE_CHANGE },
 { "DELETEGROUP",
   WD_USER_LOGGED_IN,		1,	"n",	true,		wd_cmd_deletegroup },
 { "DELETEPAGE",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_deletepage,	WD_FEATURE_PAGE },
 { "DELETEUSER",
   WD_USER_LOGGED_IN,		1,	"n",	true,		wd_cmd_deleteuser },
 { "EDIT",
   WD_USER_LOGGED_IN,		2,	"-e",	true,		wd_cmd_edit,		WD_FEATURE_CHANGE },
 { "EDITBOARD",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_editboard,	WD_FEATURE_BOARDS },
 { "EDITGROUP",
   WD_USER_LOGGED_IN,		1,	"n",	true,		wd_cmd_editgroup },
 { "EDITUSER",
   WD_USER_LOGGED_IN,		1,	"nln",	true,		wd_cmd_edituser },
 { "ENTRIES",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_entries,		WD_FEATURE_ENTRIES },
 { "EVENTS",
   WD_USER_LOGGED_IN,		0,	"",	false,		wd_cmd_events,		WD_FEATURE_EVENTS },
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
 { "LIFTBAN",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_liftban,		WD_FEATURE_MONITOR },
 { "LIST",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_list },
 { "LISTRECURSIVE",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_listrecursive },
 { "MARKERS",
   WD_USER_LOGGED_IN,		0,	"",	false,		wd_cmd_markers,		WD_FEATURE_ENTRIES },
 { "ME",
   WD_USER_LOGGED_IN,		2,	"-c",	true,		wd_cmd_me },
 { "MONITOR",
   WD_USER_LOGGED_IN,		0,	"",	false,		wd_cmd_monitor,		WD_FEATURE_MONITOR },
 { "MOVE",
   WD_USER_LOGGED_IN,		2,	"--",	true,		wd_cmd_move },
 { "MSG",
   WD_USER_LOGGED_IN,		2,	"-p",	true,		wd_cmd_msg },
 { "NEWFILES",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_newfiles,		WD_FEATURE_FILES },
 { "NEWS",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_news },
 { "NICK",
   WD_USER_SAID_HELLO,		1,	"n",	true,		wd_cmd_nick },
 { "PAGE",
   WD_USER_LOGGED_IN,		1,	"c",	true,		wd_cmd_page,		WD_FEATURE_PAGE },
 { "PAGES",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_pages,		WD_FEATURE_PAGE },
 { "PASS",
   WD_USER_GAVE_USER,		1,	"l",	true,		wd_cmd_pass },
 { "PASSWORD",
   WD_USER_LOGGED_IN,		2,	"ll",	true,		wd_cmd_password,		WD_FEATURE_ACCOUNT },
 { "PICTURE",
   WD_USER_LOGGED_IN,		1,	"-",	false,		wd_cmd_picture,		WD_FEATURE_PICTURES },
 { "PING",
   WD_USER_CONNECTED,		0,	"",	false,		wd_cmd_ping },
 { "POST",
   WD_USER_LOGGED_IN,		1,	"t",	true,		wd_cmd_post },
 { "PRIVCHAT",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_privchat },
 { "PRIVILEGES",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_privileges },
 { "PROFILE",
   WD_USER_LOGGED_IN,		1,	"n",	true,		wd_cmd_profile,		WD_FEATURE_PROFILE },
 { "PUT",
   WD_USER_LOGGED_IN,		3,	"--l",	true,		wd_cmd_put },
 { "REACT",
   WD_USER_LOGGED_IN,		3,	"---",	true,		wd_cmd_react,		WD_FEATURE_REPLIES },
 { "REACTIONS",
   WD_USER_LOGGED_IN,		1,	"-",	true,		wd_cmd_reactions,	WD_FEATURE_REPLIES },
 { "READGROUP",
   WD_USER_LOGGED_IN,		1,	"n",	true,		wd_cmd_readgroup },
 { "READUSER",
   WD_USER_LOGGED_IN,		1,	"n",	true,		wd_cmd_readuser },
 { "REGISTER",
   WD_USER_SAID_HELLO,		2,	"ll",	true,		wd_cmd_register,		WD_FEATURE_ACCOUNT },
 { "SAY",
   WD_USER_LOGGED_IN,		2,	"-p",	true,		wd_cmd_say },
 { "SEARCH",
   WD_USER_LOGGED_IN,		1,	"l",	true,		wd_cmd_search },
 { "SEEN",
   WD_USER_LOGGED_IN,		2,	"--",	false,		wd_cmd_seen,		WD_FEATURE_ENTRIES },
 { "SETPROFILE",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_setprofile,	WD_FEATURE_PROFILE },
 { "SETSETTINGS",
   WD_USER_LOGGED_IN,		0,	"",	true,		wd_cmd_setsettings,	WD_FEATURE_SETTINGS },
 { "SETTINGS",
   WD_USER_LOGGED_IN,		0,	"",	false,		wd_cmd_settings,	WD_FEATURE_SETTINGS },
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
 { "WRITE",
   WD_USER_LOGGED_IN,		2,	"-p",	true,		wd_cmd_write,		WD_FEATURE_BOARDS },
};


void wd_command_loop_for_user(wd_user_t *user) {
	wi_pool_t			*pool;
	wd_input_t			*input;
	wi_string_t			*string;
	wd_user_state_t		state;
	
	pool = wi_pool_init(wi_pool_alloc());
	input = wi_retain(wd_input_with_socket(wd_user_socket(user)));

	while((state = wd_user_state(user)) <= WD_USER_LOGGED_IN) {
		if(state < WD_USER_LOGGED_IN && wd_user_login_duration(user) > wd_settings->logintimeout) {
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
	wd_features_t	features = wd_user_features(user);
	
	/* only possible in an extended session */
	if(!wi_string_is_utf8(buffer)) {
		wd_reply(503, WI_STR("Syntax Error"));
		
		return;
	}
	
	wi_parse_wired_command(buffer, &command, &arguments);

	index = wd_command_index(command);

	if(index == WI_NOT_FOUND || (wd_commands[index].feature & ~features)) {
		wd_reply(501, WI_STR("Command Not Recognized"));

		return;
	}
	
	/* only a 211 can end the answer */
	if(wd_commands[index].feature && !wd_command_tag()) {
		wd_reply(503, WI_STR("Syntax Error"));
		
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
	
	if((features & WD_FEATURE_EXTENDED) && !wd_command_arguments_are_valid(wd_commands[index].types, arguments)) {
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
			
			case WD_ARGUMENT_COMMENT:
				valid = (length <= WD_TEXT_LIMIT && wd_text_is_valid(argument, true));
				break;
			
			/* must have something to say, unless there are pictures; those of an entry are only known later */
			case WD_ARGUMENT_CHAT:
			case WD_ARGUMENT_MESSAGE:
			case WD_ARGUMENT_ENTRY:
				if(length == 0 && (types[i] == WD_ARGUMENT_ENTRY || (types[i] == WD_ARGUMENT_MESSAGE && wd_pictures_attribute(arguments, i + 1))))
					break;
				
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



/* Returns false after a reply with an error, like the functions below */
static wi_boolean_t wd_number_argument(wi_string_t *argument, uint64_t *number) {
	if(wd_text_parse_number(wi_string_cstring(argument), INT64_MAX, number))
		return true;
	
	wd_command_fail(503);
	
	return false;
}



static wi_boolean_t wd_boolean_argument(wi_string_t *argument, uint64_t *number) {
	if(!wd_number_argument(argument, number))
		return false;
	
	if(*number <= 1)
		return true;
	
	wd_command_fail(503);
	
	return false;
}



/* Whether the conversation exists is found out later, except that private chats have no entries, and boards don't exist for
   sessions that don't know them */
static wi_boolean_t wd_conversation_argument(wi_string_t *argument, wd_conversation_t *conversation) {
	const char		*string = wi_string_cstring(argument);
	uint32_t		code = 540;
	
	if(strcmp(string, WD_HISTORY_CHAT) == 0) {
		conversation->type = WD_CONVERSATION_CHAT;
		
		return true;
	}
	
	if(*string == '\0' || !strchr("cbt", *string) || !wd_text_parse_number(string + 1, INT64_MAX, &conversation->number)) {
		code = 503;
	}
	else if(*string != 'c' && (wd_user_features(wd_users_user_for_thread()) & WD_FEATURE_BOARDS)) {
		conversation->type = (*string == 'b') ? WD_CONVERSATION_BOARD : WD_CONVERSATION_TOPIC;
		
		return true;
	}
	
	wd_command_fail(code);
	
	return false;
}



/* Returns the value of the attribute, or NULL. The index is the one of the first field that can be an attribute. */
wi_string_t * wd_command_attribute(wi_array_t *arguments, wi_uinteger_t index, const char *key) {
	wi_string_t		*argument;
	size_t			length = strlen(key);
	
	for(; index < wi_array_count(arguments); index++) {
		argument = WI_ARRAY(arguments, index);
		
		if(strncmp(wi_string_cstring(argument), key, length) == 0 && wi_string_cstring(argument)[length] == '=')
			return wi_string_substring_from_index(argument, length + 1);
	}
	
	return NULL;
}



/* Returns NULL if there is no formatting, or if the session can't send any */
static wi_string_t * wd_style_attribute(wi_array_t *arguments, wi_uinteger_t index) {
	wi_string_t		*style;
	
	if(!(wd_user_features(wd_users_user_for_thread()) & WD_FEATURE_STYLE))
		return NULL;
	
	style = wd_command_attribute(arguments, index, "style");
	
	return (style && wi_string_length(style) > 0) ? style : NULL;
}



/* The numbers of pictures, or NULL if there are none, or if the session can't send any */
static wi_string_t * wd_pictures_attribute(wi_array_t *arguments, wi_uinteger_t index) {
	if(!(wd_user_features(wd_users_user_for_thread()) & WD_FEATURE_PICTURES))
		return NULL;
	
	return wd_command_attribute(arguments, index, "pictures");
}



/* NULL if there is no such attribute. Returns false after a reply with an error, like the functions below. */
static wi_boolean_t wd_line_attribute(wi_array_t *arguments, wi_uinteger_t index, const char *key, wi_uinteger_t limit, wi_string_t **line) {
	*line = wd_command_attribute(arguments, index, key);
	
	if(!*line || (wi_string_length(*line) <= limit && wd_text_is_valid(*line, false)))
		return true;
	
	wd_command_fail(542);
	
	return false;
}



/* The flag stays as it is if there is no such attribute */
static wi_boolean_t wd_flag_attribute(wi_array_t *arguments, wi_uinteger_t index, const char *key, int *flag) {
	uint64_t		number = *flag;
	
	if(!wd_number_attribute(arguments, index, key, 0, 1, &number))
		return false;
	
	*flag = number;
	
	return true;
}



/* All that new boards can have, too */
static wi_boolean_t wd_board_attributes(wi_array_t *arguments, wd_boards_changes_t *changes) {
	uint64_t		position = changes->position;
	
	if(!wd_line_attribute(arguments, 1, "about", WD_BOARDS_ABOUT_LIMIT, &changes->about) ||
	   !wd_flag_attribute(arguments, 1, "closed", &changes->closed) ||
	   !wd_flag_attribute(arguments, 1, "bulletin", &changes->bulletin) ||
	   !wd_number_attribute(arguments, 1, "position", 0, WD_BOARDS_MAX_POSITION, &position))
		return false;
	
	changes->position	= position;
	changes->access		= wd_command_attribute(arguments, 1, "access");
	
	return true;
}



/* Of a command for an account. Sessions that know rights end the fields before them, as described for the protocol, so that
   nothing that follows is taken for the folder which old programs can add. Without the attribute, the changes are NULL. */
static wi_boolean_t wd_rights_attribute(wi_array_t **arguments, wi_uinteger_t fields, wi_string_t **changes) {
	*changes = NULL;
	
	if(!(wd_user_features(wd_users_user_for_thread()) & WD_FEATURE_RIGHTS) || wi_array_count(*arguments) <= fields)
		return true;
	
	*changes	= wd_command_attribute(*arguments, fields, "rights");
	*arguments	= wi_array_subarray_with_range(*arguments, wi_make_range(0, fields));
	
	if(*changes && !wd_rights_changes_are_valid(*changes)) {
		wd_reply(542, WI_STR("Content Refused"));
		
		return false;
	}
	
	return true;
}



/* The number stays as it is if there is no such attribute */
static wi_boolean_t wd_number_attribute(wi_array_t *arguments, wi_uinteger_t index, const char *key, uint64_t min, uint64_t max, uint64_t *number) {
	wi_string_t		*value;
	uint64_t		result;
	
	value = wd_command_attribute(arguments, index, key);
	
	if(!value)
		return true;
	
	if(!wd_text_parse_number(wi_string_cstring(value), INT64_MAX, &result) || result < min || result > max) {
		wd_reply(542, WI_STR("Content Refused"));
		
		return false;
	}
	
	*number = result;
	
	return true;
}



/* Of a command that only extended sessions have; 0 is no error. The seconds are 0 if they are not known. */
static void wd_reply_code(uint32_t code, wi_uinteger_t retry) {
	if(code == 0)
		return;
	
	wd_command_fail(code);
	
	if(code == 541 && retry > 0)
		wd_message_add_attribute(wd_command_result(), WD_FEATURE_EXTENDED, WI_STR("retry=%u"), retry);
}



static wi_boolean_t wd_command_is_within_limit(wd_ratelimit_t limit) {
	wi_uinteger_t	retry;
	
	if(wd_ratelimits_count(limit, wd_users_user_for_thread(), &retry))
		return true;
	
	wd_reply_code(541, retry);
	
	return false;
}



/* What the user may not send, or nobody */
static void wd_reply_refusal(uint32_t code) {
	switch(code) {
		case 500:	wd_reply(code, WI_STR("Command Failed")); break;
		case 516:	wd_reply(code, WI_STR("Permission Denied")); break;
		case 540:	wd_reply(code, WI_STR("Not Found")); break;
		default:	wd_reply(code, WI_STR("Content Refused")); break;
	}
}



/* Those that a message is sent with, or NULL if there are none. After that, they must be used or given back. Returns false after
   a reply with an error, like the next function. */
static wi_boolean_t wd_take_pictures(wi_array_t *arguments, wi_uinteger_t index, wi_array_t **pictures) {
	wi_string_t		*string;
	uint32_t		code;
	
	*pictures	= NULL;
	string		= wd_pictures_attribute(arguments, index);
	
	if(!string)
		return true;
	
	code = wd_pictures_take(string, pictures);
	
	if(code == 0)
		return true;
	
	wd_reply_refusal(code);
	
	return false;
}



/* Only the server changes the folder with public pictures */
static wi_boolean_t wd_attachments_are_protected(wi_string_t *realpath) {
	if(!wd_attachments_contain_path(realpath, true))
		return false;
	
	wd_reply(516, WI_STR("Permission Denied"));
	
	return true;
}



/* Users can only register while the group for new accounts exists */
static void wd_group_has_changed(wi_string_t *name) {
	if(wi_is_equal(name, wd_settings->newaccountsgroup))
		wd_extensions_announce_parameters();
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
	APPLICATIONS
*/

static void wd_cmd_applications(wi_array_t *arguments) {
	wd_reply_code(wd_registration_reply_applications(wd_users_user_for_thread()), 0);
}



/* Others have to receive it, so it must not be as long as a command may be */
static wi_boolean_t wd_chat_text_is_accepted(wi_string_t *text) {
	if(wi_string_length(text) <= WD_TEXT_LIMIT)
		return true;
	
	wd_reply(500, WI_STR("Command Failed"));
	
	return false;
}



/* For "SAY" and "ME": what a session that knows entries sends stays together, as only such ones can have formatting. For all
   others, each line that is not empty is a message of its own. */
static void wd_chat_say(wi_array_t *arguments, wd_store_entry_type_t type) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_chat_t		*chat;
	wi_array_t		*lines, *pictures = NULL;
	wi_string_t		*text = WI_ARRAY(arguments, 1);
	uint64_t		reply = 0;
	wi_uinteger_t	i, count;
	
	chat = wd_chats_chat_with_cid(wi_string_uint32(WI_ARRAY(arguments, 0)));
	
	if(!chat || !wd_chat_contains_user(chat, user)) {
		wd_command_fail(540);
		
		return;
	}
	
	if(!wd_chat_text_is_accepted(text))
		return;
	
	if(wd_user_features(user) & WD_FEATURE_ENTRIES) {
		if(wd_text_count_lines(text) > WD_HISTORY_LINES)
			wd_reply(542, WI_STR("Content Refused"));
		else if((!(wd_user_features(user) & WD_FEATURE_REPLIES) || wd_number_attribute(arguments, 2, "reply", 1, INT64_MAX, &reply)) &&
				(type != WD_STORE_SAY || wd_take_pictures(arguments, 2, &pictures)))
			wd_chat_publish_text(chat, type, text, wd_style_attribute(arguments, 2), reply, pictures);
		
		return;
	}
	
	lines = wi_string_components_separated_by_string(text, WI_STR("\n\r"));
	count = wi_array_count(lines);
	
	for(i = 0; i < count; i++) {
		if(wi_string_length(WI_ARRAY(lines, i)) > 0)
			wd_chat_publish_text(chat, type, WI_ARRAY(lines, i), NULL, 0, NULL);
	}
}



/* What is said in the public chat becomes an entry in the same step in which all others get it. If this is not possible,
   they get it without a number. */
static void wd_chat_publish_text(wd_chat_t *chat, wd_store_entry_type_t type, wi_string_t *text, wi_string_t *style, uint64_t reply, wi_array_t *pictures) {
	wd_user_t			*user = wd_users_user_for_thread();
	wd_store_entry_t	*entry;
	wd_message_t		*message;
	wd_store_result_t	result;
	uint32_t			code;
	wi_boolean_t		stored = false;
	
	if(chat == wd_public_chat)
		wd_pictures_add_files(pictures);
	
	message = wd_message_with_number((type == WD_STORE_SAY) ? 300 : 301);
	wd_message_add_field(message, WI_STR("%u"), wd_chat_cid(chat));
	wd_message_add_field(message, WI_STR("%u"), wd_user_uid(user));
	wd_message_add_lines(message, text);
	wd_message_add_style(message, style);
	wd_pictures_add_to_message(message, pictures);
	
	wd_server_lock_publishing();
	
	/* the account may just have been deleted, and its entries with it */
	if(wd_user_state(user) != WD_USER_LOGGED_IN) {
		wd_server_unlock_publishing();
		wd_pictures_give_back(pictures);
		wd_command_fail(516);
		
		return;
	}
	
	code = wd_user_check_style(user, style, text);
	
	if(code == 0 && reply > 0)
		code = (chat == wd_public_chat) ? wd_history_check_reply(reply) : 540;
	
	entry			= wd_history_entry(type, text, style);
	entry->reply	= reply;
	entry->pictures	= wi_retain(pictures);
	
	if(code == 0 && chat == wd_public_chat) {
		result = wd_store_add_entry(entry);
		stored = (result == WD_STORE_DONE);
		
		/* others would not see what it answers */
		if(result == WD_STORE_FAILED && reply > 0)
			code = 500;
	}
	
	if(code != 0) {
		wd_server_unlock_publishing();
		wd_pictures_give_back(pictures);
		wd_reply_refusal(code);
		
		return;
	}
	
	if(entry->is_stored)
		wd_pictures_were_stored(pictures);
	else
		wd_pictures_were_delivered(pictures, wd_chat_users(chat), (chat == wd_public_chat) ? 0 : wd_chat_cid(chat));
	
	if(stored)
		wd_message_add_attribute(message, WD_FEATURE_ENTRIES, WI_STR("id=%llu"), entry->number);
	
	wd_message_add_attribute(message, WD_FEATURE_ENTRIES, WI_STR("time=%@"), wi_time_interval_rfc3339_string(entry->time));
	
	if(entry->reply > 0)
		wd_message_add_attribute(message, WD_FEATURE_REPLIES, WI_STR("reply=%llu"), entry->reply);
	
	wd_publish_message(chat, message);
	
	wd_server_unlock_publishing();
	
	if(stored && wd_command_result() && (wd_user_features(user) & WD_FEATURE_ENTRIES))
		wd_message_add_attribute(wd_command_result(), WD_FEATURE_ENTRIES, WI_STR("id=%llu"), entry->number);
}



#pragma mark -

/*
	ATTACH <name> <size>
*/

static void wd_cmd_attach(wi_array_t *arguments) {
	uint64_t		size;
	wi_uinteger_t	retry;
	uint32_t		code;
	
	if(!wd_number_argument(WI_ARRAY(arguments, 1), &size))
		return;
	
	code = wd_pictures_attach(WI_ARRAY(arguments, 0), size, &retry);
	
	wd_reply_code(code, retry);
}



/*
	BAN <uid> <reason>
*/

/* Everybody sees the same as after a "KICK" */
static void wd_kick_user(wd_user_t *user, wd_user_t *other_user, wi_string_t *reason) {
	wd_store_event_t	*event;
	
	wd_broadcast(wd_public_chat, 306, WI_STR("%u%c%u%c%#@"),
				 wd_user_uid(other_user),	WD_FIELD_SEPARATOR,
				 wd_user_uid(user),			WD_FIELD_SEPARATOR,
				 reason);
	
	event = wd_events_event("user-kicked", user);
	wd_events_set_user(event, wd_user_login(other_user), wd_user_nick(other_user));
	wd_events_set_ip(event, wd_user_ip(other_user));
	wd_events_set_text(event, reason);
	wd_events_add(event);
	
	wd_user_set_state(other_user, WD_USER_DISCONNECTED);
}



/* At the login as well, since a ban can be newer than the connection. Returns whether the user was refused. */
static wi_boolean_t wd_refuse_banned_user(wd_user_t *user) {
	wi_string_t		*ip = wd_user_ip(user);
	
	if(!wd_banlist_ip_is_banned(ip))
		return false;
	
	wd_reply(511, WI_STR("Banned"));
	wi_log_info(WI_STR("Connection from %@ denied, host is banned"), ip);
	
	wd_user_set_state(user, WD_USER_DISCONNECTED);
	
	return true;
}



static void wd_cmd_ban(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_user_t		*other_user;
	wd_uid_t		uid;
	wi_boolean_t	is_own_client;
	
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

	/* all can have the same address behind a proxy, and nobody could connect any more to lift the ban */
	is_own_client = wi_is_equal(wd_connections_client_for_ip(wd_user_ip(other_user)), wd_connections_client_for_ip(wd_user_ip(user)));
	
	if(wd_command_result())
		wd_message_add_attribute(wd_command_result(), WD_FEATURE_MONITOR, WI_STR("banned=%u"), !is_own_client);
	
	if(is_own_client) {
		wi_log_info(WI_STR("%@ kicked %@, who can't be banned because both have the same address"),
			wd_user_identifier(user), wd_user_identifier(other_user));
		
		wd_kick_user(user, other_user, WI_ARRAY(arguments, 1));
		
		return;
	}
	
	wd_broadcast(wd_public_chat, 307, WI_STR("%u%c%u%c%#@"),
				 wd_user_uid(other_user),	WD_FIELD_SEPARATOR,
				 wd_user_uid(user),			WD_FIELD_SEPARATOR,
				 WI_ARRAY(arguments, 1));

	wi_log_info(WI_STR("%@ banned %@"),
		wd_user_identifier(user),
		wd_user_identifier(other_user));

	wd_banlist_ban_user(user, other_user, WI_ARRAY(arguments, 1));

	wd_user_set_state(other_user, WD_USER_DISCONNECTED);
}



/*
	BANNER
*/

static void wd_cmd_banner(wi_array_t *arguments) {
	wd_reply(203, WI_STR("%#@"), wd_server_banner());
}




/*
	BANS
*/

static void wd_cmd_bans(wi_array_t *arguments) {
	if(wd_command_is_within_limit(WD_RATELIMIT_ADMINISTRATION))
		wd_reply_code(wd_banlist_reply(), 0);
}



/*
	BOARDS
*/

static void wd_cmd_boards(wi_array_t *arguments) {
	wd_reply_code(wd_boards_reply_boards(), 0);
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
	CODES
*/

static void wd_cmd_codes(wi_array_t *arguments) {
	wd_reply_code(wd_registration_reply_codes(wd_users_user_for_thread()), 0);
}



/*
	COMMENT <path> <comment>
*/

static void wd_cmd_comment(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_string_t		*path, *realpath, *comment;
	
	if(!wd_user_account(user)->alter_files) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	path = wd_visible_path_argument(WI_ARRAY(arguments, 0));
	
	if(!path)
		return;
	
	realpath = wi_string_by_resolving_aliases_in_path(wd_files_real_path(path));
	
	if(wd_attachments_are_protected(realpath))
		return;
	
	/* only the file system knows how long a name can be */
	if(!wi_fs_lstat_path(realpath, NULL) && wi_error_code() == ENAMETOOLONG) {
		wd_reply(520, WI_STR("File or Directory Not Found"));
		
		return;
	}
	
	/* with a longer one, clients would drop the answer to STAT. Those of Wired 1.1 know no error for it. */
	comment = wd_text_by_cutting(WI_ARRAY(arguments, 1), WD_TEXT_LIMIT);
	
	/* it also succeeds for a file that does not exist */
	if(!wd_files_set_comment(path, comment))
		wd_reply(500, WI_STR("Command Failed"));
	else if(wi_fs_path_exists(realpath, NULL))
		wd_events_add_with_paths("file-changed", path, NULL);
}



/*
	CONNECTS
*/

static void wd_cmd_connects(wi_array_t *arguments) {
	uint64_t		limit = 50;
	
	if(!wd_number_attribute(arguments, 0, "limit", 1, WD_PROFILES_MAX_CONNECTS, &limit) || !wd_command_is_within_limit(WD_RATELIMIT_ENTRIES))
		return;
	
	wd_reply_code(wd_profiles_reply_connects(limit), 0);
}



/*
	CREATEBOARD <name> [about=<text>] [closed=<0|1>] [access=<...>] [bulletin=<0|1>] [position=<number>]
*/

static void wd_cmd_createboard(wi_array_t *arguments) {
	wd_boards_changes_t		changes = wd_boards_no_changes;
	uint64_t				number;
	uint32_t				code;
	
	changes.name = WI_ARRAY(arguments, 0);
	
	if(!wd_board_attributes(arguments, &changes))
		return;
	
	code = wd_boards_create(&changes, &number);
	
	if(code == 0) {
		wi_log_info(WI_STR("%@ created the board \"%@\""),
			wd_user_identifier(wd_users_user_for_thread()),
			changes.name);
		
		wd_message_add_attribute(wd_command_result(), WD_FEATURE_BOARDS, WI_STR("id=%llu"), number);
	}
	
	wd_reply_code(code, 0);
}



/*
	CREATECODE [expires=<date>] [note=<text>]
*/

static void wd_cmd_createcode(wi_array_t *arguments) {
	wi_uinteger_t	retry = 0;
	uint32_t		code;
	
	code = wd_registration_reply_new_code(wd_users_user_for_thread(), wd_command_attribute(arguments, 0, "expires"), wd_command_attribute(arguments, 0, "note"), &retry);
	
	wd_reply_code(code, retry);
}



/*
	CREATEGROUP <...>
*/

static void wd_cmd_creategroup(wi_array_t *arguments) {
	wd_user_t				*user = wd_users_user_for_thread();
	wd_account_t			*account;
	wi_string_t				*rights;
	wd_accounts_result_t	result;

	if(!wd_user_account(user)->create_accounts) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	if(!wd_rights_attribute(&arguments, WD_ACCOUNT_GROUP_FIELDS, &rights))
		return;
	
	account = wi_autorelease(wd_account_init_group_with_array(wd_account_alloc(), arguments));
	
	result = wd_accounts_create_group(account, rights);
	
	if(result == WD_ACCOUNTS_OK) {
		wi_log_info(WI_STR("%@ created the group \"%@\""),
			wd_user_identifier(user),
			account->name);
		
		wd_events_add_with_subject("group-created", account->name);
		
		wd_group_has_changed(account->name);
	}
	
	wd_reply_accounts_result(result);
}



/*
	CREATEUSER <...>
*/

static void wd_cmd_createuser(wi_array_t *arguments) {
	wd_user_t				*user = wd_users_user_for_thread();
	wd_account_t			*account;
	wi_string_t				*rights;
	wd_accounts_result_t	result;

	if(!wd_user_account(user)->create_accounts) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	if(!wd_rights_attribute(&arguments, WD_ACCOUNT_USER_FIELDS, &rights))
		return;
	
	account = wi_autorelease(wd_account_init_user_with_array(wd_account_alloc(), arguments));
	
	result = wd_accounts_create_user(account, rights);
	
	if(result == WD_ACCOUNTS_OK) {
		wi_log_info(WI_STR("%@ created the user \"%@\""),
			wd_user_identifier(user),
			account->name);
		
		wd_events_add_with_user("user-created", account->name);
	}
	
	wd_reply_accounts_result(result);
}



/*
	DECIDE <login> <approve>
*/

static void wd_cmd_decide(wi_array_t *arguments) {
	uint64_t		approve;
	
	if(!wd_boolean_argument(WI_ARRAY(arguments, 1), &approve))
		return;
	
	wd_reply_code(wd_registration_decide(wd_users_user_for_thread(), WI_ARRAY(arguments, 0), approve), 0);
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
	wi_string_t		*path, *realpath;
	wi_boolean_t	has_attachments;
	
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
	
	realpath = wd_files_real_path(path);
	
	if(!wd_attachments_allow_deletion(realpath)) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	has_attachments = wd_attachments_contain_path(realpath, false);
	
	if(wd_files_delete_path(path)) {
		if(has_attachments)
			wd_pictures_files_were_deleted();
		
		wi_log_info(WI_STR("%@ deleted \"%@\""),
			wd_user_identifier(user),
			path);
		
		wd_events_add_with_paths("file-deleted", path, NULL);
	}
}



/*
	DELETEBOARD <board>
*/

static void wd_cmd_deleteboard(wi_array_t *arguments) {
	uint64_t	number;
	uint32_t	code;
	
	if(!wd_number_argument(WI_ARRAY(arguments, 0), &number))
		return;
	
	code = wd_boards_delete(number);
	
	if(code == 0)
		wi_log_info(WI_STR("%@ deleted board %llu"), wd_user_identifier(wd_users_user_for_thread()), number);
	
	wd_reply_code(code, 0);
}



/*
	DELETECODE <id>
*/

static void wd_cmd_deletecode(wi_array_t *arguments) {
	uint64_t	number;
	
	if(wd_number_argument(WI_ARRAY(arguments, 0), &number))
		wd_reply_code(wd_registration_delete_code(wd_users_user_for_thread(), number), 0);
}



/*
	DELETEENTRY <id> [tree=<0|1>]
*/

static void wd_cmd_deleteentry(wi_array_t *arguments) {
	uint64_t		number, tree = 0;
	uint32_t		code;
	
	if(!wd_number_argument(WI_ARRAY(arguments, 0), &number) ||
	   !wd_number_attribute(arguments, 1, "tree", 0, 1, &tree) ||
	   !wd_command_is_within_limit(WD_RATELIMIT_CHANGES))
		return;
	
	/* only a topic on a board has one */
	if(!(wd_user_features(wd_users_user_for_thread()) & WD_FEATURE_BOARDS) || !wd_boards_delete_entry(number, tree, &code))
		code = tree ? 540 : wd_history_delete_entry(number);
	
	wd_pictures_clean_up();
	
	wd_reply_code(code, 0);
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
		
		wd_events_add_with_subject("group-deleted", name);
		
		wd_group_has_changed(name);
	}
	
	wd_reply_accounts_result(result);
}



/*
	DELETEPAGE <id>
*/

static void wd_cmd_deletepage(wi_array_t *arguments) {
	uint64_t	number;
	
	if(wd_number_argument(WI_ARRAY(arguments, 0), &number))
		wd_reply_code(wd_pages_delete_page(wd_users_user_for_thread(), number), 0);
}



/*
	DELETEUSER <name>
*/

static void wd_cmd_deleteuser(wi_array_t *arguments) {
	wd_user_t				*user = wd_users_user_for_thread();
	wi_string_t				*name;
	wd_store_event_t		*event;
	uint64_t				entries = 0;
	wd_accounts_result_t	result;

	if((wd_user_features(user) & WD_FEATURE_CHANGE) && !wd_number_attribute(arguments, 1, "entries", 0, 1, &entries))
		return;
	
	if(!wd_user_account(user)->delete_accounts || (entries && !(wd_user_rights(user) & WD_RIGHT_MODERATE))) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	name = WI_ARRAY(arguments, 0);
	result = wd_accounts_delete_user(name, entries);

	if(result == WD_ACCOUNTS_OK) {
		wi_log_info(WI_STR("%@ deleted the user \"%@\"%s"),
			wd_user_identifier(user),
			name,
			entries ? " and all that was written with this account" : "");
		
		event = wd_events_event("user-deleted", user);
		event->flag = (entries != 0);
		wd_events_set_user(event, name, NULL);
		wd_events_add(event);
	}
	
	wd_reply_accounts_result(result);
}



/*
	EDIT <id> <text> [title=<title>]
*/

static void wd_cmd_edit(wi_array_t *arguments) {
	wi_string_t		*text = WI_ARRAY(arguments, 1), *style, *title = NULL;
	uint64_t		number;
	uint32_t		code;
	wi_boolean_t	boards;
	
	boards = ((wd_user_features(wd_users_user_for_thread()) & WD_FEATURE_BOARDS) != 0);
	
	if(!wd_number_argument(WI_ARRAY(arguments, 0), &number) ||
	   (boards && !wd_line_attribute(arguments, 2, "title", WD_BOARDS_TITLE_LIMIT, &title)))
		return;
	
	if(!wd_command_is_within_limit(WD_RATELIMIT_CHANGES))
		return;
	
	style = wd_style_attribute(arguments, 2);
	
	if(!boards || !wd_boards_edit_entry(number, text, style, title, &code))
		code = (wd_text_count_lines(text) > WD_HISTORY_LINES) ? 542 : wd_history_edit_entry(number, text, style);
	
	wd_reply_code(code, 0);
}



/*
	EDITBOARD <board> [name=<name>] [news=<0|1>] [...]
*/

static void wd_cmd_editboard(wi_array_t *arguments) {
	wd_boards_changes_t		changes = wd_boards_no_changes;
	uint64_t				number;
	uint32_t				code;
	
	if(!wd_number_argument(WI_ARRAY(arguments, 0), &number))
		return;
	
	changes.name = wd_command_attribute(arguments, 1, "name");
	
	if(!wd_flag_attribute(arguments, 1, "news", &changes.news) || !wd_board_attributes(arguments, &changes))
		return;
	
	code = wd_boards_edit(number, &changes);
	
	if(code == 0)
		wi_log_info(WI_STR("%@ changed board %llu"), wd_user_identifier(wd_users_user_for_thread()), number);
	
	wd_reply_code(code, 0);
}



/*
	EDITGROUP <...>
*/

static void wd_cmd_editgroup(wi_array_t *arguments) {
	wd_user_t				*user = wd_users_user_for_thread();
	wd_account_t			*account;
	wd_store_event_t		*event;
	wi_string_t				*rights, *differences;
	wd_accounts_result_t	result;

	if(!wd_user_account(user)->edit_accounts) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	if(!wd_rights_attribute(&arguments, WD_ACCOUNT_GROUP_FIELDS, &rights))
		return;
	
	account = wi_autorelease(wd_account_init_group_with_array(wd_account_alloc(), arguments));
	
	result = wd_accounts_edit_group(account, rights, &differences);
	
	if(result == WD_ACCOUNTS_OK) {
		wi_log_info(WI_STR("%@ modified the group \"%@\""),
			wd_user_identifier(user),
			account->name);
		
		if(wi_string_length(differences) > 0) {
			event = wd_events_event("group-changed", user);
			wd_events_set_subject(event, account->name);
			event->text = wi_retain(differences);
			wd_events_add(event);
		}
	}
	
	wd_reply_accounts_result(result);
}



/*
	EDITUSER <...>
*/

static void wd_cmd_edituser(wi_array_t *arguments) {
	wd_user_t				*user = wd_users_user_for_thread();
	wd_account_t			*account;
	wd_store_event_t		*event;
	wi_string_t				*rights, *differences;
	wd_accounts_result_t	result;

	if(!wd_user_account(user)->edit_accounts) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	if(!wd_rights_attribute(&arguments, WD_ACCOUNT_USER_FIELDS, &rights))
		return;
	
	account = wi_autorelease(wd_account_init_user_with_array(wd_account_alloc(), arguments));
	
	result = wd_accounts_edit_user(account, rights, &differences);
	
	if(result == WD_ACCOUNTS_OK) {
		wi_log_info(WI_STR("%@ modified the user \"%@\""),
			wd_user_identifier(user),
			account->name);
		
		if(wi_string_length(differences) > 0) {
			event = wd_events_event("user-changed", user);
			wd_events_set_user(event, account->name, NULL);
			event->text = wi_retain(differences);
			wd_events_add(event);
		}
	}
	
	wd_reply_accounts_result(result);
}



/*
	ENTRIES <conversation> [after=<id>] [before=<id>] [limit=<count>] [sort=last]
*/

static void wd_cmd_entries(wi_array_t *arguments) {
	wd_conversation_t	conversation;
	wi_string_t			*sort;
	uint64_t			after = 0, before = INT64_MAX, limit = WD_HISTORY_LIMIT;
	uint32_t			code = 0;
	wi_boolean_t		from_start, more = false;
	
	if(!wd_conversation_argument(WI_ARRAY(arguments, 0), &conversation) ||
	   !wd_number_attribute(arguments, 1, "after", 0, INT64_MAX, &after) ||
	   !wd_number_attribute(arguments, 1, "before", 0, INT64_MAX, &before) ||
	   !wd_number_attribute(arguments, 1, "limit", 1, WD_HISTORY_MAX_LIMIT, &limit))
		return;
	
	from_start	= (wd_command_attribute(arguments, 1, "after") != NULL);
	sort		= wd_command_attribute(arguments, 1, "sort");
	
	if(sort && (conversation.type != WD_CONVERSATION_BOARD || !wi_is_equal(sort, WI_STR("last")))) {
		wd_command_fail(542);
		
		return;
	}
	
	if(!wd_command_is_within_limit(WD_RATELIMIT_ENTRIES))
		return;
	
	switch(conversation.type) {
		case WD_CONVERSATION_CHAT:
			code = wd_history_reply_entries(after, before, limit, from_start, &more);
			break;
		
		case WD_CONVERSATION_BOARD:
			code = wd_boards_reply_topics(conversation.number, (sort != NULL), after, before, limit, from_start, &more);
			break;
		
		case WD_CONVERSATION_TOPIC:
			code = wd_boards_reply_entries(conversation.number, after, before, limit, from_start, &more);
			break;
	}
	
	if(code != 0)
		wd_command_fail(code);
	else
		wd_message_add_attribute(wd_command_result(), WD_FEATURE_ENTRIES, WI_STR("more=%u"), more);
}



/*
	EVENTS
*/

static void wd_cmd_events(wi_array_t *arguments) {
	wi_string_t		*search;
	uint64_t		after = 0, before = INT64_MAX, limit = WD_EVENTS_LIMIT;
	uint32_t		code;
	wi_boolean_t	more;
	
	if(!wd_number_attribute(arguments, 0, "after", 0, INT64_MAX, &after) ||
	   !wd_number_attribute(arguments, 0, "before", 0, INT64_MAX, &before) ||
	   !wd_number_attribute(arguments, 0, "limit", 1, WD_EVENTS_MAX_LIMIT, &limit))
		return;
	
	search = wd_command_attribute(arguments, 0, "search");
	
	if(search && (wi_string_length(search) == 0 || wi_string_length(search) > WD_EVENTS_SEARCH_LIMIT || !wd_text_is_valid(search, false))) {
		wd_command_fail(542);
		
		return;
	}
	
	if(!wd_command_is_within_limit(WD_RATELIMIT_ADMINISTRATION))
		return;
	
	code = wd_events_reply(after, before, limit, wd_command_attribute(arguments, 0, "after") != NULL, wd_command_attribute(arguments, 0, "group"),
						   wd_command_attribute(arguments, 0, "login"), search, &more);
	
	if(code != 0)
		wd_command_fail(code);
	else
		wd_message_add_attribute(wd_command_result(), WD_FEATURE_EVENTS, WI_STR("more=%u"), more);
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
	
	if(wd_attachments_are_protected(realpath))
		return;
	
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
		
		wd_events_add_with_paths("folder-created", path, NULL);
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

	if(wd_user_state(user) != WD_USER_CONNECTED) {
		wd_command_fail(516);
		
		return;
	}
	
	if(wd_refuse_banned_user(user))
		return;
	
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
		if(transfer->user == other_user && wd_transfer_state(transfer) == WD_TRANSFER_RUNNING) {
			if(!account->view_dropboxes) {
				if(wd_files_path_of_user_is_dropbox(other_user, transfer->path))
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

	wi_log_info(WI_STR("%@ kicked %@"),
		wd_user_identifier(user),
		wd_user_identifier(other_user));

	wd_kick_user(user, other_user, WI_ARRAY(arguments, 1));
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
	LIFTBAN <id>
*/

static void wd_cmd_liftban(wi_array_t *arguments) {
	uint64_t		number;
	
	if(wd_number_argument(WI_ARRAY(arguments, 0), &number) && wd_command_is_within_limit(WD_RATELIMIT_CHANGES))
		wd_reply_code(wd_banlist_lift_ban(number), 0);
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
	MARKERS
*/

static void wd_cmd_markers(wi_array_t *arguments) {
	uint32_t		code;
	
	if(!wd_command_is_within_limit(WD_RATELIMIT_MARKERS))
		return;
	
	code = wd_history_reply_markers();
	
	if(code == 0 && (wd_user_features(wd_users_user_for_thread()) & WD_FEATURE_BOARDS))
		code = wd_boards_reply_markers();
	
	if(code != 0)
		wd_command_fail(code);
}



/*
	ME <cid> <chat>
*/

static void wd_cmd_me(wi_array_t *arguments) {
	wd_chat_say(arguments, WD_STORE_ME);
}



/*
	MONITOR
*/

static void wd_cmd_monitor(wi_array_t *arguments) {
	if(wd_command_is_within_limit(WD_RATELIMIT_ADMINISTRATION))
		wd_reply_code(wd_monitor_reply(), 0);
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

	/* a link that leads there can be moved */
	if(wd_attachments_contain_path(wd_files_real_path(frompath), false)) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}
	
	if(wd_attachments_are_protected(wi_string_by_resolving_aliases_in_path(wd_files_real_path(topath))))
		return;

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
	wi_string_t		*text = WI_ARRAY(arguments, 1), *style;
	wi_array_t		*pictures;
	wd_uid_t		uid;
	uint32_t		code;

	uid = wi_string_uint32(WI_ARRAY(arguments, 0));
	other_user = wd_users_user_with_uid(uid);

	if(!other_user) {
		wd_reply(512, WI_STR("Client Not Found"));

		return;
	}

	if(!wd_chat_text_is_accepted(text) || !wd_take_pictures(arguments, 2, &pictures))
		return;
	
	style = wd_style_attribute(arguments, 2);

	message = wd_message_with_number(305);
	wd_message_add_field(message, WI_STR("%u"), wd_user_uid(user));
	wd_message_add_text(message, text);
	wd_message_add_style(message, style);
	wd_pictures_add_to_message(message, pictures);
	wd_message_add_attribute(message, WD_FEATURE_ENTRIES, WI_STR("time=%@"), wi_time_interval_rfc3339_string(floor(wi_time_interval())));
	
	wd_server_lock_publishing();
	
	code = wd_user_check_style(user, style, text);
	
	if(code == 0) {
		wd_pictures_were_delivered(pictures, wi_array_with_data(user, other_user, NULL), 0);
		wd_sreply_message(other_user, message);
	}
	
	wd_server_unlock_publishing();
	
	if(code != 0) {
		wd_pictures_give_back(pictures);
		wd_reply_refusal(code);
	}
}



/*
	NEWFILES <since>
*/

static void wd_cmd_newfiles(wi_array_t *arguments) {
	wi_date_t		*since;
	uint64_t		before = INT64_MAX, limit = 200;
	uint32_t		code;
	wi_boolean_t	more;
	
	since = wi_date_with_rfc3339_string(WI_ARRAY(arguments, 0));
	
	if(!since) {
		wd_command_fail(503);
		
		return;
	}
	
	if(!wd_number_attribute(arguments, 1, "before", 0, INT64_MAX, &before) ||
	   !wd_number_attribute(arguments, 1, "limit", 1, WD_NEWFILES_MAX_LIMIT, &limit) || !wd_command_is_within_limit(WD_RATELIMIT_ENTRIES))
		return;
	
	code = wd_newfiles_reply(wi_date_time_interval(since) < 0.0 ? 0 : wi_date_time_interval(since), before, limit, &more);
	
	if(code == 0)
		wd_message_add_attribute(wd_command_result(), WD_FEATURE_FILES, WI_STR("more=%u"), more);
	
	wd_reply_code(code, 0);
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
	PAGE <message>
*/

static void wd_cmd_page(wi_array_t *arguments) {
	wi_boolean_t	stored, active;
	wi_uinteger_t	retry = 0;
	uint32_t		code;
	
	code = wd_pages_send(wd_users_user_for_thread(), WI_ARRAY(arguments, 0), &stored, &active, &retry);
	
	if(code != 0) {
		wd_reply_code(code, retry);
	} else {
		wd_message_add_attribute(wd_command_result(), WD_FEATURE_PAGE, WI_STR("stored=%u"), stored);
		wd_message_add_attribute(wd_command_result(), WD_FEATURE_PAGE, WI_STR("active=%u"), active);
	}
}



/*
	PAGES
*/

static void wd_cmd_pages(wi_array_t *arguments) {
	wd_reply_code(wd_pages_reply_pages(wd_users_user_for_thread()), 0);
}



/*
	PASS <password>
*/

static void wd_cmd_pass(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_string_t		*ip, *password, *hash, *version, *tls = WI_STR("");
	wd_account_t	*account;
	wd_message_t	*message;
	uint64_t		last;
	wi_uinteger_t	count = 0;
	wi_boolean_t	is_right;

	if(wd_user_state(user) != WD_USER_GAVE_USER) {
		wd_command_fail(516);
		
		return;
	}
	
	ip = wd_user_ip(user);
	password = WI_ARRAY(arguments, 0);
	
	/* repeated if the account changes meanwhile, also because another login with it converts the password */
	do {
		if(count++ == WD_COMMANDS_LOGIN_CHECKS) {
			wd_refuse_login(user, account ? account->name : NULL, WI_STR("The account keeps changing"));
			
			return;
		}
		
		account = wd_accounts_read_user_and_group(wd_user_login(user));
		
		hash = account ? account->password : NULL;
		
		if(!account && (wd_user_features(user) & WD_FEATURE_APPLICATIONS))
			hash = wd_registration_password_of_application(wd_user_login(user));
		
		is_right = wd_logins_check_password(hash, password, ip);
		
		/* whoever is banned meanwhile does not learn whether it was right */
		if(wd_refuse_banned_user(user))
			return;
		
		if(!is_right) {
			wd_refuse_login(user, account ? account->name : NULL, account ? WI_STR("Wrong password") : WI_STR("No such account"));
			
			return;
		}
		
		/* only who knows the password learns that nobody has decided yet */
		if(!account) {
			wd_reply(545, WI_STR("Waiting For Approval"));
			wi_log_info(WI_STR("Login from %@ failed: The account is not approved yet"), wd_user_identifier(user));
			
			return;
		}
		
		if(!wd_accounts_allow_login_from_ip(account, ip)) {
			/* takes as long as for an unknown account and counts as a failure, so that nobody finds this one */
			wd_logins_check_password(NULL, password, ip);
			wd_refuse_login(user, account ? account->name : NULL, WI_STR("An account that can administer the server needs a password"));
			
			return;
		}
		
		if(!wd_password_is_empty(account->password) && !wd_password_is_hashed(account->password))
			wd_accounts_upgrade_password(account, password);
		
		wd_accounts_identify_for_login(account);
	} while(!wd_accounts_set_account_for_login(account));
	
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
	
	wd_profiles_begin_session(user, &last);

	wi_lock_lock(wd_status_lock);
	wd_current_users++;
	wd_total_users++;
	wd_write_status(true);
	wi_lock_unlock(wd_status_lock);

	message = wd_message_with_number(201);
	wd_message_add_field(message, WI_STR("%u"), wd_user_uid(user));
	
	if(last > 0)
		wd_message_add_attribute(message, WD_FEATURE_PROFILE, WI_STR("last=%@"), wi_time_interval_rfc3339_string(last));
	
	wd_reply_message(message);
	
	wd_chat_add_user_and_broadcast(wd_public_chat, user);
}



/* The client can't tell the reasons apart */
/* The login is NULL if there is no such account */
static void wd_refuse_login(wd_user_t *user, wi_string_t *login, wi_string_t *reason) {
	/* whoever knows about it finds it */
	wd_events_add_failed_login(wd_user_ip(user), login);
	wd_reply(510, WI_STR("Login Failed"));
	
	if(wd_logins_ip_is_refused(wd_user_ip(user))) {
		reason = WI_STR("Too many failures");
		wd_user_set_state(user, WD_USER_DISCONNECTED);
	}
	
	wi_log_info(WI_STR("Login from %@ failed: %@"),
		wd_user_identifier(user), reason);
}



/*
	PASSWORD <old> <new>
*/

static void wd_cmd_password(wi_array_t *arguments) {
	wi_uinteger_t	retry = 0;
	uint32_t		code;
	
	code = wd_registration_change_password(wd_users_user_for_thread(), WI_ARRAY(arguments, 0), WI_ARRAY(arguments, 1), &retry);
	
	wd_reply_code(code, retry);
}



/*
	PICTURE <picture>
*/

static void wd_cmd_picture(wi_array_t *arguments) {
	uint64_t		number;
	
	if(!wd_number_argument(WI_ARRAY(arguments, 0), &number) || !wd_command_is_within_limit(WD_RATELIMIT_PICTURES))
		return;
	
	wd_reply_code(wd_pictures_request(number), 0);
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
	
	if(wd_attachments_are_protected(realpath))
		return;
	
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
	PROFILE <login>
*/

static void wd_cmd_profile(wi_array_t *arguments) {
	if(wd_command_is_within_limit(WD_RATELIMIT_ENTRIES))
		wd_reply_code(wd_profiles_reply(WI_ARRAY(arguments, 0)), 0);
}



/*
	REACT <id> <emoji> <add>
*/

static void wd_cmd_react(wi_array_t *arguments) {
	uint64_t		number, add;
	
	if(!wd_number_argument(WI_ARRAY(arguments, 0), &number) || !wd_boolean_argument(WI_ARRAY(arguments, 2), &add))
		return;
	
	if(wd_command_is_within_limit(WD_RATELIMIT_REACTIONS))
		wd_reply_code(wd_reactions_change(number, WI_ARRAY(arguments, 1), add), 0);
}



/*
	REACTIONS <id>
*/

static void wd_cmd_reactions(wi_array_t *arguments) {
	uint64_t		number;
	
	if(wd_number_argument(WI_ARRAY(arguments, 0), &number) && wd_command_is_within_limit(WD_RATELIMIT_ENTRIES))
		wd_reply_code(wd_reactions_reply(number), 0);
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
	REGISTER <login> <password> [code=<code>]
*/

static void wd_cmd_register(wi_array_t *arguments) {
	wd_user_t		*user = wd_users_user_for_thread();
	wi_string_t		*text = NULL;
	wi_uinteger_t	retry = 0;
	uint32_t		code = 516;
	wi_boolean_t	waiting;
	
	if(wd_user_features(user) & WD_FEATURE_APPLICATIONS)
		text = wd_command_attribute(arguments, 2, "text");
	
	if(wd_user_state(user) == WD_USER_SAID_HELLO) {
		if(wd_refuse_banned_user(user))
			return;
		
		code = wd_registration_create_account(user, WI_ARRAY(arguments, 0), WI_ARRAY(arguments, 1), wd_command_attribute(arguments, 2, "code"),
											  text ? text : WI_STR(""), &waiting, &retry);
	}
	
	if(code != 0)
		wd_reply_code(code, retry);
	else
		wd_message_add_attribute(wd_command_result(), WD_FEATURE_APPLICATIONS, WI_STR("waiting=%u"), waiting);
}



/*
	SAY <cid> <message>
*/

static void wd_cmd_say(wi_array_t *arguments) {
	wd_chat_say(arguments, WD_STORE_SAY);
}



/*
	SEARCH <query>
*/

static void wd_cmd_search(wi_array_t *arguments) {
	wd_files_search(WI_ARRAY(arguments, 0));
}



/*
	SEEN <conversation> <id>
*/

static void wd_cmd_seen(wi_array_t *arguments) {
	wd_conversation_t	conversation;
	uint64_t			number;
	uint32_t			code = 0;
	
	if(!wd_conversation_argument(WI_ARRAY(arguments, 0), &conversation) || !wd_number_argument(WI_ARRAY(arguments, 1), &number) ||
	   !wd_command_is_within_limit(WD_RATELIMIT_MARKERS))
		return;
	
	switch(conversation.type) {
		case WD_CONVERSATION_CHAT:
			code = wd_history_set_marker(number);
			break;
		
		case WD_CONVERSATION_BOARD:
			code = wd_boards_set_board_marker(conversation.number, number);
			break;
		
		case WD_CONVERSATION_TOPIC:
			code = wd_boards_set_topic_marker(conversation.number, number);
			break;
	}
	
	if(code != 0)
		wd_command_fail(code);
}



/*
	SETPROFILE
*/

static void wd_cmd_setprofile(wi_array_t *arguments) {
	wd_store_profile_changes_t	changes = { NULL, NULL, NULL, NULL, -1 };
	
	changes.text	= wd_command_attribute(arguments, 0, "text");
	changes.style	= wd_command_attribute(arguments, 0, "style");
	changes.image	= wd_command_attribute(arguments, 0, "image");
	changes.links	= wd_command_attribute(arguments, 0, "links");
	
	if(!wd_flag_attribute(arguments, 0, "hidden", &changes.hidden) || !wd_command_is_within_limit(WD_RATELIMIT_CHANGES))
		return;
	
	wd_reply_code(wd_profiles_change(&changes), 0);
}



/*
	SETSETTINGS
*/

static void wd_cmd_setsettings(wi_array_t *arguments) {
	wi_uinteger_t	retry = 0;
	uint32_t		code;
	
	code = wd_remotesettings_change(arguments, &retry);
	
	wd_reply_code(code, retry);
}



/*
	SETTINGS
*/

static void wd_cmd_settings(wi_array_t *arguments) {
	if(wd_command_is_within_limit(WD_RATELIMIT_ADMINISTRATION))
		wd_reply_code(wd_remotesettings_reply(), 0);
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
	wd_user_t			*user = wd_users_user_for_thread();
	wd_chat_t			*chat;
	wd_store_entry_t	*entry = NULL;
	wi_string_t			*topic = WI_ARRAY(arguments, 1), *style;
	uint32_t			code;

	chat = wd_chats_chat_with_cid(wi_string_uint32(WI_ARRAY(arguments, 0)));

	if(!chat || (chat != wd_public_chat && !wd_chat_contains_user(chat, user))) {
		wd_command_fail(540);
		
		return;
	}
	
	style = wd_style_attribute(arguments, 2);
	
	wd_server_lock_publishing();
	
	if(wd_user_state(user) != WD_USER_LOGGED_IN || (chat == wd_public_chat && !wd_user_account(user)->set_topic))
		code = 516;
	else
		code = wd_user_check_style(user, style, topic);
	
	if(code == 0) {
		if(chat == wd_public_chat) {
			entry = wd_history_entry(WD_STORE_TOPIC, topic, style);
			wd_store_add_entry(entry);
		}
		
		wd_chat_publish_topic(chat, wd_topic_with_string(topic, style, entry));
	}
	
	wd_server_unlock_publishing();
	
	if(code != 0)
		wd_reply_refusal(code);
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
	
	if(wd_attachments_are_protected(realpath))
		return;
	
	/* opening a drop box needs the same privilege as looking into it */
	if(!account->view_dropboxes && wd_files_type(realpath) == WD_FILE_TYPE_DROPBOX) {
		wd_reply(516, WI_STR("Permission Denied"));
		
		return;
	}

	/* it also succeeds for a file that does not exist */
	if(!wd_files_set_type(path, type))
		wd_reply_error();
	else if(wi_fs_path_exists(realpath, NULL))
		wd_events_add_with_paths("file-changed", path, NULL);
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



/*
	WRITE <conversation> <text> [title=<title>] [reply=<id>]
*/

static void wd_cmd_write(wi_array_t *arguments) {
	wd_conversation_t	conversation;
	wi_string_t			*text = WI_ARRAY(arguments, 1), *style, *title = NULL;
	wi_array_t			*pictures;
	uint64_t			number, reply = 0;
	uint32_t			code;
	
	if(!wd_conversation_argument(WI_ARRAY(arguments, 0), &conversation))
		return;
	
	if(conversation.type == WD_CONVERSATION_CHAT) {
		wd_command_fail(540);
		
		return;
	}
	
	if(!wd_line_attribute(arguments, 2, "title", WD_BOARDS_TITLE_LIMIT, &title) ||
	   !wd_number_attribute(arguments, 2, "reply", 1, INT64_MAX, &reply) ||
	   !wd_command_is_within_limit(WD_RATELIMIT_WRITES) ||
	   !wd_take_pictures(arguments, 2, &pictures))
		return;
	
	style = wd_style_attribute(arguments, 2);
	
	if(conversation.type == WD_CONVERSATION_BOARD)
		code = wd_boards_start_topic(conversation.number, text, style, pictures, (title && wi_string_length(title) > 0) ? title : NULL, &number);
	else
		code = wd_boards_reply(conversation.number, reply, text, style, pictures, &number);
	
	if(code == 0)
		wd_message_add_attribute(wd_command_result(), WD_FEATURE_BOARDS, WI_STR("id=%llu"), number);
	else
		wd_pictures_give_back(pictures);
	
	wd_reply_code(code, 0);
}
