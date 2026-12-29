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

#ifndef WD_STORE_H
#define WD_STORE_H 1

#include <wired/wired.h>

#include "pictureheaders.h"

/* What the server keeps apart from the files of Wired 1.1. Every operation is a single step, and fails without having
   changed anything if the store can't be used at the moment. The server goes on then, with less. */

/* seconds between the parts of a long deletion, in which others get their turn */
#define WD_STORE_PAUSE					0.01

enum _wd_store_type {
	WD_STORE_USER						= 1,
	WD_STORE_GROUP						= 2
};
typedef enum _wd_store_type				wd_store_type_t;

enum _wd_store_state {
	WD_STORE_UNAVAILABLE				= 0,
	WD_STORE_UNKNOWN,
	WD_STORE_KNOWN,
	WD_STORE_DELETED
};
typedef enum _wd_store_state			wd_store_state_t;

struct _wd_store_account {
	wi_string_t							*identity;
	wi_string_t							*name;
	
	/* what this and later versions have added to the line, without the identity */
	wi_string_t							*fields;
	
	/* tells whether two lines have the same password: empty if there is none, and NULL if it can't be told */
	wi_string_t							*password;
};
typedef struct _wd_store_account		wd_store_account_t;

enum _wd_store_result {
	WD_STORE_FAILED						= 0,
	WD_STORE_DONE,
	WD_STORE_NOT_FOUND,
	
	/* the sender has no room left for so much */
	WD_STORE_NO_ROOM
};
typedef enum _wd_store_result			wd_store_result_t;

enum _wd_store_entry_type {
	WD_STORE_SAY						= 1,
	WD_STORE_ME							= 2,
	WD_STORE_TOPIC						= 3
};
typedef enum _wd_store_entry_type		wd_store_entry_type_t;

/* A picture of an entry. The files with its content are not here. */
struct _wd_store_picture {
	wi_runtime_base_t					base;
	
	uint64_t							number;
	
	/* 0 without an entry, and the board of the entry, or 0 for the chat */
	uint64_t							entry;
	uint64_t							board;
	
	wd_picture_type_t					type;
	uint64_t							size;
	uint32_t							width;
	uint32_t							height;
	wi_string_t							*name;
	
	/* an identity, or the same for all guests, only to count the bytes */
	wi_string_t							*sender;
	
	/* the path in the folder of the attachments, or NULL if it is not there */
	wi_string_t							*file;
	
	/* the entry is still there, but the content is not */
	wi_boolean_t						deleted;
};
typedef struct _wd_store_picture		wd_store_picture_t;

/* A ban that ends by itself */
struct _wd_store_ban {
	wi_runtime_base_t					base;
	
	uint64_t							number;
	
	/* what the address counts as, see wd_connections_client_for_ip() */
	wi_string_t							*client;
	
	int64_t								time;
	int64_t								end;
	
	/* what ends it while the server runs, by wi_monotonic_time_interval() */
	wi_time_interval_t					monotonic_end;
	
	/* who was banned, and by whom */
	wi_string_t							*user;
	wi_string_t							*user_nick;
	wi_boolean_t						is_member;
	wi_string_t							*login;
	wi_string_t							*nick;
	wi_string_t							*reason;
	
	/* whether it is stored, and whether anything is stored for the client: that can also be an older one */
	wi_boolean_t						is_stored;
	wi_boolean_t						has_row;
};
typedef struct _wd_store_ban			wd_store_ban_t;

/* the most that is kept: what anybody can cause without an account of a member has a part of its own */
#define WD_STORE_MAX_EVENTS				40000
#define WD_STORE_MAX_OUTSIDE_EVENTS		10000

/* No account and no address has more of its part than one of so many */
#define WD_STORE_EVENT_SHARES			10

/* What somebody did. Which fields have a value depends on what it was, see events.c. */
struct _wd_store_event {
	wi_runtime_base_t					base;
	
	uint64_t							number;
	int64_t								time;
	wi_string_t							*event;
	
	/* an identity, or an address as in a ban, or NULL if nobody did it. Only to count them. */
	wi_string_t							*sender;
	
	wi_string_t							*nick;
	wi_string_t							*login;
	wi_boolean_t						is_member;
	
	/* to whom */
	wi_string_t							*user;
	wi_string_t							*user_nick;
	wi_string_t							*ip;
	
	wi_string_t							*subject;
	uint64_t							board;
	
	/* below the folder of all files, and which of the two were in a drop box */
	wi_string_t							*path;
	wi_string_t							*target;
	uint32_t							dropboxes;
	
	wi_string_t							*old_value;
	wi_string_t							*new_value;
	
	/* which of the two are only the beginning */
	uint32_t							shortened;
	
	wi_string_t							*text;
	uint64_t							amount;
	wi_boolean_t						flag;
	int64_t								last;
};
typedef struct _wd_store_event			wd_store_event_t;

/* A line of the public chat, or a topic of it */
struct _wd_store_entry {
	wi_runtime_base_t					base;
	
	/* 0 if it was not stored */
	uint64_t							number;
	
	/* false if it only has a number, as the history is switched off */
	wi_boolean_t						is_stored;
	
	wd_store_entry_type_t				type;
	int64_t								time;
	wi_string_t							*nick;
	wi_string_t							*login;
	wi_string_t							*text;
	
	/* the formatting of the text, or NULL */
	wi_string_t							*style;
	
	/* or NULL if there are none */
	wi_array_t							*pictures;
	
	wi_boolean_t						member;
	
	/* of the account, and of the connection if the account does not tell who the author is */
	wi_string_t							*identity;
	wi_string_t							*session;
	
	/* what the entries of a guest are counted for, and what users with the privilege see with a topic */
	wi_string_t							*address;
	
	/* 0 if it was not edited */
	int64_t								edited;
	
	/* the number of the entry that it answers, or 0 */
	uint64_t							reply;
	
	/* only a placeholder */
	wi_boolean_t						deleted;
};
typedef struct _wd_store_entry			wd_store_entry_t;

/* An emoji that a member has added to an entry of the public chat or of a board */
struct _wd_store_reaction {
	wi_runtime_base_t					base;
	
	uint64_t							entry;
	wi_string_t							*emoji;
	wi_string_t							*identity;
	wi_string_t							*nick;
	wi_string_t							*login;
	
	/* users who have added the same one */
	uint64_t							count;
};
typedef struct _wd_store_reaction		wd_store_reaction_t;

/* What a member tells about itself, with when the account was created and was last connected, as far as it is known */
struct _wd_store_profile {
	wi_runtime_base_t					base;
	
	wi_string_t							*text;
	wi_string_t							*style;
	wi_string_t							*image;
	wi_string_t							*links;
	uint64_t							since;
	uint64_t							seen;
	
	/* what the member does is not told to others */
	wi_boolean_t						hidden;
};
typedef struct _wd_store_profile		wd_store_profile_t;

/* What is NULL or -1 stays as it is. A new text has no other style than this one. */
struct _wd_store_profile_changes {
	wi_string_t							*text;
	wi_string_t							*style;
	wi_string_t							*image;
	wi_string_t							*links;
	int									hidden;
};
typedef struct _wd_store_profile_changes	wd_store_profile_changes_t;

/* A login. Only those of members have an identity, and none if it is not known. */
struct _wd_store_connect {
	wi_runtime_base_t					base;
	
	uint64_t							time;
	wi_string_t							*nick;
	wi_string_t							*login;
	wi_boolean_t						member;
	wi_string_t							*identity;
};
typedef struct _wd_store_connect		wd_store_connect_t;

/* An application for an account, with the hash of the password */
struct _wd_store_application {
	wi_runtime_base_t					base;
	
	wi_string_t							*login;
	wi_string_t							*password;
	wi_string_t							*text;
	wi_string_t							*ip;
	int64_t								time;
};
typedef struct _wd_store_application	wd_store_application_t;

enum _wd_store_file_state {
	WD_STORE_FILE_NEW					= 0,
	
	/* it has moved, was written again or was missing */
	WD_STORE_FILE_CHANGED,
	WD_STORE_FILE_KNOWN
};
typedef enum _wd_store_file_state		wd_store_file_state_t;

/* One in the record of the files, with the time when it was found, or 0 if it was there before */
struct _wd_store_file {
	wi_runtime_base_t					base;
	
	wi_string_t							*path;
	uint64_t							inode;
	uint64_t							size;
	uint64_t							modified;
	
	uint64_t							number;
	uint64_t							found;
	
	/* what the record knows of a file that the index has found, and its path there if that is another one */
	wd_store_file_state_t				state;
	wi_string_t							*old_path;
};
typedef struct _wd_store_file			wd_store_file_t;

/* An invitation that is not used up. The code itself is known only to those who have it. */
struct _wd_store_code {
	wi_runtime_base_t					base;
	
	uint64_t							number;
	wi_string_t							*hash;
	
	/* the identity of an account */
	wi_string_t							*creator;
	
	int64_t								created;
	int64_t								expires;
	wi_string_t							*note;
};
typedef struct _wd_store_code			wd_store_code_t;

/* A message to those who run the server */
struct _wd_store_page {
	wi_runtime_base_t					base;
	
	uint64_t							number;
	int64_t								time;
	
	/* an identity, or the address of a guest, only to count the pages */
	wi_string_t							*sender;
	
	wi_string_t							*nick;
	wi_string_t							*login;
	wi_string_t							*text;
	wi_boolean_t						member;
};
typedef struct _wd_store_page			wd_store_page_t;

struct _wd_store_board {
	wi_runtime_base_t					base;
	
	uint64_t							number;
	wi_string_t							*name;
	wi_string_t							*about;
	wi_boolean_t						closed;
	wi_boolean_t						bulletin;
	
	/* whether it is linked to the news */
	wi_boolean_t						news;
	
	uint64_t							position;
};
typedef struct _wd_store_board			wd_store_board_t;

enum _wd_store_value {
	WD_STORE_UNSET						= -1,
	WD_STORE_DENIED						= 0,
	WD_STORE_ALLOWED					= 1
};
typedef enum _wd_store_value			wd_store_value_t;

/* What was set for an account or a group on a board */
struct _wd_store_grant {
	wi_runtime_base_t					base;
	
	uint64_t							board;
	wd_store_type_t						type;
	wi_string_t							*identity;
	
	/* NULL if the account or group is missing at the moment */
	wi_string_t							*name;
	
	wd_store_value_t					read;
	wd_store_value_t					topics;
	wd_store_value_t					replies;
};
typedef struct _wd_store_grant			wd_store_grant_t;

/* An entry on a board. Without an identity and a session, nobody knows who has written it. */
struct _wd_store_post {
	wi_runtime_base_t					base;
	
	uint64_t							number;
	uint64_t							board;
	
	/* the number of the first entry of its topic, also in this one itself */
	uint64_t							topic;
	
	/* 0 for the first entry */
	uint64_t							reply;
	
	int64_t								time;
	wi_string_t							*nick;
	wi_string_t							*login;
	wi_string_t							*text;
	wi_string_t							*style;
	wi_array_t							*pictures;
	wi_string_t							*title;
	wi_boolean_t						member;
	wi_string_t							*identity;
	wi_string_t							*session;
	int64_t								edited;
	
	/* only a placeholder */
	wi_boolean_t						deleted;
	
	/* was there before it became an entry, and so is never unread */
	wi_boolean_t						old;
	
	/* the form in which the news have it, or NULL if it is made from the rest */
	wi_string_t							*news;
	
	/* of the topic: the replies, the latest entry or 0, and who has written it. Entries that are not the first one only have
	   them after a deletion. */
	uint64_t							replies;
	uint64_t							last;
	wi_string_t							*last_nick;
	int64_t								last_time;
	
	/* of the topic, for the account that it was read for */
	uint64_t							unread;
	
	/* there is nothing left of it after a deletion */
	wi_boolean_t						removed;
};
typedef struct _wd_store_post			wd_store_post_t;

/* A post in the file of the news. The numbers are those of the entries that it stands for in the file that was written
   last, and in the one that was going to be written after it. They are 0 if it is not there. */
struct _wd_store_news_key {
	wi_runtime_base_t					base;
	
	wi_string_t							*key;
	uint64_t							written;
	uint64_t							noted;
	
	/* gets its number in the same step, or NULL */
	wd_store_post_t						*post;
};
typedef struct _wd_store_news_key		wd_store_news_key_t;


void									wd_store_init(void);
void									wd_store_open(wi_string_t *);
void									wd_store_close(void);

wi_boolean_t							wd_store_is_available(void);
wi_string_t *							wd_store_identifier(void);
wi_string_t *							wd_store_last_identifier(void);

wd_store_state_t						wd_store_account_state(wd_store_type_t, wi_string_t *, wi_string_t **);
wi_boolean_t							wd_store_set_accounts(wd_store_type_t, const wd_store_account_t *, wi_uinteger_t);
wi_boolean_t							wd_store_delete_account(wd_store_type_t, wi_string_t *, wi_boolean_t);
wi_array_t *							wd_store_unfinished_deletions(void);
wi_boolean_t							wd_store_begin_deletion(wi_string_t *);
wi_boolean_t							wd_store_finish_deletion(wi_string_t *);
wd_store_result_t						wd_store_lost_account(wd_store_type_t, wi_string_t *, wi_string_t *, wi_set_t *, wd_store_account_t *, int64_t *);

void									wd_store_set_history_limits(int64_t, int64_t);
wd_store_entry_t *						wd_store_entry_with_type(wd_store_entry_type_t);
wd_store_result_t						wd_store_add_entry(wd_store_entry_t *);
wd_store_result_t						wd_store_edit_entry(wd_store_entry_t *);
wi_array_t *							wd_store_delete_entry(uint64_t, wd_store_entry_t *, wd_store_result_t *);
wd_store_result_t						wd_store_delete_entries_of_account(wi_string_t *);
wi_boolean_t							wd_store_expire_entries(void);

wd_store_entry_t *						wd_store_entry(uint64_t, wd_store_result_t *);
wd_store_entry_t *						wd_store_topic(wd_store_result_t *);
wi_array_t *							wd_store_entries(uint64_t, uint64_t, wi_uinteger_t, wi_boolean_t, wi_boolean_t *);
wi_boolean_t							wd_store_highest_number(uint64_t *);
wi_boolean_t							wd_store_number_of_latest(wi_uinteger_t, uint64_t *);

wd_store_result_t						wd_store_set_marker(wi_string_t *, wi_string_t *, uint64_t *);
wi_boolean_t							wd_store_marker(wi_string_t *, wi_string_t *, uint64_t *);
wi_boolean_t							wd_store_count_unread(wi_string_t *, uint64_t, uint64_t *);

wd_store_reaction_t *					wd_store_reaction(void);
wd_store_result_t						wd_store_change_reaction(wd_store_reaction_t *, wi_boolean_t, wi_uinteger_t, wi_uinteger_t);
wi_array_t *							wd_store_reactions(uint64_t);
wi_array_t *							wd_store_reaction_counts(uint64_t, wi_string_t *);
wi_mutable_array_t *					wd_store_boards_with_reactions(wi_string_t *);

wd_store_connect_t *					wd_store_connect_record(void);
wi_boolean_t							wd_store_begin_session(wd_store_connect_t *, wi_boolean_t, uint64_t *);
wi_boolean_t							wd_store_end_session(wi_string_t *);
wi_array_t *							wd_store_connects(int64_t, wi_string_t *, wi_uinteger_t);
wi_boolean_t							wd_store_expire_connects(int64_t);
wd_store_result_t						wd_store_change_profile(wi_string_t *, const wd_store_profile_changes_t *);
wd_store_profile_t *					wd_store_profile(wi_string_t *);

wd_store_application_t *				wd_store_application(void);
wd_store_result_t						wd_store_check_application(wi_string_t *, wi_uinteger_t, wi_uinteger_t);
wi_boolean_t							wd_store_add_application(wd_store_application_t *, wi_string_t *);
wd_store_application_t *				wd_store_application_for_login(wi_string_t *, wd_store_result_t *);
wi_array_t *							wd_store_applications(void);
wd_store_result_t						wd_store_delete_application(wi_string_t *);
wi_boolean_t							wd_store_expire_applications(void);

wd_store_ban_t *						wd_store_ban(void);
wi_array_t *							wd_store_bans(void);
wi_boolean_t							wd_store_add_ban(wd_store_ban_t *);
wd_store_result_t						wd_store_delete_ban(wi_string_t *);
wd_store_result_t						wd_store_delete_bans(void);

wd_store_event_t *						wd_store_event(void);
wi_array_t *							wd_store_events(uint64_t, uint64_t, wi_uinteger_t, wi_boolean_t, wi_string_t *, wi_string_t *);
wi_boolean_t							wd_store_add_event(wd_store_event_t *, int64_t);
wi_boolean_t							wd_store_expire_events(int64_t);

wd_store_file_t *						wd_store_file(wi_string_t *, uint64_t, uint64_t, uint64_t);
wi_boolean_t							wd_store_begin_files(wi_string_t *, uint64_t *);
wi_boolean_t							wd_store_end_files(void);
wi_boolean_t							wd_store_find_files(wi_array_t *);
wi_boolean_t							wd_store_change_files(wi_array_t *);
wi_mutable_array_t *					wd_store_numbers_of_files(uint64_t, uint64_t);
wi_boolean_t							wd_store_set_files_missing(wi_array_t *);
wi_boolean_t							wd_store_add_file(wd_store_file_t *);
wi_boolean_t							wd_store_move_files(wi_string_t *, wi_string_t *);
wi_boolean_t							wd_store_delete_files(wi_string_t *);
wi_array_t *							wd_store_files(uint64_t, uint64_t, wi_uinteger_t);

wd_store_code_t *						wd_store_code(void);
wd_store_result_t						wd_store_add_code(wd_store_code_t *, wi_uinteger_t);
wi_array_t *							wd_store_codes(wi_string_t *);
wd_store_code_t *						wd_store_code_with_number(uint64_t, wd_store_result_t *);
wd_store_code_t *						wd_store_code_with_hash(wi_string_t *, wd_store_result_t *);
wd_store_result_t						wd_store_delete_code(uint64_t);
wd_store_result_t						wd_store_reserve_code(uint64_t, wi_string_t *);
wd_store_result_t						wd_store_release_code(wi_string_t *);
wi_boolean_t							wd_store_use_code(wi_string_t *, wi_string_t *);
wi_array_t *							wd_store_reservations(void);
wi_boolean_t							wd_store_expire_codes(void);
wi_string_t *							wd_store_inviter(wi_string_t *);
wd_store_result_t						wd_store_find_login_in_entries(wi_string_t *);

wd_store_page_t *						wd_store_page(void);
wd_store_result_t						wd_store_add_page(wd_store_page_t *, wi_uinteger_t, wi_uinteger_t);
wi_array_t *							wd_store_pages(void);
wd_store_result_t						wd_store_delete_page(uint64_t);
wi_boolean_t							wd_store_expire_pages(int64_t);

wd_store_board_t *						wd_store_board(void);
wd_store_grant_t *						wd_store_grant(wd_store_type_t, wi_string_t *);
wi_array_t *							wd_store_boards(void);
wi_array_t *							wd_store_grants(uint64_t);
wd_store_result_t						wd_store_add_board(wd_store_board_t *, wi_array_t *, wi_array_t *, wi_array_t *);
wd_store_result_t						wd_store_change_board(wd_store_board_t *, wi_array_t *, wi_array_t *, wi_array_t *);
wd_store_result_t						wd_store_delete_board(uint64_t);
wi_boolean_t							wd_store_delete_remains_of_boards(void);
wi_boolean_t							wd_store_board_counts(uint64_t, uint64_t *, uint64_t *);

wd_store_post_t *						wd_store_new_post(uint64_t);
wd_store_result_t						wd_store_add_post(wd_store_post_t *);
wd_store_post_t *						wd_store_post(uint64_t, wd_store_result_t *);
wd_store_result_t						wd_store_edit_post(wd_store_post_t *);
wi_array_t *							wd_store_delete_post(uint64_t, wd_store_result_t *);
wd_store_result_t						wd_store_delete_topic(uint64_t);
wi_array_t *							wd_store_delete_posts_of_account(wi_string_t *);
wi_array_t *							wd_store_topics(uint64_t, wi_string_t *, wi_boolean_t, uint64_t, uint64_t, wi_uinteger_t, wi_boolean_t, wi_boolean_t *);
wi_array_t *							wd_store_posts_of_topic(uint64_t, wi_string_t *, uint64_t, uint64_t, wi_uinteger_t, wi_boolean_t, wi_boolean_t *);

wd_store_result_t						wd_store_set_board_marker(wi_string_t *, uint64_t, uint64_t *);
wd_store_result_t						wd_store_set_topic_marker(wi_string_t *, uint64_t, uint64_t *);
wi_boolean_t							wd_store_board_marker(wi_string_t *, uint64_t, uint64_t *);
wi_boolean_t							wd_store_count_unread_on_board(wi_string_t *, uint64_t, uint64_t *);
wi_boolean_t							wd_store_count_unread_in_topic(wi_string_t *, uint64_t, uint64_t *);

wi_boolean_t							wd_store_news_were_linked(wi_boolean_t *);
wi_array_t *							wd_store_news(uint64_t, wi_uinteger_t, wi_boolean_t *);
wd_store_result_t						wd_store_clear_news(void);
wd_store_news_key_t *					wd_store_news_key(wi_string_t *);
wi_array_t *							wd_store_news_keys(void);
wd_store_result_t						wd_store_change_news(wi_array_t *, wi_array_t *, wi_array_t *);

wd_store_picture_t *					wd_store_new_picture(void);
wi_string_t *							wd_store_mark_of_pictures(void);
wi_boolean_t							wd_store_take_number(uint64_t *);
wi_boolean_t							wd_store_skip_numbers(uint64_t);
wd_store_picture_t *					wd_store_picture(uint64_t, wd_store_result_t *);
wi_array_t *							wd_store_pictures_with_file(uint64_t, wi_uinteger_t);
wi_array_t *							wd_store_useless_pictures(uint64_t, wi_uinteger_t);
wi_boolean_t							wd_store_space_of_pictures(wi_string_t *, int64_t *, uint64_t *);
wi_mutable_dictionary_t *				wd_store_space_of_senders(void);
wi_boolean_t							wd_store_delete_picture(uint64_t);
wi_boolean_t							wd_store_clear_file_of_picture(uint64_t);
wi_boolean_t							wd_store_finish_picture(uint64_t);

/* About the files. These log what goes wrong, and are for commands that run without the store. */
wi_boolean_t							wd_store_back_up(wi_string_t *, wi_string_t *);
wi_boolean_t							wd_store_restore(wi_string_t *, wi_string_t *);
wi_boolean_t							wd_store_renew(wi_string_t *);

#endif /* WD_STORE_H */
