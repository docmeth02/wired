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
#include "boards.h"
#include "chats.h"
#include "commands.h"
#include "connections.h"
#include "files.h"
#include "history.h"
#include "identities.h"
#include "main.h"
#include "messages.h"
#include "passwords.h"
#include "pictures.h"
#include "reactions.h"
#include "rights.h"
#include "server.h"
#include "settings.h"
#include "storage.h"
#include "store.h"
#include "text.h"
#include "users.h"

/* the field for what was set of the rights */
#define WD_ACCOUNT_RIGHTS_KEY			"rights="

#define WD_ACCOUNT_GET_INSTANCE(array, count, index) \
	((count) > (index) ? wi_retain(WI_ARRAY((array), (index))) : NULL)

#define WD_ACCOUNT_GET_BOOL(array, count, index) \
	((count) > (index) ? wi_string_bool(WI_ARRAY((array), (index))) : false)

#define WD_ACCOUNT_GET_UINT32(array, count, index) \
	((count) > (index) ? wi_string_uint32(WI_ARRAY((array), (index))) : 0)


/* what a reload means for a session */
struct _wd_accounts_change {
	wd_user_t						*user;
	
	/* the new account, or NULL if there is none for this session any more */
	wd_account_t					*account;
	
	wi_boolean_t					admin_changed;
};
typedef struct _wd_accounts_change	wd_accounts_change_t;

/* what somebody can hand out: the account with the privileges of its group, and the rights that apply to its user */
struct _wd_accounts_power {
	wd_account_t					*account;
	wi_string_t						*identity;
	wd_rights_t						rights;
};
typedef struct _wd_accounts_power	wd_accounts_power_t;


static wd_account_t *				wd_accounts_read_account(wd_store_type_t, wi_string_t *);
static wd_account_t *				wd_accounts_find_account(wd_store_type_t, wi_string_t *, wi_string_t *);
static wd_account_t *				wd_accounts_account_with_line(wd_store_type_t, wi_string_t *);
static wi_string_t *				wd_accounts_folder(wi_string_t *);
static void							wd_accounts_merge_group(wd_account_t *, wd_account_t *);
static wi_lock_t *					wd_accounts_file_lock(wd_store_type_t);
static wi_boolean_t					wd_accounts_lock_file(wd_store_type_t, wi_string_t *, int *);
static void							wd_accounts_unlock_file(wd_store_type_t, int);
static wi_boolean_t					wd_accounts_write_contents(wd_store_type_t, wi_string_t *, wi_string_t *);
static wi_boolean_t					wd_accounts_replace_line(wd_store_type_t, wi_string_t *, wi_string_t *, wi_string_t *);
static wi_mutable_array_t *			wd_accounts_forget_account(wd_store_type_t, wi_string_t *, wi_boolean_t);
static wi_boolean_t					wd_accounts_delete_entries(wi_string_t *, wi_mutable_array_t *);
static wi_boolean_t					wd_accounts_remove_group(wd_settings_t *, wi_string_t *);
static wi_string_t *				wd_accounts_contents_by_replacing_line(wi_string_t *, wi_string_t *, wi_string_t *);
static wi_string_t *				wd_accounts_contents_by_replacing_field(wi_string_t *, wi_uinteger_t, wi_string_t *, wi_string_t *, wi_string_t *);
static void							wd_accounts_identify_file(wd_store_type_t, wi_string_t *);
static void							wd_accounts_reply_names(wi_string_t *, wi_lock_t *, uint32_t);
static wi_boolean_t					wd_accounts_get_power(wd_accounts_power_t *);
static wd_accounts_result_t			wd_accounts_check_user(const wd_accounts_power_t *, wd_account_t *, wd_rights_t, wi_string_t *);
static wd_accounts_result_t			wd_accounts_check_group(const wd_accounts_power_t *, wd_account_t *, wd_rights_t);
static wd_accounts_result_t			wd_accounts_check_folders_of_members(const wd_accounts_power_t *, wi_string_t *);
static wd_accounts_result_t			wd_accounts_check_deletion_of_group(const wd_accounts_power_t *, wd_settings_t *, wd_account_t *);
static wi_array_t *					wd_accounts_members_of_group(wi_string_t *, wi_string_t *);
static wd_accounts_result_t			wd_accounts_check_access(const wd_accounts_power_t *, wd_member_t, const wd_member_t *);
static wd_member_t					wd_accounts_member(wd_account_t *);
static wd_member_t					wd_accounts_new_member(wd_account_t *);
static wi_boolean_t					wd_accounts_withhold_rights(const wd_accounts_power_t *, wd_account_t *, wi_boolean_t, wd_rights_t);
static wi_boolean_t					wd_accounts_power_covers_account(const wd_accounts_power_t *, wd_account_t *, wi_boolean_t);
static wi_boolean_t					wd_accounts_power_covers_group(const wd_accounts_power_t *, wd_account_t *, wi_boolean_t);
static wi_boolean_t					wd_accounts_power_covers_new_member(const wd_accounts_power_t *, wd_account_t *);
static wd_accounts_result_t			wd_accounts_check_new_member(const wd_accounts_power_t *, wd_account_t *);
static wi_boolean_t					wd_accounts_has_privileges_of_account(wd_account_t *, wd_account_t *);
static wi_boolean_t					wd_accounts_has_limits_of_account(wd_account_t *, wd_account_t *);
static wi_boolean_t					wd_accounts_limit_is_inside(wi_uinteger_t, wi_uinteger_t);
static wi_boolean_t					wd_accounts_files_are_inside(wi_string_t *, wd_account_t *);
static void							wd_accounts_load_accounts(wi_string_t *, wi_string_t *);
static wi_dictionary_t *			wd_accounts_lines_by_name(wd_store_type_t, wi_string_t *);
static wd_account_t *				wd_accounts_user_and_group_with_lines(wi_dictionary_t *, wi_dictionary_t *, wi_string_t *);
static void							wd_accounts_apply_changes(wd_accounts_change_t *, wi_uinteger_t);
static void							wd_accounts_disconnect_users_with_account(wi_string_t *, wi_string_t *);
static void							wd_accounts_disconnect_user(wd_user_t *);
static wi_boolean_t					wd_accounts_counts_as_member(wd_account_t *);
static wi_boolean_t					wd_accounts_belongs_to_user(wd_account_t *, wd_user_t *);
static void							wd_accounts_drop_deleted_identity(wd_account_t *);
static void							wd_accounts_sreply_privileges(wd_user_t *);
static void							wd_accounts_add_rights(wd_message_t *, wd_account_t *, wi_boolean_t);
static wi_boolean_t					wd_accounts_have_same_privileges(const wd_account_t *, const wd_account_t *);
static wi_boolean_t					wd_accounts_have_same_string(wi_string_t *, wi_string_t *);
static wi_string_t *				wd_accounts_differences(const wd_account_t *, const wd_account_t *, wi_boolean_t);
static void							wd_accounts_copy_attributes(wd_account_t *, wd_account_t *);

static wi_boolean_t					wd_account_is_valid(wd_account_t *);
static wi_boolean_t					wd_account_has_folder(wd_account_t *);
static wi_string_t *				wd_account_user_line(wd_account_t *);
static wi_string_t *				wd_account_group_line(wd_account_t *);
static void							wd_account_set_rights(wd_account_t *, wi_string_t *);
static void							wd_account_set_additional_fields(wd_account_t *, wi_array_t *, wi_uinteger_t);
static wi_string_t *				wd_account_line_with_additional_fields(wd_account_t *, wi_string_t *);
static void							wd_account_dealloc(wi_runtime_instance_t *);


/* Locks are always taken in this order: folders of the files, accounts, users, groups, publishing (server.c), store. The
   lock of a file is held while it is read or replaced. */
static wi_lock_t					*wd_users_lock;
static wi_lock_t					*wd_groups_lock;

/* Held while accounts are read and given to users, so that nobody gets an older one than others have read. A command that
   changes accounts holds it from its first check until all users have the new ones, so what was checked stays true. */
static wi_lock_t					*wd_accounts_lock;

/* only one thread deletes entries of accounts */
static wi_lock_t					*wd_accounts_deletion_lock;

static wi_runtime_id_t				wd_account_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wd_account_runtime_class = {
	"wd_account_t",
	wd_account_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_accounts_init(void) {
	wd_account_runtime_id = wi_runtime_register_class(&wd_account_runtime_class);

	wd_users_lock = wi_lock_init(wi_lock_alloc());
	wd_groups_lock = wi_lock_init(wi_lock_alloc());
	wd_accounts_lock = wi_lock_init(wi_lock_alloc());
	wd_accounts_deletion_lock = wi_lock_init(wi_lock_alloc());
}



#pragma mark -

wd_account_t * wd_accounts_read_user_and_group(wi_string_t *name) {
	wd_account_t		*user, *group;
	
	user = wd_accounts_read_user(name);
	
	if(!user)
		return NULL;
	
	if(wi_string_length(user->group) > 0) {
		group = wd_accounts_read_group(user->group);
		
		if(group)
			wd_accounts_merge_group(user, group);
	}
	
	return user;
}



/* What the group has replaces what the user has, also the rights: those that are not set in the group are derived from the
   privileges of the group */
static void wd_accounts_merge_group(wd_account_t *user, wd_account_t *group) {
	/* a group without a folder leaves the user in its own */
	if(group->files && wi_string_length(group->files) == 0) {
		wi_release(group->files);
		group->files = NULL;
	}
	
	wd_accounts_copy_attributes(group, user);
	
	wi_release(user->rights);
	user->rights = wi_retain(group->rights);
	
	wi_release(user->group_identity);
	user->group_identity = wi_retain(group->identity);
}



wd_account_t * wd_accounts_read_user(wi_string_t *name) {
	return wd_accounts_read_account(WD_STORE_USER, name);
}



wd_account_t * wd_accounts_read_group(wi_string_t *name) {
	return wd_accounts_read_account(WD_STORE_GROUP, name);
}



static wd_account_t * wd_accounts_read_account(wd_store_type_t type, wi_string_t *name) {
	wd_account_t	*account;
	
	wi_lock_lock(wd_accounts_file_lock(type));
	account = wd_accounts_find_account(type, (type == WD_STORE_USER) ? wd_settings->users : wd_settings->groups, name);
	wi_lock_unlock(wd_accounts_file_lock(type));
	
	return account;
}



/* Must be called with the lock of the file held */
static wd_account_t * wd_accounts_find_account(wd_store_type_t type, wi_string_t *path, wi_string_t *name) {
	wi_file_t		*file;
	wi_array_t		*array;
	wi_string_t		*string;
	wd_account_t	*account = NULL;
	
	file = wi_file_for_reading(path);
	
	if(!file) {
		wi_log_error(WI_STR("Could not open %@: %m"), path);

		return NULL;
	}
	
	while(!account && (string = wi_file_read_config_line(file))) {
		array = wi_string_components_separated_by_string(string, WI_STR(":"));
		
		if(wi_array_count(array) > 0 && wi_is_equal(WI_ARRAY(array, 0), name))
			account = wd_accounts_account_with_line(type, string);
	}
	
	/* the pool can keep the file for much longer */
	wi_file_close(file);
	
	return account;
}



static wd_account_t * wd_accounts_account_with_line(wd_store_type_t type, wi_string_t *line) {
	wi_array_t		*fields;
	wd_account_t	*account;
	
	fields	= wi_string_components_separated_by_string(line, WI_STR(":"));
	account	= wd_account_alloc();
	
	if(type == WD_STORE_USER)
		wd_account_init_user_with_array(account, fields);
	else
		wd_account_init_group_with_array(account, fields);
	
	wd_account_set_additional_fields(account, fields, wd_identities_known_fields(type));
	
	if(account->files) {
		wi_autorelease(account->files);
		account->files = wi_retain(wd_accounts_folder(account->files));
	}
	
	return wi_autorelease(account);
}



/* The files can be from somebody else, and no client could give an account such a folder: ".." must not lead out of the
   files that are shared, also if a zero hides it */
static wi_string_t * wd_accounts_folder(wi_string_t *folder) {
	wi_string_t		*path = wi_string_with_cstring(wi_string_cstring(folder));
	
	if(wi_array_contains_data(wi_string_components_separated_by_string(path, WI_STR("/")), WI_STR("..")))
		return wd_files_canonical_path(path);
	
	return path;
}



/* With what its group gives, if there is one */
wd_accounts_result_t wd_accounts_find_user_with_identity(wi_string_t *identity, wd_account_t **account) {
	wi_enumerator_t		*enumerator;
	wi_dictionary_t		*users, *groups;
	wi_string_t			*name;
	
	users	= wd_accounts_lines_by_name(WD_STORE_USER, wd_settings->users);
	groups	= wd_accounts_lines_by_name(WD_STORE_GROUP, wd_settings->groups);
	
	if(!users || !groups)
		return WD_ACCOUNTS_FAILED;
	
	enumerator = wi_dictionary_key_enumerator(users);
	
	while((name = wi_enumerator_next_data(enumerator))) {
		if(wi_is_equal(wd_identity_in_line(WD_STORE_USER, wi_dictionary_data_for_key(users, name)), identity)) {
			*account = wd_accounts_user_and_group_with_lines(users, groups, name);
			
			return WD_ACCOUNTS_OK;
		}
	}
	
	return WD_ACCOUNTS_NOT_FOUND;
}



/* Whether there is an account whose name differs in upper and lower case at most */
wd_accounts_result_t wd_accounts_find_similar_name(wi_string_t *name) {
	wi_dictionary_t		*users;
	
	users = wd_accounts_lines_by_name(WD_STORE_USER, wd_settings->users);
	
	if(!users)
		return WD_ACCOUNTS_FAILED;
	
	return wd_accounts_have_similar_name(users, name) ? WD_ACCOUNTS_EXISTS : WD_ACCOUNTS_NOT_FOUND;
}



/* The same for accounts that were read before, by name */
wi_boolean_t wd_accounts_have_similar_name(wi_dictionary_t *accounts, wi_string_t *name) {
	wi_enumerator_t		*enumerator;
	wi_string_t			*other_name;
	
	enumerator = wi_dictionary_key_enumerator(accounts);
	
	while((other_name = wi_enumerator_next_data(enumerator))) {
		if(wi_string_case_insensitive_compare(other_name, name) == 0)
			return true;
	}
	
	return false;
}



/* By name, with an empty one for an account that has none. Returns NULL if the file can't be read. */
wi_dictionary_t * wd_accounts_identities(wd_store_type_t type) {
	wi_enumerator_t				*enumerator;
	wi_dictionary_t				*lines;
	wi_mutable_dictionary_t		*identities;
	wi_string_t					*name, *identity;
	
	lines = wd_accounts_lines_by_name(type, (type == WD_STORE_USER) ? wd_settings->users : wd_settings->groups);
	
	if(!lines)
		return NULL;
	
	identities	= wi_mutable_dictionary();
	enumerator	= wi_dictionary_key_enumerator(lines);
	
	while((name = wi_enumerator_next_data(enumerator))) {
		identity = wd_identity_in_line(type, wi_dictionary_data_for_key(lines, name));
		wi_mutable_dictionary_set_data_for_key(identities, identity ? identity : WI_STR(""), name);
	}
	
	return identities;
}



/* With what their groups give. Returns NULL if a file can't be read. */
wi_array_t * wd_accounts_all_accounts(void) {
	wi_enumerator_t			*enumerator;
	wi_dictionary_t			*users, *groups;
	wi_mutable_array_t		*accounts;
	wi_string_t				*name;
	
	users	= wd_accounts_lines_by_name(WD_STORE_USER, wd_settings->users);
	groups	= wd_accounts_lines_by_name(WD_STORE_GROUP, wd_settings->groups);
	
	if(!users || !groups)
		return NULL;
	
	accounts	= wi_mutable_array();
	enumerator	= wi_dictionary_key_enumerator(users);
	
	while((name = wi_enumerator_next_data(enumerator)))
		wi_mutable_array_add_data(accounts, wd_accounts_user_and_group_with_lines(users, groups, name));
	
	return accounts;
}



/* One wd_member_t for each account, whose identities last as long as the pool. Returns NULL if a file can't be read. Must be
   called between wd_accounts_begin_reading() and wd_accounts_end_reading(). */
wi_data_t * wd_accounts_all_members(void) {
	wi_enumerator_t		*enumerator;
	wi_array_t			*accounts;
	wi_mutable_data_t	*members;
	wd_account_t		*account;
	wd_member_t			member;
	
	accounts = wd_accounts_all_accounts();
	
	if(!accounts)
		return NULL;
	
	members		= wi_mutable_data();
	enumerator	= wi_array_data_enumerator(accounts);
	
	while((account = wi_enumerator_next_data(enumerator))) {
		member = wd_accounts_member(account);
		wi_mutable_data_append_bytes(members, &member, sizeof(member));
	}
	
	return members;
}



/* What a session of the account, with what its group gives, is on boards. Must be called between
   wd_accounts_begin_reading() and wd_accounts_end_reading(). */
static wd_member_t wd_accounts_member(wd_account_t *account) {
	return (wd_member_t) {
		.rights			= wd_rights_for_account(account, wd_accounts_counts_as_member(account)),
		.identity		= account->identity,
		.group_identity	= account->group_identity
	};
}



#pragma mark -

static wi_lock_t * wd_accounts_file_lock(wd_store_type_t type) {
	return (type == WD_STORE_USER) ? wd_users_lock : wd_groups_lock;
}



/* Returns false if another program keeps the folder locked: then the file must not be changed */
static wi_boolean_t wd_accounts_lock_file(wd_store_type_t type, wi_string_t *path, int *folder) {
	if(!wd_storage_lock_folder(path, folder))
		return false;
	
	wi_lock_lock(wd_accounts_file_lock(type));
	
	return true;
}



static void wd_accounts_unlock_file(wd_store_type_t type, int folder) {
	wi_lock_unlock(wd_accounts_file_lock(type));
	wd_storage_unlock_folder(folder);
}



/* Nobody else can change accounts, or what sessions may do. Returns false if another program keeps the folder locked. */
wi_boolean_t wd_accounts_begin_change(wi_string_t *path, int *folder) {
	if(!wd_storage_lock_folder(path, folder))
		return false;
	
	wd_accounts_begin_reading();
	
	return true;
}



void wd_accounts_end_change(int folder) {
	wd_accounts_end_reading();
	wd_storage_unlock_folder(folder);
	
	wd_boards_update_public();
}



/* The same for what depends on accounts without changing them */
void wd_accounts_begin_reading(void) {
	wi_lock_lock(wd_accounts_lock);
}



void wd_accounts_end_reading(void) {
	wi_lock_unlock(wd_accounts_lock);
}



/* Gives an identity to each account that has none. Must be called with the lock of the file held, as all that changes
   it. */
static wi_boolean_t wd_accounts_write_contents(wd_store_type_t type, wi_string_t *path, wi_string_t *contents) {
	wi_string_t		*new_contents;
	
	new_contents = wd_identities_complete_contents(type, contents);
	
	if(!wd_storage_write_file(path, new_contents, 0600))
		return false;
	
	wd_identities_warn_about_new(type, contents, new_contents);
	wd_identities_store_contents(type, new_contents);
	
	return true;
}



/* Gives an identity to each account that has none, and tells the store about all */
void wd_accounts_identify(void) {
	wd_settings_t	*settings = wd_settings;
	
	wd_accounts_identify_file(WD_STORE_USER, settings->users);
	wd_accounts_identify_file(WD_STORE_GROUP, settings->groups);
}



static void wd_accounts_identify_file(wd_store_type_t type, wi_string_t *path) {
	wi_string_t		*contents, *new_contents;
	int				folder;
	
	if(wd_storage_is_missing(path) || !wd_accounts_lock_file(type, path, &folder))
		return;
	
	contents = wd_storage_read_accounts(path);
	
	if(contents) {
		new_contents = wd_identities_complete_contents(type, contents);
		
		if(wi_is_equal(contents, new_contents) || wd_storage_write_file(path, new_contents, 0600)) {
			wd_identities_warn_about_new(type, contents, new_contents);
			wd_identities_store_contents(type, new_contents);
		}
	}
	
	wd_accounts_unlock_file(type, folder);
}



/* The same if another program has added or changed the line of this account since the files were read. Whoever checks the
   account afterwards finds what is in the file then. */
void wd_accounts_identify_for_login(wd_account_t *account) {
	wi_string_t			*name;
	wd_store_state_t	state;
	
	if(account->identity) {
		state = wd_store_account_state(WD_STORE_USER, account->identity, &name);
		
		if(state == WD_STORE_UNAVAILABLE || (state == WD_STORE_KNOWN && wi_is_equal(name, account->name)))
			return;
	}
	
	wd_accounts_identify_file(WD_STORE_USER, wd_settings->users);
}



#pragma mark -

/* What the user of this thread can hand out. Returns false if the session has ended meanwhile. Must be called between
   wd_accounts_begin_reading() and wd_accounts_end_reading(), as what follows with it. */
static wi_boolean_t wd_accounts_get_power(wd_accounts_power_t *power) {
	wd_user_t	*user = wd_users_user_for_thread();
	
	power->account	= wd_user_account(user);
	power->identity	= wd_user_identity(user);
	power->rights	= wd_user_rights(user);
	
	return (wd_user_state(user) == WD_USER_LOGGED_IN);
}



/* The changes of the rights are those of a command, or NULL, as in the following functions */
wd_accounts_result_t wd_accounts_create_user(wd_account_t *account, wi_string_t *changes) {
	wd_accounts_power_t		power;
	wd_accounts_result_t	result;
	wi_string_t				*path = wd_settings->users;
	int						folder;
	
	if(!wd_account_is_valid(account))
		return WD_ACCOUNTS_INVALID;
	
	wd_account_set_password(account, wd_password_with_token(account->password));
	
	if(!wd_accounts_begin_change(path, &folder))
		return WD_ACCOUNTS_FAILED;
	
	wi_lock_lock(wd_users_lock);
	
	if(!wd_accounts_get_power(&power) || !power.account->create_accounts) {
		result = WD_ACCOUNTS_DENIED;
	}
	else if(wd_accounts_find_account(WD_STORE_USER, path, account->name)) {
		result = WD_ACCOUNTS_EXISTS;
	} else {
		/* protocol 1.1 has no field for the folder, so a new account gets the one of its creator */
		if(!account->files && !power.account->elevate_privileges)
			account->files = wi_retain(power.account->files);
		
		if(changes)
			wd_account_set_rights(account, wd_rights_settings_by_changing(NULL, changes));
		
		result = wd_accounts_check_user(&power, account, 0, NULL);
		
		if(result == WD_ACCOUNTS_OK && !wd_accounts_replace_line(WD_STORE_USER, path, NULL, wd_account_user_line(account)))
			result = WD_ACCOUNTS_FAILED;
	}
	
	wi_lock_unlock(wd_users_lock);
	
	/* somebody who has applied for this login can no longer get it */
	if(result == WD_ACCOUNTS_OK)
		wd_store_delete_application(account->name);
	
	wd_accounts_end_change(folder);
	
	return result;
}



wd_accounts_result_t wd_accounts_create_group(wd_account_t *account, wi_string_t *changes) {
	wd_accounts_power_t		power;
	wd_accounts_result_t	result;
	wi_string_t				*path = wd_settings->groups;
	int						folder;
	
	if(!wd_account_is_valid(account))
		return WD_ACCOUNTS_INVALID;
	
	if(!wd_accounts_begin_change(path, &folder))
		return WD_ACCOUNTS_FAILED;
	
	wi_lock_lock(wd_groups_lock);
	
	if(!wd_accounts_get_power(&power) || !power.account->create_accounts) {
		result = WD_ACCOUNTS_DENIED;
	}
	else if(wd_accounts_find_account(WD_STORE_GROUP, path, account->name)) {
		result = WD_ACCOUNTS_EXISTS;
	} else {
		if(changes)
			wd_account_set_rights(account, wd_rights_settings_by_changing(NULL, changes));
		
		result = wd_accounts_check_group(&power, account, 0);
		
		if(result == WD_ACCOUNTS_OK && !wd_accounts_replace_line(WD_STORE_GROUP, path, NULL, wd_account_group_line(account)))
			result = WD_ACCOUNTS_FAILED;
	}
	
	wi_lock_unlock(wd_groups_lock);
	
	/* users can have named it before */
	if(result == WD_ACCOUNTS_OK)
		wd_accounts_load_accounts(NULL, account->name);
	
	wd_accounts_end_change(folder);
	
	return result;
}



/* Also returns what is different now, separated as in a message, as nobody else knows how it was before. The same for groups. */
wd_accounts_result_t wd_accounts_edit_user(wd_account_t *account, wi_string_t *changes, wi_string_t **differences) {
	wd_accounts_power_t		power;
	wd_account_t			*existing_account, old_account;
	wd_accounts_result_t	result;
	wd_rights_t				old_rights;
	wi_string_t				*old_group, *path = wd_settings->users;
	wi_boolean_t			keep_password;
	int						folder;
	
	if(!wd_account_is_valid(account))
		return WD_ACCOUNTS_INVALID;
	
	keep_password = (!account->password || wi_is_equal(account->password, WI_STR(WD_PASSWORD_PLACEHOLDER)));
	
	if(!keep_password)
		wd_account_set_password(account, wd_password_with_token(account->password));
	
	if(!wd_accounts_begin_change(path, &folder))
		return WD_ACCOUNTS_FAILED;
	
	wi_lock_lock(wd_users_lock);
	
	if(!wd_accounts_get_power(&power) || !power.account->edit_accounts) {
		result = WD_ACCOUNTS_DENIED;
	}
	else if(!(existing_account = wd_accounts_find_account(WD_STORE_USER, path, account->name))) {
		result = WD_ACCOUNTS_NOT_FOUND;
	} else {
		old_rights	= wd_rights_for_account(existing_account, wd_accounts_counts_as_member(existing_account));
		old_group	= wi_autorelease(wi_retain(existing_account->group));
		
		if(keep_password)
			wd_account_set_password(account, wd_password_is_hashed(existing_account->password)
				? existing_account->password
				: wd_password_with_token(existing_account->password));
		
		old_account			= *existing_account;
		old_account.group	= wi_autorelease(wi_retain(existing_account->group));
		old_account.files	= wi_autorelease(wi_retain(existing_account->files));
		old_account.rights	= wi_autorelease(wi_retain(existing_account->rights));
		
		wd_accounts_copy_attributes(account, existing_account);
		
		if(changes)
			wd_account_set_rights(existing_account, wd_rights_settings_by_changing(existing_account->rights, changes));
		
		/* fields that weren't sent keep their stored value, so it is the merged account that counts */
		result = wd_accounts_check_user(&power, existing_account, old_rights, old_group);
		
		/* which may have taken away more rights */
		*differences = wd_accounts_differences(&old_account, existing_account, !keep_password);
		
		if(result == WD_ACCOUNTS_OK && !wd_accounts_replace_line(WD_STORE_USER, path, account->name, wd_account_user_line(existing_account)))
			result = WD_ACCOUNTS_FAILED;
	}
	
	wi_lock_unlock(wd_users_lock);
	
	if(result == WD_ACCOUNTS_OK)
		wd_accounts_load_accounts(account->name, NULL);
	
	wd_accounts_end_change(folder);
	
	return result;
}



wd_accounts_result_t wd_accounts_edit_group(wd_account_t *account, wi_string_t *changes, wi_string_t **differences) {
	wd_accounts_power_t		power;
	wd_account_t			*existing_account, old_account;
	wd_accounts_result_t	result;
	wd_rights_t				old_rights;
	wi_string_t				*path = wd_settings->groups;
	wi_boolean_t			had_files;
	int						folder;
	
	if(!wd_account_is_valid(account))
		return WD_ACCOUNTS_INVALID;
	
	if(!wd_accounts_begin_change(path, &folder))
		return WD_ACCOUNTS_FAILED;
	
	wi_lock_lock(wd_users_lock);
	wi_lock_lock(wd_groups_lock);
	
	if(!wd_accounts_get_power(&power) || !power.account->edit_accounts) {
		result = WD_ACCOUNTS_DENIED;
	}
	else if(!(existing_account = wd_accounts_find_account(WD_STORE_GROUP, path, account->name))) {
		result = WD_ACCOUNTS_NOT_FOUND;
	} else {
		old_rights	= wd_rights_for_account(existing_account, true);
		had_files	= wd_account_has_folder(existing_account);
		
		old_account			= *existing_account;
		old_account.group	= wi_autorelease(wi_retain(existing_account->group));
		old_account.files	= wi_autorelease(wi_retain(existing_account->files));
		old_account.rights	= wi_autorelease(wi_retain(existing_account->rights));
		
		wd_accounts_copy_attributes(account, existing_account);
		
		if(changes)
			wd_account_set_rights(existing_account, wd_rights_settings_by_changing(existing_account->rights, changes));
		
		/* fields that weren't sent keep their stored value, so it is the merged account that counts */
		result = wd_accounts_check_group(&power, existing_account, old_rights);
		
		*differences = wd_accounts_differences(&old_account, existing_account, false);
		
		if(result == WD_ACCOUNTS_OK && had_files && !wd_account_has_folder(existing_account))
			result = wd_accounts_check_folders_of_members(&power, existing_account->name);
		
		if(result == WD_ACCOUNTS_OK && !wd_accounts_replace_line(WD_STORE_GROUP, path, account->name, wd_account_group_line(existing_account)))
			result = WD_ACCOUNTS_FAILED;
	}
	
	wi_lock_unlock(wd_groups_lock);
	wi_lock_unlock(wd_users_lock);
	
	if(result == WD_ACCOUNTS_OK)
		wd_accounts_load_accounts(NULL, account->name);
	
	wd_accounts_end_change(folder);
	
	return result;
}



/* With the entries that were written with it, if wanted. The account is gone also if those could not be deleted yet. */
wd_accounts_result_t wd_accounts_delete_user(wi_string_t *name, wi_boolean_t entries) {
	wd_accounts_power_t		power;
	wd_account_t			*account = NULL;
	wd_accounts_result_t	result = WD_ACCOUNTS_FAILED;
	wi_mutable_array_t		*reacted_boards = NULL;
	wi_string_t				*path = wd_settings->users;
	int						folder;
	
	if(entries && !wd_store_is_available())
		return WD_ACCOUNTS_FAILED;
	
	if(!wd_accounts_begin_change(path, &folder))
		return WD_ACCOUNTS_FAILED;
	
	wi_lock_lock(wd_users_lock);
	
	if(!wd_accounts_get_power(&power) || !power.account->delete_accounts || (entries && !(power.rights & WD_RIGHT_MODERATE))) {
		result = WD_ACCOUNTS_DENIED;
	}
	else if(!(account = wd_accounts_find_account(WD_STORE_USER, path, name))) {
		result = WD_ACCOUNTS_NOT_FOUND;
	}
	else if(!entries || !account->identity || wd_store_begin_deletion(account->identity)) {
		if(wd_accounts_replace_line(WD_STORE_USER, path, name, NULL))
			result = WD_ACCOUNTS_OK;
		else if(entries && account->identity)
			wd_store_finish_deletion(account->identity);
	}
	
	wi_lock_unlock(wd_users_lock);
	
	/* what was set for it on boards counts until its sessions have ended */
	if(result == WD_ACCOUNTS_OK) {
		wd_accounts_disconnect_users_with_account(name, account->identity);
		reacted_boards = wd_accounts_forget_account(WD_STORE_USER, account->identity, entries);
	}
	
	wd_accounts_end_change(folder);
	
	/* nobody can add another one now, and others need not wait for it */
	if(result == WD_ACCOUNTS_OK && entries && account->identity) {
		wi_lock_lock(wd_accounts_deletion_lock);
		
		if(!wd_accounts_delete_entries(account->identity, reacted_boards))
			result = WD_ACCOUNTS_FAILED;
		
		wi_lock_unlock(wd_accounts_deletion_lock);
	}
	
	if(reacted_boards)
		wd_reactions_publish_out_of_date(reacted_boards);
	
	return result;
}



/* A line that brings it back is another account. Returns the boards where it had reactions. Must be called with the lock of the
   accounts held. */
static wi_mutable_array_t * wd_accounts_forget_account(wd_store_type_t type, wi_string_t *identity, wi_boolean_t entries) {
	wi_mutable_array_t	*reacted_boards = NULL;
	
	if(identity) {
		/* nobody adds one in between */
		wd_server_lock_publishing();
		reacted_boards = wd_store_boards_with_reactions(identity);
		wd_store_delete_account(type, identity, entries);
		wd_server_unlock_publishing();
		
		wd_boards_forget_account(type, identity);
	}
	
	return reacted_boards ? reacted_boards : wi_mutable_array();
}



/* Goes on where a failure of the store or the end of the server has interrupted it */
void wd_accounts_finish_deletions(void) {
	wi_mutable_array_t	*reacted_boards = wi_mutable_array();
	wi_array_t			*identities;
	wi_uinteger_t		i;
	
	/* one that still runs is not unfinished */
	if(!wi_lock_trylock(wd_accounts_deletion_lock))
		return;
	
	/* after a crash, the database may only know that the account is missing */
	wd_accounts_begin_reading();
	
	identities = wd_store_unfinished_deletions();
	
	for(i = 0; identities && i < wi_array_count(identities); i++)
		wi_mutable_array_add_data(reacted_boards, wd_accounts_forget_account(WD_STORE_USER, WI_ARRAY(identities, i), true));
	
	wd_accounts_end_reading();
	
	for(i = 0; identities && i < wi_array_count(identities); i++) {
		wd_accounts_delete_entries(WI_ARRAY(identities, i), WI_ARRAY(reacted_boards, i));
		wd_reactions_publish_out_of_date(WI_ARRAY(reacted_boards, i));
	}
	
	wi_lock_unlock(wd_accounts_deletion_lock);
}



/* What is announced with it is no longer among the boards where only reactions were deleted. Must be called with the deletion
   lock, and no other one. */
static wi_boolean_t wd_accounts_delete_entries(wi_string_t *identity, wi_mutable_array_t *reacted_boards) {
	wi_boolean_t	chat, boards;
	
	chat	= wd_history_delete_entries_of_account(identity, reacted_boards);
	boards	= wd_boards_delete_entries_of_account(identity, reacted_boards);
	
	if(chat && boards)
		wd_store_finish_deletion(identity);
	
	wd_pictures_clean_up();
	
	return (chat && boards);
}



/* Either deletes the group and removes its members from it, or does nothing */
wd_accounts_result_t wd_accounts_delete_group(wi_string_t *name) {
	wd_settings_t			*settings = wd_settings;
	wd_accounts_power_t		power;
	wd_account_t			*group = NULL;
	wd_accounts_result_t	result;
	int						users_folder, groups_folder = -1;
	
	if(!wd_storage_lock_folder(settings->users, &users_folder))
		return WD_ACCOUNTS_FAILED;
	
	if(!wd_storage_folder_is_same(settings->users, settings->groups) &&
	   !wd_storage_lock_folder(settings->groups, &groups_folder)) {
		wd_storage_unlock_folder(users_folder);
		
		return WD_ACCOUNTS_FAILED;
	}
	
	wd_accounts_begin_reading();
	
	wi_lock_lock(wd_users_lock);
	wi_lock_lock(wd_groups_lock);
	
	if(!wd_accounts_get_power(&power) || !power.account->delete_accounts) {
		result = WD_ACCOUNTS_DENIED;
	}
	else if(!(group = wd_accounts_find_account(WD_STORE_GROUP, settings->groups, name))) {
		result = WD_ACCOUNTS_NOT_FOUND;
	} else {
		result = wd_accounts_check_deletion_of_group(&power, settings, group);
		
		if(result == WD_ACCOUNTS_OK && !wd_accounts_remove_group(settings, name))
			result = WD_ACCOUNTS_FAILED;
	}
	
	wi_lock_unlock(wd_groups_lock);
	wi_lock_unlock(wd_users_lock);
	
	/* what was set for it on boards counts until no session has it any more */
	if(result == WD_ACCOUNTS_OK) {
		wd_accounts_load_accounts(NULL, name);
		wd_accounts_forget_account(WD_STORE_GROUP, group->identity, false);
	}
	
	wd_accounts_end_reading();
	
	wd_storage_unlock_folder(groups_folder);
	wd_storage_unlock_folder(users_folder);
	
	wd_boards_update_public();
	
	return result;
}



/* Both files are complete before the first one is replaced, so that a full disk changes nothing */
static wi_boolean_t wd_accounts_remove_group(wd_settings_t *settings, wi_string_t *name) {
	wi_string_t		*old_users, *changed_users, *changed_groups, *users, *groups, *new_users, *new_groups;
	
	old_users		= wd_storage_read_accounts(settings->users);
	changed_users	= wd_accounts_contents_by_replacing_field(settings->users, 2, NULL, name, WI_STR(""));
	changed_groups	= wd_accounts_contents_by_replacing_line(settings->groups, name, NULL);
	
	if(!old_users || !changed_users || !changed_groups)
		return false;
	
	users		= wd_identities_complete_contents(WD_STORE_USER, changed_users);
	groups		= wd_identities_complete_contents(WD_STORE_GROUP, changed_groups);
	new_users	= wd_storage_prepare_file(settings->users, wi_string_cstring(users), wi_string_length(users), 0600);
	
	if(!new_users)
		return false;
	
	new_groups = wd_storage_prepare_file(settings->groups, wi_string_cstring(groups), wi_string_length(groups), 0600);
	
	if(!new_groups) {
		wd_storage_discard_file(new_users);
		
		return false;
	}
	
	if(!wd_storage_commit_file(settings->users, new_users)) {
		wd_storage_discard_file(new_groups);
		
		return false;
	}
	
	if(!wd_storage_commit_file(settings->groups, new_groups)) {
		if(!wd_storage_write_file(settings->users, old_users, 0600))
			wi_log_error(WI_STR("Could not restore the members of the group \"%@\", which still exists"), name);
		
		return false;
	}
	
	wd_identities_warn_about_new(WD_STORE_USER, changed_users, users);
	wd_identities_warn_about_new(WD_STORE_GROUP, changed_groups, groups);
	wd_identities_store_contents(WD_STORE_USER, users);
	wd_identities_store_contents(WD_STORE_GROUP, groups);
	
	return true;
}



/* The users file with another value of a field wherever it has the old one, for one user or without a name for all */
static wi_string_t * wd_accounts_contents_by_replacing_field(wi_string_t *path, wi_uinteger_t index, wi_string_t *name, wi_string_t *old_value, wi_string_t *new_value) {
	wi_mutable_array_t		*lines, *fields;
	wi_string_t				*contents, *line, *line_name;
	wi_uinteger_t			i, count;
	
	contents = wd_storage_read_accounts(path);
	
	if(!contents)
		return NULL;
	
	lines = wi_autorelease(wi_mutable_copy(wi_string_components_separated_by_string(contents, WI_STR("\n"))));
	count = wi_array_count(lines);
	
	for(i = 0; i < count; i++) {
		line = WI_ARRAY(lines, i);
		line_name = wd_identities_name_in_line(line);
		
		if(!line_name || (name && !wi_is_equal(line_name, name)))
			continue;
		
		fields = wi_autorelease(wi_mutable_copy(wi_string_components_separated_by_string(line, WI_STR(":"))));
		
		if(wi_array_count(fields) > index && wi_is_equal(WI_ARRAY(fields, index), old_value)) {
			wi_mutable_array_replace_data_at_index(fields, new_value, index);
			wi_mutable_array_replace_data_at_index(lines, wi_array_components_joined_by_string(fields, WI_STR(":")), i);
		}
	}
	
	return wi_array_components_joined_by_string(lines, WI_STR("\n"));
}



/* Stores the hash of a password that is still in the old format, also in this account, unless someone has changed it
   meanwhile */
void wd_accounts_upgrade_password(wd_account_t *account, wi_string_t *token) {
	wd_account_t	*existing_account;
	wi_string_t		*password, *contents, *path = wd_settings->users;
	int				folder;
	
	password = wd_password_with_token(token);
	
	if(!wd_accounts_lock_file(WD_STORE_USER, path, &folder))
		return;
	
	existing_account = wd_accounts_find_account(WD_STORE_USER, path, account->name);
	
	if(existing_account && wi_is_equal(existing_account->password, account->password)) {
		contents = wd_accounts_contents_by_replacing_field(path, 1, account->name, account->password, password);
		
		if(contents && wd_accounts_write_contents(WD_STORE_USER, path, contents)) {
			wd_account_set_password(account, password);
			
			wi_log_info(WI_STR("Stored the password of \"%@\" as a salted hash"), account->name);
		}
	}
	
	wd_accounts_unlock_file(WD_STORE_USER, folder);
}



/* Of somebody who has registered. Must be called between wd_accounts_begin_change() and wd_accounts_end_change(), after all
   checks. The password is a hash. */
wi_boolean_t wd_accounts_add_member_of_group(wi_string_t *name, wi_string_t *password, wi_string_t *group, wi_string_t *identity) {
	wd_account_t		*account;
	wi_boolean_t		result;
	
	account				= wi_autorelease(wd_account_alloc());
	account->name		= wi_retain(name);
	account->password	= wi_retain(password);
	account->group		= wi_retain(group);
	account->identity	= wi_retain(identity);
	
	wi_lock_lock(wd_users_lock);
	result = wd_accounts_replace_line(WD_STORE_USER, wd_settings->users, NULL, wd_account_user_line(account));
	wi_lock_unlock(wd_users_lock);
	
	return result;
}



/* Of the user of this thread. The old password is the hash that was checked, and the new one is a hash as well. If the
   account is another one meanwhile, or has another password, it is not found. */
wd_accounts_result_t wd_accounts_change_password(wi_string_t *old_password, wi_string_t *new_password) {
	wd_accounts_power_t		power;
	wd_account_t			*account;
	wd_accounts_result_t	result = WD_ACCOUNTS_FAILED;
	wd_user_t				*user = wd_users_user_for_thread();
	wi_string_t				*contents, *path = wd_settings->users;
	int						folder;
	
	if(!wd_accounts_begin_change(path, &folder))
		return WD_ACCOUNTS_FAILED;
	
	wi_lock_lock(wd_users_lock);
	
	if(!wd_accounts_get_power(&power) || !(power.rights & WD_RIGHT_CHANGE_PASSWORD) || !wd_user_is_member(user)) {
		result = WD_ACCOUNTS_DENIED;
	} else {
		account = wd_accounts_find_account(WD_STORE_USER, path, power.account->name);
		
		if(!account || !wd_accounts_belongs_to_user(account, user) || !wi_is_equal(account->password, old_password)) {
			result = WD_ACCOUNTS_NOT_FOUND;
		} else {
			contents = wd_accounts_contents_by_replacing_field(path, 1, account->name, old_password, new_password);
			
			if(contents && wd_accounts_write_contents(WD_STORE_USER, path, contents))
				result = WD_ACCOUNTS_OK;
		}
	}
	
	wi_lock_unlock(wd_users_lock);
	
	if(result == WD_ACCOUNTS_OK)
		wd_accounts_load_accounts(power.account->name, NULL);
	
	wd_accounts_end_change(folder);
	
	return result;
}



/* The account that ships with the server has every privilege and no password */
void wd_accounts_warn_about_empty_passwords(void) {
	wi_enumerator_t		*enumerator;
	wi_array_t			*accounts;
	wd_account_t		*account;
	
	accounts = wd_accounts_all_accounts();
	
	if(!accounts)
		return;
	
	enumerator = wi_array_data_enumerator(accounts);
	
	while((account = wi_enumerator_next_data(enumerator))) {
		if(wd_password_is_empty(account->password) && wd_accounts_has_admin_privileges(account)) {
			wi_log_warn(WI_STR("The account \"%@\" can administer the server and has no password: It can only log in from this computer until a password is set"),
				account->name);
		}
	}
}



wi_boolean_t wd_accounts_allow_login_from_ip(wd_account_t *account, wi_string_t *ip) {
	return (!wd_password_is_empty(account->password) ||
			!wd_accounts_has_admin_privileges(account) ||
			wd_connections_ip_is_loopback(ip));
}



wi_boolean_t wd_accounts_has_admin_privileges(wd_account_t *account) {
	return (account->create_accounts || account->edit_accounts || account->delete_accounts ||
			account->elevate_privileges || account->kick_users || account->ban_users);
}



#pragma mark -

/* Nobody may hand out more than they have, neither directly nor through a group; the same goes for the folder. This is
   about the whole account and not only about what was changed, as a new password is enough to take it over. */
static wd_accounts_result_t wd_accounts_check_user(const wd_accounts_power_t *power, wd_account_t *account, wd_rights_t old_rights, wi_string_t *old_group) {
	wi_dictionary_t		*groups;
	wi_string_t			*line;
	wd_account_t		*group;
	wd_member_t			result;
	wi_boolean_t		member, covered;
	
	if(power->account->elevate_privileges)
		return WD_ACCOUNTS_OK;
	
	member = wd_accounts_counts_as_member(account);
	
	if(!wd_accounts_withhold_rights(power, account, member, old_rights) ||
	   !wd_accounts_power_covers_account(power, account, member) ||
	   !wd_accounts_files_are_inside(account->files, power->account))
		return WD_ACCOUNTS_DENIED;
	
	result = (wd_member_t) { .rights = wd_rights_for_account(account, member), .identity = account->identity };
	
	if(account->group && wi_string_length(account->group) > 0) {
		groups = wd_accounts_lines_by_name(WD_STORE_GROUP, wd_settings->groups);
		
		if(!groups)
			return WD_ACCOUNTS_FAILED;
		
		line = wi_dictionary_data_for_key(groups, account->group);
		
		/* somebody else may create a group with this name later, and nobody knows what it gives then */
		if(line) {
			group					= wd_accounts_account_with_line(WD_STORE_GROUP, line);
			covered					= wd_accounts_power_covers_group(power, group, member);
			result.rights			= wd_rights_for_account(group, member);
			result.group_identity	= group->identity;
		} else {
			covered = (wi_is_equal(account->group, old_group) && wd_accounts_has_limits_of_account(power->account, account));
		}
	} else {
		covered = wd_accounts_has_limits_of_account(power->account, account);
	}
	
	return covered ? wd_accounts_check_access(power, result, NULL) : WD_ACCOUNTS_DENIED;
}



/* What counts is what a member of it gets, as guests have less */
static wd_accounts_result_t wd_accounts_check_group(const wd_accounts_power_t *power, wd_account_t *account, wd_rights_t old_rights) {
	if(power->account->elevate_privileges)
		return WD_ACCOUNTS_OK;
	
	if(!wd_accounts_withhold_rights(power, account, true, old_rights) || !wd_accounts_power_covers_group(power, account, true))
		return WD_ACCOUNTS_DENIED;
	
	return wd_accounts_check_access(power, wd_accounts_new_member(account), NULL);
}



/* A member of a group without a folder keeps the own one, so clearing the one of the group can give access as well. Must be
   called with the lock of the users held. */
static wd_accounts_result_t wd_accounts_check_folders_of_members(const wd_accounts_power_t *power, wi_string_t *name) {
	wi_enumerator_t	*enumerator;
	wi_array_t		*members;
	wd_account_t	*account;
	
	if(power->account->elevate_privileges)
		return WD_ACCOUNTS_OK;
	
	members = wd_accounts_members_of_group(wd_settings->users, name);
	
	if(!members)
		return WD_ACCOUNTS_FAILED;
	
	enumerator = wi_array_data_enumerator(members);
	
	while((account = wi_enumerator_next_data(enumerator))) {
		if(!wd_accounts_files_are_inside(account->files, power->account))
			return WD_ACCOUNTS_DENIED;
	}
	
	return WD_ACCOUNTS_OK;
}



/* The members get the privileges and rights in their own lines back. Must be called with the lock of the users held. */
static wd_accounts_result_t wd_accounts_check_deletion_of_group(const wd_accounts_power_t *power, wd_settings_t *settings, wd_account_t *group) {
	wi_enumerator_t			*enumerator;
	wi_array_t				*members;
	wd_account_t			*account;
	wd_member_t				member, old_member;
	wd_accounts_result_t	result = WD_ACCOUNTS_OK;
	
	if(power->account->elevate_privileges)
		return WD_ACCOUNTS_OK;
	
	members = wd_accounts_members_of_group(settings->users, group->name);
	
	if(!members)
		return WD_ACCOUNTS_FAILED;
	
	enumerator = wi_array_data_enumerator(members);
	
	while((account = wi_enumerator_next_data(enumerator))) {
		if(!wd_accounts_power_covers_account(power, account, wd_accounts_counts_as_member(account)) ||
		   !wd_accounts_has_limits_of_account(power->account, account) ||
		   !wd_accounts_files_are_inside(account->files, power->account))
			return WD_ACCOUNTS_DENIED;
	}
	
	/* a group without members is no reason to do it while the store fails */
	if(wi_array_count(members) == 0)
		return wd_store_is_available() ? WD_ACCOUNTS_OK : WD_ACCOUNTS_FAILED;
	
	enumerator = wi_array_data_enumerator(members);
	
	while(result == WD_ACCOUNTS_OK && (account = wi_enumerator_next_data(enumerator))) {
		member		= wd_accounts_member(account);
		old_member	= (wd_member_t) {
			.rights			= wd_rights_for_account(group, wd_accounts_counts_as_member(account)),
			.identity		= account->identity,
			.group_identity	= group->identity
		};
		
		result = wd_accounts_check_access(power, member, &old_member);
	}
	
	return result;
}



/* The accounts as in their own lines, or NULL if they can't be read */
static wi_array_t * wd_accounts_members_of_group(wi_string_t *path, wi_string_t *name) {
	wi_enumerator_t		*enumerator;
	wi_mutable_array_t	*members;
	wi_string_t			*contents, *line;
	wd_account_t		*account;
	
	contents = wd_storage_read_accounts(path);
	
	if(!contents)
		return NULL;
	
	members		= wi_mutable_array();
	enumerator	= wi_array_data_enumerator(wi_string_components_separated_by_string(contents, WI_STR("\n")));
	
	while((line = wi_enumerator_next_data(enumerator))) {
		if(!wd_identities_name_in_line(line))
			continue;
		
		account = wd_accounts_account_with_line(WD_STORE_USER, line);
		
		if(wi_is_equal(account->group, name))
			wi_mutable_array_add_data(members, account);
	}
	
	return members;
}



/* The last check, for all that change what somebody can do on boards. Only the store knows about them. What the old member,
   if there is one, could do before is not new. */
static wd_accounts_result_t wd_accounts_check_access(const wd_accounts_power_t *power, wd_member_t member, const wd_member_t *old_member) {
	wd_member_t			user;
	wi_boolean_t		covered;
	
	user = (wd_member_t) { .rights = power->rights, .identity = power->identity, .group_identity = power->account->group_identity };
	
	if(!wd_boards_compare_members(&user, &member, old_member, &covered))
		return WD_ACCOUNTS_FAILED;
	
	return covered ? WD_ACCOUNTS_OK : WD_ACCOUNTS_DENIED;
}



/* Somebody in the group for whose account nothing was set */
static wd_member_t wd_accounts_new_member(wd_account_t *group) {
	return (wd_member_t) { .rights = wd_rights_for_account(group, true), .group_identity = group->identity };
}



/* Plain sessions can't name rights. So one that would only be new because the privileges give it is set to 0 if the user
   does not have it. Returns false if the account has such a right for another reason. */
static wi_boolean_t wd_accounts_withhold_rights(const wd_accounts_power_t *power, wd_account_t *account, wi_boolean_t member, wd_rights_t old_rights) {
	wd_rights_t		rights;
	
	rights = wd_rights_for_account(account, member) & ~(power->rights | WD_RIGHTS_WITHOUT_POWER);
	
	if(rights & (wd_rights_set_in_settings(account->rights) | old_rights))
		return false;
	
	if(rights)
		wd_account_set_rights(account, wd_rights_settings_by_denying(account->rights, rights));
	
	return true;
}



static wi_boolean_t wd_accounts_power_covers_account(const wd_accounts_power_t *power, wd_account_t *account, wi_boolean_t member) {
	return (wd_accounts_has_privileges_of_account(power->account, account) &&
			(wd_rights_for_account(account, member) & ~(power->rights | WD_RIGHTS_WITHOUT_POWER)) == 0 &&
			!wd_rights_settings_exceed(account->rights, power->account->rights));
}



/* A group without a folder leaves its users in their own */
static wi_boolean_t wd_accounts_power_covers_group(const wd_accounts_power_t *power, wd_account_t *group, wi_boolean_t member) {
	return (wd_accounts_power_covers_account(power, group, member) &&
			wd_accounts_has_limits_of_account(power->account, group) &&
			(!wd_account_has_folder(group) || wd_accounts_files_are_inside(group->files, power->account)));
}



/* The same for somebody who gets a new account in the group, which has no folder of its own */
static wi_boolean_t wd_accounts_power_covers_new_member(const wd_accounts_power_t *power, wd_account_t *group) {
	return (power->account->elevate_privileges ||
			(wd_accounts_power_covers_group(power, group, true) &&
			 wd_accounts_files_are_inside(wd_account_has_folder(group) ? group->files : NULL, power->account)));
}



/* Whether the user of this thread can let others create accounts in the group. Must be called between
   wd_accounts_begin_reading() and wd_accounts_end_reading(). */
wd_accounts_result_t wd_accounts_check_invitation(wd_account_t *group) {
	wd_accounts_power_t		power;
	
	if(!wd_accounts_get_power(&power) || !(power.rights & WD_RIGHT_INVITE))
		return WD_ACCOUNTS_DENIED;
	
	return wd_accounts_check_new_member(&power, group);
}



/* Whether the user can let others register in the group. Must be called between wd_accounts_begin_reading() and
   wd_accounts_end_reading(). */
wd_accounts_result_t wd_accounts_check_group_for_registration(wd_account_t *group) {
	wd_accounts_power_t		power;
	
	return wd_accounts_get_power(&power) ? wd_accounts_check_new_member(&power, group) : WD_ACCOUNTS_DENIED;
}



static wd_accounts_result_t wd_accounts_check_new_member(const wd_accounts_power_t *power, wd_account_t *group) {
	if(!wd_accounts_power_covers_new_member(power, group))
		return WD_ACCOUNTS_DENIED;
	
	return power->account->elevate_privileges ? WD_ACCOUNTS_OK : wd_accounts_check_access(power, wd_accounts_new_member(group), NULL);
}



/* The same for the account with this identity, whose user need not be there. Without a group, only the right counts. */
wd_accounts_result_t wd_accounts_check_invitation_by_account(wi_string_t *identity, wd_account_t *group, wd_account_t **account) {
	wd_accounts_power_t		power;
	wd_accounts_result_t	result;
	
	result = wd_accounts_find_user_with_identity(identity, account);
	
	if(result != WD_ACCOUNTS_OK)
		return result;
	
	power.account	= *account;
	power.identity	= power.account->identity;
	power.rights	= wd_rights_for_account(power.account, wd_accounts_is_member(power.account));
	
	if(!(power.rights & WD_RIGHT_INVITE) || (group && !wd_accounts_power_covers_new_member(&power, group)))
		return WD_ACCOUNTS_DENIED;
	
	if(!group || power.account->elevate_privileges)
		return WD_ACCOUNTS_OK;
	
	return wd_accounts_check_access(&power, wd_accounts_new_member(group), NULL);
}



#pragma mark -

static wi_boolean_t wd_accounts_has_privileges_of_account(wd_account_t *user_account, wd_account_t *account) {
	if(account->get_user_info && !user_account->get_user_info)
		return false;

	if(account->broadcast && !user_account->broadcast)
		return false;

	if(account->post_news && !user_account->post_news)
		return false;

	if(account->clear_news && !user_account->clear_news)
		return false;

	if(account->download && !user_account->download)
		return false;

	if(account->upload && !user_account->upload)
		return false;

	if(account->upload_anywhere && !user_account->upload_anywhere)
		return false;

	if(account->create_folders && !user_account->create_folders)
		return false;

	if(account->alter_files && !user_account->alter_files)
		return false;

	if(account->delete_files && !user_account->delete_files)
		return false;

	if(account->view_dropboxes && !user_account->view_dropboxes)
		return false;

	if(account->create_accounts && !user_account->create_accounts)
		return false;

	if(account->edit_accounts && !user_account->edit_accounts)
		return false;

	if(account->delete_accounts && !user_account->delete_accounts)
		return false;

	if(account->elevate_privileges && !user_account->elevate_privileges)
		return false;

	if(account->kick_users && !user_account->kick_users)
		return false;

	if(account->ban_users && !user_account->ban_users)
		return false;

	if(account->cannot_be_kicked && !user_account->cannot_be_kicked)
		return false;

	if(account->set_topic && !user_account->set_topic)
		return false;
	
	return true;
}



static wi_boolean_t wd_accounts_has_limits_of_account(wd_account_t *user_account, wd_account_t *account) {
	return (wd_accounts_limit_is_inside(account->download_speed, user_account->download_speed) &&
			wd_accounts_limit_is_inside(account->upload_speed, user_account->upload_speed) &&
			wd_accounts_limit_is_inside(account->download_limit, user_account->download_limit) &&
			wd_accounts_limit_is_inside(account->upload_limit, user_account->upload_limit));
}



/* 0 is no limit */
static wi_boolean_t wd_accounts_limit_is_inside(wi_uinteger_t limit, wi_uinteger_t user_limit) {
	return (user_limit == 0 || (limit > 0 && limit <= user_limit));
}



static wi_boolean_t wd_accounts_files_are_inside(wi_string_t *files, wd_account_t *user_account) {
	return wd_files_path_is_inside(files ? files : WI_STR("/"), user_account->files ? user_account->files : WI_STR("/"));
}



/* Checking a password takes time, in which the account may have been changed or replaced by another one of that name.
   Returns false then: what has been checked is no longer true. The user is logged in before the account can be deleted
   or loaded again, because that concerns only those who are. */
wi_boolean_t wd_accounts_set_account_for_login(wd_account_t *checked_account) {
	wd_user_t		*user = wd_users_user_for_thread();
	wd_account_t	*account;
	wi_boolean_t	result = false;
	
	wi_lock_lock(wd_accounts_lock);
	
	account = wd_accounts_read_user_and_group(wd_user_login(user));
	
	if(account && wi_is_equal(account->password, checked_account->password) &&
	   (!checked_account->identity || wi_is_equal(account->identity, checked_account->identity)) &&
	   wd_accounts_allow_login_from_ip(account, wd_user_ip(user))) {
		wd_accounts_drop_deleted_identity(account);
		
		wd_server_lock_publishing();
		wd_user_begin_session(user, account, wd_accounts_is_member(account));
		wd_history_begin_session(user);
		wd_boards_begin_session(user);
		wd_server_unlock_publishing();
		
		result = true;
	}
	
	wi_lock_unlock(wd_accounts_lock);
	
	return result;
}



/* Accounts without a password are shared by people who don't know each other */
wi_boolean_t wd_accounts_is_member(wd_account_t *account) {
	return (!wd_password_is_empty(account->password) && !wi_is_equal(account->name, WI_STR("guest")));
}



/* A session stays one of a member when the account loses its password, and so has what the account gives to members. Must be
   called between wd_accounts_begin_reading() and wd_accounts_end_reading(). */
static wi_boolean_t wd_accounts_counts_as_member(wd_account_t *account) {
	return (wd_accounts_is_member(account) || wd_users_member_is_logged_in(account->name));
}



/* Whether this account, which now has the login of the user, is the one of the session. A session has no identity if the
   file could not be written at the login. The account is the same then if it has the same password, whose hash is unique. */
static wi_boolean_t wd_accounts_belongs_to_user(wd_account_t *account, wd_user_t *user) {
	wi_string_t		*identity = wd_user_identity(user);
	
	if(identity)
		return wi_is_equal(account->identity, identity);
	
	wd_accounts_drop_deleted_identity(account);
	
	return (!account->identity || wi_is_equal(account->password, wd_user_account(user)->password));
}



/* If the file can't be written, an account that was deleted and came back still has its old identity there */
static void wd_accounts_drop_deleted_identity(wd_account_t *account) {
	wi_string_t		*name;
	
	if(account->identity && wd_store_account_state(WD_STORE_USER, account->identity, &name) == WD_STORE_DELETED) {
		wi_release(account->identity);
		account->identity = NULL;
	}
}



/* Another program may have changed the files */
void wd_accounts_reload_accounts_for_all_users(void) {
	wd_accounts_identify();
	
	wd_accounts_begin_reading();
	wd_accounts_load_accounts(NULL, NULL);
	wd_accounts_end_reading();
}



#pragma mark -

/* Replaces the line of an account; without a name the line is added, without a line the account is removed */
static wi_boolean_t wd_accounts_replace_line(wd_store_type_t type, wi_string_t *path, wi_string_t *name, wi_string_t *new_line) {
	wi_string_t		*contents;
	
	contents = wd_accounts_contents_by_replacing_line(path, name, new_line);
	
	return (contents && wd_accounts_write_contents(type, path, contents));
}



static wi_string_t * wd_accounts_contents_by_replacing_line(wi_string_t *path, wi_string_t *name, wi_string_t *new_line) {
	wi_mutable_array_t	*lines;
	wi_string_t			*contents;
	wi_uinteger_t		i, count;
	
	contents = wd_storage_read_accounts(path);
	
	if(!contents)
		return NULL;
	
	lines = wi_autorelease(wi_mutable_copy(wi_string_components_separated_by_string(contents, WI_STR("\n"))));
	count = wi_array_count(lines);
	
	/* the last component is empty if the file ends with a newline */
	if(count > 0 && wi_string_length(wi_array_last_data(lines)) == 0)
		wi_mutable_array_remove_data_at_index(lines, --count);
	
	for(i = 0; name && i < count; i++) {
		if(wi_is_equal(wd_identities_name_in_line(WI_ARRAY(lines, i)), name)) {
			if(new_line)
				wi_mutable_array_replace_data_at_index(lines, new_line, i);
			else
				wi_mutable_array_remove_data_at_index(lines, i);
			
			break;
		}
	}
	
	if(!name)
		wi_mutable_array_add_data(lines, new_line);
	
	if(wi_array_count(lines) > 0)
		wi_mutable_array_add_data(lines, WI_STR(""));
	
	return wi_array_components_joined_by_string(lines, WI_STR("\n"));
}



/* Gives new accounts to the sessions with the name of a user or a group, or to all of them. Everything is read before the
   first one changes, so that nobody sees a mixture of old and new ones. Must be called between
   wd_accounts_begin_reading() and wd_accounts_end_reading(). */
static void wd_accounts_load_accounts(wi_string_t *user_name, wi_string_t *group_name) {
	wi_array_t				*sessions;
	wi_dictionary_t			*users, *groups;
	wd_accounts_change_t	*changes;
	wd_user_t				*user;
	wd_account_t			*account;
	wi_uinteger_t			i, count = 0;
	
	users	= wd_accounts_lines_by_name(WD_STORE_USER, wd_settings->users);
	groups	= wd_accounts_lines_by_name(WD_STORE_GROUP, wd_settings->groups);
	
	/* nobody knows what is in a file that can't be read, so all sessions stay as they are */
	if(users && groups) {
		sessions	= wd_users_all_users();
		changes		= wi_malloc(wi_array_count(sessions) * sizeof(wd_accounts_change_t));
		
		for(i = 0; i < wi_array_count(sessions); i++) {
			user	= WI_ARRAY(sessions, i);
			account	= wd_user_account(user);
			
			if(!account || (user_name && !wi_is_equal(account->name, user_name)) ||
			   (group_name && !wi_is_equal(account->group, group_name)))
				continue;
			
			account = wd_accounts_user_and_group_with_lines(users, groups, account->name);
			
			if(account && !wd_accounts_belongs_to_user(account, user))
				account = NULL;
			
			changes[count].user				= user;
			changes[count].account			= account;
			changes[count].admin_changed	= false;
			count++;
		}
		
		wd_accounts_apply_changes(changes, count);
		
		wi_free(changes);
	}
}



/* Returns NULL if the file can't be read. Of several lines with the same name, the first one counts. */
static wi_dictionary_t * wd_accounts_lines_by_name(wd_store_type_t type, wi_string_t *path) {
	wi_enumerator_t				*enumerator;
	wi_mutable_dictionary_t		*lines;
	wi_string_t					*contents, *line, *name;
	
	if(type == WD_STORE_GROUP && wd_storage_is_missing(path))
		return wi_dictionary();
	
	wi_lock_lock(wd_accounts_file_lock(type));
	contents = wd_storage_read_accounts(path);
	wi_lock_unlock(wd_accounts_file_lock(type));
	
	if(!contents)
		return NULL;
	
	lines		= wi_mutable_dictionary();
	enumerator	= wi_array_data_enumerator(wi_string_components_separated_by_string(contents, WI_STR("\n")));
	
	while((line = wi_enumerator_next_data(enumerator))) {
		if(wi_string_length(line) == 0 || wi_string_has_prefix(line, WI_STR("#")))
			continue;
		
		name = wi_array_first_data(wi_string_components_separated_by_string(line, WI_STR(":")));
		
		if(!wi_dictionary_contains_key(lines, name))
			wi_mutable_dictionary_set_data_for_key(lines, line, name);
	}
	
	return lines;
}



static wd_account_t * wd_accounts_user_and_group_with_lines(wi_dictionary_t *users, wi_dictionary_t *groups, wi_string_t *name) {
	wd_account_t	*user;
	wi_string_t		*line;
	
	line = wi_dictionary_data_for_key(users, name);
	
	if(!line)
		return NULL;
	
	user = wd_accounts_account_with_line(WD_STORE_USER, line);
	line = (wi_string_length(user->group) > 0) ? wi_dictionary_data_for_key(groups, user->group) : NULL;
	
	if(line)
		wd_accounts_merge_group(user, wd_accounts_account_with_line(WD_STORE_GROUP, line));
	
	return user;
}



/* In a single step for all others. Must be called with the lock of the accounts held. */
static void wd_accounts_apply_changes(wd_accounts_change_t *changes, wi_uinteger_t count) {
	wd_accounts_change_t	*change;
	wi_uinteger_t			i;
	wd_rights_t				rights;
	wi_boolean_t			admin;
	
	wd_server_lock_publishing();
	
	for(i = 0; i < count; i++) {
		change = &changes[i];
		
		if(change->account) {
			admin	= wd_user_is_admin(change->user);
			rights	= wd_user_rights(change->user);
			wd_user_set_account(change->user, change->account);
			wd_history_change_session(change->user, rights);
			change->admin_changed = (admin != wd_user_is_admin(change->user));
		} else {
			wd_accounts_disconnect_user(change->user);
		}
	}
	
	for(i = 0; i < count; i++) {
		change = &changes[i];
		
		if(change->admin_changed)
			wd_user_publish_status(change->user);
		
		if(change->account) {
			wd_accounts_sreply_privileges(change->user);
			wd_boards_change_session(change->user);
		}
	}
	
	wd_server_unlock_publishing();
}



/* The name in a session can be an older one, if another program has renamed the account. Must be called with the lock of
   the accounts held. */
static void wd_accounts_disconnect_users_with_account(wi_string_t *name, wi_string_t *identity) {
	wi_enumerator_t		*enumerator;
	wd_user_t			*user;
	wd_account_t		*account;
	
	wd_server_lock_publishing();
	
	enumerator = wi_array_data_enumerator(wd_users_all_users());
	
	while((user = wi_enumerator_next_data(enumerator))) {
		account = wd_user_account(user);
		
		if(account && (wi_is_equal(account->name, name) || (identity && wi_is_equal(wd_user_identity(user), identity))))
			wd_accounts_disconnect_user(user);
	}
	
	wd_server_unlock_publishing();
}



/* Must be called with the locks of the accounts and of publishing held. The thread of the user announces the parting,
   after the login if that is still being answered. */
static void wd_accounts_disconnect_user(wd_user_t *user) {
	if(wd_user_state(user) != WD_USER_LOGGED_IN)
		return;
	
	wi_log_info(WI_STR("Disconnecting %@: The account was deleted or belongs to somebody else now"), wd_user_identifier(user));
	
	wd_user_set_state(user, WD_USER_ACCOUNT_DELETED);
}



static void wd_accounts_sreply_privileges(wd_user_t *user) {
	wd_account_t	*account = wd_user_account(user);
	wd_message_t	*message;
	wi_uinteger_t	i;
	const uint32_t	privileges[] = {
		account->get_user_info,
		account->broadcast,
		account->post_news,
		account->clear_news,
		account->download,
		account->upload,
		account->upload_anywhere,
		account->create_folders,
		account->alter_files,
		account->delete_files,
		account->view_dropboxes,
		account->create_accounts,
		account->edit_accounts,
		account->delete_accounts,
		account->elevate_privileges,
		account->kick_users,
		account->ban_users,
		account->cannot_be_kicked,
		account->download_speed,
		account->upload_speed,
		account->download_limit,
		account->upload_limit,
		account->set_topic
	};
	
	message = wd_message_with_number(602);
	
	for(i = 0; i < WI_ARRAY_SIZE(privileges); i++)
		wd_message_add_field(message, WI_STR("%u"), privileges[i]);
	
	/* sessions that can change entries need to know who may delete those of others */
	wd_message_add_attribute(message, WD_FEATURE_RIGHTS | WD_FEATURE_CHANGE, WI_STR("effective=%@"), wd_rights_names(wd_user_rights(user)));
	
	wd_sreply_message(user, message);
}



static wi_boolean_t wd_accounts_have_same_privileges(const wd_account_t *account, const wd_account_t *other_account) {
	return (account->get_user_info == other_account->get_user_info &&
			account->broadcast == other_account->broadcast &&
			account->post_news == other_account->post_news &&
			account->clear_news == other_account->clear_news &&
			account->download == other_account->download &&
			account->upload == other_account->upload &&
			account->upload_anywhere == other_account->upload_anywhere &&
			account->create_folders == other_account->create_folders &&
			account->alter_files == other_account->alter_files &&
			account->delete_files == other_account->delete_files &&
			account->view_dropboxes == other_account->view_dropboxes &&
			account->create_accounts == other_account->create_accounts &&
			account->edit_accounts == other_account->edit_accounts &&
			account->delete_accounts == other_account->delete_accounts &&
			account->elevate_privileges == other_account->elevate_privileges &&
			account->kick_users == other_account->kick_users &&
			account->ban_users == other_account->ban_users &&
			account->cannot_be_kicked == other_account->cannot_be_kicked &&
			account->set_topic == other_account->set_topic);
}



static wi_string_t * wd_accounts_differences(const wd_account_t *old_account, const wd_account_t *account, wi_boolean_t is_password_different) {
	wi_mutable_array_t	*differences;
	
	differences = wi_mutable_array();
	
	if(is_password_different)
		wi_mutable_array_add_data(differences, WI_STR("password"));
	
	if(!wd_accounts_have_same_string(old_account->group, account->group))
		wi_mutable_array_add_data(differences, WI_STR("group"));
	
	if(!wd_accounts_have_same_privileges(old_account, account))
		wi_mutable_array_add_data(differences, WI_STR("privileges"));
	
	if(!wd_accounts_have_same_string(old_account->rights, account->rights))
		wi_mutable_array_add_data(differences, WI_STR("rights"));
	
	if(old_account->download_speed != account->download_speed || old_account->upload_speed != account->upload_speed ||
	   old_account->download_limit != account->download_limit || old_account->upload_limit != account->upload_limit)
		wi_mutable_array_add_data(differences, WI_STR("limits"));
	
	if(!wd_accounts_have_same_string(old_account->files, account->files))
		wi_mutable_array_add_data(differences, WI_STR("folder"));
	
	return wi_array_components_joined_by_string(differences, WI_STR(WD_GROUP_SEPARATOR_STR));
}



/* None is the same as an empty one */
static wi_boolean_t wd_accounts_have_same_string(wi_string_t *string, wi_string_t *other_string) {
	return wi_is_equal(string ? string : WI_STR(""), other_string ? other_string : WI_STR(""));
}



static void wd_accounts_copy_attributes(wd_account_t *src_account, wd_account_t *dst_account) {
	if(src_account->password) {
		wi_release(dst_account->password);
		dst_account->password		= wi_retain(src_account->password);
	}
	
	if(src_account->group) {
		wi_release(dst_account->group);
		dst_account->group			= wi_retain(src_account->group);
	}
	
	dst_account->get_user_info		= src_account->get_user_info;
	dst_account->broadcast			= src_account->broadcast;
	dst_account->post_news			= src_account->post_news;
	dst_account->clear_news			= src_account->clear_news;
	dst_account->download			= src_account->download;
	dst_account->upload				= src_account->upload;
	dst_account->upload_anywhere	= src_account->upload_anywhere;
	dst_account->create_folders		= src_account->create_folders;
	dst_account->alter_files		= src_account->alter_files;
	dst_account->delete_files		= src_account->delete_files;
	dst_account->view_dropboxes		= src_account->view_dropboxes;
	dst_account->create_accounts	= src_account->create_accounts;
	dst_account->edit_accounts		= src_account->edit_accounts;
	dst_account->delete_accounts	= src_account->delete_accounts;
	dst_account->elevate_privileges	= src_account->elevate_privileges;
	dst_account->kick_users			= src_account->kick_users;
	dst_account->ban_users			= src_account->ban_users;
	dst_account->cannot_be_kicked	= src_account->cannot_be_kicked;
	dst_account->download_speed		= src_account->download_speed;
	dst_account->upload_speed		= src_account->upload_speed;
	dst_account->download_limit		= src_account->download_limit;
	dst_account->upload_limit		= src_account->upload_limit;
	dst_account->set_topic			= src_account->set_topic;
	
	if(src_account->files) {
		wi_release(dst_account->files);
		dst_account->files			= wi_retain(src_account->files);
	}
}



#pragma mark -

void wd_accounts_reply_privileges(void) {
	wd_accounts_sreply_privileges(wd_users_user_for_thread());
}



void wd_accounts_reply_user_account(wi_string_t *name) {
	wd_account_t		*account;
	wd_message_t		*message;
	wi_string_t			*inviter;
	
	account = wd_accounts_read_user(name);
	
	if(!account) {
		wd_reply(513, WI_STR("Account Not Found"));
		
		return;
	}

	message = wd_message_with_number(600);
	wd_message_add_field(message, WI_STR("%#@%c%#@%c%#@%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%u%c%u%c%u%c%u%c%d"),
			 account->name,						WD_FIELD_SEPARATOR,
			 wd_password_is_empty(account->password) ? NULL : WI_STR(WD_PASSWORD_PLACEHOLDER),
			 									WD_FIELD_SEPARATOR,
			 account->group,					WD_FIELD_SEPARATOR,
			 account->get_user_info,			WD_FIELD_SEPARATOR,
			 account->broadcast,				WD_FIELD_SEPARATOR,
			 account->post_news,				WD_FIELD_SEPARATOR,
			 account->clear_news,				WD_FIELD_SEPARATOR,
			 account->download,					WD_FIELD_SEPARATOR,
			 account->upload,					WD_FIELD_SEPARATOR,
			 account->upload_anywhere,			WD_FIELD_SEPARATOR,
			 account->create_folders,			WD_FIELD_SEPARATOR,
			 account->alter_files,				WD_FIELD_SEPARATOR,
			 account->delete_files,				WD_FIELD_SEPARATOR,
			 account->view_dropboxes,			WD_FIELD_SEPARATOR,
			 account->create_accounts,			WD_FIELD_SEPARATOR,
			 account->edit_accounts,			WD_FIELD_SEPARATOR,
			 account->delete_accounts,			WD_FIELD_SEPARATOR,
			 account->elevate_privileges,		WD_FIELD_SEPARATOR,
			 account->kick_users,				WD_FIELD_SEPARATOR,
			 account->ban_users,				WD_FIELD_SEPARATOR,
			 account->cannot_be_kicked,			WD_FIELD_SEPARATOR,
			 account->download_speed,			WD_FIELD_SEPARATOR,
			 account->upload_speed,				WD_FIELD_SEPARATOR,
			 account->download_limit,			WD_FIELD_SEPARATOR,
			 account->upload_limit,				WD_FIELD_SEPARATOR,
			 account->set_topic);
	
	wd_accounts_add_rights(message, account, wd_accounts_is_member(account));
	
	inviter = account->identity ? wd_store_inviter(account->identity) : NULL;
	
	if(inviter)
		wd_message_add_attribute(message, WD_FEATURE_ACCOUNT, WI_STR("inviter=%@"), wd_text_line(inviter, WD_TEXT_NAME_LIMIT));
	
	wd_reply_message(message);
}



void wd_accounts_reply_group_account(wi_string_t *name) {
	wd_account_t		*account;
	wd_message_t		*message;
	
	account = wd_accounts_read_group(name);
	
	if(!account) {
		wd_reply(513, WI_STR("Account Not Found"));
		
		return;
	}

	message = wd_message_with_number(601);
	wd_message_add_field(message, WI_STR("%#@%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%d%c%u%c%u%c%u%c%u%c%d"),
			 account->name,					WD_FIELD_SEPARATOR,
			 account->get_user_info,		WD_FIELD_SEPARATOR,
			 account->broadcast,			WD_FIELD_SEPARATOR,
			 account->post_news,			WD_FIELD_SEPARATOR,
			 account->clear_news,			WD_FIELD_SEPARATOR,
			 account->download,				WD_FIELD_SEPARATOR,
			 account->upload,				WD_FIELD_SEPARATOR,
			 account->upload_anywhere,		WD_FIELD_SEPARATOR,
			 account->create_folders,		WD_FIELD_SEPARATOR,
			 account->alter_files,			WD_FIELD_SEPARATOR,
			 account->delete_files,			WD_FIELD_SEPARATOR,
			 account->view_dropboxes,		WD_FIELD_SEPARATOR,
			 account->create_accounts,		WD_FIELD_SEPARATOR,
			 account->edit_accounts,		WD_FIELD_SEPARATOR,
			 account->delete_accounts,		WD_FIELD_SEPARATOR,
			 account->elevate_privileges,	WD_FIELD_SEPARATOR,
			 account->kick_users,			WD_FIELD_SEPARATOR,
			 account->ban_users,			WD_FIELD_SEPARATOR,
			 account->cannot_be_kicked,		WD_FIELD_SEPARATOR,
			 account->download_speed,		WD_FIELD_SEPARATOR,
			 account->upload_speed,			WD_FIELD_SEPARATOR,
			 account->download_limit,		WD_FIELD_SEPARATOR,
			 account->upload_limit,			WD_FIELD_SEPARATOR,
			 account->set_topic);
	
	wd_accounts_add_rights(message, account, true);
	
	wd_reply_message(message);
}



/* Of the account itself, what was set and what results from it */
static void wd_accounts_add_rights(wd_message_t *message, wd_account_t *account, wi_boolean_t member) {
	wd_message_add_attribute(message, WD_FEATURE_RIGHTS, WI_STR("rights=%@"), wd_rights_well_formed_settings(account->rights));
	wd_message_add_attribute(message, WD_FEATURE_RIGHTS, WI_STR("effective=%@"), wd_rights_names(wd_rights_for_account(account, member)));
}



void wd_accounts_reply_user_list(void) {
	wd_accounts_reply_names(wd_settings->users, wd_users_lock, 610);
}



void wd_accounts_reply_group_list(void) {
	wd_accounts_reply_names(wd_settings->groups, wd_groups_lock, 620);
}



static void wd_accounts_reply_names(wi_string_t *path, wi_lock_t *lock, uint32_t n) {
	wi_enumerator_t	*enumerator;
	wi_string_t		*contents, *line, *name;
	
	wi_lock_lock(lock);
	contents = wd_storage_read_accounts(path);
	wi_lock_unlock(lock);
	
	if(contents) {
		enumerator = wi_array_data_enumerator(wi_string_components_separated_by_string(contents, WI_STR("\n")));
		
		while((line = wi_enumerator_next_data(enumerator))) {
			name = wd_identities_name_in_line(line);
			
			if(name)
				wd_reply(n, WI_STR("%#@"), name);
		}
	} else {
		wd_command_fail(500);
	}
	
	wd_reply(n + 1, WI_STR("Done"));
}



#pragma mark -

wd_account_t * wd_account_alloc(void) {
	return wi_runtime_create_instance(wd_account_runtime_id, sizeof(wd_account_t));
}



wd_account_t * wd_account_init_user_with_array(wd_account_t *account, wi_array_t *array) {
	wi_uinteger_t	count;
	
	count						= wi_array_count(array);
	account->name				= WD_ACCOUNT_GET_INSTANCE(array, count, 0);
	account->password			= WD_ACCOUNT_GET_INSTANCE(array, count, 1);
	account->group				= WD_ACCOUNT_GET_INSTANCE(array, count, 2);
	account->get_user_info		= WD_ACCOUNT_GET_BOOL(array, count, 3);
	account->broadcast			= WD_ACCOUNT_GET_BOOL(array, count, 4);
	account->post_news			= WD_ACCOUNT_GET_BOOL(array, count, 5);
	account->clear_news			= WD_ACCOUNT_GET_BOOL(array, count, 6);
	account->download			= WD_ACCOUNT_GET_BOOL(array, count, 7);
	account->upload				= WD_ACCOUNT_GET_BOOL(array, count, 8);
	account->upload_anywhere	= WD_ACCOUNT_GET_BOOL(array, count, 9);
	account->create_folders		= WD_ACCOUNT_GET_BOOL(array, count, 10);
	account->alter_files		= WD_ACCOUNT_GET_BOOL(array, count, 11);
	account->delete_files		= WD_ACCOUNT_GET_BOOL(array, count, 12);
	account->view_dropboxes		= WD_ACCOUNT_GET_BOOL(array, count, 13);
	account->create_accounts	= WD_ACCOUNT_GET_BOOL(array, count, 14);
	account->edit_accounts		= WD_ACCOUNT_GET_BOOL(array, count, 15);
	account->delete_accounts	= WD_ACCOUNT_GET_BOOL(array, count, 16);
	account->elevate_privileges	= WD_ACCOUNT_GET_BOOL(array, count, 17);
	account->kick_users			= WD_ACCOUNT_GET_BOOL(array, count, 18);
	account->ban_users			= WD_ACCOUNT_GET_BOOL(array, count, 19);
	account->cannot_be_kicked	= WD_ACCOUNT_GET_BOOL(array, count, 20);
	account->download_speed		= WD_ACCOUNT_GET_UINT32(array, count, 21);
	account->upload_speed		= WD_ACCOUNT_GET_UINT32(array, count, 22);
	account->download_limit		= WD_ACCOUNT_GET_UINT32(array, count, 23);
	account->upload_limit		= WD_ACCOUNT_GET_UINT32(array, count, 24);
	account->set_topic			= WD_ACCOUNT_GET_BOOL(array, count, 25);
	account->files				= WD_ACCOUNT_GET_INSTANCE(array, count, 26);

	return account;
}



wd_account_t * wd_account_init_group_with_array(wd_account_t *account, wi_array_t *array) {
	wi_uinteger_t	count;
	
	count						= wi_array_count(array);
	account->name				= WD_ACCOUNT_GET_INSTANCE(array, count, 0);
	account->get_user_info		= WD_ACCOUNT_GET_BOOL(array, count, 1);
	account->broadcast			= WD_ACCOUNT_GET_BOOL(array, count, 2);
	account->post_news			= WD_ACCOUNT_GET_BOOL(array, count, 3);
	account->clear_news			= WD_ACCOUNT_GET_BOOL(array, count, 4);
	account->download			= WD_ACCOUNT_GET_BOOL(array, count, 5);
	account->upload				= WD_ACCOUNT_GET_BOOL(array, count, 6);
	account->upload_anywhere	= WD_ACCOUNT_GET_BOOL(array, count, 7);
	account->create_folders		= WD_ACCOUNT_GET_BOOL(array, count, 8);
	account->alter_files		= WD_ACCOUNT_GET_BOOL(array, count, 9);
	account->delete_files		= WD_ACCOUNT_GET_BOOL(array, count, 10);
	account->view_dropboxes		= WD_ACCOUNT_GET_BOOL(array, count, 11);
	account->create_accounts	= WD_ACCOUNT_GET_BOOL(array, count, 12);
	account->edit_accounts		= WD_ACCOUNT_GET_BOOL(array, count, 13);
	account->delete_accounts	= WD_ACCOUNT_GET_BOOL(array, count, 14);
	account->elevate_privileges	= WD_ACCOUNT_GET_BOOL(array, count, 15);
	account->kick_users			= WD_ACCOUNT_GET_BOOL(array, count, 16);
	account->ban_users			= WD_ACCOUNT_GET_BOOL(array, count, 17);
	account->cannot_be_kicked	= WD_ACCOUNT_GET_BOOL(array, count, 18);
	account->download_speed		= WD_ACCOUNT_GET_UINT32(array, count, 19);
	account->upload_speed		= WD_ACCOUNT_GET_UINT32(array, count, 20);
	account->download_limit		= WD_ACCOUNT_GET_UINT32(array, count, 21);
	account->upload_limit		= WD_ACCOUNT_GET_UINT32(array, count, 22);
	account->set_topic			= WD_ACCOUNT_GET_BOOL(array, count, 23);
	account->files				= WD_ACCOUNT_GET_INSTANCE(array, count, 24);

	return account;
}



/* These accounts could not be read back from the file, or would change others in it */
static wi_boolean_t wd_account_is_valid(wd_account_t *account) {
	return (wi_string_length(account->name) > 0 &&
			!wi_string_has_prefix(account->name, WI_STR("#")) &&
			wd_storage_field_is_valid(account->name) &&
			wd_storage_field_is_valid(account->group) &&
			wd_storage_field_is_valid(account->files) &&
			(!account->files || wd_files_path_is_valid(account->files)));
}



static wi_boolean_t wd_account_has_folder(wd_account_t *account) {
	return (account->files && wi_string_length(account->files) > 0);
}



static wi_string_t * wd_account_user_line(wd_account_t *account) {
	wi_string_t		*line;
	
	line = wi_string_with_format(WI_STR("%#@:%#@:%#@:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%u:%u:%u:%u:%d:%#@"),
		account->name,
		account->password,
		account->group,
		account->get_user_info,
		account->broadcast,
		account->post_news,
		account->clear_news,
		account->download,
		account->upload,
		account->upload_anywhere,
		account->create_folders,
		account->alter_files,
		account->delete_files,
		account->view_dropboxes,
		account->create_accounts,
		account->edit_accounts,
		account->delete_accounts,
		account->elevate_privileges,
		account->kick_users,
		account->ban_users,
		account->cannot_be_kicked,
		account->download_speed,
		account->upload_speed,
		account->download_limit,
		account->upload_limit,
		account->set_topic,
		account->files);
	
	return wd_account_line_with_additional_fields(account, line);
}



static wi_string_t * wd_account_group_line(wd_account_t *account) {
	wi_string_t		*line;
	
	line = wi_string_with_format(WI_STR("%#@:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%u:%u:%u:%u:%d:%#@"),
		account->name,
		account->get_user_info,
		account->broadcast,
		account->post_news,
		account->clear_news,
		account->download,
		account->upload,
		account->upload_anywhere,
		account->create_folders,
		account->alter_files,
		account->delete_files,
		account->view_dropboxes,
		account->create_accounts,
		account->edit_accounts,
		account->delete_accounts,
		account->elevate_privileges,
		account->kick_users,
		account->ban_users,
		account->cannot_be_kicked,
		account->download_speed,
		account->upload_speed,
		account->download_limit,
		account->upload_limit,
		account->set_topic,
		account->files);
	
	return wd_account_line_with_additional_fields(account, line);
}



/* What this and newer versions have added at the end of a line. Only for lines of the files: Commands are parsed as
   accounts too, but nothing that a client sends after the known fields may be stored. */
static void wd_account_set_additional_fields(wd_account_t *account, wi_array_t *fields, wi_uinteger_t known_count) {
	wi_mutable_array_t	*others;
	wi_string_t			*field, *identity;
	wi_uinteger_t		i;
	
	others = wi_mutable_array();
	
	for(i = known_count; i < wi_array_count(fields); i++) {
		field		= WI_ARRAY(fields, i);
		identity	= wd_identity_from_field(field);
		
		if(identity && !account->identity)
			account->identity = wi_retain(identity);
		else if(wi_string_has_prefix(field, WI_STR(WD_ACCOUNT_RIGHTS_KEY)) && !account->rights)
			account->rights = wi_retain(wi_string_substring_from_index(field, strlen(WD_ACCOUNT_RIGHTS_KEY)));
		else
			wi_mutable_array_add_data(others, field);
	}
	
	if(wi_array_count(others) > 0)
		account->additional_fields = wi_retain(wi_array_components_joined_by_string(others, WI_STR(":")));
}



static wi_string_t * wd_account_line_with_additional_fields(wd_account_t *account, wi_string_t *line) {
	if(account->identity)
		line = wi_string_with_format(WI_STR("%@:%@"), line, wd_identity_field(account->identity));
	
	if(account->rights)
		line = wi_string_with_format(WI_STR("%@:%s%@"), line, WD_ACCOUNT_RIGHTS_KEY, account->rights);
	
	if(account->additional_fields)
		line = wi_string_with_format(WI_STR("%@:%@"), line, account->additional_fields);
	
	return line;
}



static void wd_account_set_rights(wd_account_t *account, wi_string_t *rights) {
	wi_retain(rights);
	wi_release(account->rights);
	account->rights = rights;
}



void wd_account_set_password(wd_account_t *account, wi_string_t *password) {
	wi_retain(password);
	wi_release(account->password);
	account->password = password;
}



static void wd_account_dealloc(wi_runtime_instance_t *instance) {
	wd_account_t		*account = instance;
	
	wi_release(account->name);
	wi_release(account->password);
	wi_release(account->group);
	wi_release(account->files);
	wi_release(account->identity);
	wi_release(account->rights);
	wi_release(account->additional_fields);
	wi_release(account->group_identity);
}
