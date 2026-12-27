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

#include "store.h"
#include "store-sqlite.h"

/* for which nobody has decided */
#define WD_STORE_APPLICATIONS_TIME		(30 * 86400)

#define WD_STORE_APPLICATION_COLUMNS	"login, password, text, ip, time"

/* The part of the store for applications for accounts. Logins that only differ in upper and lower case are the same here. */


static void								wd_store_application_dealloc(wi_runtime_instance_t *);
static wd_store_application_t *			wd_store_application_in_row(sqlite3_stmt *);


static wi_runtime_id_t					wd_store_application_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				wd_store_application_runtime_class = {
	"wd_store_application_t",
	wd_store_application_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_store_applications_init(void) {
	wd_store_application_runtime_id = wi_runtime_register_class(&wd_store_application_runtime_class);
}



wd_store_application_t * wd_store_application(void) {
	return wi_autorelease(wi_runtime_create_instance(wd_store_application_runtime_id, sizeof(wd_store_application_t)));
}



static void wd_store_application_dealloc(wi_runtime_instance_t *instance) {
	wd_store_application_t		*application = instance;
	
	wi_release(application->login);
	wi_release(application->password);
	wi_release(application->text);
	wi_release(application->ip);
}



static wd_store_application_t * wd_store_application_in_row(sqlite3_stmt *statement) {
	wd_store_application_t		*application = wd_store_application();
	
	application->login		= wi_retain(wd_store_string_in_column(statement, 0));
	application->password	= wi_retain(wd_store_string_in_column(statement, 1));
	application->text		= wi_retain(wd_store_string_in_column(statement, 2));
	application->ip			= wi_retain(wd_store_string_in_column(statement, 3));
	application->time		= sqlite3_column_int64(statement, 4);
	
	return application;
}



#pragma mark -

/* Whether another one can wait from a client with this address, or at all */
wd_store_result_t wd_store_check_application(wi_string_t *client, wi_uinteger_t client_limit, wi_uinteger_t limit) {
	wd_store_result_t	result = WD_STORE_FAILED;
	int64_t				client_count, count, first = time(NULL) - WD_STORE_APPLICATIONS_TIME;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		if(wd_store_read_number(&client_count, "SELECT COUNT(*) FROM applications WHERE client = ? AND time > ?", "sn", client, first) &&
		   wd_store_read_number(&count, "SELECT COUNT(*) FROM applications WHERE time > ?", "n", first))
			result = (client_count < (int64_t) client_limit && count < (int64_t) limit) ? WD_STORE_DONE : WD_STORE_NO_ROOM;
		else
			wd_store_fail();
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* The login must be free. One that has expired gives way. */
wi_boolean_t wd_store_add_application(wd_store_application_t *application, wi_string_t *client) {
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = wd_store_begin(WD_STORE_SAFE);
	
	if(result) {
		result = wd_store_end(wd_store_execute(NULL,
			"INSERT OR REPLACE INTO applications (login, password, text, ip, client, time) VALUES (?, ?, ?, ?, ?, ?)", "sssssn",
			application->login, application->password, application->text, application->ip, client, application->time) == SQLITE_DONE);
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}



/* NULL with the reason if there is none */
wd_store_application_t * wd_store_application_for_login(wi_string_t *login, wd_store_result_t *result) {
	wd_store_application_t	*application = NULL;
	sqlite3_stmt			*statement;
	int						step;
	
	*result = WD_STORE_FAILED;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		step = wd_store_query(&statement, "SELECT " WD_STORE_APPLICATION_COLUMNS " FROM applications WHERE login = ? AND time > ?", "sn",
							  login, (int64_t) time(NULL) - WD_STORE_APPLICATIONS_TIME);
		
		if(step == SQLITE_ROW) {
			application	= wd_store_application_in_row(statement);
			*result		= WD_STORE_DONE;
		}
		else if(step == SQLITE_DONE) {
			*result		= WD_STORE_NOT_FOUND;
		}
		
		sqlite3_finalize(statement);
		
		if(*result == WD_STORE_FAILED)
			wd_store_fail();
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return application;
}



/* With the oldest one first, or NULL if it fails */
wi_array_t * wd_store_applications(void) {
	wi_mutable_array_t	*applications = NULL;
	sqlite3_stmt		*statement;
	int					result;
	
	wi_lock_lock(wd_store_lock);
	
	if(wd_store_connect()) {
		applications	= wi_mutable_array();
		result			= wd_store_query(&statement, "SELECT " WD_STORE_APPLICATION_COLUMNS " FROM applications WHERE time > ? ORDER BY time, number", "n",
										 (int64_t) time(NULL) - WD_STORE_APPLICATIONS_TIME);
		
		for(; result == SQLITE_ROW; result = sqlite3_step(statement))
			wi_mutable_array_add_data(applications, wd_store_application_in_row(statement));
		
		sqlite3_finalize(statement);
		
		if(result != SQLITE_DONE) {
			wd_store_fail();
			applications = NULL;
		}
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return applications;
}



wd_store_result_t wd_store_delete_application(wi_string_t *login) {
	return wd_store_change_row("DELETE FROM applications WHERE login = ?", "s", login);
}



wi_boolean_t wd_store_expire_applications(void) {
	int64_t			count, last = time(NULL) - WD_STORE_APPLICATIONS_TIME;
	wi_boolean_t	result;
	
	wi_lock_lock(wd_store_lock);
	
	result = (wd_store_connect() &&
			  (wd_store_read_number(&count, "SELECT COUNT(*) FROM applications WHERE time <= ?", "n", last) || wd_store_fail()));
	
	if(result && count > 0) {
		result = (wd_store_begin(WD_STORE_FAST) &&
				  wd_store_end(wd_store_execute(NULL, "DELETE FROM applications WHERE time <= ?", "n", last) == SQLITE_DONE));
	}
	
	wi_lock_unlock(wd_store_lock);
	
	return result;
}
