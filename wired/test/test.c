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
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <sqlite3.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <wired/wired.h>

#include "accounts.h"
#include "connections.h"
#include "emojis.h"
#include "identities.h"
#include "logins.h"
#include "protocol.h"
#include "ratelimits.h"
#include "rights.h"
#include "storage.h"
#include "store.h"
#include "style.h"
#include "text.h"
#include "users.h"

#ifdef _WIN32
#include <windows.h>

#define random()					rand()
#define srandom(seed)				srand(seed)
#define socketpair(a, b, c, sds)	wi_windows_socketpair(sds)
#endif

#define WD_TEST(expression)			wd_test((expression), #expression, __LINE__)

#define WD_TEST_USER_FIELDS			27


static void							wd_test(wi_boolean_t, const char *, int);
static wi_string_t *				wd_test_message(uint32_t, wi_uinteger_t);
static void							wd_test_protocol(void);
static void							wd_test_text(void);
static void							wd_test_emojis(void);
static void							wd_test_line(void);
static void							wd_test_styles(const char *);
static void							wd_test_style_limits(void);
static void							wd_test_random_styles(void);
static void							wd_test_copy(void);
static void							wd_test_lock(void);
static void							wd_test_set_clock(void);
static void							wd_test_set_clock_during_message(void);
static void							wd_test_rights(void);
static void							wd_test_rights_settings(void);
static void							wd_test_identity(void);
static void							wd_test_accounts(void);
static void							wd_test_store(void);
static void							wd_test_codes(void);
static void							wd_test_pages(void);
static void							wd_test_store_failures(void);
static void							wd_test_store_changes(void);
static void							wd_test_bans(void);
static void							wd_test_events(void);
static void							wd_test_entries(void);
static void							wd_test_replies(void);
static void							wd_test_reactions(void);
static void							wd_test_connects_and_sessions(void);
static void							wd_test_profiles(void);
static void							wd_test_new_files(void);
static void							wd_test_applications(void);
static void							wd_test_entry_limits(void);
static void							wd_test_topics(void);
static void							wd_test_deletions(void);
static void							wd_test_lost_accounts(void);
static void							wd_test_markers(void);
static void							wd_test_boards(void);
static void							wd_test_posts(void);
static void							wd_test_deleted_posts(void);
static void							wd_test_board_markers(void);
static void							wd_test_news(void);
static void							wd_test_pictures(void);

static wi_string_t *				wd_test_path(const char *);
static wi_string_t *				wd_test_user_line(const char *, const char *);
static wi_string_t *				wd_test_identity_at_line(wi_string_t *, wi_uinteger_t);
static wi_string_t *				wd_test_change_users(wi_string_t *);
static wi_string_t *				wd_test_query(wi_string_t *, const char *);
static wi_string_t *				wd_test_repeated(const char *, wi_uinteger_t, const char *);
static mode_t						wd_test_mode(wi_string_t *);
static wi_boolean_t					wd_test_file_contains(wi_string_t *, const char *);
static wd_store_entry_t *			wd_test_entry(wd_store_entry_type_t, const char *, const char *);
static uint64_t						wd_test_say(const char *, const char *);
static uint64_t						wd_test_answer(const char *, uint64_t);
static wd_store_result_t			wd_test_delete_entry(uint64_t, wd_store_entry_t *);
static wi_string_t *				wd_test_removed_entries(uint64_t);
static wi_boolean_t				wd_test_login(wi_string_t *);
static int64_t						wd_test_login_at(wi_string_t *, const char *, int64_t);
static wi_string_t *				wd_test_connects(int64_t);
static wd_store_result_t			wd_test_change_profile(wi_string_t *, const char *, const char *, const char *, int);
static wi_string_t *				wd_test_profile(wi_string_t *);
static wi_boolean_t				wd_test_apply(const char *, const char *);
static wi_string_t *				wd_test_find_file(const char *, uint64_t, uint64_t, wi_boolean_t);
static wi_string_t *				wd_test_files(uint64_t, uint64_t, wi_uinteger_t);
static wd_store_result_t			wd_test_react(uint64_t, const char *, wi_string_t *, wi_boolean_t);
static wi_string_t *				wd_test_reactions_of_entry(uint64_t, wi_string_t *);
static wi_string_t *				wd_test_entries_between(uint64_t, uint64_t, wi_uinteger_t, wi_boolean_t);
static wd_store_board_t *			wd_test_board(const char *);
static uint64_t						wd_test_write(uint64_t, uint64_t, uint64_t, const char *);
static wi_string_t *				wd_test_posts_string(wi_array_t *, const wi_boolean_t *);
static wi_string_t *				wd_test_delete(uint64_t);
static wi_array_t *					wd_test_new_pictures(const char *, wi_uinteger_t, uint64_t, wi_boolean_t);
static wi_string_t *				wd_test_picture_numbers(wi_array_t *);
static wi_string_t *				wd_test_space(const char *);


static int							wd_tests_failed;

#ifdef _WIN32
static char							wd_test_folder[] = "wired-tests.XXXXXX";
#else
static char							wd_test_folder[] = "/tmp/wired-tests.XXXXXX";
#endif

/* takes the place of the function of the system; 0 for a lock that is available */
static int							wd_test_lock_error;

/* how far the clock is ahead */
static time_t						wd_test_clock_offset;


/* Tests of the parts of wired that need no server. The argument is the file with examples of formatted text. */
int main(int argc, const char **argv) {
	wi_pool_t		*pool;
	
	wi_initialize();
	wi_load(argc, argv);
	
	if(argc != 2) {
		fprintf(stderr, "usage: %s styles.json\n", argv[0]);
		
		return EXIT_FAILURE;
	}
	
	pool = wi_pool_init(wi_pool_alloc());
	
	if(!mkdtemp(wd_test_folder)) {
		perror("mkdtemp");
		
		return EXIT_FAILURE;
	}
	
	wd_store_init();
	
	wd_test_protocol();
	wd_test_text();
	wd_test_emojis();
	wd_test_line();
	wd_test_styles(argv[1]);
	wd_test_style_limits();
	wd_test_random_styles();
	wd_test_copy();
	wd_test_lock();
	wd_test_set_clock();
	wd_test_set_clock_during_message();
	wd_test_rights();
	wd_test_rights_settings();
	wd_test_identity();
	wd_test_accounts();
	wd_test_store();
	wd_test_codes();
	wd_test_pages();
	wd_test_store_failures();
	wd_test_store_changes();
	wd_test_bans();
	wd_test_events();
	wd_test_entries();
	wd_test_replies();
	wd_test_reactions();
	wd_test_connects_and_sessions();
	wd_test_profiles();
	wd_test_new_files();
	wd_test_applications();
	wd_test_entry_limits();
	wd_test_topics();
	wd_test_deletions();
	wd_test_lost_accounts();
	wd_test_markers();
	wd_test_boards();
	wd_test_posts();
	wd_test_deleted_posts();
	wd_test_board_markers();
	wd_test_news();
	wd_test_pictures();
	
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



static void wd_test_emojis(void) {
	static const char		*emojis[] = {
		"\U0001F44D", "\U0001F44D\U0001F3FD", "\u2764", "\u2764\uFE0F", "\u261D\U0001F3FF", "1\uFE0F\u20E3", "#\u20E3", "\U0001F1E9\U0001F1EA",
		"\U0001F469\u200D\U0001F4BB", "\U0001F3F3\uFE0F\u200D\U0001F308", "\U0001F3F4\u200D\u2620\uFE0F", "\U0001F937\U0001F3FB\u200D\u2642\uFE0F",
		"\U0001F469\U0001F3FB\u200D\u2764\uFE0F\u200D\U0001F48B\u200D\U0001F468\U0001F3FF", "\U0001FAE8", "\u00A9\uFE0F",
		"\U0001F3F4\U000E0067\U000E0062\U000E0073\U000E0063\U000E0074\U000E007F"
	};
	static const char		*others[] = {
		"", "a", "1", "#", ":-)", "\u00E9", "\u4E2D", "\u0416", "\uFE0F", "\u200D", "\u20E3", "\u2714x", "x\U0001F44D", "\U0001F44D ", "\U0001F44D:1",
		"\U0001F44D\n", "\xC2\x85", "\u202E\U0001F44D", "\U0001F44D\U0001F44D", "\U0001F34E\U0001F3FD", "\U0001F3FD", "\U0001F44D\uFE0E",
		"\U0001F44D\u200D", "\U0001F469\u200Da", "\U0001F1E9", "\U0001F1E9\U0001F1EA\U0001F1E9", "12\u20E3", "\u2764\uFE0F\uFE0F",
		"\U0001F3F4\U000E0067", "\U0001F44D\U000E0067\U000E007F", "\u2122a", "\u25A0", "\U0001F44D\u0301",
		"\U0001F469\u200D\U0001F469\u200D\U0001F469\u200D\U0001F469\u200D\U0001F469\u200D\U0001F469\u200D\U0001F469\u200D\U0001F469\u200D\U0001F469\u200D\U0001F469"
	};
	wi_uinteger_t			i;
	
	for(i = 0; i < WI_ARRAY_SIZE(emojis); i++)
		WD_TEST(wd_emojis_is_emoji(wi_string_with_cstring(emojis[i])));
	
	for(i = 0; i < WI_ARRAY_SIZE(others); i++)
		WD_TEST(!wd_emojis_is_emoji(wi_string_with_cstring(others[i])));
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
	WD_TEST(wd_text_count_lines(WI_STR("")) == 1);
	
	/* the text around it is what it was, and an emoji of several characters stays one */
	WD_TEST(wi_is_equal(wd_text_by_removing_invisible(WI_STR("photo\u202Egpj.exe")), WI_STR("photogpj.exe")));
	WD_TEST(wi_is_equal(wd_text_by_removing_invisible(WI_STR("\u200E\u2066a\u00AD\u200Bb\u2069\uFEFF\u061C")), WI_STR("ab")));
	WD_TEST(wi_is_equal(wd_text_by_removing_invisible(WI_STR("\U0001F469\u200D\U0001F4BB \u00E9\u2026\u05D0")), WI_STR("\U0001F469\u200D\U0001F4BB \u00E9\u2026\u05D0")));
	WD_TEST(wi_string_length(wd_text_by_removing_invisible(WI_STR("\u202E\u200B"))) == 0);
	
	WD_TEST(wd_text_count_lines(WI_STR("a")) == 1);
	WD_TEST(wd_text_count_lines(WI_STR("\na\n\nb\n")) == 5);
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



int gettimeofday(struct timeval *tv, void *tz) {
	struct timespec	ts;
	
	clock_gettime(CLOCK_REALTIME, &ts);
	
	tv->tv_sec = ts.tv_sec + wd_test_clock_offset;
	tv->tv_usec = (suseconds_t) (ts.tv_nsec / 1000);
	
	return 0;
}



/* The limits only need this of all that belongs to users */
wi_string_t * wd_user_sender(wd_user_t *user) {
	return WI_STR("sender");
}



/* The examples that the tests of the clients use as well. The database can read their format. */
static void wd_test_styles(const char *path) {
	sqlite3			*database;
	sqlite3_stmt	*statement = NULL;
	wi_string_t		*contents, *text, *style, *fallback;
	wi_uinteger_t	count = 0;
	wi_boolean_t	accepted;
	
	contents = wi_autorelease(wi_string_init_with_contents_of_file(wi_string_alloc(), wi_fs_path_with_native_path(wi_string_with_cstring(path))));
	WD_TEST(contents != NULL);
	
	sqlite3_open(":memory:", &database);
	sqlite3_prepare_v2(database,
		"SELECT json_extract(value, '$.name'), json_extract(value, '$.text'), json_extract(value, '$.style'), "
		"json_extract(value, '$.accepted'), json_extract(value, '$.fallback') FROM json_each(?, '$.examples')", -1, &statement, NULL);
	
	if(contents)
		sqlite3_bind_text(statement, 1, wi_string_cstring(contents), wi_string_length(contents), SQLITE_TRANSIENT);
	
	while(sqlite3_step(statement) == SQLITE_ROW) {
		text		= wi_string_with_cstring((const char *) sqlite3_column_text(statement, 1));
		style		= wi_string_with_cstring((const char *) sqlite3_column_text(statement, 2));
		accepted	= (sqlite3_column_int(statement, 3) != 0);
		fallback	= accepted ? wi_string_with_cstring((const char *) sqlite3_column_text(statement, 4)) : text;
		
		if(wd_style_is_valid(style, text) != accepted || !wi_is_equal(wd_style_fallback_text(style, text), fallback)) {
			printf("example \"%s\"\n", sqlite3_column_text(statement, 0));
			
			wd_tests_failed++;
		}
		
		count++;
	}
	
	WD_TEST(count > 100);
	
	sqlite3_finalize(statement);
	sqlite3_close(database);
}



static wi_string_t * wd_test_repeated(const char *string, wi_uinteger_t count, const char *end) {
	wi_mutable_string_t	*result;
	
	for(result = wi_mutable_string(); count > 0; count--)
		wi_mutable_string_append_bytes(result, string, strlen(string));
	
	wi_mutable_string_append_bytes(result, end, strlen(end));
	
	return result;
}



static void wd_test_style_limits(void) {
	wi_string_t			*text = wd_test_repeated("a", WD_STYLE_MAX_LENGTH, "");
	wi_mutable_string_t	*style = wi_mutable_string();
	wi_uinteger_t		i;
	
	for(i = 0; i < WD_STYLE_MAX_RANGES; i++)
		wi_mutable_string_append_format(style, WI_STR("%sbold:%u,1"), (i > 0) ? " " : "", i);
	
	WD_TEST(wd_style_is_valid(style, text));
	wi_mutable_string_append_string(style, WI_STR(" bold:9999,1"));
	WD_TEST(!wd_style_is_valid(style, text));
	
	/* the address of a link, and the name of its host */
	WD_TEST(wd_style_is_valid(wi_string_with_format(WI_STR("link:0,1:http://a/%@"), wd_test_repeated("a", 2048 - 9, "")), text));
	WD_TEST(!wd_style_is_valid(wi_string_with_format(WI_STR("link:0,1:http://a/%@"), wd_test_repeated("a", 2048 - 8, "")), text));
	WD_TEST(wd_style_is_valid(wi_string_with_format(WI_STR("link:0,1:http://%@:12345"), wd_test_repeated("a", 253, "")), text));
	WD_TEST(!wd_style_is_valid(wi_string_with_format(WI_STR("link:0,1:http://%@"), wd_test_repeated("a", 254, "")), text));
	
	/* all of it: seven links of 2067 bytes with the space, and one that takes the rest */
	style = wi_mutable_string();
	
	for(i = 0; i < 7; i++)
		wi_mutable_string_append_format(style, WI_STR("link:%07u,1:http://a/%@ "), i, wd_test_repeated("a", 2048 - 9, ""));
	
	wi_mutable_string_append_format(style, WI_STR("link:7,1:http://a/%@"), wd_test_repeated("a", WD_STYLE_MAX_LENGTH - 18 - wi_string_length(style), ""));
	WD_TEST(wi_string_length(style) == WD_STYLE_MAX_LENGTH && wd_style_is_valid(style, text));
	wi_mutable_string_append_string(style, WI_STR("a"));
	WD_TEST(!wd_style_is_valid(style, text));
	
	/* the text for those without formatting must not be longer than any other: here each line gets two bytes more */
	text = wd_test_repeated("\n", WD_TEXT_LIMIT / 3, "");
	WD_TEST(!wd_style_is_valid(wi_string_with_format(WI_STR("quote:0,%u"), wi_string_length(text)), text));
	text = wd_test_repeated("\n", WD_TEXT_LIMIT / 3 - 1, "aa");
	WD_TEST(wd_style_is_valid(wi_string_with_format(WI_STR("quote:0,%u"), wi_string_length(text)), text));
	WD_TEST(wi_string_length(wd_style_fallback_text(wi_string_with_format(WI_STR("quote:0,%u"), wi_string_length(text)), text)) == WD_TEXT_LIMIT);
}



/* Whatever comes, nothing outside of the text and its formatting is read, and nothing of the text is lost */
static void wd_test_random_styles(void) {
	static const char	*texts[] = { "a", "bc", " ", "\n", "\n\n", "\303\274", "\360\237\230\200", "e\314\201", "http://a.example" };
	static const char	*kinds[] = { "bold", "italic", "strike", "code", "color", "link", "quote", "item", "number", "pre", "blink", "" };
	static const char	*right_arguments[] = { "", "", "", "", ":bright-red", ":https://b.example/?%20", "", ":4", "", "", "", "" };
	static const char	*arguments[] = {
		"", ":red", ":bright-", ":2", ":9", ":01", ":http://a.example", ":http://[::1]:80/%20", ":https://b/%2", ":wired://a:",
		":http://[", ":http://", ":x@y", ":"
	};
	wi_pool_t			*pool;
	wi_mutable_string_t	*text, *style;
	wi_string_t			*fallback;
	const char			*p, *q;
	wi_uinteger_t		i, j, kind, length, start, accepted = 0;
	
	srandom(4);
	pool = wi_pool_init(wi_pool_alloc());
	
	for(i = 0; i < 200000; i++) {
		text	= wi_mutable_string();
		style	= wi_mutable_string();
		
		for(j = random() % 9; j > 0; j--)
			wi_mutable_string_append_string(text, wi_string_with_cstring(texts[random() % WI_ARRAY_SIZE(texts)]));
		
		length = wi_string_length(text);
		
		for(j = random() % 5, start = 0; j > 0; j--) {
			kind	= random() % WI_ARRAY_SIZE(kinds);
			start	+= random() % 3;
			wi_mutable_string_append_format(style, WI_STR("%s:%u,%u%s%s"), kinds[kind], start, random() % (length + 2),
				(random() % 4 > 0) ? right_arguments[kind] : arguments[random() % WI_ARRAY_SIZE(arguments)], (j > 1) ? " " : "");
		}
		
		/* some of them with a wrong byte */
		if(wi_string_length(style) > 0 && random() % 8 == 0)
			((char *) wi_string_cstring(style))[random() % wi_string_length(style)] = 1 + random() % 255;
		
		fallback = wd_style_fallback_text(style, text);
		
		if(wd_style_is_valid(style, text)) {
			for(p = wi_string_cstring(text), q = wi_string_cstring(fallback); *q; q++) {
				if(*p && *p == *q)
					p++;
			}
			
			WD_TEST(*p == '\0' && wi_string_is_utf8(fallback));
			accepted += (wi_string_length(style) > 0);
		} else {
			WD_TEST(fallback == text);
		}
		
		wi_pool_drain(pool);
	}
	
	WD_TEST(accepted > 5000);
	wi_release(pool);
}



/* The copy is complete or not there, and nothing is replaced */
static void wd_test_copy(void) {
	wi_string_t		*source = wd_test_path("source"), *path = wd_test_path("copy"), *link = wd_test_path("link");
	
	WD_TEST(wd_storage_write_file(source, WI_STR("content"), 0644));
	WD_TEST(wd_storage_copy_file(source, path, 0600));
	WD_TEST(wi_is_equal(wd_storage_read_file(path), WI_STR("content")));
	WD_TEST(wd_test_mode(path) == 0600);
	
	WD_TEST(wd_storage_write_file(source, WI_STR("other"), 0644));
	WD_TEST(!wd_storage_copy_file(source, path, 0600) && errno == EEXIST);
	WD_TEST(wi_is_equal(wd_storage_read_file(path), WI_STR("content")));
	
	WD_TEST(unlink(wi_string_cstring(path)) == 0);
	WD_TEST(!wd_storage_copy_file(wi_string_by_deleting_last_path_component(source), path, 0600));
#ifndef _WIN32
	WD_TEST(errno == EISDIR);
#endif
	WD_TEST(wd_storage_is_missing(path));
	WD_TEST(!wd_storage_copy_file(wd_test_path("missing"), path, 0600) && errno == ENOENT);
	WD_TEST(symlink(wi_string_cstring(source), wi_string_cstring(link)) == 0);
	WD_TEST(!wd_storage_copy_file(link, path, 0600) && errno == ELOOP);
	WD_TEST(wd_storage_is_missing(path));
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



/* Nobody waits longer or shorter because somebody has set the clock */
static void wd_test_set_clock(void) {
	static const int	offsets[] = { 0, -86400, 86400 };
	wi_string_t			*ip = WI_STR("192.0.2.1");
	wi_uinteger_t		i, retry = 0;
	
	wd_logins_init();
	wd_ratelimits_init();
	
	for(i = 0; i < 5; i++)
		wd_logins_add_failure_for_ip(ip);
	
	for(i = 0; i < 3; i++)
		WD_TEST(wd_ratelimits_count(WD_RATELIMIT_PASSWORDS, NULL, &retry));
	
	for(i = 0; i < WI_ARRAY_SIZE(offsets); i++) {
		wd_test_clock_offset = offsets[i];
		
		WD_TEST(fabs(wi_time_interval() - time(NULL) - offsets[i]) < 60.0);
		WD_TEST(wd_logins_refusal_for_ip(ip) == 5);
		WD_TEST(!wd_ratelimits_count(WD_RATELIMIT_PASSWORDS, NULL, &retry) && retry == 3600);
	}
	
	wd_test_clock_offset = 0;
}



static void wd_test_set_clock_during_message(void) {
	static const int	offsets[] = { 0, -86400, 86400 };
	wd_input_t			*input;
	wi_socket_t			*socket, *other_socket;
	wi_string_t			*message;
	wi_uinteger_t		i;
	int					sockets[2];
	
	wd_connections_init();
	
	WD_TEST(socketpair(AF_UNIX, SOCK_STREAM, 0, sockets) == 0);
	
	socket			= wi_autorelease(wi_socket_init_with_descriptor(wi_socket_alloc(), sockets[0]));
	other_socket	= wi_autorelease(wi_socket_init_with_descriptor(wi_socket_alloc(), sockets[1]));
	input			= wd_input_with_socket(socket);
	
	wi_socket_set_direction(socket, WI_SOCKET_READ);
	
	WD_TEST(send(sockets[1], "PING", 4, 0) == 4);
	WD_TEST(wd_input_read_message(input, 5.0, &message) && !message && wd_input_has_data(input));
	
	for(i = 0; i < WI_ARRAY_SIZE(offsets); i++) {
		wd_test_clock_offset = offsets[i];
		
		WD_TEST(wd_input_message_time(input) >= 0.0 && wd_input_message_time(input) < 60.0);
	}
	
	wd_test_clock_offset = 0;
	
	wi_socket_close(other_socket);
}



#pragma mark -

static void wd_test_rights(void) {
	static const wd_rights_t	everybody = WD_RIGHT_CHANGE_PASSWORD | WD_RIGHT_PAGE_SYSOP | WD_RIGHT_READ_LATEST |
									WD_RIGHT_STYLE_TEXT | WD_RIGHT_READ_BOARDS | WD_RIGHT_REACT | WD_RIGHT_EDIT_PROFILE;
	static const wd_rights_t	members = WD_RIGHT_READ_HISTORY | WD_RIGHT_START_TOPICS | WD_RIGHT_WRITE_REPLIES |
									WD_RIGHT_READ_CONNECTS | WD_RIGHT_SEND_PICTURES;
	static const struct {
		const char				*settings;
		wd_rights_t				added;
		wd_rights_t				removed;
	} settings[] = {
		{ "", 0, 0 },
		{ "invite=1", WD_RIGHT_INVITE, 0 },
		{ "page-sysop=0 invite=1  moderate=1", WD_RIGHT_INVITE | WD_RIGHT_MODERATE, WD_RIGHT_PAGE_SYSOP },
		{ "style-text=0 style-text=1", 0, WD_RIGHT_STYLE_TEXT },
		{ "style-text= style-text=0", 0, WD_RIGHT_STYLE_TEXT },
		{ "start-topics=0 write-replies=1", 0, WD_RIGHT_START_TOPICS },
		{ "invite=2 invite invite= invite=11 xinvite=1 invite1=1 Invite=1 later-version=1 =1 =", 0, 0 },
		{ "invite=x invite=1", WD_RIGHT_INVITE, 0 },
		{ "hide-activity=1", WD_RIGHT_HIDE_ACTIVITY, 0 },
		{ "change-settings=1", WD_RIGHT_CHANGE_SETTINGS, 0 },
		{ "read-events=1", WD_RIGHT_READ_EVENTS, 0 }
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
	
	account.rights = WI_STR("start-topics=1 style-text=0");
	WD_TEST(wd_rights_for_account(&account, false) == ((everybody | WD_RIGHT_START_TOPICS) & ~WD_RIGHT_STYLE_TEXT));
	
	account.rights = WI_STR("change-settings=1 read-events=1");
	WD_TEST(wd_rights_for_account(&account, false) == everybody);
	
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
	WD_TEST_DERIVED(upload, 0);
	WD_TEST_DERIVED(upload_anywhere, 0);
	WD_TEST_DERIVED(elevate_privileges, 0);
	
	/* only for members, and only with both */
	account.edit_accounts = true;
	WD_TEST(wd_rights_for_account(&account, true) == (everybody | members | WD_RIGHT_MANAGE_BOARDS));
	account.elevate_privileges = true;
	WD_TEST(wd_rights_for_account(&account, true) == (everybody | members | WD_RIGHT_MANAGE_BOARDS | WD_RIGHT_CHANGE_SETTINGS |
														  WD_RIGHT_READ_EVENTS));
	WD_TEST(wd_rights_for_account(&account, false) == (everybody | WD_RIGHT_MANAGE_BOARDS));
	account.edit_accounts = account.elevate_privileges = false;
	
	/* a right that was set does not follow the privileges */
	account.create_accounts = true;
	account.rights = WI_STR("invite=0");
	WD_TEST(wd_rights_for_account(&account, false) == (everybody | WD_RIGHT_APPROVE_ACCOUNTS));
}



static void wd_test_rights_settings(void) {
	static const struct {
		const char				*changes;
		wi_boolean_t			valid;
	} changes[] = {
		{ "", true },
		{ "invite=1", true },
		{ "invite=1 later= later-version=0", true },
		{ "invite=1  later=1", false },
		{ " invite=1", false },
		{ "invite=1 ", false },
		{ " ", false },
		{ "invite", false },
		{ "invite=2", false },
		{ "invite=10", false },
		{ "Invite=1", false },
		{ "=1", false },
		{ "invite=1\nlater=1", false },
		{ "invite=1:later=1", false },
		{ "invite=1 later=1 invite=", false },
		{ "invite=1 invite2=1", true }
	};
	static const struct {
		const char				*settings;
		const char				*changes;
		const char				*result;
	} results[] = {
		{ NULL, "", NULL },
		{ NULL, "invite=1", "invite=1" },
		{ NULL, "invite=", NULL },
		{ NULL, "later-version=1", NULL },
		{ "invite=1", "invite=", NULL },
		{ "invite=1", "invite=0", "invite=0" },
		{ "invite=1 later=1 moderate=0 invite=0", "invite= page-sysop=0", "later=1 moderate=0 page-sysop=0" },
		{ "later=1", "later=0", "later=1" },
		{ "x invite=7 invite=1", "moderate=1", "x invite=7 invite=1 moderate=1" }
	};
	static const struct {
		const char				*settings;
		const char				*other_settings;
		wi_boolean_t			exceed;
	} unknown[] = {
		{ NULL, NULL, false },
		{ "invite=1", NULL, false },
		{ "later=0 other", NULL, false },
		{ "later=1", NULL, true },
		{ "later=1", "later=0", true },
		{ "later=1", "x=1 later=1", false },
		{ "later=0 later=1", NULL, false },
		{ "later=1", "later=0 later=1", true }
	};
	wi_mutable_string_t			*string;
	wi_string_t					*result;
	wi_uinteger_t				i;
	
	for(i = 0; i < WI_ARRAY_SIZE(changes); i++)
		WD_TEST(wd_rights_changes_are_valid(wi_string_with_cstring(changes[i].changes)) == changes[i].valid);
	
	string = wi_mutable_string();
	
	while(wi_string_length(string) < 4000)
		wi_mutable_string_append_format(string, WI_STR("%sright%u=1"), wi_string_length(string) > 0 ? " " : "", (uint32_t) wi_string_length(string));
	
	WD_TEST(wd_rights_changes_are_valid(string));
	wi_mutable_string_append_format(string, WI_STR(" %s=1"), "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
	WD_TEST(!wd_rights_changes_are_valid(string));
	
	for(i = 0; i < WI_ARRAY_SIZE(results); i++) {
		result = wd_rights_settings_by_changing(results[i].settings ? wi_string_with_cstring(results[i].settings) : NULL,
			wi_string_with_cstring(results[i].changes));
		
		if(results[i].result)
			WD_TEST(result && wi_is_equal(result, wi_string_with_cstring(results[i].result)));
		else
			WD_TEST(!result);
	}
	
	for(i = 0; i < WI_ARRAY_SIZE(unknown); i++) {
		WD_TEST(wd_rights_settings_exceed(unknown[i].settings ? wi_string_with_cstring(unknown[i].settings) : NULL,
			unknown[i].other_settings ? wi_string_with_cstring(unknown[i].other_settings) : NULL) == unknown[i].exceed);
	}
	
	WD_TEST(wi_is_equal(wd_rights_settings_by_denying(WI_STR("x=1"), WD_RIGHT_MODERATE | WD_RIGHT_INVITE), WI_STR("x=1 invite=0 moderate=0")));
	WD_TEST(wi_is_equal(wd_rights_well_formed_settings(WI_STR("x invite=7 invite=0 later=1 invite=1 moderate= =1")), WI_STR("invite=0 later=1")));
	WD_TEST(wi_is_equal(wd_rights_well_formed_settings(NULL), WI_STR("")));
	WD_TEST(wd_rights_set_in_settings(WI_STR("invite=0 moderate=1 later=1 page-sysop=")) == (WD_RIGHT_INVITE | WD_RIGHT_MODERATE));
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
#ifdef _WIN32
	union { SECURITY_DESCRIPTOR descriptor; char bytes[4096]; } security;
	SECURITY_DESCRIPTOR_CONTROL		control;
	DWORD							size, revision;
	
	if(!GetFileSecurityA(wi_string_cstring(path), DACL_SECURITY_INFORMATION, &security.descriptor, sizeof(security), &size) ||
	   !GetSecurityDescriptorControl(&security.descriptor, &control, &revision))
		return 0;
	
	/* a private file has none of the rights of its folder, and the integration tests check which it has */
	return (control & SE_DACL_PROTECTED) ? 0600 : 0644;
#else
	struct stat		sb;
	
	return (stat(wi_string_cstring(path), &sb) == 0) ? (sb.st_mode & 0777) : 0;
#endif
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
	WD_TEST(wd_store_delete_account(WD_STORE_USER, anna, false));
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
	WD_TEST(wi_is_equal(wd_test_query(path, "PRAGMA user_version"), WI_STR("9")));
	
	/* only of a user */
	WD_TEST(wd_test_login(identity));
	WD_TEST(!wd_test_query(path, "SELECT login FROM accounts"));
	
	/* numbers are never used again */
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT number FROM accounts"), WI_STR("1")));
	wd_test_query(path, "DELETE FROM accounts");
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, &(wd_store_account_t) { identity, WI_STR("name"), WI_STR("") }, 1));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT number FROM accounts"), WI_STR("2")));
	WD_TEST(wd_test_login(identity));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT abs(login - strftime('%s', 'now')) < 60 FROM accounts"), WI_STR("1")));
	
	/* nothing works after the end, and everything is there again */
	wd_store_close();
	WD_TEST(!wd_store_identifier());
	WD_TEST(!wd_test_login(identity));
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



static wd_store_result_t wd_test_add_code(const char *hash, wi_string_t *creator, int64_t time, wi_uinteger_t limit, uint64_t *number) {
	wd_store_code_t		*code;
	wd_store_result_t	result;
	
	code			= wd_store_code();
	code->hash		= wi_string_init_with_cstring(wi_string_alloc(), hash);
	code->creator	= wi_retain(creator);
	code->created	= (int64_t) wi_time_interval();
	code->expires	= code->created + time;
	code->note		= wi_retain(WI_STR(""));
	
	result	= wd_store_add_code(code, limit);
	*number	= code->number;
	
	return result;
}



static void wd_test_codes(void) {
	wi_string_t			*path = wd_test_path("codes.db"), *anna = wd_identity_random(), *berta = wd_identity_random(), *carl = wd_identity_random();
	wd_store_account_t	accounts[] = { { anna, WI_STR("anna"), WI_STR("") }, { berta, WI_STR("berta"), WI_STR("") } };
	wd_store_result_t	result;
	uint64_t			first, second, third;
	
	wd_store_open(path);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, accounts, 2));
	
	WD_TEST(wd_test_add_code("one", anna, 60, 2, &first) == WD_STORE_DONE);
	WD_TEST(wd_test_add_code("two", anna, 60, 2, &second) == WD_STORE_DONE && second > first);
	WD_TEST(wd_test_add_code("three", anna, 60, 2, &third) == WD_STORE_NO_ROOM);
	WD_TEST(wd_test_add_code("three", berta, 60, 2, &third) == WD_STORE_DONE);
	WD_TEST(wi_array_count(wd_store_codes(anna)) == 2 && wi_array_count(wd_store_codes(NULL)) == 3);
	
	/* only one can have it, and nobody who has it sees it as a valid one */
	WD_TEST(wd_store_code_with_hash(WI_STR("one"), &result)->number == first && result == WD_STORE_DONE);
	WD_TEST(wd_store_reserve_code(first, carl) == WD_STORE_DONE);
	WD_TEST(wd_store_reserve_code(first, berta) == WD_STORE_NOT_FOUND);
	WD_TEST(!wd_store_code_with_hash(WI_STR("one"), &result) && result == WD_STORE_NOT_FOUND);
	WD_TEST(!wd_store_code_with_number(first, &result) && wd_store_delete_code(first) == WD_STORE_NOT_FOUND);
	WD_TEST(wi_array_count(wd_store_reservations()) == 1 && wi_is_equal(WI_ARRAY(wd_store_reservations(), 0), carl));
	
	WD_TEST(wd_store_release_code(carl) == WD_STORE_DONE && wd_store_release_code(carl) == WD_STORE_NOT_FOUND);
	WD_TEST(wd_store_code_with_number(first, &result) != NULL && wi_array_count(wd_store_reservations()) == 0);
	
	/* also if the account is not known yet */
	WD_TEST(wd_store_reserve_code(first, carl) == WD_STORE_DONE && wd_store_use_code(carl, WI_STR("carl")));
	WD_TEST(wi_is_equal(wd_store_inviter(carl), WI_STR("anna")) && !wd_store_inviter(anna));
	WD_TEST(wd_store_reserve_code(second, berta) == WD_STORE_DONE && wd_store_use_code(berta, WI_STR("berta")));
	WD_TEST(wi_is_equal(wd_store_inviter(berta), WI_STR("anna")));
	WD_TEST(wi_array_count(wd_store_codes(NULL)) == 1);
	WD_TEST(wd_store_use_code(anna, WI_STR("anna")) && !wd_store_inviter(anna));
	
	/* they are gone with the account of their creator */
	WD_TEST(wd_store_delete_account(WD_STORE_USER, berta, false) && wi_array_count(wd_store_codes(NULL)) == 0);
	
	/* numbers are never used again */
	WD_TEST(wd_test_add_code("four", anna, 60, 1, &second) == WD_STORE_DONE && second > third);
	wd_test_query(path, "UPDATE codes SET expires = expires - 61");
	WD_TEST(wi_array_count(wd_store_codes(NULL)) == 0 && wd_store_reserve_code(second, carl) == WD_STORE_NOT_FOUND);
	WD_TEST(wd_test_add_code("five", anna, 60, 1, &first) == WD_STORE_DONE);
	WD_TEST(wd_store_expire_codes() && wi_is_equal(wd_test_query(path, "SELECT GROUP_CONCAT(hash) FROM codes"), WI_STR("five")));
	
	/* one that is reserved is settled first */
	WD_TEST(wd_store_reserve_code(first, wd_identity_random()) == WD_STORE_DONE);
	wd_test_query(path, "UPDATE codes SET expires = expires - 61");
	WD_TEST(wd_store_expire_codes() && wi_array_count(wd_store_reservations()) == 1);
	
	wd_store_close();
	WD_TEST(!wd_store_codes(NULL) && !wd_store_reservations() && wd_store_reserve_code(first, carl) == WD_STORE_FAILED);
	WD_TEST(!wd_store_code_with_number(first, &result) && result == WD_STORE_FAILED);
}



static void wd_test_pages(void) {
	wd_store_page_t		*page;
	wi_uinteger_t		i;
	
	wd_store_open(wd_test_path("pages.db"));
	
	for(i = 0; i < 6; i++) {
		page			= wd_store_page();
		page->time		= 1000 + i;
		page->sender	= wi_string_init_with_format(wi_string_alloc(), WI_STR("%u"), i / 3);
		page->nick		= wi_retain(WI_STR("nick"));
		page->login		= wi_retain(WI_STR("login"));
		page->text		= wi_retain(WI_STR("two\nlines"));
		page->member	= (i % 2 == 0);
		
		/* the third one of each, and the last one of all */
		WD_TEST(wd_store_add_page(page, 2, 3) == ((i == 2 || i > 3) ? WD_STORE_NO_ROOM : WD_STORE_DONE));
		WD_TEST(page->number == ((i == 2 || i > 3) ? 0 : (i == 3) ? 3 : i + 1));
	}
	
	WD_TEST(wi_array_count(wd_store_pages()) == 3);
	page = WI_ARRAY(wd_store_pages(), 1);
	WD_TEST(page->number == 2 && page->time == 1001 && !page->member && wi_is_equal(page->text, WI_STR("two\nlines")));
	WD_TEST(wd_store_delete_page(2) == WD_STORE_DONE && wd_store_delete_page(2) == WD_STORE_NOT_FOUND);
	WD_TEST(wi_array_count(wd_store_pages()) == 2);
	WD_TEST(wd_store_expire_pages(999) && wi_array_count(wd_store_pages()) == 2);
	WD_TEST(wd_store_expire_pages(1000) && wi_array_count(wd_store_pages()) == 1);
	
	wd_store_close();
	WD_TEST(!wd_store_pages() && wd_store_delete_page(1) == WD_STORE_FAILED && !wd_store_expire_pages(1000));
}



static void wd_test_store_failures(void) {
	wi_string_t		*path = wd_test_path("failing.db"), *identity = wd_identity_random(), *name;
#ifndef _WIN32
	wi_string_t		*moved = wd_test_path("moved.db");
#endif
	
	/* a newer version */
	wd_store_open(path);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, &(wd_store_account_t) { identity, WI_STR("name"), WI_STR("") }, 1));
	wd_store_close();
	wd_test_query(path, "PRAGMA user_version = 10");
	wd_store_open(path);
	WD_TEST(!wd_store_identifier());
	WD_TEST(!wd_store_set_accounts(WD_STORE_USER, NULL, 0));
	WD_TEST(wd_store_account_state(WD_STORE_USER, identity, &name) == WD_STORE_UNAVAILABLE);
	wd_store_close();
	WD_TEST(wi_is_equal(wd_test_query(path, "PRAGMA user_version"), WI_STR("10")));
	wd_test_query(path, "PRAGMA user_version = 9");
	
	/* one that was created and deleted without the database */
	wd_store_open(path);
	WD_TEST(wd_store_delete_account(WD_STORE_USER, WI_STR("0123456789abcdef0123456789abcdef"), false));
	WD_TEST(wd_store_account_state(WD_STORE_USER, WI_STR("0123456789abcdef0123456789abcdef"), &name) == WD_STORE_DELETED);
	wd_store_close();
	
#ifndef _WIN32
	/* nothing takes the place of a file that vanishes, and a deletion is not forgotten; on Windows, it can not vanish */
	wd_store_open(path);
	WD_TEST(wd_store_identifier() != NULL);
	WD_TEST(rename(wi_string_cstring(path), wi_string_cstring(moved)) == 0);
	WD_TEST(!wd_store_identifier());
	WD_TEST(!wd_store_delete_account(WD_STORE_USER, identity, false));
	WD_TEST(wd_store_account_state(WD_STORE_USER, identity, &name) == WD_STORE_DELETED);
	WD_TEST(!wi_fs_path_exists(path, NULL));
	WD_TEST(rename(wi_string_cstring(moved), wi_string_cstring(path)) == 0);
	wi_thread_sleep(5.1);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, NULL, 0));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT identity FROM accounts WHERE deleted IS NOT NULL"), identity));
	wd_store_close();
	
#endif
	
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



#pragma mark -

/* Also in the log beside the database */
static wi_boolean_t wd_test_file_contains(wi_string_t *path, const char *text) {
	wi_string_t		*log = wi_string_with_format(WI_STR("%@-wal"), path);
	wi_data_t		*data;
	wi_uinteger_t	i;
	
	for(i = 0; i < 2; i++) {
		data = wi_autorelease(wi_data_init_with_contents_of_file(wi_data_alloc(), (i == 0) ? path : log));
		
		if(data && memmem(wi_data_bytes(data), wi_data_length(data), text, strlen(text)))
			return true;
	}
	
	return false;
}



/* One of a member, or of a guest if the author is an address */
static wd_store_entry_t * wd_test_entry(wd_store_entry_type_t type, const char *author, const char *text) {
	wd_store_entry_t	*entry;
	
	entry			= wd_store_entry_with_type(type);
	entry->member	= (strchr(author, '.') == NULL);
	entry->nick		= wi_string_init_with_cstring(wi_string_alloc(), author);
	entry->login	= wi_string_init_with_cstring(wi_string_alloc(), author);
	entry->text		= wi_string_init_with_cstring(wi_string_alloc(), text);
	entry->identity	= wi_string_init_with_cstring(wi_string_alloc(), entry->member ? author : "guest");
	
	if(!entry->member) {
		entry->session	= wi_retain(WI_STR("session"));
		entry->address	= wi_string_init_with_cstring(wi_string_alloc(), author);
	}
	
	return entry;
}



/* Returns the number, or 0 if it was not stored */
static uint64_t wd_test_say(const char *author, const char *text) {
	wd_store_entry_t	*entry = wd_test_entry(WD_STORE_SAY, author, text);
	
	return (wd_store_add_entry(entry) == WD_STORE_DONE) ? entry->number : 0;
}



/* The texts, and "+" at the end if there are more */
static wi_string_t * wd_test_entries_between(uint64_t after, uint64_t before, wi_uinteger_t limit, wi_boolean_t from_start) {
	wi_mutable_string_t	*string;
	wi_enumerator_t		*enumerator;
	wi_array_t			*entries;
	wd_store_entry_t	*entry;
	wi_boolean_t		more;
	
	entries		= wd_store_entries(after, before, limit, from_start, &more);
	string		= wi_mutable_string();
	enumerator	= wi_array_data_enumerator(entries);
	
	while((entry = wi_enumerator_next_data(enumerator)))
		wi_mutable_string_append_format(string, WI_STR("%@ "), entry->text);
	
	wi_mutable_string_append_string(string, more ? WI_STR("+") : WI_STR("."));
	
	return string;
}



static void wd_test_undo_seventh_change(wi_string_t *path) {
	wd_test_query(path, "DROP TRIGGER entry_with_reactions_deleted");
	wd_test_query(path, "DROP TRIGGER entry_with_reactions_cleared");
	wd_test_query(path, "DROP TRIGGER post_with_reactions_deleted");
	wd_test_query(path, "DROP TRIGGER post_with_reactions_cleared");
	wd_test_query(path, "DROP TRIGGER account_deleted");
	wd_test_query(path, "DROP TABLE reactions");
	wd_test_query(path, "DROP TABLE profiles");
	wd_test_query(path, "DROP TABLE connects");
	wd_test_query(path, "DROP TABLE files");
	wd_test_query(path, "DROP TABLE applications");
	wd_test_query(path, "ALTER TABLE store DROP COLUMN files");
	wd_test_query(path, "ALTER TABLE store DROP COLUMN indexed");
	wd_test_query(path, "ALTER TABLE accounts DROP COLUMN since");
	wd_test_query(path, "ALTER TABLE accounts DROP COLUMN logout");
	wd_test_query(path, "ALTER TABLE accounts DROP COLUMN hidden");
	wd_test_query(path, "DROP INDEX entries_by_reply");
	wd_test_query(path, "DROP TRIGGER entry_changed");
	wd_test_query(path, "CREATE TRIGGER entry_changed AFTER UPDATE OF size ON entries BEGIN SELECT 1; END");
	wd_test_query(path, "ALTER TABLE entries DROP COLUMN reply");
	wd_test_query(path, "ALTER TABLE entries DROP COLUMN deleted");
}



static void wd_test_undo_sixth_change(wi_string_t *path) {
	wd_test_query(path, "ALTER TABLE accounts DROP COLUMN unwanted");
	wd_test_query(path, "ALTER TABLE accounts DROP COLUMN password");
}



static void wd_test_undo_ninth_change(wi_string_t *path) {
	wd_test_query(path, "DROP TABLE bans");
	wd_test_query(path, "DROP TABLE events");
}



static void wd_test_undo_eighth_change(wi_string_t *path) {
	wd_test_query(path, "DROP TRIGGER entry_pictures");
	wd_test_query(path, "DROP TRIGGER entry_pictures_cleared");
	wd_test_query(path, "DROP TRIGGER post_pictures");
	wd_test_query(path, "DROP TRIGGER post_pictures_cleared");
	wd_test_query(path, "DROP TABLE pictures");
	wd_test_query(path, "ALTER TABLE store DROP COLUMN pictures");
}



static void wd_test_undo_fifth_change(wi_string_t *path) {
	wd_test_query(path, "ALTER TABLE store DROP COLUMN news");
	wd_test_query(path, "DROP TABLE posts");
	wd_test_query(path, "DROP TABLE boards");
	wd_test_query(path, "DROP TABLE access");
	wd_test_query(path, "DROP TABLE topicmarkers");
	wd_test_query(path, "DROP TABLE newsfile");
}



static void wd_test_undo_fourth_change(wi_string_t *path) {
	wd_test_query(path, "ALTER TABLE accounts DROP COLUMN inviter");
	wd_test_query(path, "DROP TABLE codes");
	wd_test_query(path, "DROP TABLE pages");
}



/* Databases of the versions before */
static void wd_test_store_changes(void) {
	wi_string_t			*path = wd_test_path("changes.db"), *name;
	sqlite3				*database;
	wd_store_result_t	result;
	
	sqlite3_open(wi_string_cstring(path), &database);
	sqlite3_exec(database,
		"CREATE TABLE store (identifier TEXT NOT NULL);"
		"CREATE TABLE accounts (number INTEGER PRIMARY KEY AUTOINCREMENT, type INTEGER NOT NULL, identity TEXT NOT NULL,"
		"name TEXT NOT NULL, fields TEXT NOT NULL, created INTEGER NOT NULL, login INTEGER, missing INTEGER, deleted INTEGER,"
		"UNIQUE (type, identity));"
		"INSERT INTO store VALUES ('before');"
		"INSERT INTO accounts (type, identity, name, fields, created) VALUES (1, 'anna', 'Anna', '', 1);"
		"PRAGMA user_version = 1;", NULL, NULL, NULL);
	sqlite3_close(database);
	
	wd_store_set_history_limits(3600, 1000000);
	wd_store_open(path);
	WD_TEST(wi_is_equal(wd_store_identifier(), WI_STR("before")));
	WD_TEST(wd_store_account_state(WD_STORE_USER, WI_STR("anna"), &name) == WD_STORE_KNOWN && wi_is_equal(name, WI_STR("Anna")));
	WD_TEST(wd_test_say("anna", "a") == 1);
	WD_TEST(wi_is_equal(wd_test_query(path, "PRAGMA auto_vacuum"), WI_STR("2")));
	WD_TEST(wi_is_equal(wd_test_query(path, "PRAGMA user_version"), WI_STR("9")));
	wd_store_close();
	
	/* from the eighth to the ninth */
	wd_test_undo_ninth_change(path);
	wd_test_query(path, "PRAGMA user_version = 8");
	wd_store_open(path);
	WD_TEST(wi_array_count(wd_store_bans()) == 0);
	WD_TEST(wi_is_equal(wd_test_query(path, "PRAGMA user_version"), WI_STR("9")));
	wd_store_close();
	
	/* from the seventh one */
	wd_test_undo_ninth_change(path);
	wd_test_undo_eighth_change(path);
	wd_test_query(path, "PRAGMA user_version = 7");
	wd_store_open(path);
	WD_TEST(wi_array_count(wd_store_pictures_with_file(0, 5)) == 0);
	WD_TEST(wi_is_equal(wd_test_query(path, "PRAGMA user_version"), WI_STR("9")));
	wd_store_close();
	
	/* from the fifth one */
	wd_test_undo_ninth_change(path);
	wd_test_undo_eighth_change(path);
	wd_test_undo_seventh_change(path);
	wd_test_undo_sixth_change(path);
	wd_test_query(path, "PRAGMA user_version = 5");
	wd_store_open(path);
	WD_TEST(wi_array_count(wd_store_unfinished_deletions()) == 0);
	WD_TEST(wi_is_equal(wd_test_query(path, "PRAGMA user_version"), WI_STR("9")));
	wd_store_close();
	
	/* from the fourth one */
	wd_test_undo_ninth_change(path);
	wd_test_undo_eighth_change(path);
	wd_test_undo_seventh_change(path);
	wd_test_undo_sixth_change(path);
	wd_test_undo_fifth_change(path);
	wd_test_query(path, "PRAGMA user_version = 4");
	wd_store_open(path);
	WD_TEST(wi_array_count(wd_store_boards()) == 0 && wd_test_board("board")->number == 1 && wd_test_write(1, 0, 0, "anna") == 2);
	WD_TEST(wi_is_equal(wd_test_entries_between(0, INT64_MAX, 5, true), WI_STR("a .")));
	WD_TEST(wi_is_equal(wd_test_query(path, "PRAGMA user_version"), WI_STR("9")));
	wd_store_close();
	
	/* from the third one */
	wd_test_undo_ninth_change(path);
	wd_test_undo_eighth_change(path);
	wd_test_undo_seventh_change(path);
	wd_test_undo_sixth_change(path);
	wd_test_undo_fifth_change(path);
	wd_test_undo_fourth_change(path);
	wd_test_query(path, "PRAGMA user_version = 3");
	wd_store_open(path);
	WD_TEST(wi_array_count(wd_store_codes(NULL)) == 0 && wi_array_count(wd_store_pages()) == 0 && !wd_store_inviter(WI_STR("anna")));
	WD_TEST(wi_array_count(wd_store_reservations()) == 0 && wi_is_equal(wd_test_entries_between(0, INT64_MAX, 5, true), WI_STR("a .")));
	WD_TEST(wi_is_equal(wd_test_query(path, "PRAGMA user_version"), WI_STR("9")));
	wd_store_close();
	
	/* from the second one */
	wd_test_undo_ninth_change(path);
	wd_test_undo_eighth_change(path);
	wd_test_undo_seventh_change(path);
	wd_test_undo_sixth_change(path);
	wd_test_undo_fifth_change(path);
	wd_test_undo_fourth_change(path);
	wd_test_query(path, "ALTER TABLE entries DROP COLUMN style");
	wd_test_query(path, "PRAGMA user_version = 2");
	wd_store_open(path);
	WD_TEST(wi_is_equal(wd_test_entries_between(0, INT64_MAX, 5, true), WI_STR("a .")) && !wd_store_entry(1, &result)->style);
	WD_TEST(wi_is_equal(wd_test_query(path, "PRAGMA user_version"), WI_STR("9")));
	wd_store_close();
}



static wd_store_ban_t * wd_test_ban(uint64_t number, const char *client, int64_t end) {
	wd_store_ban_t	*ban = wd_store_ban();
	
	ban->number		= number;
	ban->client		= wi_retain(wi_string_with_cstring(client));
	ban->time		= time(NULL);
	ban->end		= end;
	ban->user		= wi_retain(WI_STR("guest"));
	ban->user_nick	= wi_retain(WI_STR("Zo\303\253"));
	ban->login		= wi_retain(WI_STR("admin"));
	ban->nick		= wi_retain(WI_STR("'"));
	ban->reason		= wi_retain(WI_STR(""));
	ban->is_member	= true;
	
	return ban;
}



static void wd_test_bans(void) {
	wi_string_t		*path = wd_test_path("bans.db");
	wd_store_ban_t	*ban;
	wi_array_t		*bans;
	int64_t			now = time(NULL);
	
	wd_store_open(path);
	WD_TEST(wd_store_bans() && wi_array_count(wd_store_bans()) == 0);
	WD_TEST(wd_store_add_ban(wd_test_ban(5000000000ULL, "10.0.0.1", now + 100)));
	WD_TEST(wd_store_add_ban(wd_test_ban(5, "2001:db8::", now + 100)));
	WD_TEST(wd_store_add_ban(wd_test_ban(6, "10.0.0.2", now - 1)));
	wd_store_close();
	
	/* also those that have ended, the server deletes them */
	wd_store_open(path);
	bans = wd_store_bans();
	WD_TEST(wi_array_count(bans) == 3 && ((wd_store_ban_t *) WI_ARRAY(bans, 1))->end == now - 1);
	WD_TEST(wd_store_delete_ban(WI_STR("10.0.0.2")) == WD_STORE_DONE);
	ban = WI_ARRAY(bans, 2);
	WD_TEST(ban->number == 5000000000ULL && wi_is_equal(ban->client, WI_STR("10.0.0.1")) && ban->end == now + 100 && ban->is_member);
	WD_TEST(wi_is_equal(ban->user, WI_STR("guest")) && wi_is_equal(ban->user_nick, WI_STR("Zo\303\253")));
	WD_TEST(wi_is_equal(ban->login, WI_STR("admin")) && wi_is_equal(ban->nick, WI_STR("'")) && wi_string_length(ban->reason) == 0);
	
	/* one for each client */
	WD_TEST(wd_store_add_ban(wd_test_ban(7, "10.0.0.1", now + 5)));
	bans = wd_store_bans();
	WD_TEST(wi_array_count(bans) == 2 && ((wd_store_ban_t *) WI_ARRAY(bans, 1))->number == 7);
	WD_TEST(wd_store_delete_ban(WI_STR("10.0.0.1")) == WD_STORE_DONE);
	WD_TEST(wd_store_delete_ban(WI_STR("10.0.0.1")) == WD_STORE_NOT_FOUND);
	
	/* all of them */
	WD_TEST(wd_store_add_ban(wd_test_ban(8, "10.0.0.1", now + 5)));
	WD_TEST(wd_store_delete_bans() == WD_STORE_DONE && wi_array_count(wd_store_bans()) == 0);
	wd_store_close();
	
	WD_TEST(!wd_store_bans() && !wd_store_add_ban(ban) && wd_store_delete_bans() == WD_STORE_FAILED);
}



static wd_store_event_t * wd_test_event(const char *name, const char *sender, int64_t time) {
	wd_store_event_t	*event = wd_store_event();
	
	event->event	= wi_retain(wi_string_with_cstring(name));
	event->sender	= sender ? wi_retain(wi_string_with_cstring(sender)) : NULL;
	event->time		= time;
	event->last		= time;
	event->amount	= 1;
	
	return event;
}



/* The events as "name:amount" */
static wi_string_t * wd_test_events_between(uint64_t after, uint64_t before, wi_uinteger_t limit, wi_boolean_t from_start, const char *kinds, const char *login) {
	wi_mutable_string_t		*string = wi_mutable_string();
	wi_array_t				*events;
	wd_store_event_t		*event;
	wi_uinteger_t			i;
	
	events = wd_store_events(after, before, limit, from_start, kinds ? wi_string_with_cstring(kinds) : NULL,
							 login ? wi_string_with_cstring(login) : NULL);
	
	if(!events)
		return NULL;
	
	for(i = 0; i < wi_array_count(events); i++) {
		event = WI_ARRAY(events, i);
		wi_mutable_string_append_format(string, WI_STR("%s%@:%llu"), (i > 0) ? " " : "", event->event, event->amount);
	}
	
	return string;
}



static void wd_test_events(void) {
	wi_string_t			*path = wd_test_path("events.db");
	wi_pool_t			*pool;
	wd_store_event_t	*event;
	wi_uinteger_t		i;
	
	wd_store_open(path);
	WD_TEST(wi_is_equal(wd_test_events_between(0, INT64_MAX, 10, false, NULL, NULL), WI_STR("")));
	
	event = wd_test_event("everything", "10.0.0.1", 1000);
	event->nick			= wi_retain(WI_STR("Zo\303\253"));
	event->login		= wi_retain(WI_STR("admin"));
	event->is_member	= true;
	event->user			= wi_retain(WI_STR("guest"));
	event->user_nick	= wi_retain(WI_STR("'"));
	event->ip			= wi_retain(WI_STR("2001:db8::"));
	event->subject		= wi_retain(WI_STR("subject"));
	event->board		= 5000000000ULL;
	event->path			= wi_retain(WI_STR("/a"));
	event->target		= wi_retain(WI_STR("/b"));
	event->dropboxes	= 2;
	event->old_value	= wi_retain(WI_STR(""));
	event->new_value	= wi_retain(WI_STR("new"));
	event->shortened	= 1;
	event->text			= wi_retain(WI_STR("text"));
	event->amount		= 6000000000ULL;
	event->flag			= true;
	event->last			= 2000;
	WD_TEST(wd_store_add_event(event, 0));
	wd_store_close();
	wd_store_open(path);
	
	event = WI_ARRAY(wd_store_events(0, INT64_MAX, 10, true, NULL, NULL), 0);
	WD_TEST(event->number == 1 && event->time == 1000 && event->last == 2000 && event->is_member && event->flag);
	WD_TEST(wi_is_equal(event->sender, WI_STR("10.0.0.1")) && wi_is_equal(event->nick, WI_STR("Zo\303\253")) && wi_is_equal(event->login, WI_STR("admin")));
	WD_TEST(wi_is_equal(event->user, WI_STR("guest")) && wi_is_equal(event->user_nick, WI_STR("'")) && wi_is_equal(event->ip, WI_STR("2001:db8::")));
	WD_TEST(wi_is_equal(event->subject, WI_STR("subject")) && event->board == 5000000000ULL && event->amount == 6000000000ULL);
	WD_TEST(wi_is_equal(event->path, WI_STR("/a")) && wi_is_equal(event->target, WI_STR("/b")) && event->dropboxes == 2);
	WD_TEST(wi_string_length(event->old_value) == 0 && wi_is_equal(event->new_value, WI_STR("new")) && event->shortened == 1);
	WD_TEST(wi_is_equal(event->text, WI_STR("text")));
	
	/* the same kind from the same sender within the interval, and a login that is not known does not replace one */
	event = wd_test_event("failed", "10.0.0.1", 3000);
	event->user = wi_retain(WI_STR("anna"));
	WD_TEST(wd_store_add_event(event, 600) && wd_store_add_event(wd_test_event("failed", "10.0.0.1", 3599), 600));
	WD_TEST(wd_store_add_event(wd_test_event("failed", "10.0.0.2", 3599), 600) && wd_store_add_event(wd_test_event("failed", "10.0.0.1", 3600), 600));
	WD_TEST(wd_store_add_event(wd_test_event("other", NULL, 3601), 0) && wd_store_add_event(wd_test_event("other", NULL, 3601), 0));
	WD_TEST(wi_is_equal(wd_test_events_between(1, INT64_MAX, 10, true, NULL, NULL), WI_STR("failed:2 failed:1 failed:1 other:1 other:1")));
	event = WI_ARRAY(wd_store_events(1, INT64_MAX, 1, true, NULL, NULL), 0);
	WD_TEST(event->time == 3000 && event->last == 3599 && wi_is_equal(event->user, WI_STR("anna")));
	
	/* the first or the last ones, of some kinds, and by or to a login */
	WD_TEST(wi_is_equal(wd_test_events_between(1, INT64_MAX, 2, true, NULL, NULL), WI_STR("failed:2 failed:1")));
	event = WI_ARRAY(wd_store_events(0, 6, 2, false, NULL, NULL), 0);
	WD_TEST(event->number == 5);
	WD_TEST(wi_is_equal(wd_test_events_between(0, INT64_MAX, 10, true, "'everything','other'", NULL), WI_STR("everything:6000000000 other:1 other:1")));
	WD_TEST(wi_is_equal(wd_test_events_between(0, INT64_MAX, 10, true, NULL, "anna"), WI_STR("failed:2")));
	WD_TEST(wi_is_equal(wd_test_events_between(0, INT64_MAX, 10, true, NULL, "admin"), WI_STR("everything:6000000000")));
	WD_TEST(wi_is_equal(wd_test_events_between(0, INT64_MAX, 10, true, NULL, "guest"), WI_STR("everything:6000000000")));
	WD_TEST(wi_is_equal(wd_test_events_between(0, INT64_MAX, 10, true, "'other'", "anna"), WI_STR("")));
	
	/* those that are older */
	WD_TEST(wd_store_expire_events(3599) && wi_is_equal(wd_test_events_between(0, INT64_MAX, 10, true, NULL, NULL), WI_STR("failed:1 failed:1 other:1 other:1")));
	
	/* whoever causes too many only pushes the own ones out, and first those of the most frequent kind */
	WD_TEST(wd_store_add_event(wd_test_event("rare", "flood", 4000), 0));
	pool = wi_pool_init(wi_pool_alloc());
	
	for(i = 0; i < WD_STORE_MAX_OUTSIDE_EVENTS / WD_STORE_EVENT_SHARES + 10; i++) {
		if(!wd_store_add_event(wd_test_event("often", "flood", 4000), 0))
			break;
		
		wi_pool_drain(pool);
	}
	
	wi_release(pool);
	WD_TEST(i == WD_STORE_MAX_OUTSIDE_EVENTS / WD_STORE_EVENT_SHARES + 10);
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM events WHERE sender = 'flood'"), WI_STR("1000")));
	WD_TEST(wi_is_equal(wd_test_events_between(0, INT64_MAX, 10, true, "'rare','failed','other'", NULL), WI_STR("failed:1 failed:1 other:1 other:1 rare:1")));
	
	/* a member has a larger share */
	wd_test_query(path, "WITH RECURSIVE numbers(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM numbers WHERE i < 4000) "
						"INSERT INTO events (time, event, sender, member) SELECT 5000, 'filler', 'busy', 1 FROM numbers");
	event = wd_test_event("filler", "busy", 5000);
	event->is_member = true;
	WD_TEST(wd_store_add_event(event, 0));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM events WHERE sender = 'busy'"), WI_STR("4000")));
	
	/* the oldest go if there are too many, but not those that were caused without an account of a member */
	wd_test_query(path, "WITH RECURSIVE numbers(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM numbers WHERE i < 45000) "
						"INSERT INTO events (time, event) SELECT 5000, 'filler' FROM numbers");
	WD_TEST(wd_store_add_event(wd_test_event("last", NULL, 6000), 0));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM events WHERE member IS NOT 0"), WI_STR("40000")));
	WD_TEST(wi_is_equal(wd_test_events_between(0, INT64_MAX, 1, false, NULL, NULL), WI_STR("last:1")));
	WD_TEST(wi_is_equal(wd_test_events_between(0, INT64_MAX, 10, true, "'rare','failed','other'", NULL), WI_STR("failed:1 failed:1 rare:1")));
	
	/* and those push out none of the others */
	wd_test_query(path, "WITH RECURSIVE numbers(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM numbers WHERE i < 9500) "
						"INSERT INTO events (time, event, sender, member) SELECT 5000, 'filler', 'sender' || i, 0 FROM numbers");
	WD_TEST(wd_store_add_event(wd_test_event("outside", "10.0.0.3", 6000), 0));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM events WHERE member = 0"), WI_STR("10000")));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM events WHERE member IS NOT 0"), WI_STR("40000")));
	WD_TEST(wi_is_equal(wd_test_events_between(0, INT64_MAX, 10, true, "'rare','failed','last','outside'", NULL), WI_STR("last:1 outside:1")));
	
	/* in several steps */
	WD_TEST(wd_store_expire_events(6000) && wi_is_equal(wd_test_events_between(0, INT64_MAX, 10, true, NULL, NULL), WI_STR("last:1 outside:1")));
	WD_TEST(wd_store_expire_events(INT64_MAX) && wi_is_equal(wd_test_events_between(0, INT64_MAX, 10, true, NULL, NULL), WI_STR("")));
	
	/* a number is never used again, clients ask for those after one */
	WD_TEST(wd_store_add_event(wd_test_event("next", NULL, 7000), 0));
	event = WI_ARRAY(wd_store_events(0, INT64_MAX, 1, true, NULL, NULL), 0);
	WD_TEST(event->number > 54000);
	wd_store_close();
	
	WD_TEST(!wd_store_events(0, INT64_MAX, 1, true, NULL, NULL) && !wd_store_add_event(wd_test_event("closed", NULL, 1), 0) && !wd_store_expire_events(1));
}



static void wd_test_entries(void) {
	wi_string_t			*path = wd_test_path("entries.db"), *copy = wd_test_path("copy.db");
	wd_store_entry_t	*entry;
	wd_store_result_t	result;
	wi_mutable_string_t	*text;
	uint64_t			number;
	wi_uinteger_t		i;
	
	wd_store_set_history_limits(3600, 10000000);
	wd_store_open(path);
	
	WD_TEST(wd_store_highest_number(&number) && number == 0);
	WD_TEST(wd_store_number_of_latest(1, &number) && number == 0);
	WD_TEST(wi_is_equal(wd_test_entries_between(0, INT64_MAX, 5, true), WI_STR(".")));
	
	for(i = 1; i <= 5; i++)
		WD_TEST(wd_test_say((i % 2) ? "anna" : "1.2.3.4", wi_string_cstring(wi_string_with_format(WI_STR("e%u"), i))) == i);
	
	WD_TEST(wi_is_equal(wd_test_entries_between(0, INT64_MAX, 5, true), WI_STR("e1 e2 e3 e4 e5 .")));
	WD_TEST(wi_is_equal(wd_test_entries_between(0, INT64_MAX, 4, true), WI_STR("e1 e2 e3 e4 +")));
	WD_TEST(wi_is_equal(wd_test_entries_between(0, INT64_MAX, 4, false), WI_STR("e2 e3 e4 e5 +")));
	WD_TEST(wi_is_equal(wd_test_entries_between(1, 5, 3, false), WI_STR("e2 e3 e4 .")));
	WD_TEST(wi_is_equal(wd_test_entries_between(1, 5, 2, true), WI_STR("e2 e3 +")));
	WD_TEST(wi_is_equal(wd_test_entries_between(5, INT64_MAX, 2, true), WI_STR(".")));
	WD_TEST(wd_store_number_of_latest(5, &number) && number == 1);
	WD_TEST(wd_store_number_of_latest(6, &number) && number == 0);
	
	entry = wd_store_entry(2, &result);
	WD_TEST(result == WD_STORE_DONE && entry->number == 2 && entry->type == WD_STORE_SAY && !entry->member && entry->edited == 0);
	WD_TEST(wi_is_equal(entry->nick, WI_STR("1.2.3.4")) && wi_is_equal(entry->session, WI_STR("session")));
	WD_TEST(!wd_store_entry(6, &result) && result == WD_STORE_NOT_FOUND);
	
	/* only the text, its formatting and the time of the edit */
	WD_TEST(!entry->style);
	wi_release(entry->text);
	wi_release(entry->nick);
	entry->text		= wi_retain(WI_STR("edited"));
	entry->style	= wi_retain(WI_STR("bold:0,6"));
	entry->nick		= wi_retain(WI_STR("other"));
	entry->edited	= 7;
	WD_TEST(wd_store_edit_entry(entry) == WD_STORE_DONE);
	entry = wd_store_entry(2, &result);
	WD_TEST(wi_is_equal(entry->text, WI_STR("edited")) && wi_is_equal(entry->nick, WI_STR("1.2.3.4")) && entry->edited == 7);
	WD_TEST(wi_is_equal(entry->style, WI_STR("bold:0,6")));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT size FROM entries WHERE number = 2"), WI_STR("226")));
	
	/* gone for good, also from the files */
	WD_TEST(wd_test_say("anna", "very secret words") == 6);
	WD_TEST(wd_test_file_contains(path, "very secret words"));
	WD_TEST(wd_test_delete_entry(6, NULL) == WD_STORE_DONE);
	WD_TEST(wd_test_delete_entry(6, NULL) == WD_STORE_NOT_FOUND);
	WD_TEST(wd_store_expire_entries());
	WD_TEST(!wd_test_file_contains(path, "very secret words") && wd_test_file_contains(path, "edited"));
	WD_TEST(wd_test_say("anna", "e7") == 7);
	WD_TEST(wd_store_edit_entry(wd_test_entry(WD_STORE_SAY, "anna", "x")) == WD_STORE_NOT_FOUND);
	
	/* what a crash leaves behind. Numbers are never used again. */
	WD_TEST(system(wi_string_cstring(wi_string_with_format(WI_STR("cp %@ %@ && cp %@-wal %@-wal"), path, copy, path, copy))) == 0);
	wd_store_close();
	wd_store_open(copy);
	WD_TEST(wi_is_equal(wd_test_entries_between(4, INT64_MAX, 5, true), WI_STR("e5 e7 .")));
	WD_TEST(wd_test_say("anna", "e") == 1001);
	wd_store_close();
	wd_store_open(path);
	WD_TEST(wd_test_say("anna", "e") == 8);
	WD_TEST(wd_test_delete_entry(8, NULL) == WD_STORE_DONE);
	wd_store_close();
	wd_store_open(path);
	WD_TEST(wd_test_say("anna", "e") == 9);
	
	/* all of an account */
	WD_TEST(wd_store_delete_entries_of_account(WI_STR("anna")) == WD_STORE_DONE);
	WD_TEST(wd_store_delete_entries_of_account(WI_STR("anna")) == WD_STORE_NOT_FOUND);
	WD_TEST(wi_is_equal(wd_test_entries_between(0, INT64_MAX, 9, true), WI_STR("edited e4 .")));
	
	/* long ones come in several parts, but at least one of them */
	text = wi_mutable_string();
	
	for(i = 0; i < 700000; i++)
		wi_mutable_string_append_string(text, WI_STR("x"));
	
	for(i = 0; i < 3; i++)
		wd_test_say((i == 0) ? "berta" : (i == 1) ? "carl" : "dora", wi_string_cstring(text));
	
	WD_TEST(wi_string_length(wd_test_entries_between(9, INT64_MAX, 9, true)) == 700002);
	WD_TEST(wi_string_has_suffix(wd_test_entries_between(9, INT64_MAX, 9, false), WI_STR("+")));
	
	/* without a history, all but topics only get their number */
	wd_store_set_history_limits(0, 10000000);
	WD_TEST(wd_test_say("anna", "e") == 13);
	WD_TEST(wd_store_expire_entries());
	WD_TEST(wi_is_equal(wd_test_entries_between(0, INT64_MAX, 9, true), WI_STR(".")));
	wd_store_close();
	
	/* nothing works now */
	WD_TEST(wd_test_say("anna", "e") == 0);
	WD_TEST(!wd_store_entry(1, &result) && result == WD_STORE_FAILED);
	WD_TEST(wd_store_entries(0, 9, 9, true, &(wi_boolean_t) { false }) == NULL);
	WD_TEST(wd_test_delete_entry(1, NULL) == WD_STORE_FAILED);
	WD_TEST(!wd_store_expire_entries());
}



static wd_store_result_t wd_test_delete_entry(uint64_t number, wd_store_entry_t *topic) {
	wd_store_result_t	result;
	
	wd_store_delete_entry(number, topic, &result);
	
	return result;
}



static uint64_t wd_test_answer(const char *name, uint64_t reply) {
	wd_store_entry_t	*entry;
	
	entry			= wd_test_entry(WD_STORE_SAY, name, "answer");
	entry->reply	= reply;
	
	return (wd_store_add_entry(entry) == WD_STORE_DONE) ? entry->number : 0;
}



/* The numbers of those that are gone */
static wi_string_t * wd_test_removed_entries(uint64_t number) {
	wi_mutable_string_t	*string;
	wd_store_result_t	result;
	wi_array_t			*numbers;
	wi_uinteger_t		i;
	
	string	= wi_mutable_string();
	numbers	= wd_store_delete_entry(number, NULL, &result);
	
	for(i = 0; i < wi_array_count(numbers); i++)
		wi_mutable_string_append_format(string, (i == 0) ? WI_STR("%lld") : WI_STR(" %lld"), wi_number_int64(WI_ARRAY(numbers, i)));
	
	return (result == WD_STORE_DONE) ? string : NULL;
}



static void wd_test_replies(void) {
	wi_string_t			*path = wd_test_path("replies.db");
	wd_store_entry_t	*entry;
	wd_store_result_t	result;
	uint64_t			count;
	wi_uinteger_t		i;
	
	wd_store_set_history_limits(3600, 10000000);
	wd_store_open(path);
	
	/* 1 <- 2 <- 3 <- 4, and 1 <- 5 */
	WD_TEST(wd_test_say("anna", "question") == 1);
	WD_TEST(wd_test_answer("berta", 1) == 2 && wd_test_answer("1.2.3.4", 2) == 3 && wd_test_answer("anna", 3) == 4 && wd_test_answer("berta", 1) == 5);
	WD_TEST(wd_store_entry(1, &result)->reply == 0 && wd_store_entry(3, &result)->reply == 2);
	
	/* what is answered stays without its content, and counts for nobody */
	WD_TEST(wi_is_equal(wd_test_removed_entries(3), WI_STR("")));
	entry = wd_store_entry(3, &result);
	WD_TEST(entry->deleted && entry->reply == 2 && entry->type == WD_STORE_SAY && !entry->identity && !entry->session && !entry->address);
	WD_TEST(wi_string_length(entry->nick) == 0 && wi_string_length(entry->login) == 0 && wi_string_length(entry->text) == 0 && !entry->member);
	WD_TEST(!wd_test_query(path, "SELECT size FROM sizes WHERE name = '1.2.3.4'"));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT size FROM sizes WHERE name = 'guests'"), WI_STR("0")));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT size = (SELECT SUM(size) FROM entries) FROM sizes WHERE name = ''"), WI_STR("1")));
	WD_TEST(wd_store_count_unread(WI_STR("anna"), 0, &count) && count == 2);
	WD_TEST(!wd_test_removed_entries(3));
	
	/* the last reply takes the placeholders with it, up to one that is answered or was never deleted */
	WD_TEST(wi_is_equal(wd_test_removed_entries(2), WI_STR("")) && wi_is_equal(wd_test_removed_entries(1), WI_STR("")));
	WD_TEST(wi_is_equal(wd_test_removed_entries(4), WI_STR("4 3 2")));
	WD_TEST(wd_store_entry(1, &result)->deleted);
	WD_TEST(wi_is_equal(wd_test_removed_entries(5), WI_STR("5 1")));
	WD_TEST(wd_test_say("anna", "a") == 6 && wd_test_answer("anna", 6) == 7);
	WD_TEST(wi_is_equal(wd_test_removed_entries(7), WI_STR("7")) && !wd_store_entry(6, &result)->deleted);
	
	/* one that is gone can be answered no longer, but this entry stays what it is */
	WD_TEST(wd_test_answer("berta", 7) == 8 && wi_is_equal(wd_test_removed_entries(8), WI_STR("8")));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) || ' ' || SUM(size) FROM sizes WHERE name != 'guests'"), WI_STR("2 418")));
	
	/* all of an account, of which some answer each other: only what others have answered stays */
	for(i = 0; i < 150; i++)
		WD_TEST(wd_test_answer("carl", 8 + i) == 9 + i);
	
	WD_TEST(wd_test_answer("anna", 20) == 159);
	
	while((result = wd_store_delete_entries_of_account(WI_STR("carl"))) == WD_STORE_DONE)
		;
	
	WD_TEST(result == WD_STORE_NOT_FOUND);
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT group_concat(number) FROM entries WHERE NOT deleted"), WI_STR("6,159")));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) || ' ' || MAX(number) FROM entries WHERE deleted"), WI_STR("12 20")));
	WD_TEST(!wd_test_query(path, "SELECT size FROM sizes WHERE name = 'carl'"));
	WD_TEST(wi_is_equal(wd_test_removed_entries(159), WI_STR("159 20 19 18 17 16 15 14 13 12 11 10 9")));
	WD_TEST(wi_is_equal(wd_test_entries_between(0, INT64_MAX, 9, true), WI_STR("a .")));
	
	/* they expire like all others */
	WD_TEST(wd_test_answer("berta", 6) == 160 && wi_is_equal(wd_test_removed_entries(6), WI_STR("")));
	wd_store_set_history_limits(3600, 300);
	WD_TEST(wd_store_expire_entries() && wi_is_equal(wd_test_entries_between(0, INT64_MAX, 9, true), WI_STR("answer .")));
	WD_TEST(wi_is_equal(wd_test_removed_entries(160), WI_STR("160")));
	wd_store_close();
}



static wd_store_result_t wd_test_react(uint64_t entry, const char *emoji, wi_string_t *identity, wi_boolean_t add) {
	wd_store_reaction_t		*reaction;
	
	reaction			= wd_store_reaction();
	reaction->entry		= entry;
	reaction->emoji		= wi_string_init_with_cstring(wi_string_alloc(), emoji);
	reaction->identity	= wi_retain(identity);
	reaction->nick		= wi_retain(identity);
	reaction->login		= wi_retain(identity);
	
	return wd_store_change_reaction(reaction, add, 4, 3);
}



/* The counts for the account, and the names of all */
static wi_string_t * wd_test_reactions_of_entry(uint64_t entry, wi_string_t *identity) {
	wi_mutable_string_t		*string;
	wi_array_t				*reactions;
	wd_store_reaction_t		*reaction;
	wi_uinteger_t			i;
	
	string		= wi_mutable_string();
	reactions	= wd_store_reaction_counts(entry, identity);
	
	for(i = 0; i < wi_array_count(reactions); i++) {
		reaction = WI_ARRAY(reactions, i);
		wi_mutable_string_append_format(string, WI_STR("%@%llu%s "), reaction->emoji, reaction->count, reaction->identity ? "!" : "");
	}
	
	reactions = wd_store_reactions(entry);
	
	for(i = 0; i < wi_array_count(reactions); i++) {
		reaction = WI_ARRAY(reactions, i);
		wi_mutable_string_append_format(string, WI_STR("%@=%@,%llu "), reaction->emoji, reaction->nick, reaction->count);
	}
	
	return string;
}



static void wd_test_reactions(void) {
	wi_string_t		*path = wd_test_path("reactions.db"), *anna = WI_STR("anna"), *berta = WI_STR("berta");
	wi_array_t		*boards;
	
	wd_store_set_history_limits(3600, 10000000);
	wd_store_open(path);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, (const wd_store_account_t []) { { anna, anna, WI_STR("") }, { berta, berta, WI_STR("") } }, 2));
	WD_TEST(wd_test_say("anna", "one") == 1 && wd_test_say("berta", "two") == 2 && wd_test_answer("carl", 1) == 3);
	WD_TEST(wd_test_board("board")->number == 1 && wd_test_write(1, 0, 0, "anna") == 4 && wd_test_write(1, 4, 4, "berta") == 5);
	
	/* each one once, sorted by its first use, with a limit for different ones */
	WD_TEST(wd_test_react(1, "a", anna, true) == WD_STORE_DONE && wd_test_react(1, "a", anna, true) == WD_STORE_NOT_FOUND);
	WD_TEST(wd_test_react(1, "b", berta, true) == WD_STORE_DONE && wd_test_react(1, "a", berta, true) == WD_STORE_DONE);
	WD_TEST(wi_is_equal(wd_test_reactions_of_entry(1, berta), WI_STR("a2! b1! a=anna,2 a=berta,2 b=berta,1 ")));
	WD_TEST(wi_is_equal(wd_test_reactions_of_entry(1, NULL), WI_STR("a2 b1 a=anna,2 a=berta,2 b=berta,1 ")));
	WD_TEST(wd_test_react(1, "c", anna, true) == WD_STORE_DONE && wd_test_react(1, "d", berta, true) == WD_STORE_DONE);
	WD_TEST(wd_test_react(1, "e", anna, true) == WD_STORE_NO_ROOM && wd_test_react(1, "d", berta, false) == WD_STORE_DONE);
	WD_TEST(wd_test_react(1, "b", anna, true) == WD_STORE_DONE);
	
	/* and one for each account, also for what others have added already */
	WD_TEST(wd_test_react(1, "d", anna, true) == WD_STORE_NO_ROOM && wd_test_react(1, "b", anna, true) == WD_STORE_NOT_FOUND);
	
	/* the place stays as long as somebody has it */
	WD_TEST(wd_test_react(1, "a", anna, false) == WD_STORE_DONE && wd_test_react(1, "a", anna, false) == WD_STORE_NOT_FOUND);
	WD_TEST(wi_is_equal(wd_test_reactions_of_entry(1, anna), WI_STR("a1 b2! c1! a=berta,1 b=berta,2 b=anna,2 c=anna,1 ")));
	WD_TEST(wd_test_react(1, "a", berta, false) == WD_STORE_DONE && wd_test_react(1, "a", berta, true) == WD_STORE_DONE);
	WD_TEST(wi_is_equal(wd_test_reactions_of_entry(1, NULL), WI_STR("b2 c1 a1 b=berta,2 b=anna,2 c=anna,1 a=berta,1 ")));
	WD_TEST(wi_is_equal(wd_test_reactions_of_entry(2, anna), WI_STR("")));
	
	/* they go with the entry, also if this leaves its place */
	WD_TEST(wd_test_react(3, "a", anna, true) == WD_STORE_DONE && wd_test_react(4, "a", berta, true) == WD_STORE_DONE &&
			wd_test_react(5, "a", anna, true) == WD_STORE_DONE);
	boards = wd_store_boards_with_reactions(anna);
	WD_TEST(wi_array_count(boards) == 2 && wi_number_int64(WI_ARRAY(boards, 0)) == 0 && wi_number_int64(WI_ARRAY(boards, 1)) == 1);
	WD_TEST(wi_array_count(wd_store_boards_with_reactions(WI_STR("carl"))) == 0);
	WD_TEST(wi_is_equal(wd_test_removed_entries(1), WI_STR("")) && wi_is_equal(wd_test_removed_entries(3), WI_STR("3 1")));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT group_concat(entry) FROM reactions"), WI_STR("4,5")));
	WD_TEST(wi_is_equal(wd_test_delete(4), WI_STR("(4):1,5,0 .")));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT group_concat(entry) FROM reactions"), WI_STR("5")));
	WD_TEST(wd_test_react(2, "a", anna, true) == WD_STORE_DONE && wd_test_react(2, "a", berta, true) == WD_STORE_DONE);
	
	/* and with the account, which can not come back with one */
	WD_TEST(wd_store_delete_account(WD_STORE_USER, anna, false));
	WD_TEST(wi_is_equal(wd_test_reactions_of_entry(2, NULL), WI_STR("a1 a=berta,1 ")) && wi_array_count(wd_store_reactions(5)) == 0);
	WD_TEST(wd_test_react(2, "a", anna, true) == WD_STORE_NOT_FOUND);
	WD_TEST(wd_test_react(4, "a", berta, true) == WD_STORE_NOT_FOUND && wd_test_react(99, "a", berta, true) == WD_STORE_NOT_FOUND);
	wd_test_query(path, "UPDATE accounts SET missing = 1 WHERE identity = 'berta'");
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, NULL, 0) && wi_array_count(wd_store_reactions(2)) == 0);
	wd_store_close();
	
	WD_TEST(wd_test_react(2, "a", berta, true) == WD_STORE_FAILED && !wd_store_reactions(2) && !wd_store_reaction_counts(2, anna));
	WD_TEST(!wd_store_boards_with_reactions(anna));
}



static wi_boolean_t wd_test_login(wi_string_t *identity) {
	return (wd_test_login_at(identity, "nick", time(NULL)) >= 0);
}



/* Returns the time of the login before, or -1 */
static int64_t wd_test_login_at(wi_string_t *identity, const char *nick, int64_t time) {
	wd_store_connect_t		*connect;
	uint64_t				last;
	
	connect				= wd_store_connect_record();
	connect->time		= time;
	connect->nick		= wi_string_init_with_cstring(wi_string_alloc(), nick);
	connect->login		= wi_retain(identity ? identity : WI_STR("guest"));
	connect->member		= (identity != NULL);
	connect->identity	= wi_retain(identity);
	
	return wd_store_begin_session(connect, true, &last) ? (int64_t) last : -1;
}



static wi_string_t * wd_test_connects_without(int64_t time, const char *hidden) {
	wi_mutable_string_t		*string = wi_mutable_string();
	wi_array_t				*connects = wd_store_connects(time, wi_string_with_cstring(hidden), 4);
	wd_store_connect_t		*connect;
	wi_uinteger_t			i;
	
	for(i = 0; i < wi_array_count(connects); i++) {
		connect = WI_ARRAY(connects, i);
		wi_mutable_string_append_format(string, WI_STR("%s%llu:%@/%@"), i > 0 ? " " : "", connect->time, connect->nick, connect->login);
	}
	
	return string;
}



static wi_string_t * wd_test_connects(int64_t time) {
	return wd_test_connects_without(time, "\n");
}



static void wd_test_connects_and_sessions(void) {
	wi_string_t		*path = wd_test_path("connects.db"), *anna = WI_STR("anna"), *berta = WI_STR("berta");
	uint64_t		last;
	
	wd_store_open(path);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, (const wd_store_account_t []) { { anna, anna, WI_STR("") }, { berta, berta, WI_STR("") } }, 2));
	
	/* the one before, also if both are shortly after each other and so are one for others */
	WD_TEST(wd_test_login_at(anna, "a", 1000) == 0 && wd_test_login_at(anna, "b", 1599) == 1000 && wd_test_login_at(berta, "b", 1600) == 0);
	WD_TEST(wi_is_equal(wd_test_connects(0), WI_STR("1600:b/berta 1599:b/anna")));
	WD_TEST(wd_test_login_at(anna, "b", 2199) == 1599 && wi_is_equal(wd_test_connects(0), WI_STR("2199:b/anna 1600:b/berta 1599:b/anna")));
	
	/* of guests only the nick is known, and so the times of none */
	WD_TEST(wd_test_login_at(NULL, "x", 3000) == 0 && wd_test_login_at(NULL, "y", 3001) == 0 && wd_test_login_at(NULL, "x", 3002) == 0);
	WD_TEST(wi_is_equal(wd_test_connects(0), WI_STR("3002:x/guest 3001:y/guest 2199:b/anna 1600:b/berta")));
	WD_TEST(wi_is_equal(wd_test_connects(2199), WI_STR("3002:x/guest 3001:y/guest 2199:b/anna")));
	
	/* others take the place of those that are left out */
	WD_TEST(wi_is_equal(wd_test_connects_without(0, "\nanna\nann\n"), WI_STR("3002:x/guest 3001:y/guest 1600:b/berta")));
	WD_TEST(wi_is_equal(wd_test_connects_without(0, "\nguest\nann\n"), WI_STR("2199:b/anna 1600:b/berta 1599:b/anna")));
	
	WD_TEST(wd_store_expire_connects(1600) && wi_is_equal(wd_test_query(path, "SELECT group_concat(time) FROM connects"), WI_STR("1600,2199,3001,3002")));
	
	/* all that is known of somebody who hides, or whose account is deleted, is gone */
	WD_TEST(wd_test_change_profile(anna, NULL, NULL, NULL, 1) == WD_STORE_DONE && wd_test_login_at(anna, "a", 4000) == 2199);
	WD_TEST(wi_is_equal(wd_test_connects(0), WI_STR("3002:x/guest 3001:y/guest 1600:b/berta")));
	WD_TEST(wd_test_change_profile(anna, NULL, NULL, NULL, 0) == WD_STORE_DONE && wd_test_login_at(anna, "a", 5000) == 4000);
	WD_TEST(wi_is_equal(wd_test_connects(3002), WI_STR("5000:a/anna 3002:x/guest")));
	WD_TEST(wd_store_delete_account(WD_STORE_USER, anna, false) && wd_test_login_at(anna, "a", 6000) == 0 && wd_store_end_session(anna));
	WD_TEST(wi_is_equal(wd_test_connects(3002), WI_STR("3002:x/guest")));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT (login IS NULL) || (logout IS NULL) FROM accounts WHERE identity = 'anna'"), WI_STR("11")));
	
	/* there is a limit for all */
	wd_test_query(path, "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 10100) "
						"INSERT INTO connects (time, nick, login, member) SELECT 10000 + i, i, 'guest', 0 FROM n");
	WD_TEST(wd_test_login_at(berta, "b", 30000) == 1600);
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) || ' ' || MIN(time) FROM connects"), WI_STR("10000 10102")));
	
	/* the setting is off */
	WD_TEST(wd_store_expire_connects(INT64_MAX) && wi_is_equal(wd_test_connects(0), WI_STR("")));
	wd_store_close();
	WD_TEST(!wd_store_connects(0, WI_STR("\n"), 1) && !wd_store_expire_connects(1) && wd_test_login_at(berta, "b", 1) == -1 && !wd_store_end_session(berta));
	last = 1;
	WD_TEST(!wd_store_begin_session(wd_store_connect_record(), true, &last) && last == 0);
}



static wd_store_result_t wd_test_change_profile(wi_string_t *identity, const char *text, const char *style, const char *links, int hidden) {
	wd_store_profile_changes_t	changes = { NULL, NULL, NULL, NULL, hidden };
	
	changes.text	= text ? wi_string_with_cstring(text) : NULL;
	changes.style	= style ? wi_string_with_cstring(style) : NULL;
	changes.links	= links ? wi_string_with_cstring(links) : NULL;
	
	return wd_store_change_profile(identity, &changes);
}



static wi_string_t * wd_test_profile(wi_string_t *identity) {
	wd_store_profile_t		*profile = wd_store_profile(identity);
	
	if(!profile)
		return WI_STR("failed");
	
	return wi_string_with_format(WI_STR("%@ %@ %@ %u %u"), profile->text ? profile->text : WI_STR("-"), profile->style ? profile->style : WI_STR("-"),
		profile->links ? profile->links : WI_STR("-"), profile->hidden, profile->since > 0);
}



static void wd_test_profiles(void) {
	wi_string_t			*path = wd_test_path("profiles.db"), *anna = WI_STR("anna"), *berta = WI_STR("berta");
	wd_store_account_t	accounts[] = { { anna, anna, WI_STR("") }, { berta, berta, WI_STR("") } };
	wd_store_profile_t	*profile;
	
	/* only what comes later is known to be new */
	wd_store_open(path);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, accounts, 1) && wd_store_set_accounts(WD_STORE_USER, accounts, 2));
	WD_TEST(wi_is_equal(wd_test_profile(anna), WI_STR("- - - 0 0")) && wi_is_equal(wd_test_profile(berta), WI_STR("- - - 0 1")));
	WD_TEST(wi_is_equal(wd_test_profile(WI_STR("carl")), WI_STR("- - - 0 0")));
	
	WD_TEST(wd_test_change_profile(anna, "text", "b:0:4", NULL, -1) == WD_STORE_DONE && wd_test_change_profile(anna, NULL, NULL, "links", 1) == WD_STORE_DONE);
	WD_TEST(wi_is_equal(wd_test_profile(anna), WI_STR("text b:0:4 links 1 0")));
	WD_TEST(wd_test_change_profile(anna, "other", NULL, "", -1) == WD_STORE_DONE && wi_is_equal(wd_test_profile(anna), WI_STR("other - - 1 0")));
	WD_TEST(wd_test_change_profile(anna, "", NULL, NULL, 0) == WD_STORE_DONE && wi_is_equal(wd_test_profile(anna), WI_STR("- - - 0 0")));
	
	/* the end of a session, or its start if that is all there is */
	WD_TEST(wd_store_profile(berta)->seen == 0 && wd_test_login_at(berta, "b", 1000) == 0 && wd_store_profile(berta)->seen == 1000);
	WD_TEST(wd_store_end_session(berta));
	profile = wd_store_profile(berta);
	WD_TEST(profile && profile->seen > 1000);
	
	WD_TEST(wd_test_change_profile(berta, "text", NULL, NULL, 1) == WD_STORE_DONE && wd_store_delete_account(WD_STORE_USER, berta, false));
	WD_TEST(wd_test_change_profile(berta, "text", NULL, NULL, -1) == WD_STORE_NOT_FOUND);
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT group_concat(identity) FROM profiles"), anna));
	wd_store_close();
	WD_TEST(wi_is_equal(wd_test_profile(anna), WI_STR("failed")) && wd_test_change_profile(anna, "a", NULL, NULL, -1) == WD_STORE_FAILED);
}



/* What the index does with a file, whose old path is still there or not. Returns the number and the state before. */
static wi_string_t * wd_test_find_file(const char *path, uint64_t inode, uint64_t modified, wi_boolean_t exists) {
	wd_store_file_t			*file = wd_store_file(wi_string_with_cstring(path), inode, 10, modified);
	wi_array_t				*files = wi_array_with_data(file, (void *) NULL);
	wd_store_file_state_t	state;
	
	if(!wd_store_find_files(files))
		return WI_STR("failed");
	
	state = file->state;
	
	if(file->old_path && exists)
		file->state = WD_STORE_FILE_KNOWN;
	
	if(!wd_store_change_files(files))
		return WI_STR("failed");
	
	return wi_string_with_format(WI_STR("%llu %s%@"), file->number,
		(state == WD_STORE_FILE_NEW) ? "new" : (state == WD_STORE_FILE_CHANGED) ? "changed" : "known", file->old_path ? file->old_path : WI_STR(""));
}



static wi_string_t * wd_test_files(uint64_t since, uint64_t before, wi_uinteger_t limit) {
	wi_mutable_string_t		*string = wi_mutable_string();
	wi_array_t				*files = wd_store_files(since, before, limit);
	wd_store_file_t			*file;
	wi_uinteger_t			i;
	
	if(!files)
		return WI_STR("failed");
	
	for(i = 0; i < wi_array_count(files); i++) {
		file = WI_ARRAY(files, i);
		wi_mutable_string_append_format(string, WI_STR("%s%llu:%@"), i > 0 ? " " : "", file->number, file->path);
	}
	
	return string;
}



static void wd_test_new_files(void) {
	wi_string_t			*path = wd_test_path("newfiles.db"), *folder = WI_STR("/files");
	wi_array_t			*numbers;
	wd_store_file_t		*file;
	uint64_t			last, now = time(NULL);
	
	wd_store_open(path);
	WD_TEST(wd_store_begin_files(folder, &last) && last == 0);
	
	/* what the index finds first was there before, but not an upload */
	WD_TEST(wi_is_equal(wd_test_find_file("/a", 1, 100, false), WI_STR("1 new")) && wd_store_add_file(wd_store_file(WI_STR("/up"), 2, 10, 100)));
	WD_TEST(wi_is_equal(wd_test_find_file("/up", 2, 100, false), WI_STR("2 known")) && wi_is_equal(wd_test_find_file("/f/b", 3, 100, false), WI_STR("3 new")));
	WD_TEST(wi_is_equal(wd_test_find_file("/f0", 4, 100, false), WI_STR("4 new")) && wd_store_end_files());
	WD_TEST(wi_is_equal(wd_test_files(0, 100, 10), WI_STR("2:/up")));
	WD_TEST(wi_is_equal(wd_test_find_file("/n%_'Ã", 5, 100, false), WI_STR("5 new")) && wi_is_equal(wd_test_files(now, 100, 10), WI_STR("5:/n%_'Ã 2:/up")));
	WD_TEST(wi_is_equal(wd_test_files(now + 60, 100, 10), WI_STR("")) && wi_is_equal(wd_test_files(0, 5, 10), WI_STR("2:/up")) &&
			wi_is_equal(wd_test_files(0, 100, 1), WI_STR("5:/n%_'Ã")));
	
	/* written again, moved, there twice, and another one with the same number of the file system */
	WD_TEST(wi_is_equal(wd_test_find_file("/up", 6, 200, false), WI_STR("2 changed")) && wi_is_equal(wd_test_find_file("/up", 6, 200, false), WI_STR("2 known")));
	WD_TEST(wi_is_equal(wd_test_find_file("/moved", 6, 200, false), WI_STR("2 changed/up")) && wi_is_equal(wd_test_find_file("/moved", 6, 200, false), WI_STR("2 known")));
	WD_TEST(wi_is_equal(wd_test_find_file("/link", 6, 200, true), WI_STR("2 changed/moved")) && wi_is_equal(wd_test_find_file("/moved", 6, 200, false), WI_STR("2 known")));
	WD_TEST(wi_is_equal(wd_test_find_file("/other", 6, 300, false), WI_STR("6 new")));
	
	/* an upload that the index has found first, and one that takes the place of another file */
	WD_TEST(wd_store_add_file(wd_store_file(WI_STR("/other"), 6, 10, 300)) && wi_is_equal(wd_test_files(0, 7, 1), WI_STR("6:/other")));
	WD_TEST(wd_store_add_file(wd_store_file(WI_STR("/other"), 7, 10, 300)) && wi_is_equal(wd_test_files(0, 100, 1), WI_STR("7:/other")));
	
	/* folders and nothing with a similar name */
	WD_TEST(wd_store_move_files(WI_STR("/f"), WI_STR("/gÃ")) && wi_is_equal(wd_test_query(path, "SELECT group_concat(path) FROM (SELECT path FROM files WHERE number IN (3, 4) ORDER BY number)"),
																				 WI_STR("/gÃ/b,/f0")));
	WD_TEST(wd_store_move_files(WI_STR("/gÃ"), WI_STR("/f/x")) && wd_store_move_files(WI_STR("/moved"), WI_STR("/other")));
	WD_TEST(wi_is_equal(wd_test_files(0, 100, 10), WI_STR("5:/n%_'Ã 2:/other")));
	WD_TEST(wd_store_delete_files(WI_STR("/f")) && wi_is_equal(wd_test_query(path, "SELECT group_concat(number) FROM (SELECT number FROM files ORDER BY number)"), WI_STR("1,2,4,5")));
	
	/* one that is missing keeps its number if the same one comes back */
	numbers = wd_store_numbers_of_files(1, 4);
	WD_TEST(wi_array_count(numbers) == 2 && wi_number_int64(WI_ARRAY(numbers, 0)) == 2 && wi_number_int64(WI_ARRAY(numbers, 1)) == 4);
	WD_TEST(wd_store_set_files_missing(numbers) && wi_is_equal(wd_test_files(0, 100, 10), WI_STR("5:/n%_'Ã")));
	WD_TEST(wi_array_count(wd_store_numbers_of_files(1, 4)) == 0);
	WD_TEST(wi_is_equal(wd_test_find_file("/other", 60, 200, false), WI_STR("2 changed")) && wi_is_equal(wd_test_find_file("/f0", 40, 200, false), WI_STR("8 new")));
	WD_TEST(wi_is_equal(wd_test_files(0, 100, 10), WI_STR("8:/f0 5:/n%_'Ã 2:/other")));
	WD_TEST(wd_store_set_files_missing(wd_store_numbers_of_files(7, 8)) && wd_store_end_files() &&
			wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM files"), WI_STR("4")));
	wd_test_query(path, "UPDATE files SET missing = missing - 31 * 86400 WHERE missing IS NOT NULL");
	WD_TEST(wd_store_end_files() && wi_is_equal(wd_test_query(path, "SELECT group_concat(number) FROM (SELECT number FROM files ORDER BY number)"), WI_STR("1,2,5")));
	
	/* a clock that was wrong does not change the order */
	wd_test_query(path, "UPDATE files SET found = found + 1000 WHERE number = 5");
	WD_TEST(wi_is_equal(wd_test_find_file("/later", 8, 100, false), WI_STR("9 new")) && wi_is_equal(wd_test_files(now + 900, 100, 10), WI_STR("9:/later 5:/n%_'Ã")));
	
	/* another folder has other files */
	WD_TEST(wd_store_begin_files(folder, &last) && last == 9);
	wd_test_query(path, "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 2500) "
						"INSERT INTO files (path, inode, size, modified) SELECT '/n/' || i, i, 1, 1 FROM n");
	WD_TEST(wd_store_begin_files(WI_STR("/others"), &last) && last == 0 && wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM files"), WI_STR("0")));
	WD_TEST(wd_store_end_files() && wd_store_begin_files(WI_STR("/others"), NULL));
	WD_TEST(wd_store_begin_files(folder, NULL) && wi_is_equal(wd_test_query(path, "SELECT indexed FROM store"), WI_STR("0")));
	wd_store_close();
	
	file = wd_store_file(WI_STR("/a"), 1, 1, 1);
	WD_TEST(!wd_store_begin_files(folder, &last) && !wd_store_add_file(file) && !wd_store_find_files(wi_array_with_data(file, (void *) NULL)) &&
			!wd_store_files(0, 1, 1) && !wd_store_numbers_of_files(0, 1) && !wd_store_end_files() && !wd_store_move_files(folder, folder));
}



static wi_boolean_t wd_test_apply(const char *login, const char *client) {
	wd_store_application_t	*application = wd_store_application();
	
	application->login		= wi_string_init_with_cstring(wi_string_alloc(), login);
	application->password	= wi_string_init_with_cstring(wi_string_alloc(), "hash");
	application->text		= wi_string_init_with_cstring(wi_string_alloc(), "I\n'am\303\237");
	application->ip			= wi_string_init_with_cstring(wi_string_alloc(), "fe80::1");
	application->time		= time(NULL);
	
	return wd_store_add_application(application, wi_string_with_cstring(client));
}



static void wd_test_applications(void) {
	wi_string_t				*path = wd_test_path("applications.db"), *a = WI_STR("a"), *b = WI_STR("b"), *ben = WI_STR("ben");
	wd_store_application_t	*application;
	wd_store_result_t		result;
	
	wd_store_open(path);
	WD_TEST(wd_store_check_application(a, 1, 2) == WD_STORE_DONE && wi_array_count(wd_store_applications()) == 0);
	WD_TEST(!wd_store_application_for_login(ben, &result) && result == WD_STORE_NOT_FOUND);
	WD_TEST(wd_test_apply("Ben", "a") && wd_store_check_application(a, 1, 2) == WD_STORE_NO_ROOM && wd_store_check_application(b, 1, 2) == WD_STORE_DONE);
	WD_TEST(wd_test_apply("carl", "b") && wd_store_check_application(WI_STR("c"), 1, 2) == WD_STORE_NO_ROOM);
	
	application = wd_store_application_for_login(ben, &result);
	WD_TEST(result == WD_STORE_DONE && wi_is_equal(application->login, WI_STR("Ben")) && wi_is_equal(application->password, WI_STR("hash")));
	WD_TEST(wi_is_equal(application->text, WI_STR("I\n'am\303\237")) && wi_is_equal(application->ip, WI_STR("fe80::1")) && application->time > 0);
	
	/* one that has expired is not there any more, also before it is deleted */
	WD_TEST(wd_store_expire_applications() && wi_array_count(wd_store_applications()) == 2);
	wd_test_query(path, "UPDATE applications SET time = time - 30 * 86400 WHERE login = 'BEN'");
	WD_TEST(!wd_store_application_for_login(ben, &result) && result == WD_STORE_NOT_FOUND && wd_store_check_application(a, 1, 2) == WD_STORE_DONE);
	WD_TEST(wi_array_count(wd_store_applications()) == 1 && wd_test_apply("BEN", "a") && wi_array_count(wd_store_applications()) == 2);
	wd_test_query(path, "UPDATE applications SET time = time - 30 * 86400 WHERE login = 'ben'");
	WD_TEST(wd_store_expire_applications() && wi_is_equal(wd_test_query(path, "SELECT group_concat(login) FROM applications"), WI_STR("carl")));
	
	WD_TEST(wd_store_delete_application(WI_STR("CARL")) == WD_STORE_DONE && wd_store_delete_application(WI_STR("carl")) == WD_STORE_NOT_FOUND);
	wd_store_close();
	WD_TEST(!wd_test_apply("d", "d") && wd_store_check_application(a, 1, 2) == WD_STORE_FAILED && !wd_store_applications() && !wd_store_expire_applications());
	WD_TEST(!wd_store_application_for_login(ben, &result) && result == WD_STORE_FAILED && wd_store_delete_application(ben) == WD_STORE_FAILED);
}



static void wd_test_entry_limits(void) {
	wi_string_t			*path = wd_test_path("limits.db");
	wd_store_entry_t	*entry;
	wd_store_result_t	result;
	wi_uinteger_t		i, count;
	
	/* 212 bytes each, or 220 of a guest: 11 fit into a share of 2500, and 56 into the one of 12500 */
	wd_store_set_history_limits(3600, 25000);
	wd_store_open(path);
	
	for(count = 0; wd_test_say("anna", "text") > 0; count++)
		;
	
	WD_TEST(count == 11);
	WD_TEST(wd_store_add_entry(wd_test_entry(WD_STORE_SAY, "anna", "text")) == WD_STORE_NO_ROOM);
	WD_TEST(wd_store_add_entry(wd_test_entry(WD_STORE_TOPIC, "anna", "text")) == WD_STORE_DONE);
	
	/* an edit must fit as well, but can always make a text shorter */
	entry = wd_store_entry(1, &result);
	wi_release(entry->text);
	entry->text = wi_retain(wi_string_with_format(WI_STR("%0200u"), 0));
	WD_TEST(wd_store_edit_entry(entry) == WD_STORE_NO_ROOM);
	wi_release(entry->text);
	entry->text = wi_retain(WI_STR("a"));
	WD_TEST(wd_store_edit_entry(entry) == WD_STORE_DONE);
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT size FROM sizes WHERE name = 'anna'"), WI_STR("2329")));
	
	/* guests have a share each and one together */
	for(i = count = 0; i < 100; i++)
		count += (wd_test_say(wi_string_cstring(wi_string_with_format(WI_STR("10.0.0.%u"), i / 20)), "text") > 0);
	
	WD_TEST(count == 5 * 11);
	WD_TEST(wd_test_say("10.0.1.1", "text") > 0);
	WD_TEST(wd_test_say("10.0.1.1", "text") == 0);
	WD_TEST(wd_test_say("berta", "text") > 0);
	
	/* the oldest ones go, but not the topic */
	for(i = 0; i < 80; i++)
		wd_test_say(wi_string_cstring(wi_string_with_format(WI_STR("member%u"), i)), "text");
	
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT size <= 25000 AND size > 24700 FROM sizes WHERE name = ''"), WI_STR("1")));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT MIN(number) FROM entries"), WI_STR("12")));
	WD_TEST(wd_test_say("anna", "text") > 0);
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT (SELECT SUM(size) FROM entries) = (SELECT size FROM sizes WHERE name = '')"), WI_STR("1")));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT SUM(size) FROM entries WHERE member = 0"),
		wd_test_query(path, "SELECT size FROM sizes WHERE name = 'guests'")));
	
	/* a lower limit */
	wd_store_set_history_limits(3600, 1000);
	WD_TEST(wd_store_expire_entries());
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM entries"), WI_STR("4")));
	
	/* the time */
	wd_test_query(path, "UPDATE entries SET time = time - 3600 WHERE number < (SELECT MAX(number) FROM entries)");
	WD_TEST(wd_store_expire_entries());
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT group_concat(type) FROM entries"), WI_STR("3,1")));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM sizes WHERE size = 0 AND name NOT IN ('', 'guests')"), WI_STR("0")));
	wd_store_close();
	
	/* the file gets smaller again */
	wd_store_set_history_limits(3600, 100000000);
	wd_store_open(path);
	wd_test_query(path, "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 5000) INSERT INTO entries "
		"(number, type, time, size, member, identity, nick, login, text) SELECT 1000 + i, 1, 0, 4000, 1, i, '', '', "
		"hex(zeroblob(2000)) FROM n");
	WD_TEST(wi_string_int64(wd_test_query(path, "PRAGMA page_count")) > 5000);
	
	for(i = 0; i < 4; i++)
		WD_TEST(wd_store_expire_entries());
	
	WD_TEST(wi_string_int64(wd_test_query(path, "PRAGMA page_count")) < 1200);
	wd_store_close();
}



static void wd_test_topics(void) {
	wi_string_t			*path = wd_test_path("topics.db");
	wd_store_entry_t	*topic;
	wd_store_result_t	result;
	
	wd_store_set_history_limits(3600, 1000000);
	wd_store_open(path);
	
	WD_TEST(!wd_store_topic(&result) && result == WD_STORE_NOT_FOUND);
	WD_TEST(wd_store_add_entry(wd_test_entry(WD_STORE_TOPIC, "1.1.1.1", "one")) == WD_STORE_DONE);
	WD_TEST(wd_store_expire_entries());
	WD_TEST(wd_store_add_entry(wd_test_entry(WD_STORE_TOPIC, "2.2.2.2", "two")) == WD_STORE_DONE);
	topic = wd_store_topic(&result);
	WD_TEST(topic && wi_is_equal(topic->text, WI_STR("two")) && wi_is_equal(topic->address, WI_STR("2.2.2.2")));
	WD_TEST(!wd_store_entry(1, &result)->address);
	
	WD_TEST(wd_store_expire_entries());
	/* the address is followed by the nick and the login, which are the same here */
	WD_TEST(!wd_test_file_contains(path, "1.1.1.11.1.1.11.1.1.1") && wd_test_file_contains(path, "2.2.2.22.2.2.22.2.2.2"));
	
	/* stays without a history, and without the ones before it */
	wd_store_set_history_limits(0, 1000000);
	WD_TEST(wd_store_expire_entries());
	WD_TEST(!wd_store_entry(1, &result) && result == WD_STORE_NOT_FOUND);
	WD_TEST(wd_store_add_entry(wd_test_entry(WD_STORE_TOPIC, "anna", "three")) == WD_STORE_DONE);
	wd_store_close();
	wd_store_open(path);
	topic = wd_store_topic(&result);
	WD_TEST(topic && topic->number == 3 && wi_is_equal(topic->text, WI_STR("three")) && topic->member);
	
	/* another one takes its place, but only if there was something to delete */
	topic = wd_test_entry(WD_STORE_TOPIC, "berta", "");
	WD_TEST(wd_test_delete_entry(1, topic) == WD_STORE_NOT_FOUND && topic->number == 0);
	WD_TEST(wd_test_delete_entry(3, topic) == WD_STORE_DONE && topic->number == 4);
	WD_TEST(wd_store_topic(&result)->number == 4);
	
	/* also if all of its author are deleted */
	WD_TEST(wd_store_add_entry(wd_test_entry(WD_STORE_TOPIC, "carl", "")) == WD_STORE_DONE);
	WD_TEST(wd_store_delete_entries_of_account(WI_STR("berta")) == WD_STORE_DONE);
	WD_TEST(wd_store_topic(&result)->number == 5);
	wd_store_close();
}



/* An account whose entries go with it, also if the end of the server or a failure comes in between */
static void wd_test_deletions(void) {
	wi_string_t			*path = wd_test_path("deletions.db"), *anna = WI_STR("anna"), *berta = WI_STR("berta");
	wi_uinteger_t		i, parts = 0;
	const wd_store_account_t dora = { WI_STR("dora"), WI_STR("Dora"), WI_STR("rights=invite=1"), WI_STR("p") };
	
	wd_store_set_history_limits(3600, 100000000);
	wd_store_open(path);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, (const wd_store_account_t []) { { anna, anna, WI_STR("") }, { berta, berta, WI_STR("") } }, 2));
	
	for(i = 0; i < 1200; i++)
		wd_test_say((i % 12 == 0) ? "berta" : "anna", "e");
	
	WD_TEST(wd_store_delete_account(WD_STORE_USER, anna, true) && wd_store_delete_account(WD_STORE_USER, berta, false));
	WD_TEST(wd_store_delete_entries_of_account(anna) == WD_STORE_DONE);
	wd_store_close();
	WD_TEST(!wd_store_unfinished_deletions() && !wd_store_finish_deletion(anna) && wd_store_delete_entries_of_account(anna) == WD_STORE_FAILED);
	
	wd_store_open(path);
	WD_TEST(wi_array_count(wd_store_unfinished_deletions()) == 1 && wi_is_equal(WI_ARRAY(wd_store_unfinished_deletions(), 0), anna));
	
	while(wd_store_delete_entries_of_account(anna) == WD_STORE_DONE)
		parts++;
	
	WD_TEST(parts == 10 && wi_is_equal(wd_test_query(path, "SELECT COUNT(*) || login FROM entries"), WI_STR("100berta")));
	WD_TEST(wd_store_finish_deletion(anna) && wi_array_count(wd_store_unfinished_deletions()) == 0);
	
	/* the database gets it later */
	wd_store_close();
	WD_TEST(!wd_store_delete_account(WD_STORE_USER, WI_STR("carl"), true));
	wd_store_open(path);
	WD_TEST(wd_test_login(berta));
	WD_TEST(wi_array_count(wd_store_unfinished_deletions()) == 1 && wi_is_equal(WI_ARRAY(wd_store_unfinished_deletions(), 0), WI_STR("carl")));
	WD_TEST(wd_store_finish_deletion(WI_STR("carl")));
	
	/* a note only counts once the account is missing, and never again after it was found */
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, &dora, 1));
	WD_TEST(wd_store_begin_deletion(dora.identity) && wi_array_count(wd_store_unfinished_deletions()) == 0);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, NULL, 0) && wi_array_count(wd_store_unfinished_deletions()) == 1);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, &dora, 1) && wi_array_count(wd_store_unfinished_deletions()) == 0);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, NULL, 0) && wi_array_count(wd_store_unfinished_deletions()) == 0);
	
	/* it was missing before, but is back without the store having noticed */
	WD_TEST(wd_store_begin_deletion(dora.identity) && wi_array_count(wd_store_unfinished_deletions()) == 0);
	
	/* only the identity stays */
	WD_TEST(wd_test_login(dora.identity) && wd_store_delete_account(WD_STORE_USER, dora.identity, false));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT name || fields || (login IS NULL) || (password IS NULL) FROM accounts WHERE identity = 'dora'"), WI_STR("11")));
	wd_store_close();
}



/* What an older version has dropped from the lines of accounts */
static void wd_test_lost_accounts(void) {
	wi_string_t			*path = wd_test_path("lost.db"), *line, *plain, *first = WI_STR("first"), *second = WI_STR("second");
	wd_store_account_t	account;
	wi_mutable_set_t	*others = wi_mutable_set();
	int64_t				login;
	
	wd_store_open(path);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, (const wd_store_account_t []) { { first, WI_STR("anna"), WI_STR("rights=invite=1:later=2"), WI_STR("p") } }, 1));
	WD_TEST(wd_test_login(first));
	
	/* before and after the server has noticed that it is missing, but not if another line has it */
	WD_TEST(wd_store_lost_account(WD_STORE_USER, WI_STR("anna"), NULL, others, &account, &login) == WD_STORE_DONE);
	WD_TEST(wi_is_equal(account.identity, first));
	wi_mutable_set_add_data(others, first);
	WD_TEST(wd_store_lost_account(WD_STORE_USER, WI_STR("anna"), NULL, others, &account, &login) == WD_STORE_NOT_FOUND);
	wi_mutable_set_remove_data(others, first);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, (const wd_store_account_t []) { { second, WI_STR("anna"), WI_STR("") } }, 1));
	WD_TEST(wd_store_lost_account(WD_STORE_USER, WI_STR("anna"), second, others, &account, &login) == WD_STORE_DONE);
	WD_TEST(wi_is_equal(account.identity, first) && wi_is_equal(account.password, WI_STR("p")) && login > 0);
	WD_TEST(wd_store_lost_account(WD_STORE_USER, WI_STR("anna"), WI_STR("unknown"), others, &account, &login) == WD_STORE_NOT_FOUND);
	WD_TEST(wd_store_lost_account(WD_STORE_GROUP, WI_STR("anna"), NULL, others, &account, &login) == WD_STORE_NOT_FOUND);
	WD_TEST(wd_store_lost_account(WD_STORE_USER, WI_STR("berta"), NULL, others, &account, &login) == WD_STORE_NOT_FOUND);
	
	/* what the line has is newer */
	plain = WI_STR("anna:x::1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:0:0:0:0:1:");
	line = wd_identity_restore_line(WD_STORE_USER, plain, &account);
	WD_TEST(wi_is_equal(line, wi_string_by_appending_string(plain, WI_STR(":id=first:rights=invite=1:later=2"))));
	line = wd_identity_restore_line(WD_STORE_USER, wi_string_by_appending_string(plain, WI_STR(":id=second:rights=invite=0")), &account);
	WD_TEST(wi_is_equal(line, wi_string_by_appending_string(plain, WI_STR(":id=first:rights=invite=0:later=2"))));
	
	/* never the other way round, and none that was deleted */
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, (const wd_store_account_t []) { { first, WI_STR("anna"), WI_STR("") } }, 1));
	WD_TEST(wd_store_lost_account(WD_STORE_USER, WI_STR("anna"), first, others, &account, &login) == WD_STORE_NOT_FOUND);
	WD_TEST(wd_store_delete_account(WD_STORE_USER, second, false));
	wi_mutable_set_add_data(others, first);
	WD_TEST(wd_store_lost_account(WD_STORE_USER, WI_STR("anna"), NULL, others, &account, &login) == WD_STORE_NOT_FOUND);
	wd_store_close();
	WD_TEST(wd_store_lost_account(WD_STORE_USER, WI_STR("anna"), NULL, others, &account, &login) == WD_STORE_FAILED);
	
	WD_TEST(wi_is_equal(wd_identity_password_in_line(WD_STORE_USER, WI_STR("anna::")), WI_STR("")));
	WD_TEST(!wd_identity_password_in_line(WD_STORE_USER, WI_STR("anna:da39a3ee5e6b4b0d3255bfef95601890afd80700:")));
}



static void wd_test_markers(void) {
	wi_string_t			*path = wd_test_path("markers.db"), *chat = WI_STR("c1");
	uint64_t			number, count;
	
	wd_store_set_history_limits(3600, 1000000);
	wd_store_open(path);
	
	WD_TEST(wd_test_say("anna", "1") == 1 && wd_test_say("1.1.1.1", "2") == 2);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, (const wd_store_account_t []) {
		{ WI_STR("anna"), WI_STR("Anna"), WI_STR("") }, { WI_STR("berta"), WI_STR("Berta"), WI_STR("") } }, 2));
	WD_TEST(wd_test_say("anna", "3") == 3 && wd_test_say("berta", "4") == 4 && wd_test_say("1.1.1.1", "5") == 5);
	
	/* before the first time it stands where the account began */
	WD_TEST(wd_store_marker(WI_STR("anna"), chat, &number) && number == 2);
	WD_TEST(wd_store_marker(WI_STR("nobody"), chat, &number) && number == 0);
	WD_TEST(wd_store_count_unread(WI_STR("anna"), 2, &count) && count == 2);
	WD_TEST(wd_store_count_unread(WI_STR("berta"), 0, &count) && count == 4);
	
	/* what a guest wrote with the account before it got a password is that of somebody else */
	WD_TEST(wd_store_count_unread(WI_STR("guest"), 0, &count) && count == 5);
	
	/* topics are no news */
	WD_TEST(wd_store_add_entry(wd_test_entry(WD_STORE_TOPIC, "carl", "topic")) == WD_STORE_DONE);
	WD_TEST(wd_store_count_unread(WI_STR("anna"), 2, &count) && count == 2);
	
	/* only forward, and not beyond the latest entry */
	number = 1;
	WD_TEST(wd_store_set_marker(WI_STR("anna"), chat, &number) == WD_STORE_NOT_FOUND && number == 2);
	number = 4;
	WD_TEST(wd_store_set_marker(WI_STR("anna"), chat, &number) == WD_STORE_DONE && number == 4);
	WD_TEST(wd_store_set_marker(WI_STR("anna"), chat, &number) == WD_STORE_NOT_FOUND && number == 4);
	number = UINT64_MAX;
	WD_TEST(wd_store_set_marker(WI_STR("anna"), chat, &number) == WD_STORE_DONE && number == 6);
	WD_TEST(wd_store_marker(WI_STR("anna"), WI_STR("b1"), &number) && number == 2);
	WD_TEST(wd_store_marker(WI_STR("berta"), chat, &number) && number == 2);
	
	WD_TEST(wd_store_delete_account(WD_STORE_USER, WI_STR("anna"), false));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM markers"), WI_STR("0")));
	wd_store_close();
}



#pragma mark -

static wd_store_board_t * wd_test_board(const char *name) {
	wd_store_board_t	*board;
	
	board			= wd_store_board();
	board->name		= wi_string_init_with_cstring(wi_string_alloc(), name);
	board->about	= wi_retain(WI_STR(""));
	board->position	= 1;
	
	WD_TEST(wd_store_add_board(board, wi_array(), wi_array(), wi_array()) == WD_STORE_DONE);
	
	return board;
}



static uint64_t wd_test_write(uint64_t board, uint64_t topic, uint64_t reply, const char *author) {
	wd_store_post_t		*post;
	
	post			= wd_store_new_post(board);
	post->topic		= topic;
	post->reply		= reply;
	post->nick		= wi_string_init_with_cstring(wi_string_alloc(), author);
	post->login		= wi_string_init_with_cstring(wi_string_alloc(), author);
	post->text		= wi_string_init_with_format(wi_string_alloc(), WI_STR("text of %s"), author);
	post->member	= true;
	post->identity	= wi_string_init_with_cstring(wi_string_alloc(), author);
	
	return (wd_store_add_post(post) == WD_STORE_DONE) ? post->number : 0;
}



/* The numbers, in brackets for placeholders, with what is known about each topic */
/* Takes a pointer, as the posts and "more" come from the same call, and the arguments are evaluated in any order */
static wi_string_t * wd_test_posts_string(wi_array_t *posts, const wi_boolean_t *more) {
	wi_mutable_string_t	*string;
	wi_enumerator_t		*enumerator;
	wd_store_post_t		*post;
	
	if(!posts)
		return WI_STR("failed");
	
	string		= wi_mutable_string();
	enumerator	= wi_array_data_enumerator(posts);
	
	while((post = wi_enumerator_next_data(enumerator))) {
		wi_mutable_string_append_format(string, post->deleted ? WI_STR("(%llu)") : WI_STR("%llu"), post->number);
		
		if(post->removed)
			wi_mutable_string_append_string(string, WI_STR("-"));
		
		if(post->reply == 0)
			wi_mutable_string_append_format(string, WI_STR(":%llu,%llu,%llu"), post->replies, post->last, post->unread);
		
		wi_mutable_string_append_string(string, WI_STR(" "));
	}
	
	wi_mutable_string_append_string(string, (more && *more) ? WI_STR("+") : WI_STR("."));
	
	return string;
}



static wi_string_t * wd_test_delete(uint64_t number) {
	wi_array_t			*posts;
	wd_store_result_t	result;
	
	posts = wd_store_delete_post(number, &result);
	
	return (result == WD_STORE_DONE) ? wd_test_posts_string(posts, NULL) : (result == WD_STORE_NOT_FOUND) ? WI_STR("not found") : WI_STR("failed");
}



/* Returns the number of parts */
static wi_uinteger_t wd_test_delete_posts_of_account(const char *name) {
	wi_array_t			*boards;
	wi_uinteger_t		count = 0;
	
	while((boards = wd_store_delete_posts_of_account(wi_string_with_cstring(name))) && wi_array_count(boards) > 0)
		count++;
	
	return count;
}



static void wd_test_boards(void) {
	wi_string_t			*path = wd_test_path("boards.db");
	wd_store_board_t	*board;
	wd_store_grant_t	*grant;
	wi_mutable_array_t	*grants;
	wi_array_t			*result;
	uint64_t			number, topics, last;
	wi_uinteger_t		i;
	
	wd_store_open(path);
	WD_TEST(wi_array_count(wd_store_boards()) == 0);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, (const wd_store_account_t []) {
		{ WI_STR("anna"), WI_STR("Anna"), WI_STR("") }, { WI_STR("berta"), WI_STR("Berta"), WI_STR("") } }, 2));
	WD_TEST(wd_store_set_accounts(WD_STORE_GROUP, (const wd_store_account_t []) { { WI_STR("crew"), WI_STR("Crew"), WI_STR("") } }, 1));
	
	WD_TEST(wd_test_board("first")->number == 1);
	board = wd_test_board("second");
	WD_TEST(board->number == 2);
	
	grants = wi_mutable_array();
	grant = wd_store_grant(WD_STORE_USER, WI_STR("anna"));
	grant->read = WD_STORE_ALLOWED;
	wi_mutable_array_add_data(grants, grant);
	grant = wd_store_grant(WD_STORE_GROUP, WI_STR("crew"));
	grant->replies = WD_STORE_DENIED;
	wi_mutable_array_add_data(grants, grant);
	wi_release(board->about);
	board->about = wi_retain(WI_STR("about"));
	board->closed = true;
	WD_TEST(wd_store_change_board(board, grants, wi_array(), wi_array()) == WD_STORE_DONE);
	
	wd_store_close();
	wd_store_open(path);
	result = wd_store_boards();
	WD_TEST(wi_array_count(result) == 2);
	board = wi_array_last_data(result);
	WD_TEST(wi_is_equal(board->name, WI_STR("second")) && wi_is_equal(board->about, WI_STR("about")) && board->closed && !board->bulletin && !board->news);
	
	result = wd_store_grants(2);
	WD_TEST(wi_array_count(result) == 2);
	grant = wi_array_first_data(result);
	WD_TEST(grant->type == WD_STORE_GROUP && wi_is_equal(grant->name, WI_STR("Crew")) && grant->read == WD_STORE_UNSET && grant->replies == WD_STORE_DENIED);
	grant = wi_array_last_data(result);
	WD_TEST(wi_is_equal(grant->name, WI_STR("Anna")) && grant->read == WD_STORE_ALLOWED && grant->topics == WD_STORE_UNSET);
	WD_TEST(wi_array_count(wd_store_grants(1)) == 0 && wi_array_count(wd_store_grants(0)) == 2);
	
	/* one that is missing keeps what was set, and one that is renamed has its new name */
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, (const wd_store_account_t []) { { WI_STR("berta"), WI_STR("Berta"), WI_STR("") } }, 1));
	grant = wi_array_first_data(wd_store_grants(2));
	WD_TEST(wi_array_count(wd_store_grants(2)) == 2);
	WD_TEST(!((wd_store_grant_t *) wi_array_last_data(wd_store_grants(2)))->name);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, (const wd_store_account_t []) { { WI_STR("anna"), WI_STR("Zoe"), WI_STR("") } }, 1));
	WD_TEST(wi_is_equal(((wd_store_grant_t *) wi_array_last_data(wd_store_grants(2)))->name, WI_STR("Zoe")));
	
	/* for too long, or deleted, also if the database can only be read then */
	wd_test_query(path, "CREATE TRIGGER failure BEFORE UPDATE OF deleted ON accounts BEGIN SELECT RAISE(ABORT, 'failure'); END");
	WD_TEST(!wd_store_delete_account(WD_STORE_GROUP, WI_STR("crew"), false));
	wi_thread_sleep(5.1);
	WD_TEST(wi_array_count(wd_store_grants(0)) == 1);
	wd_test_query(path, "DROP TRIGGER failure");
	WD_TEST(wd_store_delete_account(WD_STORE_GROUP, WI_STR("crew"), false));
	WD_TEST(wi_array_count(wd_store_grants(0)) == 1);
	wd_test_query(path, "UPDATE accounts SET missing = 1 WHERE identity = 'anna'");
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, NULL, 0));
	WD_TEST(wi_array_count(wd_store_grants(0)) == 0);
	
	/* a value without anything set removes it */
	grants = wi_mutable_array();
	grant = wd_store_grant(WD_STORE_USER, WI_STR("berta"));
	grant->topics = WD_STORE_ALLOWED;
	wi_mutable_array_add_data(grants, grant);
	WD_TEST(wd_store_change_board(board, grants, wi_array(), wi_array()) == WD_STORE_DONE && wi_array_count(wd_store_grants(0)) == 1);
	grant->topics = WD_STORE_UNSET;
	WD_TEST(wd_store_change_board(board, grants, wi_array(), wi_array()) == WD_STORE_DONE && wi_array_count(wd_store_grants(0)) == 0);
	
	/* its number is never used again, and nothing of it is left, also if the server ends in between */
	for(i = 0; i < 1200; i++)
		number = wd_test_write(2, 0, 0, "very secret author");
	
	WD_TEST(wd_store_board_counts(2, &topics, &last) && topics == 1200 && last == number);
	WD_TEST(wd_store_delete_board(2) == WD_STORE_DONE && wd_store_delete_board(2) == WD_STORE_NOT_FOUND);
	WD_TEST(wi_array_count(wd_store_boards()) == 1);
	WD_TEST(wd_store_change_board(board, wi_array(), wi_array(), wi_array()) == WD_STORE_NOT_FOUND);
	WD_TEST(wd_test_write(2, 0, 0, "anna") == 0 && wd_test_write(9, 0, 0, "anna") == 0);
	wd_store_close();
	wd_store_open(path);
	WD_TEST(wd_test_file_contains(path, "very secret author"));
	WD_TEST(wd_store_delete_remains_of_boards() && wd_store_expire_entries());
	WD_TEST(!wd_test_file_contains(path, "very secret author"));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT (SELECT COUNT(*) FROM posts) + (SELECT COUNT(*) FROM boards)"), WI_STR("1")));
	WD_TEST(wd_test_board("third")->number == 3);
	WD_TEST(wd_test_write(3, 0, 0, "anna") == number + 1);
	wd_store_close();
	
	WD_TEST(!wd_store_boards() && !wd_store_grants(0) && wd_store_delete_board(1) == WD_STORE_FAILED);
	WD_TEST(wd_test_write(3, 0, 0, "anna") == 0);
}



static void wd_test_posts(void) {
	wi_string_t			*path = wd_test_path("posts.db");
	wd_store_post_t		*post;
	wd_store_result_t	result;
	wi_boolean_t		more;
	
	wd_store_set_history_limits(3600, 1000000);
	wd_store_open(path);
	wd_test_board("one");
	wd_test_board("two");
	
	/* the numbers are those of the chat as well */
	WD_TEST(wd_test_write(1, 0, 0, "anna") == 1 && wd_test_say("anna", "chat") == 2);
	WD_TEST(wd_test_write(1, 1, 1, "berta") == 3 && wd_test_write(1, 0, 0, "carl") == 4 && wd_test_write(2, 0, 0, "carl") == 5);
	WD_TEST(wd_test_write(1, 1, 3, "carl") == 6 && wd_test_write(1, 1, 1, "anna") == 7);
	
	/* only to an entry of the same topic and board */
	WD_TEST(wd_test_write(1, 1, 4, "anna") == 0 && wd_test_write(1, 1, 2, "anna") == 0 && wd_test_write(2, 1, 1, "anna") == 0);
	
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_topics(1, NULL, false, 0, INT64_MAX, 9, true, &more), &more), WI_STR("1:3,7,0 4:0,4,0 .")));
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_topics(1, NULL, true, 0, INT64_MAX, 9, true, &more), &more), WI_STR("4:0,4,0 1:3,7,0 .")));
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_topics(1, NULL, true, 0, INT64_MAX, 1, false, &more), &more), WI_STR("1:3,7,0 +")));
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_topics(1, NULL, true, 4, INT64_MAX, 1, true, &more), &more), WI_STR("1:3,7,0 .")));
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_topics(1, NULL, true, 0, 7, 1, false, &more), &more), WI_STR("4:0,4,0 .")));
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_posts_of_topic(1, NULL, 0, INT64_MAX, 9, true, &more), &more), WI_STR("1:3,7,0 3 6 7 .")));
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_posts_of_topic(1, NULL, 1, 7, 1, false, &more), &more), WI_STR("6 +")));
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_posts_of_topic(3, NULL, 0, 7, 1, false, &more), &more), WI_STR(".")));
	
	post = wd_store_post(1, &result);
	WD_TEST(result == WD_STORE_DONE && post->board == 1 && post->topic == 1 && post->reply == 0 && wi_is_equal(post->last_nick, WI_STR("anna")));
	post = wd_store_post(6, &result);
	WD_TEST(result == WD_STORE_DONE && post->topic == 1 && post->reply == 3 && !post->last_nick && !post->title && post->edited == 0);
	WD_TEST(!wd_store_post(2, &result) && result == WD_STORE_NOT_FOUND);
	
	post->title		= wi_retain(WI_STR("title"));
	post->style		= wi_retain(WI_STR("bold:0,1"));
	post->edited	= 5;
	WD_TEST(wd_store_edit_post(post) == WD_STORE_DONE);
	post = wd_store_post(6, &result);
	WD_TEST(wi_is_equal(post->title, WI_STR("title")) && wi_is_equal(post->style, WI_STR("bold:0,1")) && post->edited == 5);
	post->number = 2;
	WD_TEST(wd_store_edit_post(post) == WD_STORE_NOT_FOUND);
	
	/* neither the time nor the size of the history is for them */
	wd_store_set_history_limits(0, 0);
	WD_TEST(wd_store_expire_entries());
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM posts"), WI_STR("6")));
	
	WD_TEST(wd_store_find_login_in_entries(WI_STR("Berta")) == WD_STORE_DONE && wd_store_find_login_in_entries(WI_STR("dora")) == WD_STORE_NOT_FOUND);
	wd_store_close();
}



static void wd_test_deleted_posts(void) {
	wi_string_t			*path = wd_test_path("deleted.db");
	wi_array_t			*boards;
	wi_boolean_t		more;
	uint64_t			topics, last, topic, number;
	wi_uinteger_t		i;
	
	wd_store_set_history_limits(3600, 1000000);
	wd_store_open(path);
	wd_test_board("one");
	wd_test_board("two");
	
	/* 1 is answered by 2 and 5, 2 by 3, and 3 by 4 */
	WD_TEST(wd_test_write(1, 0, 0, "anna") == 1 && wd_test_write(1, 1, 1, "berta") == 2 && wd_test_write(1, 1, 2, "carl") == 3);
	WD_TEST(wd_test_write(1, 1, 3, "anna") == 4 && wd_test_write(1, 1, 1, "very secret author") == 5);
	
	WD_TEST(wi_is_equal(wd_test_delete(5), WI_STR("5- .")));
	WD_TEST(wi_is_equal(wd_test_delete(5), WI_STR("not found")));
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_topics(1, NULL, false, 0, INT64_MAX, 9, true, &more), &more), WI_STR("1:3,4,0 .")));
	WD_TEST(wd_store_expire_entries() && !wd_test_file_contains(path, "very secret author"));
	
	/* placeholders can be answered, but not deleted again */
	WD_TEST(wi_is_equal(wd_test_delete(3), WI_STR("(3) .")));
	WD_TEST(wi_is_equal(wd_test_delete(3), WI_STR("not found")));
	WD_TEST(wi_is_equal(wd_test_delete(2), WI_STR("(2) .")));
	WD_TEST(wi_is_equal(wd_test_delete(1), WI_STR("(1):1,4,0 .")));
	WD_TEST(wd_test_write(1, 1, 3, "dora") == 6);
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_posts_of_topic(1, NULL, 0, INT64_MAX, 9, true, &more), &more), WI_STR("(1):2,6,0 (2) (3) 4 6 .")));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT nick || login || text || (identity IS NULL) || member FROM posts WHERE number = 1"), WI_STR("10")));
	WD_TEST(wi_is_equal(wd_test_delete(6), WI_STR("6- .")));
	WD_TEST(wd_store_board_counts(1, &topics, &last) && topics == 1 && last == 4);
	
	/* the last reply takes them all with it */
	WD_TEST(wi_is_equal(wd_test_delete(4), WI_STR("4- (3)- (2)- (1)-:0,0,0 .")));
	WD_TEST(wd_store_board_counts(1, &topics, &last) && topics == 0 && last == 0);
	
	/* a whole topic, also one whose beginning is a placeholder */
	WD_TEST(wd_test_write(1, 0, 0, "anna") == 7 && wd_test_write(1, 7, 7, "berta") == 8 && wi_is_equal(wd_test_delete(7), WI_STR("(7):1,8,0 .")));
	WD_TEST(wd_store_delete_topic(7) == WD_STORE_DONE && wd_store_delete_topic(7) == WD_STORE_NOT_FOUND);
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM posts"), WI_STR("0")));
	
	/* All of an account: 9 has a reply of somebody else, 11 only one of its own, and 13 one that is a placeholder itself */
	WD_TEST(wd_test_write(1, 0, 0, "anna") == 9 && wd_test_write(1, 9, 9, "berta") == 10);
	WD_TEST(wd_test_write(1, 0, 0, "anna") == 11 && wd_test_write(1, 11, 11, "anna") == 12);
	WD_TEST(wd_test_write(2, 0, 0, "berta") == 13 && wd_test_write(2, 13, 13, "carl") == 14 && wd_test_write(2, 13, 14, "anna") == 15);
	WD_TEST(wi_is_equal(wd_test_delete(14), WI_STR("(14) .")));
	boards = wd_store_delete_posts_of_account(WI_STR("anna"));
	WD_TEST(wi_array_count(boards) == 2 && wi_array_count(wd_store_delete_posts_of_account(WI_STR("anna"))) == 0);
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_topics(1, NULL, false, 0, INT64_MAX, 9, true, &more), &more), WI_STR("(9):1,10,0 .")));
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_posts_of_topic(13, NULL, 0, INT64_MAX, 9, true, &more), &more), WI_STR("13:0,13,0 .")));
	WD_TEST(wd_store_board_counts(1, &topics, &last) && topics == 1 && last == 10);
	
	/* a very long row of replies */
	topic = number = wd_test_write(2, 0, 0, "dora");
	
	for(i = 0; i < 2000; i++)
		number = wd_test_write(2, topic, number, (i % 2) ? "dora" : "emil");
	
	/* in many parts */
	WD_TEST(wd_test_delete_posts_of_account("dora") == 11);
	WD_TEST(wd_store_board_counts(2, &topics, &last) && topics == 2 && last == number - 1);
	WD_TEST(wd_test_delete_posts_of_account("emil") == 10);
	WD_TEST(wd_store_board_counts(2, &topics, &last) && topics == 1 && last == 13);
	wd_store_close();
	
	WD_TEST(wi_is_equal(wd_test_delete(13), WI_STR("failed")) && !wd_store_delete_posts_of_account(WI_STR("anna")));
}



static void wd_test_board_markers(void) {
	wi_string_t			*path = wd_test_path("boardmarkers.db"), *anna = WI_STR("anna"), *berta = WI_STR("berta");
	wi_boolean_t		more;
	uint64_t			number, count;
	
	wd_store_set_history_limits(3600, 1000000);
	wd_store_open(path);
	wd_test_board("one");
	WD_TEST(wd_test_write(1, 0, 0, "carl") == 1);
	WD_TEST(wd_store_set_accounts(WD_STORE_USER, (const wd_store_account_t []) {
		{ anna, WI_STR("Anna"), WI_STR("") }, { berta, WI_STR("Berta"), WI_STR("") } }, 2));
	WD_TEST(wd_test_write(1, 1, 1, "anna") == 2 && wd_test_write(1, 0, 0, "berta") == 3 && wd_test_write(1, 3, 3, "carl") == 4 &&
			wd_test_write(1, 3, 3, "carl") == 5 && wd_test_write(1, 1, 1, "carl") == 6);
	
	/* before the first time, it stands where the account began */
	WD_TEST(wd_store_board_marker(anna, 1, &number) && number == 1);
	WD_TEST(wd_store_count_unread_on_board(anna, 1, &count) && count == 4);
	WD_TEST(wd_store_count_unread_on_board(berta, 1, &count) && count == 4);
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_topics(1, anna, false, 0, INT64_MAX, 9, true, &more), &more), WI_STR("1:2,6,1 3:2,5,3 .")));
	
	/* the higher one of a topic and its board counts */
	number = 4;
	WD_TEST(wd_store_set_topic_marker(anna, 3, &number) == WD_STORE_DONE && number == 4);
	WD_TEST(wd_store_set_topic_marker(anna, 3, &number) == WD_STORE_NOT_FOUND && number == 4);
	number = 2;
	WD_TEST(wd_store_set_topic_marker(anna, 3, &number) == WD_STORE_NOT_FOUND && number == 4);
	WD_TEST(wd_store_count_unread_in_topic(anna, 3, &count) && count == 1);
	WD_TEST(wd_store_count_unread_on_board(anna, 1, &count) && count == 2);
	WD_TEST(wd_store_count_unread_on_board(berta, 1, &count) && count == 4);
	number = 5;
	WD_TEST(wd_store_set_board_marker(anna, 1, &number) == WD_STORE_DONE && number == 5);
	WD_TEST(wd_store_count_unread_in_topic(anna, 3, &count) && count == 0);
	WD_TEST(wd_store_count_unread_in_topic(anna, 1, &count) && count == 1);
	WD_TEST(wd_store_count_unread_on_board(anna, 1, &count) && count == 1);
	
	/* not beyond the latest entry, and not below the marker of the board */
	number = INT64_MAX;
	WD_TEST(wd_store_set_topic_marker(anna, 3, &number) == WD_STORE_NOT_FOUND && number == 5);
	number = INT64_MAX;
	WD_TEST(wd_store_set_topic_marker(berta, 3, &number) == WD_STORE_DONE && number == 5);
	number = INT64_MAX;
	WD_TEST(wd_store_set_board_marker(anna, 1, &number) == WD_STORE_DONE && number == 6);
	WD_TEST(wd_test_write(1, 3, 3, "carl") == 7);
	WD_TEST(wd_store_count_unread_on_board(anna, 1, &count) && count == 1);
	
	/* placeholders don't count */
	WD_TEST(wd_test_write(1, 3, 7, "anna") == 8 && wi_is_equal(wd_test_delete(7), WI_STR("(7) .")));
	WD_TEST(wd_store_count_unread_on_board(anna, 1, &count) && count == 0);
	
	WD_TEST(wd_store_delete_topic(3) == WD_STORE_DONE);
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM topicmarkers"), WI_STR("0")));
	number = 6;
	WD_TEST(wd_store_set_topic_marker(berta, 1, &number) == WD_STORE_DONE && wd_store_set_board_marker(berta, 1, &number) == WD_STORE_DONE);
	WD_TEST(wd_store_delete_account(WD_STORE_USER, berta, false));
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT (SELECT COUNT(*) FROM topicmarkers) || (SELECT COUNT(*) FROM markers)"), WI_STR("01")));
	WD_TEST(wd_store_delete_board(1) == WD_STORE_DONE);
	WD_TEST(wi_is_equal(wd_test_query(path, "SELECT COUNT(*) FROM markers"), WI_STR("0")));
	wd_store_close();
}



static void wd_test_news(void) {
	wi_string_t				*path = wd_test_path("news.db");
	wd_store_board_t		*board;
	wd_store_post_t			*post;
	wd_store_news_key_t		*key;
	wi_mutable_array_t		*posts, *keys;
	wi_boolean_t			linked, more;
	uint64_t				count;
	wi_uinteger_t			i;
	
	wd_store_open(path);
	WD_TEST(wd_store_news_were_linked(&linked) && !linked);
	
	posts	= wi_mutable_array();
	keys	= wi_mutable_array();
	
	for(i = 1; i <= 3; i++) {
		post		= wd_store_new_post(0);
		post->time	= i;
		post->nick	= wi_retain(WI_STR("nick"));
		post->login	= wi_retain(WI_STR(""));
		post->text	= wi_retain(WI_STR("text"));
		post->news	= wi_string_init_with_format(wi_string_alloc(), WI_STR("post %u \xff"), i);
		post->old	= true;
		key			= wd_store_news_key(wi_string_with_format(WI_STR("key%u"), i));
		key->post	= wi_retain(post);
		wi_mutable_array_add_data(posts, post);
		wi_mutable_array_add_data(keys, key);
	}
	
	board			= wd_store_board();
	board->name		= wi_retain(WI_STR("News"));
	board->about	= wi_retain(WI_STR(""));
	board->news		= true;
	WD_TEST(wd_store_add_board(board, wi_array(), posts, keys) == WD_STORE_DONE);
	WD_TEST(wd_store_news_were_linked(&linked) && linked);
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_news(INT64_MAX, 2, &more), NULL), WI_STR("3:0,3,0 2:0,2,0 .")));
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_news(2, 2, &more), NULL), WI_STR("1:0,1,0 .")));
	WD_TEST(wi_is_equal(((wd_store_post_t *) wi_array_first_data(wd_store_news(INT64_MAX, 2, &more)))->news, WI_STR("post 3 \xff")));
	WD_TEST(wd_store_count_unread_on_board(WI_STR("anna"), 1, &count) && count == 0);
	WD_TEST(wi_array_count(wd_store_news_keys()) == 3 && ((wd_store_news_key_t *) wi_array_last_data(wd_store_news_keys()))->noted == 3);
	
	key = wd_store_news_key(WI_STR("key1"));
	WD_TEST(wd_store_change_news(wi_array(), wi_array_with_data(key, NULL), wi_array_with_data(wi_number_with_int64(1), NULL)) == WD_STORE_DONE);
	WD_TEST(wi_array_count(wd_store_news_keys()) == 2);
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_news(INT64_MAX, 9, &more), &more), WI_STR("3:0,3,0 2:0,2,0 .")));
	WD_TEST(wd_test_write(1, 2, 2, "anna") == 4 && wi_is_equal(wd_test_delete(2), WI_STR("(2):1,4,0 .")));
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_news(INT64_MAX, 9, &more), &more), WI_STR("3:0,3,0 .")));
	WD_TEST(wd_store_clear_news() == WD_STORE_DONE);
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_news(INT64_MAX, 9, &more), &more), WI_STR(".")));
	WD_TEST(wd_test_write(1, 0, 0, "anna") == 5);
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_news(INT64_MAX, 9, &more), &more), WI_STR("5:0,5,0 .")));
	
	/* the link goes, and comes back without what was cleared */
	board = wi_array_first_data(wd_store_boards());
	board->news = false;
	WD_TEST(wd_store_change_board(board, wi_array(), wi_array(), wi_array()) == WD_STORE_DONE);
	WD_TEST(wi_array_count(wd_store_news_keys()) == 0 && wi_array_count(wd_store_news(INT64_MAX, 9, &more)) == 0);
	WD_TEST(wd_store_news_were_linked(&linked) && linked);
	board->news = true;
	WD_TEST(wd_store_change_board(board, wi_array(), wi_array(), wi_array()) == WD_STORE_DONE);
	WD_TEST(wi_is_equal(wd_test_posts_string(wd_store_news(INT64_MAX, 9, &more), &more), WI_STR("5:0,5,0 .")));
	
	/* no second one */
	board = wd_test_board("other");
	board->news = true;
	WD_TEST(wd_store_change_board(board, wi_array(), wi_array(), wi_array()) == WD_STORE_FAILED);
	
	wd_store_close();
	WD_TEST(!wd_store_news(INT64_MAX, 9, &more) && !wd_store_news_keys() && wd_store_clear_news() == WD_STORE_FAILED);
}



#pragma mark -

/* So many of a size, in the attachments if wanted */
static wi_array_t * wd_test_new_pictures(const char *sender, wi_uinteger_t count, uint64_t size, wi_boolean_t file) {
	wi_mutable_array_t	*pictures;
	wd_store_picture_t	*picture;
	
	for(pictures = wi_mutable_array(); count > 0; count--) {
		picture			= wd_store_new_picture();
		picture->type	= WD_PICTURE_JPEG;
		picture->size	= size;
		picture->width	= 80;
		picture->height	= 48;
		picture->name	= wi_retain(WI_STR("Sunset"));
		picture->sender	= wi_retain(wi_string_with_cstring(sender));
		
		WD_TEST(wd_store_take_number(&picture->number));
		
		if(file)
			picture->file = wi_retain(wi_string_with_format(WI_STR("2026-12/%llu-Sunset.jpg"), picture->number));
		
		wi_mutable_array_add_data(pictures, picture);
	}
	
	return pictures;
}



/* With "f" for a file in the attachments, and "x" for a picture that is deleted */
static wi_string_t * wd_test_picture_numbers(wi_array_t *pictures) {
	wi_mutable_string_t	*string;
	wd_store_picture_t	*picture;
	wi_uinteger_t		i;
	
	string = wi_mutable_string();
	
	for(i = 0; pictures && i < wi_array_count(pictures); i++) {
		picture = WI_ARRAY(pictures, i);
		wi_mutable_string_append_format(string, WI_STR("%llu%s%s "), picture->number, picture->file ? "f" : "", picture->deleted ? "x" : "");
	}
	
	return string;
}



static wi_string_t * wd_test_space(const char *sender) {
	int64_t		size;
	uint64_t	oldest;
	
	if(!wd_store_space_of_pictures(sender ? wi_string_with_cstring(sender) : NULL, &size, &oldest))
		return NULL;
	
	return wi_string_with_format(WI_STR("%lld %llu"), size, oldest);
}



static void wd_test_pictures(void) {
	wi_string_t			*path = wd_test_path("pictures.db"), *mark;
	wi_mutable_dictionary_t	*sizes;
	wd_store_entry_t	*entry;
	wd_store_post_t		*post, *reply;
	wd_store_picture_t	*picture;
	wd_store_result_t	result;
	wi_boolean_t		more;
	uint64_t			number;
	
	wd_store_set_history_limits(3600, 1000000);
	wd_store_open(path);
	
	mark = wd_store_mark_of_pictures();
	WD_TEST(mark && wi_string_length(mark) == 32 && wi_is_equal(mark, wd_store_mark_of_pictures()));
	
	/* numbers 1 to 3, of which the entry gets 4 */
	entry			= wd_test_entry(WD_STORE_SAY, "anna", "");
	entry->pictures	= wi_retain(wd_test_new_pictures("anna", 3, 100, true));
	WD_TEST(wd_store_add_entry(entry) == WD_STORE_DONE && entry->number == 4);
	
	entry = wd_store_entry(4, &result);
	WD_TEST(wi_is_equal(wd_test_picture_numbers(entry->pictures), WI_STR("1f 2f 3f ")));
	
	picture = wi_array_first_data(entry->pictures);
	WD_TEST(picture->type == WD_PICTURE_JPEG && picture->size == 100 && picture->width == 80 && picture->height == 48 && picture->entry == 4 &&
			picture->board == 0 && wi_is_equal(picture->name, WI_STR("Sunset")) && wi_is_equal(picture->sender, WI_STR("anna")) &&
			wi_is_equal(picture->file, WI_STR("2026-12/1-Sunset.jpg")));
	
	WD_TEST(wd_test_say("berta", "without") == 5 && !wd_store_entry(5, &result)->pictures);
	entry = wi_array_first_data(wd_store_entries(0, INT64_MAX, 5, true, &more));
	WD_TEST(wi_array_count(entry->pictures) == 3);
	
	/* a post with a reply, which leaves a placeholder without pictures */
	wd_test_board("board");
	post			= wd_store_new_post(1);
	post->nick		= wi_retain(WI_STR("Berta"));
	post->login		= wi_retain(WI_STR("berta"));
	post->text		= wi_retain(WI_STR("text"));
	post->pictures	= wi_retain(wd_test_new_pictures("berta", 1, 50, false));
	WD_TEST(wd_store_add_post(post) == WD_STORE_DONE && post->number == 7);
	reply = wd_store_post(wd_test_write(1, 7, 7, "anna"), &result);
	WD_TEST(reply && !reply->pictures);
	WD_TEST(wd_store_picture(6, &result)->board == 1 && !wd_store_picture(6, &result)->file);
	
	WD_TEST(wi_is_equal(wd_test_space(NULL), WI_STR("350 1")));
	WD_TEST(wi_is_equal(wd_test_space("berta"), WI_STR("50 6")));
	WD_TEST(wi_is_equal(wd_test_space("nobody"), WI_STR("0 0")));
	sizes = wd_store_space_of_senders();
	WD_TEST(wi_dictionary_count(sizes) == 2 && wi_number_int64(wi_dictionary_data_for_key(sizes, WI_STR("anna"))) == 300 &&
			wi_number_int64(wi_dictionary_data_for_key(sizes, WI_STR("berta"))) == 50);
	WD_TEST(wi_is_equal(wd_test_picture_numbers(wd_store_pictures_with_file(1, 5)), WI_STR("2f 3f ")));
	WD_TEST(wi_is_equal(wd_test_picture_numbers(wd_store_useless_pictures(0, 5)), WI_STR("")));
	
	/* the entry keeps what it has lost, until it is edited */
	WD_TEST(wd_store_delete_picture(1) && wd_store_clear_file_of_picture(2));
	WD_TEST(wi_is_equal(wd_test_picture_numbers(wd_store_entry(4, &result)->pictures), WI_STR("1fx 2 3f ")));
	WD_TEST(wi_is_equal(wd_test_picture_numbers(wd_store_useless_pictures(0, 5)), WI_STR("1fx ")));
	WD_TEST(wi_is_equal(wd_test_space("anna"), WI_STR("300 2")));
	WD_TEST(wd_store_finish_picture(1));
	WD_TEST(wi_is_equal(wd_test_picture_numbers(wd_store_entry(4, &result)->pictures), WI_STR("1x 2 3f ")));
	WD_TEST(wi_is_equal(wd_test_picture_numbers(wd_store_useless_pictures(0, 5)), WI_STR("")));
	WD_TEST(wi_is_equal(wd_test_space("anna"), WI_STR("200 2")));
	WD_TEST(wd_store_edit_entry(wd_store_entry(4, &result)) == WD_STORE_DONE);
	WD_TEST(wi_is_equal(wd_test_picture_numbers(wd_store_entry(4, &result)->pictures), WI_STR("2 3f ")));
	WD_TEST(!wd_store_picture(1, &result) && result == WD_STORE_NOT_FOUND);
	
	/* all ways to lose the entry, after which only the files are left to delete */
	WD_TEST(wd_test_delete_entry(4, NULL) == WD_STORE_DONE);
	WD_TEST(wd_store_picture(2, &result)->entry == 0 && wi_is_equal(wd_test_picture_numbers(wd_store_useless_pictures(0, 5)), WI_STR("2 3f ")));
	WD_TEST(wi_is_equal(wd_test_space("anna"), WI_STR("200 0")));
	WD_TEST(wd_store_finish_picture(2) && wd_store_finish_picture(3) && !wd_store_picture(2, &result) && !wd_store_picture(3, &result));
	
	wd_store_delete_post(7, &result);
	WD_TEST(result == WD_STORE_DONE && wd_store_post(7, &result)->deleted && !wd_store_post(7, &result)->pictures);
	WD_TEST(wi_is_equal(wd_test_picture_numbers(wd_store_useless_pictures(0, 5)), WI_STR("6 ")));
	
	post			= wd_store_new_post(1);
	post->nick		= wi_retain(WI_STR("Berta"));
	post->login		= wi_retain(WI_STR("berta"));
	post->text		= wi_retain(WI_STR(""));
	post->identity	= wi_retain(WI_STR("berta"));
	post->pictures	= wi_retain(wd_test_new_pictures("berta", 1, 50, false));
	WD_TEST(wd_store_add_post(post) == WD_STORE_DONE && post->number == 10);
	WD_TEST(wi_array_count(wd_store_delete_posts_of_account(WI_STR("berta"))) == 1);
	WD_TEST(wi_is_equal(wd_test_picture_numbers(wd_store_useless_pictures(6, 5)), WI_STR("9 ")));
	
	/* the history has no room for an entry, or ends */
	entry			= wd_test_entry(WD_STORE_SAY, "anna", "");
	entry->pictures	= wi_retain(wd_test_new_pictures("anna", 1, 100, false));
	WD_TEST(wd_store_add_entry(entry) == WD_STORE_DONE);
	number = entry->number;
	wd_store_set_history_limits(3600, 0);
	WD_TEST(wd_store_expire_entries() && !wd_store_entry(number, &result));
	WD_TEST(wi_is_equal(wd_test_picture_numbers(wd_store_useless_pictures(9, 5)), WI_STR("11 ")));
	
	wd_store_set_history_limits(3600, 1000000);
	wd_store_close();
	WD_TEST(!wd_store_take_number(&number) && !wd_store_picture(6, &result) && result == WD_STORE_FAILED);
	WD_TEST(!wd_store_useless_pictures(0, 5) && !wd_store_finish_picture(6) && !wd_test_space(NULL) &&
			!wd_store_space_of_senders());
}
