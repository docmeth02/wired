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

#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <wired/wired.h>

#include "identities.h"
#include "maintenance.h"
#include "settings.h"
#include "storage.h"
#include "store.h"

#define WD_MAINTENANCE_GROUP_PREFIX		"group:"


/* What accounts have lost, and the files as they are after it was put back */
struct _wd_maintenance_plan {
	wi_string_t							*users;
	wi_string_t							*groups;
	
	/* descriptions, one in a line: of those that will be put back, and of those that may belong to somebody else */
	wi_mutable_array_t					*chosen;
	wi_mutable_array_t					*doubtful;
	
	/* names that were asked for, but not found */
	wi_mutable_array_t					*names;
};
typedef struct _wd_maintenance_plan		wd_maintenance_plan_t;


static int								wd_maintenance_back_up(wi_array_t *, wi_string_t *);
static int								wd_maintenance_restore_database(wi_array_t *, wi_string_t *);
static int								wd_maintenance_restore_accounts(wi_array_t *);
static int								wd_maintenance_restore_accounts_with_names(wi_array_t *, wi_boolean_t);
static int								wd_maintenance_lift_bans(wi_array_t *);
static wi_boolean_t						wd_maintenance_open_store(void);
static int								wd_maintenance_usage(void);

static wi_boolean_t						wd_maintenance_lock_accounts(int *, int *);
static wi_boolean_t						wd_maintenance_plan_accounts(wd_maintenance_plan_t *, wi_array_t *);
static wi_string_t *					wd_maintenance_plan_file(wd_maintenance_plan_t *, wd_store_type_t, wi_string_t *, wi_boolean_t);
static wi_boolean_t						wd_maintenance_save_accounts(wd_maintenance_plan_t *);
static void								wd_maintenance_print_plan(wd_maintenance_plan_t *);
static void								wd_maintenance_print_lines(const char *, wi_array_t *);
static wi_boolean_t						wd_maintenance_confirm(void);

static wi_string_t *					wd_maintenance_path(wi_string_t *, wi_string_t *);


/* Paths in the arguments are relative to the folder. Returns the exit status. */
int wd_maintenance_run(int argc, const char **argv, wi_string_t *folder) {
	wi_mutable_array_t	*arguments;
	int					i;
	
	arguments = wi_mutable_array();
	
	for(i = 1; i < argc; i++)
		wi_mutable_array_add_data(arguments, wi_string_with_cstring(argv[i]));
	
	if(strcmp(argv[0], "backup-database") == 0)
		return wd_maintenance_back_up(arguments, folder);
	else if(strcmp(argv[0], "restore-database") == 0)
		return wd_maintenance_restore_database(arguments, folder);
	else if(strcmp(argv[0], "restore-accounts") == 0)
		return wd_maintenance_restore_accounts(arguments);
	else if(strcmp(argv[0], "lift-bans") == 0)
		return wd_maintenance_lift_bans(arguments);
	
	return wd_maintenance_usage();
}



static int wd_maintenance_usage(void) {
	fprintf(stderr,
"Usage: wired [-d path] [-f file] command\n\
\n\
Commands:\n\
    backup-database file            copy the database, also while the server runs\n\
    restore-database [file]         put a copy in its place, or go on with the one\n\
                                    that was restored there\n\
    restore-accounts [-y] [name...] give accounts back what an older version has\n\
                                    dropped; -y does not ask\n\
    lift-bans                       end all temporary bans\n");
	
	return 2;
}



/* As root, as what root creates in the data folder gets the owner of the database, and the copy can be anywhere */
static int wd_maintenance_back_up(wi_array_t *arguments, wi_string_t *folder) {
	wi_string_t		*path;
	
	if(wi_array_count(arguments) != 1)
		return wd_maintenance_usage();
	
	path = wd_maintenance_path(WI_ARRAY(arguments, 0), folder);
	
	if(!wd_store_back_up(wd_settings->database, path))
		return 1;
	
	printf("The database was copied to %s\n", wi_string_cstring(path));
	
	return 0;
}



static int wd_maintenance_restore_database(wi_array_t *arguments, wi_string_t *folder) {
	wi_string_t		*path = wd_settings->database;
	wi_boolean_t	result;
	
	if(wi_array_count(arguments) > 1)
		return wd_maintenance_usage();
	
	if(wi_array_count(arguments) == 1)
		result = wd_store_restore(path, wd_maintenance_path(WI_ARRAY(arguments, 0), folder));
	else
		result = wd_store_renew(path);
	
	if(!result)
		return 1;
	
	/* the server can't use one that belongs to root */
	if(geteuid() == 0 && chown(wi_string_cstring(path), wd_settings->user, wd_settings->group) < 0) {
		wi_log_error(WI_STR("Could not change owner of %@: %s"), path, strerror(errno));
		
		return 1;
	}
	
	printf("The database is ready. Clients will forget what they know about the one before.\n"
		   "Pictures that it doesn't know are not deleted: The server moves them to %s.old when it starts, and gets them\n"
		   "back from there for a database that knows them.\n", wi_string_cstring(wd_settings->picturefolder));
	
	return 0;
}



#pragma mark -

/* An older version drops the identity and the rights of an account that it changes. The store still has them. The accounts
   have to be shown first, since only a person can know whether a login still belongs to the same one. */
static int wd_maintenance_restore_accounts(wi_array_t *names) {
	wi_boolean_t	confirmed;
	int				status = 1;
	
	confirmed = (wi_array_count(names) > 0 && wi_is_equal(WI_ARRAY(names, 0), WI_STR("-y")));
	
	if(confirmed)
		names = wi_array_subarray_with_range(names, wi_make_range(1, wi_array_count(names) - 1));
	
	if(wd_maintenance_open_store())
		status = wd_maintenance_restore_accounts_with_names(names, confirmed);
	
	wd_store_close();
	
	return status;
}



/* As the user of the server, for wd_store_close() afterwards */
static wi_boolean_t wd_maintenance_open_store(void) {
	wi_switch_user(wd_settings->user, wd_settings->group);
	
	/* a new one would know nothing */
	if(wd_storage_is_missing(wd_settings->database)) {
		wi_log_error(WI_STR("There is no database %@"), wd_settings->database);
		
		return false;
	}
	
	wd_store_open(wd_settings->database);
	
	return wd_store_is_available();
}



/* For somebody who can't log in any more to lift one. The server only reads them when it starts. */
static int wd_maintenance_lift_bans(wi_array_t *arguments) {
	wd_store_result_t	result = WD_STORE_FAILED;
	
	if(wi_array_count(arguments) > 0)
		return wd_maintenance_usage();
	
	if(wd_maintenance_open_store())
		result = wd_store_delete_bans();
	
	wd_store_close();
	
	if(result == WD_STORE_FAILED)
		return 1;
	
	if(result == WD_STORE_NOT_FOUND)
		printf("There are no temporary bans.\n");
	else
		printf("All temporary bans were lifted. If the server is running, start it again.\n");
	
	return 0;
}



static int wd_maintenance_restore_accounts_with_names(wi_array_t *names, wi_boolean_t confirmed) {
	wd_maintenance_plan_t	plan, new_plan;
	wi_boolean_t			planned, saved = false;
	int						users_folder, groups_folder;
	
	if(!wd_maintenance_lock_accounts(&users_folder, &groups_folder))
		return 1;
	
	planned = wd_maintenance_plan_accounts(&plan, names);
	
	wd_storage_unlock_folder(groups_folder);
	wd_storage_unlock_folder(users_folder);
	
	if(!planned)
		return 1;
	
	wd_maintenance_print_plan(&plan);
	
	if(wi_array_count(plan.chosen) == 0)
		return (wi_array_count(plan.names) > 0) ? 1 : 0;
	
	if(!confirmed && !wd_maintenance_confirm()) {
		printf("Nothing was changed.\n");
		
		return 0;
	}
	
	/* others could change the files meanwhile */
	if(!wd_maintenance_lock_accounts(&users_folder, &groups_folder))
		return 1;
	
	planned = (wd_maintenance_plan_accounts(&new_plan, names) && wi_is_equal(plan.chosen, new_plan.chosen));
	
	if(planned)
		saved = wd_maintenance_save_accounts(&new_plan);
	
	wd_storage_unlock_folder(groups_folder);
	wd_storage_unlock_folder(users_folder);
	
	if(!planned)
		wi_log_error(WI_STR("The accounts have changed meanwhile, so nothing was put back: Try again"));
	
	if(!saved)
		return 1;
	
	printf("They were put back. If the server is running, let it read the accounts again.\n"
		   "It then disconnects those who are logged in with one of them.\n");
	
	return 0;
}



static wi_boolean_t wd_maintenance_lock_accounts(int *users_folder, int *groups_folder) {
	*groups_folder = -1;
	
	if(!wd_storage_lock_folder(wd_settings->users, users_folder))
		return false;
	
	if(wd_storage_folder_is_same(wd_settings->users, wd_settings->groups) || wd_storage_lock_folder(wd_settings->groups, groups_folder))
		return true;
	
	wd_storage_unlock_folder(*users_folder);
	
	return false;
}



/* Without names, all that have certainly lost something are chosen. Must be called with the folders locked. */
static wi_boolean_t wd_maintenance_plan_accounts(wd_maintenance_plan_t *plan, wi_array_t *names) {
	wi_boolean_t	all = (wi_array_count(names) == 0);
	
	plan->chosen	= wi_mutable_array();
	plan->doubtful	= wi_mutable_array();
	plan->names		= wi_autorelease(wi_mutable_copy(names));
	plan->users		= wd_maintenance_plan_file(plan, WD_STORE_USER, wd_settings->users, all);
	plan->groups	= wd_maintenance_plan_file(plan, WD_STORE_GROUP, wd_settings->groups, all);
	
	return (plan->users && plan->groups);
}



/* Returns the new contents, or NULL if it fails */
static wi_string_t * wd_maintenance_plan_file(wd_maintenance_plan_t *plan, wd_store_type_t type, wi_string_t *path, wi_boolean_t all) {
	wi_mutable_array_t		*lines;
	wi_mutable_set_t		*identities;
	wi_mutable_string_t		*description;
	wi_string_t				*contents, *line, *name, *full_name;
	wd_store_account_t		account;
	wd_store_result_t		result;
	int64_t					login;
	wi_uinteger_t			i;
	wi_boolean_t			is_same;
	
	contents = wd_storage_is_missing(path) ? WI_STR("") : wd_storage_read_accounts(path);
	
	if(!contents)
		return NULL;
	
	lines		= wi_autorelease(wi_mutable_copy(wi_string_components_separated_by_string(contents, WI_STR("\n"))));
	identities	= wi_mutable_set();
	
	for(i = 0; i < wi_array_count(lines); i++) {
		line = WI_ARRAY(lines, i);
		
		if(wd_identities_name_in_line(line) && wd_identity_in_line(type, line))
			wi_mutable_set_add_data(identities, wd_identity_in_line(type, line));
	}
	
	for(i = 0; i < wi_array_count(lines); i++) {
		line	= WI_ARRAY(lines, i);
		name	= wd_identities_name_in_line(line);
		
		if(!name)
			continue;
		
		result = wd_store_lost_account(type, name, wd_identity_in_line(type, line), identities, &account, &login);
		
		if(result == WD_STORE_FAILED)
			return NULL;
		
		if(result == WD_STORE_NOT_FOUND)
			continue;
		
		/* a second line with the same name must not get it as well */
		wi_mutable_set_add_data(identities, account.identity);
		
		full_name	= (type == WD_STORE_GROUP) ? wi_string_with_format(WI_STR("%s%@"), WD_MAINTENANCE_GROUP_PREFIX, name) : name;
		is_same		= (type == WD_STORE_GROUP ||
					   (account.password && wi_is_equal(account.password, wd_identity_password_in_line(type, line))));
		description	= wi_autorelease(wi_mutable_copy(full_name));
		
		if(type == WD_STORE_USER) {
			if(login > 0)
				wi_mutable_string_append_format(description, WI_STR(", last login on %@"), wi_time_interval_string_with_format(login, WI_STR("%Y-%m-%d")));
			else
				wi_mutable_string_append_string(description, WI_STR(", never logged in"));
		}
		
		if(wi_string_length(account.fields) > 0)
			wi_mutable_string_append_format(description, WI_STR(", %@"), account.fields);
		
		if(all ? is_same : wi_array_contains_data(plan->names, full_name)) {
			wi_mutable_array_add_data(plan->chosen, wd_storage_printable_string(description));
			wi_mutable_array_remove_data(plan->names, full_name);
			wi_mutable_array_replace_data_at_index(lines, wd_identity_restore_line(type, line, &account), i);
		}
		else if(all) {
			wi_mutable_array_add_data(plan->doubtful, wd_storage_printable_string(description));
		}
	}
	
	return wi_array_components_joined_by_string(lines, WI_STR("\n"));
}



/* The server tells the store about it when it reads the files. Must be called with the folders locked. */
static wi_boolean_t wd_maintenance_save_accounts(wd_maintenance_plan_t *plan) {
	return (wd_storage_write_file(wd_settings->users, plan->users, 0600) &&
			wd_storage_write_file(wd_settings->groups, plan->groups, 0600));
}



static void wd_maintenance_print_plan(wd_maintenance_plan_t *plan) {
	if(wi_array_count(plan->chosen) == 0 && wi_array_count(plan->doubtful) == 0 && wi_array_count(plan->names) == 0)
		printf("No account has lost anything.\n");
	
	wd_maintenance_print_lines(
		"An older version has changed these accounts. They get back their identity, to\n"
		"which their entries, read markers, invitation codes and access to boards belong,\n"
		"and these rights unless others were set since:\n", plan->chosen);
	wd_maintenance_print_lines(
		"These have another password than before, or one in the old format, which can't be\n"
		"compared. The login may belong to another person now, who would get all of\n"
		"this. They are only put back if you name them:\n", plan->doubtful);
	wd_maintenance_print_lines("There is nothing to put back for:\n", plan->names);
	
	fflush(stdout);
}



static void wd_maintenance_print_lines(const char *title, wi_array_t *lines) {
	wi_uinteger_t	i;
	
	if(wi_array_count(lines) == 0)
		return;
	
	printf("%s\n", title);
	
	for(i = 0; i < wi_array_count(lines); i++)
		printf("    %s\n", wi_string_cstring(wd_storage_printable_string(WI_ARRAY(lines, i))));
	
	printf("\n");
}



static wi_boolean_t wd_maintenance_confirm(void) {
	char	answer[16];
	
	if(!isatty(STDIN_FILENO)) {
		printf("Add -y to put them back.\n");
		
		return false;
	}
	
	printf("Put them back? [y/N] ");
	fflush(stdout);
	
	return (fgets(answer, sizeof(answer), stdin) && (answer[0] == 'y' || answer[0] == 'Y'));
}



#pragma mark -

static wi_string_t * wd_maintenance_path(wi_string_t *path, wi_string_t *folder) {
#ifdef _WIN32
	wi_string_t		*argument = path;
	
	/* "C:\folder", and the working folder as well */
	path	= wi_fs_path_with_native_path(argument);
	folder	= wi_fs_path_with_native_path(folder);
	
	if(!path || !folder)
		wi_log_fatal(WI_STR("Could not use the path \"%@\": %m"), argument);
#endif
	
	return wi_string_has_prefix(path, WI_STR("/")) ? path : wi_string_by_appending_path_component(folder, path);
}
