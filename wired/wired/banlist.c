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

#include <wired/wired.h>

#include "banlist.h"
#include "connections.h"
#include "settings.h"

static void								wd_banlist_remove_expired_bans(void);


/* the time when each ban ends, by IP address */
static wi_mutable_dictionary_t			*wd_tempbans;


void wd_banlist_init(void) {
	wd_tempbans = wi_dictionary_init(wi_mutable_dictionary_alloc());
}



#pragma mark -

wi_boolean_t wd_banlist_ip_is_banned(wi_string_t *ip) {
	wi_file_t			*file;
	wi_string_t			*string;
	wi_number_t			*end;
	wi_boolean_t		banned = false;

	wi_dictionary_rdlock(wd_tempbans);
	end = wi_dictionary_data_for_key(wd_tempbans, wd_connections_client_for_ip(ip));
	banned = (end && wi_number_double(end) > wi_time_interval());
	wi_dictionary_unlock(wd_tempbans);
	
	if(banned)
		return banned;

	if(wd_settings->banlist) {
		file = wi_file_for_reading(wd_settings->banlist);
		
		if(!file) {
			wi_log_error(WI_STR("Could not open %@: %m"), wd_settings->banlist);
		} else {
			while((string = wi_file_read_config_line(file))) {
				if(wi_ip_matches_string(ip, string)) {
					banned = true;
					
					break;
				}
			}
		}
	}
	
	return banned;
}



void wd_banlist_add_temporary_ban_for_ip(wi_string_t *ip) {
	wi_string_t			*client;
	
	client = wd_connections_client_for_ip(ip);
	
	wi_dictionary_wrlock(wd_tempbans);
	wd_banlist_remove_expired_bans();
	wi_mutable_dictionary_set_data_for_key(wd_tempbans, wi_number_with_double(wi_time_interval() + wd_settings->bantime), client);
	wi_dictionary_unlock(wd_tempbans);
}



static void wd_banlist_remove_expired_bans(void) {
	wi_enumerator_t		*enumerator;
	wi_string_t			*ip;
	wi_time_interval_t	interval;
	
	interval = wi_time_interval();
	enumerator = wi_array_data_enumerator(wi_dictionary_all_keys(wd_tempbans));
	
	while((ip = wi_enumerator_next_data(enumerator))) {
		if(wi_number_double(wi_dictionary_data_for_key(wd_tempbans, ip)) <= interval)
			wi_mutable_dictionary_remove_data_for_key(wd_tempbans, ip);
	}
}
