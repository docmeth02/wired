/* $Id$ */

/*
 *  Copyright (c) 2004-2007 Axel Andersson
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

#include "connections.h"
#include "main.h"
#include "servers.h"
#include "settings.h"
#include "tracker.h"

/* the file is read into this struct, and wt_settings then points to a copy that never changes */
static wt_settings_t			wt_new_settings;
static wt_settings_t			wt_empty_settings;

wt_settings_t					*_Atomic wt_settings = &wt_empty_settings;

static wi_settings_t			*wt_wi_settings;

static void						wt_settings_set_defaults(wt_settings_t *);


static wi_settings_spec_t		wt_wi_settings_spec[] = {
	{ "address",			WI_SETTINGS_STRING_ARRAY,	&wt_new_settings.address },
	{ "allow multiple",		WI_SETTINGS_BOOL,			&wt_new_settings.allowmultiple },
	{ "banlist",			WI_SETTINGS_PATH,			&wt_new_settings.banlist, "banlist" },
	{ "categories",			WI_SETTINGS_PATH,			&wt_new_settings.categories, "categories" },
	{ "certificate",		WI_SETTINGS_PATH,			&wt_new_settings.certificate, "etc/certificate.pem" },
	{ "cipher",				WI_SETTINGS_STRING,			&wt_new_settings.cipher, "HIGH" },
	{ "client connections",	WI_SETTINGS_NUMBER,			&wt_new_settings.clientconnections },
	{ "client servers",		WI_SETTINGS_NUMBER,			&wt_new_settings.clientservers },
	{ "description",		WI_SETTINGS_STRING,			&wt_new_settings.description, "Wired Tracker" },
	{ "group",				WI_SETTINGS_GROUP,			&wt_new_settings.group },
	{ "legacy tls",			WI_SETTINGS_BOOL,			&wt_new_settings.legacytls },
	{ "lookup",				WI_SETTINGS_BOOL,			&wt_new_settings.lookup, "yes" },
	{ "max bandwidth",		WI_SETTINGS_NUMBER,			&wt_new_settings.maxbandwidth },
	{ "max update time",	WI_SETTINGS_TIME_INTERVAL,	&wt_new_settings.maxupdatetime, "10" },
	{ "min bandwidth",		WI_SETTINGS_NUMBER,			&wt_new_settings.minbandwidth },
	{ "min update time",	WI_SETTINGS_TIME_INTERVAL,	&wt_new_settings.minupdatetime },
	{ "name",				WI_SETTINGS_STRING,			&wt_new_settings.name, "Wired Tracker" },
	{ "pid",				WI_SETTINGS_PATH,			&wt_new_settings.pid, "trackerd.pid" },
	{ "port",				WI_SETTINGS_PORT,			&wt_new_settings.port, "2002" },
	{ "reverse lookup",		WI_SETTINGS_BOOL,			&wt_new_settings.reverselookup },
	{ "servers",			WI_SETTINGS_PATH,			&wt_new_settings.servers, "servers" },
	{ "status",				WI_SETTINGS_PATH,			&wt_new_settings.status, "trackerd.status" },
	{ "strict lookup",		WI_SETTINGS_BOOL,			&wt_new_settings.strictlookup },
	{ "total connections",	WI_SETTINGS_NUMBER,			&wt_new_settings.totalconnections },
	{ "total servers",		WI_SETTINGS_NUMBER,			&wt_new_settings.totalservers },
	{ "user",				WI_SETTINGS_USER,			&wt_new_settings.user },
};


void wt_settings_init(void) {
	wt_wi_settings = wi_settings_init_with_spec(wi_settings_alloc(),
												wt_wi_settings_spec,
												WI_ARRAY_SIZE(wt_wi_settings_spec));
}



static void wt_settings_set_defaults(wt_settings_t *settings) {
	if(settings->minupdatetime <= 0.0)
		settings->minupdatetime = WT_SETTINGS_MIN_UPDATE_TIME;
	
	if(settings->totalconnections == 0)
		settings->totalconnections = WT_SETTINGS_TOTAL_CONNECTIONS;
	
	if(settings->clientconnections == 0)
		settings->clientconnections = WT_SETTINGS_CLIENT_CONNECTIONS;
	
	if(settings->totalservers == 0)
		settings->totalservers = WT_SETTINGS_TOTAL_SERVERS;
	
	if(settings->clientservers == 0)
		settings->clientservers = WT_SETTINGS_CLIENT_SERVERS;
	
	/* an empty path stands for no file */
	if(wi_string_length(settings->pid) == 0)
		settings->pid = NULL;
	
	if(wi_string_length(settings->status) == 0)
		settings->status = NULL;
}



wi_boolean_t wt_settings_read_config(void) {
	wt_settings_t	*settings, *old_settings = wt_settings;
	
	if(!wi_settings_read_file(wt_wi_settings))
		return false;
	
	settings = wi_malloc(sizeof(wt_settings_t));
	*settings = wt_new_settings;
	memset(&wt_new_settings, 0, sizeof(wt_new_settings));
	
	wt_settings_set_defaults(settings);
	
	settings->legacytls_changed = (old_settings->legacytls != settings->legacytls);
	
	/* other threads may still use the old settings, so they are never released */
	wt_settings = settings;
	
	return true;
}



void wt_settings_apply_settings(void) {
	/* nobody logs in to a tracker */
	wd_connections_set_limits(wt_settings->totalconnections, wt_settings->clientconnections, wt_settings->clientconnections);
	wt_tracker_apply_settings();
	wt_servers_apply_settings();
}
