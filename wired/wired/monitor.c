/* $Id$ */

#include "config.h"

#include <wired/wired.h>

#include "accounts.h"
#include "commands.h"
#include "files.h"
#include "main.h"
#include "monitor.h"
#include "server.h"
#include "text.h"
#include "transfers.h"
#include "users.h"


static wd_message_t *			wd_monitor_user_message(wd_user_t *);
static wd_message_t *			wd_monitor_transfer_message(wd_transfer_t *);


/* Everybody who is logged in, each with the transfers */
uint32_t wd_monitor_reply(void) {
	wi_enumerator_t			*enumerator;
	wi_mutable_array_t		*transfers, *messages;
	wd_account_t			*account = wd_user_account(wd_users_user_for_thread());
	wd_user_t				*user;
	wd_transfer_t			*transfer;
	wd_message_t			*message;
	wi_string_t				*folder;
	wi_uinteger_t			i;
	wi_boolean_t			is_dropbox = false;
	
	if(!account->get_user_info)
		return 516;
	
	transfers	= wi_mutable_array();
	messages	= wi_mutable_array();
	
	wi_array_rdlock(wd_transfers);
	
	enumerator = wi_array_data_enumerator(wd_transfers);
	
	while((transfer = wi_enumerator_next_data(enumerator))) {
		message = wd_monitor_transfer_message(transfer);
		
		if(message) {
			wi_mutable_array_add_data(transfers, transfer);
			wi_mutable_array_add_data(messages, message);
		}
	}
	
	wi_array_unlock(wd_transfers);
	
	enumerator = wi_array_data_enumerator(wd_users_all_users());
	
	while((user = wi_enumerator_next_data(enumerator))) {
		if(wd_user_state(user) != WD_USER_LOGGED_IN)
			continue;
		
		wd_reply_message(wd_monitor_user_message(user));
		folder = NULL;
		
		for(i = 0; i < wi_array_count(transfers); i++) {
			transfer = WI_ARRAY(transfers, i);
			
			if(transfer->user != user)
				continue;
			
			/* this takes some time, so it is asked only once for files of a folder that follow each other, as they usually do */
			if(!account->view_dropboxes && !wi_is_equal(folder, wi_string_by_deleting_last_path_component(transfer->path))) {
				folder		= wi_string_by_deleting_last_path_component(transfer->path);
				is_dropbox	= wd_files_path_of_user_is_dropbox(user, transfer->path);
			}
			
			if(!is_dropbox)
				wd_reply_message(WI_ARRAY(messages, i));
		}
	}
	
	message = wd_command_result();
	wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("since=%@"), wi_date_rfc3339_string(wd_start_date));
	wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("logins=%lu"), wd_total_users);
	wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("downloads=%lu"), wd_total_downloads);
	wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("uploads=%lu"), wd_total_uploads);
	wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("sent=%llu"), wd_downloads_traffic);
	wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("received=%llu"), wd_uploads_traffic);
	
	return 0;
}



static wd_message_t * wd_monitor_user_message(wd_user_t *user) {
	wd_message_t	*message;
	
	message = wd_message_with_number(660);
	wd_message_add_field(message, WI_STR("%u"), wd_user_uid(user));
	wd_message_add_string(message, wi_time_interval_rfc3339_string(wd_user_login_time(user)));
	wd_message_add_string(message, wi_time_interval_rfc3339_string(wd_user_idle_time(user)));
	wd_message_add_line(message, wd_user_version(user) ? wd_user_version(user) : WI_STR(""), WD_TEXT_NAME_LIMIT);
	
	return message;
}



/* Returns NULL for one that has ended. Must be called with the transfers locked. */
static wd_message_t * wd_monitor_transfer_message(wd_transfer_t *transfer) {
	wd_message_t			*message;
	wd_transfer_state_t		state;
	
	state = wd_transfer_state(transfer);
	
	if(transfer->picture || (state != WD_TRANSFER_QUEUED && state != WD_TRANSFER_WAITING && state != WD_TRANSFER_RUNNING))
		return NULL;
	
	message = wd_message_with_number(661);
	wd_message_add_field(message, WI_STR("%u"), wd_user_uid(transfer->user));
	wd_message_add_field(message, WI_STR("%u"), (transfer->type == WD_TRANSFER_UPLOAD));
	wd_message_add_string(message, transfer->path);
	wd_message_add_field(message, WI_STR("%llu"), transfer->size);
	
	switch(state) {
		case WD_TRANSFER_QUEUED:
			wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("state=queued"));
			
			/* it gets one a moment later */
			if(transfer->queue > 0)
				wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("position=%u"), transfer->queue);
			break;
		
		case WD_TRANSFER_WAITING:
			wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("state=waiting"));
			break;
		
		default:
			wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("state=running"));
			wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("transferred=%llu"), transfer->transferred);
			wd_message_add_attribute(message, WD_FEATURE_MONITOR, WI_STR("speed=%u"), transfer->speed);
			break;
	}
	
	return message;
}
