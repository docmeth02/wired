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

#include <math.h>
#include <string.h>
#include <wired/wired.h>

#include "accounts.h"
#include "connections.h"
#include "extensions.h"
#include "files.h"
#include "history.h"
#include "main.h"
#include "profiles.h"
#include "registration.h"
#include "server.h"
#include "settings.h"
#include "trackers.h"

/* the file is read into this struct, and wd_settings then points to a copy that never changes */
static wd_settings_t			wd_new_settings;
static wd_settings_t			wd_empty_settings;

wd_settings_t					*_Atomic wd_settings = &wd_empty_settings;

static wi_settings_t			*wd_wi_settings;

static void						wd_settings_set_defaults(wd_settings_t *);
static wi_boolean_t				wd_settings_name_is_valid(wi_string_t *);


static wi_settings_spec_t		wd_wi_settings_spec[] = {
	{ "address",				WI_SETTINGS_STRING_ARRAY,	&wd_new_settings.address },
	{ "attachments",			WI_SETTINGS_BOOL,			&wd_new_settings.attachments, "yes" },
	{ "attachments folder",		WI_SETTINGS_STRING,			&wd_new_settings.attachmentsfolder, "Attachments" },
	{ "ban time",				WI_SETTINGS_TIME_INTERVAL,	&wd_new_settings.bantime, "1800" },
	{ "bandwidth",				WI_SETTINGS_NUMBER,			&wd_new_settings.bandwidth },
	{ "banlist",				WI_SETTINGS_PATH,			&wd_new_settings.banlist, "banlist" },
	{ "banner",					WI_SETTINGS_PATH,			&wd_new_settings.banner },
	{ "certificate",			WI_SETTINGS_PATH,			&wd_new_settings.certificate, "etc/certificate.pem" },
	{ "client connections",		WI_SETTINGS_NUMBER,			&wd_new_settings.clientconnections },
	{ "client downloads",		WI_SETTINGS_NUMBER,			&wd_new_settings.clientdownloads, "1" },
	{ "client uploads",			WI_SETTINGS_NUMBER,			&wd_new_settings.clientuploads, "1" },
	{ "connects time",			WI_SETTINGS_STRING,			&wd_new_settings.connectstime, "720" },
	{ "control cipher",			WI_SETTINGS_STRING,			&wd_new_settings.controlcipher, "HIGH" },
	{ "database",				WI_SETTINGS_PATH,			&wd_new_settings.database, "database" },
	{ "description",			WI_SETTINGS_STRING,			&wd_new_settings.description, "Wired Server" },
	{ "files",					WI_SETTINGS_PATH,			&wd_new_settings.files, "files" },
	{ "group",					WI_SETTINGS_GROUP,			&wd_new_settings.group },
	{ "groups",					WI_SETTINGS_PATH,			&wd_new_settings.groups, "groups" },
	{ "history size",			WI_SETTINGS_NUMBER,			&wd_new_settings.historysize, "50000000" },
	{ "history time",			WI_SETTINGS_TIME_INTERVAL,	&wd_new_settings.historytime, "604800" },
	{ "idle time",				WI_SETTINGS_TIME_INTERVAL,	&wd_new_settings.idletime, "600" },
	{ "ignore expression",		WI_SETTINGS_REGEXP,			&wd_new_settings.ignoreexpression },
	{ "index",					WI_SETTINGS_PATH,			&wd_new_settings.index },
	{ "index time",				WI_SETTINGS_TIME_INTERVAL,	&wd_new_settings.indextime },
	{ "legacy tls",				WI_SETTINGS_BOOL,			&wd_new_settings.legacytls },
	{ "login timeout",			WI_SETTINGS_TIME_INTERVAL,	&wd_new_settings.logintimeout },
	{ "message pictures",		WI_SETTINGS_NUMBER,			&wd_new_settings.messagepictures },
	{ "name",					WI_SETTINGS_STRING,			&wd_new_settings.name, "Wired Server" },
	{ "new accounts",			WI_SETTINGS_STRING,			&wd_new_settings.newaccounts, "invite" },
	{ "new accounts group",		WI_SETTINGS_STRING,			&wd_new_settings.newaccountsgroup },
	{ "news",					WI_SETTINGS_PATH,			&wd_new_settings.news, "news" },
	{ "news limit",				WI_SETTINGS_NUMBER,			&wd_new_settings.newslimit },
	{ "picture folder",			WI_SETTINGS_PATH,			&wd_new_settings.picturefolder, "pictures" },
	{ "picture size",			WI_SETTINGS_NUMBER,			&wd_new_settings.picturesize },
	{ "picture space",			WI_SETTINGS_NUMBER,			&wd_new_settings.picturespace, "1000000000" },
	{ "pictures",				WI_SETTINGS_BOOL,			&wd_new_settings.pictures, "yes" },
	{ "pid",					WI_SETTINGS_PATH,			&wd_new_settings.pid, "wired.pid" },
	{ "port",					WI_SETTINGS_PORT,			&wd_new_settings.port, "2000" },
	{ "register",				WI_SETTINGS_BOOL,			&wd_new_settings._register },
	{ "search method",			WI_SETTINGS_STRING,			&wd_new_settings.searchmethod },
	{ "show addresses",			WI_SETTINGS_BOOL,			&wd_new_settings.showaddresses },
	{ "show dot files",			WI_SETTINGS_BOOL,			&wd_new_settings.showdotfiles },
	{ "show invisible files",	WI_SETTINGS_BOOL,			&wd_new_settings.showinvisiblefiles },
	{ "status",					WI_SETTINGS_PATH,			&wd_new_settings.status, "wired.status" },
	{ "total connections",		WI_SETTINGS_NUMBER,			&wd_new_settings.totalconnections },
	{ "total download speed",	WI_SETTINGS_NUMBER,			&wd_new_settings.totaldownloadspeed },
	{ "total downloads",		WI_SETTINGS_NUMBER,			&wd_new_settings.totaldownloads, "10" },
	{ "total upload speed",		WI_SETTINGS_NUMBER,			&wd_new_settings.totaluploadspeed },
	{ "total uploads",			WI_SETTINGS_NUMBER,			&wd_new_settings.totaluploads, "10" },
	{ "tracker",				WI_SETTINGS_STRING_ARRAY,	&wd_new_settings.tracker },
	{ "transfer cipher",		WI_SETTINGS_STRING,			&wd_new_settings.transfercipher, "HIGH" },
	{ "url",					WI_SETTINGS_STRING,			&wd_new_settings.url },
	{ "user",					WI_SETTINGS_USER,			&wd_new_settings.user },
	{ "users",					WI_SETTINGS_PATH,			&wd_new_settings.users, "users" },
	{ "zeroconf",				WI_SETTINGS_BOOL,			&wd_new_settings.zeroconf },
};


void wd_settings_init(void) {
	wd_wi_settings = wi_settings_init_with_spec(wi_settings_alloc(),
												wd_wi_settings_spec,
												WI_ARRAY_SIZE(wd_wi_settings_spec));
}



static void wd_settings_set_defaults(wd_settings_t *settings) {
	if(settings->totalconnections == 0)
		settings->totalconnections = WD_SETTINGS_TOTAL_CONNECTIONS;
	
	if(settings->clientconnections == 0)
		settings->clientconnections = WD_SETTINGS_CLIENT_CONNECTIONS;
	
	if(settings->logintimeout <= 0.0)
		settings->logintimeout = WD_SETTINGS_LOGIN_TIMEOUT;
	
	/* clients get whole seconds */
	settings->historytime = floor(WI_CLAMP(settings->historytime, 0.0, UINT32_MAX));
	
	settings->historysize = WI_CLAMP(settings->historysize, WD_SETTINGS_MIN_HISTORY_SIZE, INT64_MAX);
	
	if(settings->picturesize == 0)
		settings->picturesize = WD_SETTINGS_PICTURE_SIZE;
	
	settings->picturesize = WI_MIN(settings->picturesize, WD_SETTINGS_MAX_PICTURE_SIZE);
	
	/* a picture that does not fit in there would be deleted at once */
	if(settings->picturespace > 0)
		settings->picturesize = WI_MIN(settings->picturesize, settings->picturespace);
	
	if(settings->messagepictures == 0)
		settings->messagepictures = WD_SETTINGS_MESSAGE_PICTURES;
	
	settings->messagepictures = WI_MIN(settings->messagepictures, WD_SETTINGS_MAX_MESSAGE_PICTURES);
	
	if(!wd_settings_name_is_valid(settings->attachmentsfolder)) {
		wi_log_warn(WI_STR("\"attachments folder\" in the config is no name of a folder, using \"Attachments\""));
		
		settings->attachmentsfolder = wi_string_init_with_cstring(wi_string_alloc(), "Attachments");
	}
	
	/* an empty path stands for no file */
	if(wi_string_length(settings->pid) == 0)
		settings->pid = NULL;
	
	if(wi_string_length(settings->status) == 0)
		settings->status = NULL;
}



static wi_boolean_t wd_settings_name_is_valid(wi_string_t *name) {
	return (wi_string_length(name) > 0 && !wi_string_has_prefix(name, WI_STR(".")) && !wi_string_contains_string(name, WI_STR("/"), 0) &&
			wd_files_path_is_valid(name));
}



wi_boolean_t wd_settings_read_config(void) {
	wd_settings_t	*settings, *old_settings = wd_settings;
	
	if(!wi_settings_read_file(wd_wi_settings))
		return false;
	
	settings = wi_malloc(sizeof(wd_settings_t));
	*settings = wd_new_settings;
	memset(&wd_new_settings, 0, sizeof(wd_new_settings));
	
	wd_settings_set_defaults(settings);
	
	settings->name_changed = !wi_is_equal(old_settings->name, settings->name);
	settings->description_changed = !wi_is_equal(old_settings->description, settings->description);
	settings->banner_changed = !wi_is_equal(old_settings->banner, settings->banner);
	settings->index_changed = (!wi_is_equal(old_settings->files, settings->files) || !wi_is_equal(old_settings->index, settings->index));
	settings->legacytls_changed = (old_settings->legacytls != settings->legacytls);
	
	if(wi_is_equal(settings->searchmethod, WI_STR("index")) && !settings->index)
		wi_log_warn(WI_STR("Search method is \"index\" but \"index\" setting is missing, search method will revert to live"));
	
	/* other threads may still use the old settings, so they are never released; who checks an account for one of them
	   must find the same afterwards */
	wd_accounts_begin_reading();
	wd_settings = settings;
	wd_accounts_end_reading();
	
	return true;
}



void wd_settings_apply_settings(void) {
	wd_connections_set_limits(wd_settings->totalconnections, wd_settings->clientconnections, WD_SETTINGS_PENDING_CONNECTIONS);
	wd_server_apply_settings();
	wd_trackers_apply_settings();
	wd_history_apply_settings();
	wd_registration_apply_settings();
	wd_profiles_apply_settings();
	wd_extensions_announce_parameters();
}



/* This starts a thread, which must not happen before the signals are blocked: it would get them instead of the main
   thread, and end the server */
void wd_settings_schedule_settings(void) {
	wd_files_schedule();
	wd_trackers_schedule();
}
