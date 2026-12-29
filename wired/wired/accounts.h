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

#ifndef WD_ACCOUNTS_H
#define WD_ACCOUNTS_H 1

#include <wired/wired.h>

#include "store.h"

/* the fields of a command for an account */
#define WD_ACCOUNT_USER_FIELDS		26
#define WD_ACCOUNT_GROUP_FIELDS		24

/* a set of rights, see rights.h */
typedef uint32_t					wd_rights_t;

struct _wd_account {
	wi_runtime_base_t				base;
	
	wi_string_t						*name;
	wi_string_t						*password;
	wi_string_t						*group;
	wi_boolean_t					get_user_info;
	wi_boolean_t					broadcast;
	wi_boolean_t					post_news;
	wi_boolean_t					clear_news;
	wi_boolean_t					download;
	wi_boolean_t					upload;
	wi_boolean_t					upload_anywhere;
	wi_boolean_t					create_folders;
	wi_boolean_t					alter_files;
	wi_boolean_t					delete_files;
	wi_boolean_t					view_dropboxes;
	wi_boolean_t					create_accounts;
	wi_boolean_t					edit_accounts;
	wi_boolean_t					delete_accounts;
	wi_boolean_t					elevate_privileges;
	wi_boolean_t					kick_users;
	wi_boolean_t					ban_users;
	wi_boolean_t					cannot_be_kicked;
	uint32_t						download_speed;
	uint32_t						upload_speed;
	uint32_t						download_limit;
	uint32_t						upload_limit;
	wi_boolean_t					set_topic;
	wi_string_t						*files;
	
	/* only of the stored line, and never taken from the fields of a command: the identity, what was set of the rights, and
	   what is unknown to this version */
	wi_string_t						*identity;
	wi_string_t						*rights;
	wi_string_t						*additional_fields;
	
	/* of the group whose privileges are in this account, or NULL if there is none */
	wi_string_t						*group_identity;
};
typedef struct _wd_account			wd_account_t;

/* What decides about the access to boards. The identities can be NULL. */
struct _wd_member {
	wd_rights_t						rights;
	wi_string_t						*identity;
	wi_string_t						*group_identity;
};
typedef struct _wd_member			wd_member_t;

enum _wd_accounts_result {
	WD_ACCOUNTS_OK					= 0,
	WD_ACCOUNTS_EXISTS,
	WD_ACCOUNTS_NOT_FOUND,
	WD_ACCOUNTS_INVALID,
	WD_ACCOUNTS_DENIED,
	WD_ACCOUNTS_FAILED
};
typedef enum _wd_accounts_result	wd_accounts_result_t;


void								wd_accounts_init(void);

wd_account_t *						wd_accounts_read_user_and_group(wi_string_t *);
wd_account_t *						wd_accounts_read_user(wi_string_t *);
wi_boolean_t						wd_accounts_is_member(wd_account_t *);
wd_account_t *						wd_accounts_read_group(wi_string_t *);
wd_accounts_result_t				wd_accounts_find_user_with_identity(wi_string_t *, wd_account_t **);
wd_accounts_result_t				wd_accounts_find_similar_name(wi_string_t *);
wi_boolean_t						wd_accounts_have_similar_name(wi_dictionary_t *, wi_string_t *);
wi_dictionary_t *					wd_accounts_identities(wd_store_type_t);
wi_array_t *						wd_accounts_all_accounts(void);
wd_member_t							wd_accounts_member(wd_account_t *);

wi_boolean_t						wd_accounts_begin_change(wi_string_t *, int *);
void								wd_accounts_end_change(int);
void								wd_accounts_begin_reading(void);
void								wd_accounts_end_reading(void);

wd_accounts_result_t				wd_accounts_create_user(wd_account_t *, wi_string_t *);
wd_accounts_result_t				wd_accounts_create_group(wd_account_t *, wi_string_t *);
wd_accounts_result_t				wd_accounts_edit_user(wd_account_t *, wi_string_t *, wi_string_t **);
wd_accounts_result_t				wd_accounts_edit_group(wd_account_t *, wi_string_t *, wi_string_t **);
wd_accounts_result_t				wd_accounts_delete_user(wi_string_t *, wi_boolean_t);
void								wd_accounts_finish_deletions(void);
wd_accounts_result_t				wd_accounts_delete_group(wi_string_t *);
wi_boolean_t						wd_accounts_add_member_of_group(wi_string_t *, wi_string_t *, wi_string_t *, wi_string_t *);
wd_accounts_result_t				wd_accounts_change_password(wi_string_t *, wi_string_t *);
wd_accounts_result_t				wd_accounts_check_invitation(wd_account_t *);
wd_accounts_result_t				wd_accounts_check_group_for_registration(wd_account_t *);
wd_accounts_result_t				wd_accounts_check_invitation_by_account(wi_string_t *, wd_account_t *, wd_account_t **);
void								wd_accounts_identify(void);
void								wd_accounts_identify_for_login(wd_account_t *);
void								wd_accounts_upgrade_password(wd_account_t *, wi_string_t *);
void								wd_accounts_warn_about_empty_passwords(void);
wi_boolean_t						wd_accounts_allow_login_from_ip(wd_account_t *, wi_string_t *);
wi_boolean_t						wd_accounts_has_admin_privileges(wd_account_t *);
wi_boolean_t						wd_accounts_set_account_for_login(wd_account_t *);
void								wd_accounts_reload_accounts_for_all_users(void);

void								wd_accounts_reply_privileges(void);
void								wd_accounts_reply_user_account(wi_string_t *);
void								wd_accounts_reply_group_account(wi_string_t *);
void								wd_accounts_reply_user_list(void);
void								wd_accounts_reply_group_list(void);

wd_account_t *						wd_account_alloc(void);
void								wd_account_set_password(wd_account_t *, wi_string_t *);
wd_account_t *						wd_account_init_user_with_array(wd_account_t *, wi_array_t *);
wd_account_t *						wd_account_init_group_with_array(wd_account_t *, wi_array_t *);

#endif /* WD_ACCOUNTS_H */
