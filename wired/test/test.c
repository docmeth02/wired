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

#include <sys/file.h>
#include <sys/stat.h>
#include <errno.h>
#include <fcntl.h>
#include <sqlite3.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <wired/wired.h>

#include "accounts.h"
#include "identities.h"
#include "protocol.h"
#include "rights.h"
#include "storage.h"
#include "store.h"
#include "text.h"

#define WD_TEST(expression)			wd_test((expression), #expression, __LINE__)

#define WD_TEST_USER_FIELDS			27


static void							wd_test(wi_boolean_t, const char *, int);
static wi_string_t *				wd_test_message(uint32_t, wi_uinteger_t);
static void							wd_test_protocol(void);
static void							wd_test_text(void);
static void							wd_test_line(void);
static void							wd_test_lock(void);
static void							wd_test_rights(void);
static void							wd_test_identity(void);
static void							wd_test_accounts(void);
static void							wd_test_store(void);
static void							wd_test_store_failures(void);

static wi_string_t *				wd_test_path(const char *);
static wi_string_t *				wd_test_user_line(const char *, const char *);
static wi_string_t *				wd_test_identity_at_line(wi_string_t *, wi_uinteger_t);
static wi_string_t *				wd_test_change_users(wi_string_t *);
static wi_string_t *				wd_test_query(wi_string_t *, const char *);
static mode_t						wd_test_mode(wi_string_t *);


static int							wd_tests_failed;

static char							wd_test_folder[] = "/tmp/wired-tests.XXXXXX";

/* takes the place of the function of the system; 0 for a lock that is available */
static int							wd_test_lock_error;


/* Tests of the parts of wired that need no server */
int main(int argc, const char **argv) {
	wi_pool_t		*pool;
	
	wi_initialize();
	wi_load(argc, argv);
	
	pool = wi_pool_init(wi_pool_alloc());
	
	if(!mkdtemp(wd_test_folder)) {
		perror("mkdtemp");
		
		return EXIT_FAILURE;
	}
	
	wd_store_init();
	
	wd_test_protocol();
	wd_test_text();
	wd_test_line();
	wd_test_lock();
	wd_test_rights();
	wd_test_identity();
	wd_test_accounts();
	wd_test_store();
	wd_test_store_failures();
	
	wi_fs_delete_path(wi_string_with_cstring(wd_test_folder));
	wi_release(pool);
	
	return (wd_tests_failed == 0) ? EXIT_SUCCESS : EXIT_FAILURE;
}



static void wd_test(wi_boolean_t passed, const char *expression, int line) {
	if(!passed) {
		printf("line %d: %s\n", line, expression);
		
		wd_tests_failed++;
	}
}



static wi_string_t * wd_test_message(uint32_t number, wi_uinteger_t fields) {
	wi_mutable_string_t		*string;
	
	string = wi_mutable_string_with_format(WI_STR("%u x"), number);
	
	while(--fields > 0)
		wi_mutable_string_append_string(string, WI_STR("\34x"));
	
	wi_mutable_string_append_string(string, WI_STR("\4"));
	
	return string;
}



static void wd_test_protocol(void) {
	static const uint32_t	messages[][2] = {
		{ 200, 7 }, { 201, 1 }, { 300, 3 }, { 302, 11 }, { 308, 17 }, { 310, 11 }, { 341, 6 }, { 400, 3 }, { 401, 2 },
		{ 402, 7 }, { 500, 1 }, { 516, 1 }, { 523, 1 }, { 600, 26 }, { 602, 23 }, { 621, 1 }
	};
	static const uint32_t	unknown[] = { 0, 199, 204, 210, 211, 312, 350, 380, 403, 405, 524, 540, 541, 542, 640, 700 };
	uint32_t				number, fields;
	wi_uinteger_t			i;
	
	for(i = 0; i < WI_ARRAY_SIZE(messages); i++) {
		number = messages[i][0];
		fields = messages[i][1];
		
		WD_TEST(wd_protocol_message_is_plain(number, wd_test_message(number, fields)));
		WD_TEST(!wd_protocol_message_is_plain(number, wd_test_message(number, fields + 1)));
		
		if(fields > 1)
			WD_TEST(!wd_protocol_message_is_plain(number, wd_test_message(number, fields - 1)));
	}
	
	for(i = 0; i < WI_ARRAY_SIZE(unknown); i++)
		WD_TEST(!wd_protocol_message_is_plain(unknown[i], wd_test_message(unknown[i], 1)));
	
	/* a name can contain a separator */
	WD_TEST(wd_protocol_message_is_plain(410, wd_test_message(410, 6)));
}



static void wd_test_text(void) {
	static const char		*valid[] = {
		"", "text", "\302\240", "\303\237", "\342\200\247", "\342\200\252", "\360\237\230\200", "\357\277\275"
	};
	static const char		*invalid[] = {
		"\1", "a\rb", "\33[2J", "\34", "\37", "\177", "\302\200", "a\302\205", "\302\237", "\342\200\250", "\342\200\251"
	};
	wi_uinteger_t			i;
	
	for(i = 0; i < WI_ARRAY_SIZE(valid); i++) {
		WD_TEST(wd_text_is_valid(wi_string_with_cstring(valid[i]), true));
		WD_TEST(wd_text_is_valid(wi_string_with_cstring(valid[i]), false));
	}
	
	for(i = 0; i < WI_ARRAY_SIZE(invalid); i++) {
		WD_TEST(!wd_text_is_valid(wi_string_with_cstring(invalid[i]), true));
		WD_TEST(!wd_text_is_valid(wi_string_with_cstring(invalid[i]), false));
	}
	
	WD_TEST(wd_text_is_valid(WI_STR("a\n\tb"), true));
	WD_TEST(!wd_text_is_valid(WI_STR("a\nb"), false));
	WD_TEST(!wd_text_is_valid(WI_STR("a\tb"), false));
}



static void wd_test_line(void) {
	static const char		*lines[][2] = {
		{ "", "" },
		{ "text", "text" },
		{ "a\r\nb\rc\nd", "a b c d" },
		{ "a\n\nb\n\r", "a  b  " },
		{ "\ta\33b\177", " a b " },
		{ "\302\205\342\200\250x\342\200\251", "  x " },
		{ "\303\237\342\200\247\360\237\230\200", "\303\237\342\200\247\360\237\230\200" }
	};
	static const char		*texts[][2] = {
		{ "a\n\tb\n", "a\n\tb\n" },
		{ "a\r\nb\rc\n\rd", "a\nb\nc\n\nd" },
		{ "\33[2J\302\205\342\200\250\303\237", " [2J  \303\237" }
	};
	wi_uinteger_t			i;
	
	for(i = 0; i < WI_ARRAY_SIZE(texts); i++)
		WD_TEST(wi_is_equal(wd_text_lines(wi_string_with_cstring(texts[i][0])), wi_string_with_cstring(texts[i][1])));
	
	for(i = 0; i < WI_ARRAY_SIZE(lines); i++)
		WD_TEST(wi_is_equal(wd_text_line(wi_string_with_cstring(lines[i][0]), 100), wi_string_with_cstring(lines[i][1])));
	
	WD_TEST(wi_is_equal(wd_text_line(WI_STR("abc"), 3), WI_STR("abc")));
	WD_TEST(wi_is_equal(wd_text_line(WI_STR("abcd"), 3), WI_STR("abc")));
	WD_TEST(wi_is_equal(wd_text_line(WI_STR("ab\303\237"), 3), WI_STR("ab")));
	WD_TEST(wi_is_equal(wd_text_line(WI_STR("ab\303\237"), 4), WI_STR("ab\303\237")));
	WD_TEST(wi_is_equal(wd_text_line(WI_STR("\360\237\230\200"), 3), WI_STR("")));
	
	WD_TEST(wi_is_equal(wd_text_by_replacing_bytes(WI_STR("a\34b\35"), "\34\35"), WI_STR("a b ")));
	WD_TEST(wi_is_equal(wd_text_by_replacing_bytes(WI_STR("a\34b"), "\35"), WI_STR("a\34b")));
}



#pragma mark -

int flock(int fd, int operation) {
	errno = wd_test_lock_error;
	
	return (wd_test_lock_error == 0) ? 0 : -1;
}



/* Without locks everything goes on, but not if there are some and it does not get one */
static void wd_test_lock(void) {
	static const int	without_locks[] = { ENOTSUP, EOPNOTSUPP, ENOSYS, ENOLCK };
	wi_string_t			*path = wd_test_path("users");
	int					folder;
	wi_uinteger_t		i;
	
	WD_TEST(wd_storage_lock_folder(path, &folder) && folder >= 0);
	wd_storage_unlock_folder(folder);
	
	for(i = 0; i < WI_ARRAY_SIZE(without_locks); i++) {
		wd_test_lock_error = without_locks[i];
		
		WD_TEST(wd_storage_lock_folder(path, &folder) && folder == -1);
	}
	
	wd_test_lock_error = EIO;
	WD_TEST(!wd_storage_lock_folder(path, &folder) && folder == -1);
	wd_test_lock_error = 0;
	
	WD_TEST(!wd_storage_lock_folder(wd_test_path("missing/users"), &folder) && folder == -1);
}



#pragma mark -

static void wd_test_rights(void) {
	static const wd_rights_t	everybody = WD_RIGHT_CHANGE_PASSWORD | WD_RIGHT_PAGE_SYSOP | WD_RIGHT_READ_LATEST |
									WD_RIGHT_STYLE_TEXT | WD_RIGHT_EDIT_PROFILE | WD_RIGHT_REACT | WD_RIGHT_READ_BOARDS;
	static const wd_rights_t	members = WD_RIGHT_READ_HISTORY | WD_RIGHT_READ_CONNECTS | WD_RIGHT_START_TOPICS |
									WD_RIGHT_WRITE_REPLIES;
	static const struct {
		const char				*settings;
		wd_rights_t				added;
		wd_rights_t				removed;
	} settings[] = {
		{ "", 0, 0 },
		{ "invite=1", WD_RIGHT_INVITE, 0 },
		{ "page-sysop=0 invite=1  moderate=1", WD_RIGHT_INVITE | WD_RIGHT_MODERATE, WD_RIGHT_PAGE_SYSOP },
		{ "react=0 react=1", 0, WD_RIGHT_REACT },
		{ "start-topics=0 write-replies=1", 0, WD_RIGHT_START_TOPICS },
		{ "invite=2 invite invite= invite=11 xinvite=1 invite1=1 Invite=1 later-version=1 =1 =", 0, 0 },
		{ "invite=x invite=1", WD_RIGHT_INVITE, 0 }
	};
	wd_account_t				account;
	wi_uinteger_t				i;
	
	memset(&account, 0, sizeof(account));
	
	WD_TEST(wd_rights_for_account(&account, false) == everybody);
	WD_TEST(wd_rights_for_account(&account, true) == (everybody | members));
	
	/* what was set applies to members and guests */
	for(i = 0; i < WI_ARRAY_SIZE(settings); i++) {
		account.rights = wi_string_with_cstring(settings[i].settings);
		
		WD_TEST(wd_rights_for_account(&account, true) == (((everybody | members) | settings[i].added) & ~settings[i].removed));
	}
	
	account.rights = WI_STR("start-topics=1 react=0");
	WD_TEST(wd_rights_for_account(&account, false) == ((everybody | WD_RIGHT_START_TOPICS) & ~WD_RIGHT_REACT));
	
	account.rights = NULL;
	
#define WD_TEST_DERIVED(privilege, derived)												\
	WI_STMT_START																		\
		account.privilege = true;														\
		WD_TEST(wd_rights_for_account(&account, false) == (everybody | (derived)));		\
		account.privilege = false;														\
	WI_STMT_END
	
	WD_TEST_DERIVED(create_accounts, WD_RIGHT_INVITE | WD_RIGHT_APPROVE_ACCOUNTS);
	WD_TEST_DERIVED(edit_accounts, WD_RIGHT_MANAGE_BOARDS);
	WD_TEST_DERIVED(kick_users, WD_RIGHT_ANSWER_PAGES);
	WD_TEST_DERIVED(ban_users, WD_RIGHT_ANSWER_PAGES);
	WD_TEST_DERIVED(clear_news, WD_RIGHT_MODERATE);
	WD_TEST_DERIVED(upload, WD_RIGHT_SEND_PICTURES);
	WD_TEST_DERIVED(upload_anywhere, 0);
	WD_TEST_DERIVED(elevate_privileges, 0);
	
	/* a right that was set does not follow the privileges */
	account.create_accounts = true;
	account.rights = WI_STR("invite=0");
	WD_TEST(wd_rights_for_account(&account, false) == (everybody | WD_RIGHT_APPROVE_ACCOUNTS));
}



#pragma mark -

static wi_string_t * wd_test_path(const char *name) {
	return wi_string_with_format(WI_STR("%s/%s"), wd_test_folder, name);
}



/* A complete line with what comes after the fields that all versions know */
static wi_string_t * wd_test_user_line(const char *name, const char *fields) {
	wi_mutable_string_t		*string;
	wi_uinteger_t			i;
	
	string = wi_mutable_string_with_format(WI_STR("%s"), name);
	
	for(i = 1; i < WD_TEST_USER_FIELDS; i++)
		wi_mutable_string_append_string(string, WI_STR(":"));
	
	wi_mutable_string_append_format(string, WI_STR("%s"), fields);
	
	return string;
}



static wi_string_t * wd_test_identity_at_line(wi_string_t *contents, wi_uinteger_t index) {
	return wd_identity_in_line(WD_STORE_USER, WI_ARRAY(wi_string_components_separated_by_string(contents, WI_STR("\n")), index));
}



/* What the server does with a file that another program has changed */
static wi_string_t * wd_test_change_users(wi_string_t *contents) {
	contents = wd_identities_complete_contents(WD_STORE_USER, contents);
	wd_identities_store_contents(WD_STORE_USER, contents);
	
	return contents;
}



/* As another program would do it. Returns the first column of the first row. */
static wi_string_t * wd_test_query(wi_string_t *path, const char *sql) {
	sqlite3			*database;
	sqlite3_stmt	*statement = NULL;
	wi_string_t		*result = NULL;
	
	if(sqlite3_open_v2(wi_string_cstring(path), &database, SQLITE_OPEN_READWRITE, NULL) == SQLITE_OK &&
	   sqlite3_prepare_v2(database, sql, -1, &statement, NULL) == SQLITE_OK &&
	   sqlite3_step(statement) == SQLITE_ROW && sqlite3_column_text(statement, 0))
		result = wi_string_with_cstring((const char *) sqlite3_column_text(statement, 0));
	
	sqlite3_finalize(statement);
	sqlite3_close(database);
	
	return result;
}



static mode_t wd_test_mode(wi_string_t *path) {
	struct stat		sb;
	
	return (stat(wi_string_cstring(path), &sb) == 0) ? (sb.st_mode & 0777) : 0;
}



static void wd_test_identity(void) {
	static const char	*invalid[] = {
		"id=", "id=0123456789abcdef0123456789abcde", "id=0123456789abcdef0123456789abcdef0", "id=0123456789ABCDEF0123456789abcdef",
		"id=0123456789abcdef0123456789abcdeg", "ID=0123456789abcdef0123456789abcdef", "0123456789abcdef0123456789abcdef", ""
	};
	wi_string_t			*identity = WI_STR("0123456789abcdef0123456789abcdef"), *line, *contents;
	wi_uinteger_t		i;
	
	WD_TEST(wi_string_length(wd_identity_random()) == 32);
	WD_TEST(!wi_is_equal(wd_identity_random(), wd_identity_random()));
	WD_TEST(wi_is_equal(wd_identity_from_field(wd_identity_field(identity)), identity));
	
	for(i = 0; i < WI_ARRAY_SIZE(invalid); i++)
		WD_TEST(!wd_identity_from_field(wi_string_with_cstring(invalid[i])));
	
	/* only after the known fields, where 2.0 and 1.4.2 don't read it */
	WD_TEST(!wd_identity_in_line(WD_STORE_USER, WI_STR("name::id=0123456789abcdef0123456789abcdef")));
	WD_TEST(wi_is_equal(wd_identity_in_line(WD_STORE_USER, wd_test_user_line("name", ":x:id=0123456789abcdef0123456789abcdef:y")), identity));
	
	/* without a store, all accounts get one, and nothing else changes */
	contents = wd_identities_complete_contents(WD_STORE_USER, wi_string_with_format(WI_STR("# name:x\n\nshort::group\nno account\n%@\n%@"),
		wd_test_user_line("invalid", "/a:id=x:marker=1::"), wd_test_user_line("name", ":rights=invite=1:id=0123456789abcdef0123456789abcdef")));
	
	WD_TEST(wi_string_has_prefix(contents, WI_STR("# name:x\n\nshort::group:::::::::::::::::::::::::id=")));
	WD_TEST(wi_string_contains_string(contents, WI_STR("\nno account\n"), 0));
	
	line = WI_ARRAY(wi_string_components_separated_by_string(contents, WI_STR("\n")), 4);
	WD_TEST(wi_is_equal(line, wd_test_user_line("invalid", wi_string_cstring(wi_string_with_format(WI_STR("/a:%@:marker=1::"),
		wd_identity_field(wd_test_identity_at_line(contents, 4)))))));
	WD_TEST(wi_string_has_suffix(contents, WI_STR("\n" "name::::::::::::::::::::::::::"
		":rights=invite=1:id=0123456789abcdef0123456789abcdef")));
	WD_TEST(wi_is_equal(wd_identities_complete_contents(WD_STORE_USER, contents), contents));
	
	/* nobody knows which line was copied */
	contents = wi_string_with_format(WI_STR("%@\n%@\n"),
		wd_test_user_line("a", ":id=0123456789abcdef0123456789abcdef"), wd_test_user_line("b", ":id=0123456789abcdef0123456789abcdef"));
	WD_TEST(wi_is_equal(wd_identities_complete_contents(WD_STORE_USER, contents), contents));
	
	WD_TEST(wi_string_length(wd_identities_complete_contents(WD_STORE_USER, WI_STR(""))) == 0);
}



static void wd_test_accounts(void) {
	wi_string_t		*path = wd_test_path("accounts.db"), *contents, *copy, *name;
	wi_string_t		*anna, *berta, *line;
	
	wd_store_open(path);
	
	contents	= wd_test_change_users(WI_STR("anna:\nberta:\n"));
	anna		= wd_test_identity_at_line(contents, 0);
	berta		= wd_test_identity_at_line(contents, 1);
	line		= WI_ARRAY(wi_string_components_separated_by_string(contents, WI_STR("\n")), 0);
	
	WD_TEST(anna && berta && !wi_is_equal(anna, berta));
	WD_TEST(wd_store_account_state(WD_STORE_USER, anna, &name) == WD_STORE_KNOWN && wi_is_equal(name, WI_STR("anna")));
	WD_TEST(wd_store_account_state(WD_STORE_GROUP, anna, &name) == WD_STORE_UNKNOWN && !name);
	
	/* the copy gets another one, before and after the original, and also with the same name */
	copy = wd_test_change_users(wi_string_with_format(WI_STR("carl%@\n%@"), wi_string_substring_from_index(line, 4), contents));
	WD_TEST(wi_is_equal(wd_test_identity_at_line(copy, 1), anna));
	WD_TEST(wd_test_identity_at_line(copy, 0) && !wi_is_equal(wd_test_identity_at_line(copy, 0), anna));
	
	copy = wd_test_change_users(wi_string_with_format(WI_STR("%@%@\n"), contents, line));
	WD_TEST(wi_is_equal(wd_test_identity_at_line(copy, 0), anna));
	WD_TEST(!wi_is_equal(wd_test_identity_at_line(copy, 2), anna));
	
	/* renamed, and the names exchanged */
	copy = wd_test_change_users(wi_string_with_format(WI_STR("berta%@\nanna:::::::::::::::::::::::::::id=%@\n"),
		wi_string_substring_from_index(line, 4), berta));
	WD_TEST(wi_is_equal(wd_test_identity_at_line(copy, 0), anna) && wi_is_equal(wd_test_identity_at_line(copy, 1), berta));
	wd_store_account_state(WD_STORE_USER, anna, &name);
	WD_TEST(wi_is_equal(name, WI_STR("berta")));
	
	/* a copy whose original is gone, too */
	copy = wd_test_change_users(wi_string_with_format(WI_STR("dora%@\nemil%@\n"),
		wi_string_substring_from_index(line, 4), wi_string_substring_from_index(line, 4)));
	WD_TEST(wi_is_equal(wd_test_identity_at_line(copy, 0), anna) && !wi_is_equal(wd_test_identity_at_line(copy, 1), anna));
	
	/* missing for a while, and for too long */
	WD_TEST(wd_store_account_state(WD_STORE_USER, berta, &name) == WD_STORE_KNOWN);
	WD_TEST(wi_is_equal(wd_test_change_users(contents), contents));
	wd_test_change_users(WI_STR(""));
	wd_test_query(path, "UPDATE accounts SET missing = missing - 89 * 86400");
	WD_TEST(wi_is_equal(wd_test_change_users(contents), contents));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM accounts WHERE missing IS NULL"), WI_STR("2")));
	wd_test_change_users(WI_STR(""));
	wd_test_query(path, "UPDATE accounts SET missing = missing - 90 * 86400");
	WD_TEST(wd_store_account_state(WD_STORE_USER, anna, &name) == WD_STORE_DELETED && !name);
	copy = wd_test_change_users(contents);
	WD_TEST(!wi_is_equal(wd_test_identity_at_line(copy, 0), anna) && !wi_is_equal(wd_test_identity_at_line(copy, 1), berta));
	WD_TEST(wi_is_equal(wd_test_change_users(copy), copy));
	
	/* deleted */
	anna = wd_test_identity_at_line(copy, 0);
	WD_TEST(wd_store_delete_account(WD_STORE_USER, anna));
	WD_TEST(wd_store_account_state(WD_STORE_USER, anna, &name) == WD_STORE_DELETED);
	contents = wd_test_change_users(copy);
	WD_TEST(!wi_is_equal(wd_test_identity_at_line(contents, 0), anna));
	WD_TEST(wi_is_equal(wd_test_identity_at_line(contents, 1), wd_test_identity_at_line(copy, 1)));
	
	/* a copy of what older versions drop */
	wd_test_change_users(wd_test_user_line("fred", ":rights=invite=1:marker=x::"));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT fields FROM accounts WHERE name = 'fred'"), WI_STR("rights=invite=1:marker=x::")));
	
	wd_store_close();
}



static void wd_test_store(void) {
	wi_string_t		*path = wd_test_path("store.db"), *identity = wd_identity_random(), *identifier, *name;
	
	umask(022);
	wd_store_open(path);
	identifier = wd_store_identifier();
	
	WD_TEST(identifier && wi_string_length(identifier) == 32);
	WD_TEST(wd_store_set_accounts(WD_STORE_GROUP, &(wd_store_account_t) { identity, WI_STR("a:'\303\237"), WI_STR("") }, 1));
	WD_TEST(wd_test_mode(path) == 0600);
	WD_TEST(wd_test_mode(wd_test_path("store.db-wal")) == 0600);
	WD_TEST(wi_is_equal(wd_test_query(path, "PRAGMA journal_mode"), WI_STR("wal")));
	WD_TEST(wi_is_equal(wd_test_query(path, "PRAGMA user_version"), WI_STR("1")));
	
	/* only of a user */
	WD_TEST(wd_store_set_login_time(identity));
	WD_TEST(!wd_test_query(path, "SELECT login FROM accounts"));
	
	/* numbers are never used again */
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT number FROM accounts"), WI_STR("1")));
	wd_test_query(path, "DELETE FROM accounts");
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, &(wd_store_account_t) { identity, WI_STR("name"), WI_STR("") }, 1));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT number FROM accounts"), WI_STR("2")));
	WD_TEST(wd_store_set_login_time(identity));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT abs(login - strftime('%s', 'now')) < 60 FROM accounts"), WI_STR("1")));
	
	/* nothing works after the end, and everything is there again */
	wd_store_close();
	WD_TEST(!wd_store_identifier());
	WD_TEST(!wd_store_set_login_time(identity));
	WD_TEST(wd_store_account_state(WD_STORE_USER, identity, &name) == WD_STORE_UNAVAILABLE);
	
	wi_fs_set_mode_for_path(path, 0644);
	wd_store_open(path);
	WD_TEST(wi_is_equal(wd_store_identifier(), identifier));
	WD_TEST(wd_store_account_state(WD_STORE_USER, identity, &name) == WD_STORE_KNOWN && wi_is_equal(name, WI_STR("name")));
	WD_TEST(wd_test_mode(path) == 0600);
	wd_store_close();
	
	wd_store_open(wd_test_path("other.db"));
	WD_TEST(wd_store_identifier() && !wi_is_equal(wd_store_identifier(), identifier));
	wd_store_close();
}



static void wd_test_store_failures(void) {
	wi_string_t		*path = wd_test_path("failing.db"), *moved = wd_test_path("moved.db");
	wi_string_t		*identity = wd_identity_random(), *name;
	
	/* a newer version */
	wd_store_open(path);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, &(wd_store_account_t) { identity, WI_STR("name"), WI_STR("") }, 1));
	wd_store_close();
	wd_test_query(path, "PRAGMA user_version = 2");
	wd_store_open(path);
	WD_TEST(!wd_store_identifier());
	WD_TEST(!wd_store_set_accounts(WD_STORE_USER, NULL, 0));
	WD_TEST(wd_store_account_state(WD_STORE_USER, identity, &name) == WD_STORE_UNAVAILABLE);
	wd_store_close();
	WD_TEST(wi_is_equal(wd_test_query(path, "PRAGMA user_version"), WI_STR("2")));
	wd_test_query(path, "PRAGMA user_version = 1");
	
	/* one that was created and deleted without the database */
	wd_store_open(path);
	WD_TEST(wd_store_delete_account(WD_STORE_USER, WI_STR("0123456789abcdef0123456789abcdef")));
	WD_TEST(wd_store_account_state(WD_STORE_USER, WI_STR("0123456789abcdef0123456789abcdef"), &name) == WD_STORE_DELETED);
	wd_store_close();
	
	/* nothing takes the place of a file that vanishes, and a deletion is not forgotten */
	wd_store_open(path);
	WD_TEST(wd_store_identifier() != NULL);
	WD_TEST(rename(wi_string_cstring(path), wi_string_cstring(moved)) == 0);
	WD_TEST(!wd_store_identifier());
	WD_TEST(!wd_store_delete_account(WD_STORE_USER, identity));
	WD_TEST(wd_store_account_state(WD_STORE_USER, identity, &name) == WD_STORE_DELETED);
	WD_TEST(!wi_fs_path_exists(path, NULL));
	WD_TEST(rename(wi_string_cstring(moved), wi_string_cstring(path)) == 0);
	wi_thread_sleep(5.1);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, NULL, 0));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT name FROM accounts WHERE deleted IS NOT NULL"), WI_STR("name")));
	wd_store_close();
	
	/* damaged */
	WD_TEST(wi_string_write_to_file(WI_STR("This is not a database, but it is long enough to be taken for the header of one, "
		"which has a hundred bytes"), path));
	wd_store_open(path);
	WD_TEST(!wd_store_identifier());
	wd_store_close();
	WD_TEST(wi_string_has_prefix(wd_storage_read_file(path), WI_STR("This is not")));
	
	/* a full disk */
	path = wd_test_path("full.db");
	wd_store_open(path);
	wd_store_close();
	wd_test_query(path, "CREATE TRIGGER full BEFORE INSERT ON accounts BEGIN SELECT RAISE(ROLLBACK, 'full'); END");
	wd_store_open(path);
	WD_TEST(!wd_store_set_accounts(WD_STORE_USER, &(wd_store_account_t) { identity, WI_STR("name"), WI_STR("") }, 1));
	wd_store_close();
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM accounts"), WI_STR("0")));
	
	/* no folder, and a folder in its place */
	wd_store_open(wd_test_path("missing/store.db"));
	WD_TEST(!wd_store_identifier());
	wd_store_close();
	wd_store_open(wi_string_with_cstring(wd_test_folder));
	WD_TEST(!wd_store_identifier());
	wd_store_close();
}
