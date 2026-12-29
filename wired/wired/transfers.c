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

#include <sys/stat.h>
#include <sys/socket.h>
#include <fcntl.h>
#include <poll.h>
#include <unistd.h>
#include <string.h>
#include <errno.h>
#include <openssl/crypto.h>
#include <wired/wired.h>

#include "commands.h"
#include "events.h"
#include "files.h"
#include "main.h"
#include "messages.h"
#include "newfiles.h"
#include "server.h"
#include "settings.h"
#include "storage.h"
#include "transfers.h"

#define WD_TRANSFERS_TIMER_INTERVAL		1.0
#define WD_TRANSFERS_END_TIMEOUT		5.0
#define WD_TRANSFERS_ABANDON_TIMEOUT	1.0
#define WD_TRANSFERS_WAITING_INTERVAL	10.0

/* transfers that a user may have queued at the same time */
#define WD_TRANSFERS_MAX_QUEUED			100

#define WD_TRANSFER_BUFFER_SIZE			8192

/* seconds that the server waits in all for a picture of this size, as few can be sent at the same time. Every client has the
   first ones, and needs 20 KB in each second then. */
#define WD_TRANSFER_PICTURE_TIME(size)	(30.0 + (size) / 20000.0)


static wi_boolean_t						wd_transfers_queue_is_full(wd_user_t *);
static void								wd_transfers_queue_transfer(wd_transfer_t *);
static void								wd_transfers_expire(wi_timer_t *);
static void								wd_transfers_move_user_to_end_of_queue(wd_user_t *, wi_time_interval_t);
static void								wd_transfers_update_queue(void);
static wi_uinteger_t					wd_transfers_limit(wi_uinteger_t, wi_uinteger_t);
static wi_uinteger_t					wd_transfers_share(wi_uinteger_t, wi_uinteger_t);
static void								wd_transfers_end_abandoned_upload(wd_user_t *, wi_string_t *);
static wi_boolean_t						wd_transfers_stop_abandoned_upload(wd_user_t *, uint64_t, uint64_t, wi_boolean_t *);
static wi_boolean_t						wd_transfers_user_is_connected(wd_user_t *);
static wi_boolean_t						wd_transfers_socket_is_disconnected(wi_socket_t *);
static wi_boolean_t						wd_transfers_upload_exists(wd_transfer_t *);
static wi_boolean_t						wd_transfers_limit_is_reached(wi_uinteger_t, wi_uinteger_t);
static wi_integer_t						wd_transfers_compare_user(wi_runtime_instance_t *, wi_runtime_instance_t *);

static wd_transfer_t *					wd_transfer_alloc(void);
static wd_transfer_t *					wd_transfer_init_with_user(wd_transfer_t *, wd_user_t *);
static wd_transfer_t *					wd_transfer_init_download_with_user(wd_transfer_t *, wd_user_t *);
static wd_transfer_t *					wd_transfer_init_upload_with_user(wd_transfer_t *, wd_user_t *);
static void								wd_transfer_dealloc(wi_runtime_instance_t *);
static wi_string_t *					wd_transfer_description(wi_runtime_instance_t *);

static void								wd_transfer_set_state(wd_transfer_t *, wd_transfer_state_t);

static void								wd_transfer_send_message(wd_transfer_t *, wd_message_t *);
static wi_boolean_t						wd_transfer_has_end_message(wd_transfer_t *);
static void								wd_transfer_send_end(wd_transfer_t *, uint32_t);
static void								wd_transfer_send_failure(wd_transfer_t *, wi_boolean_t);

static uint32_t							wd_transfer_speed(ssize_t, wi_time_interval_t);
static wi_boolean_t						wd_transfer_open(wd_transfer_t *);
static wi_boolean_t						wd_transfer_checksum_is_valid(wd_transfer_t *);
static wi_boolean_t						wd_transfer_file_is_unchanged(wd_transfer_t *);
static void								wd_transfer_close(wd_transfer_t *);
static void								wd_transfer_remove_created_file(wd_transfer_t *);
static uint32_t							wd_transfer_finish_upload(wd_transfer_t *);
static uint32_t							wd_transfer_download(wd_transfer_t *);
static uint32_t							wd_transfer_upload(wd_transfer_t *, wd_input_t *);


wi_mutable_array_t						*wd_transfers;

/* protects the order and the state of all transfers that are not running */
static wi_lock_t						*wd_transfers_update_queue_lock;
static wi_timer_t						*wd_transfers_timer;

static wi_runtime_id_t					wd_transfer_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				wd_transfer_runtime_class = {
	"wd_transfer_t",
	wd_transfer_dealloc,
	NULL,
	NULL,
	wd_transfer_description,
	NULL
};


void wd_transfers_init(void) {
	wd_transfer_runtime_id = wi_runtime_register_class(&wd_transfer_runtime_class);

	wd_transfers = wi_array_init(wi_mutable_array_alloc());

	wd_transfers_update_queue_lock = wi_lock_init(wi_lock_alloc());
	
	wd_transfers_timer = wi_timer_init_with_function(wi_timer_alloc(),
													 wd_transfers_expire,
													 WD_TRANSFERS_TIMER_INTERVAL,
													 true);
}



void wd_transfers_schedule(void) {
	wi_timer_schedule(wd_transfers_timer);
}



#pragma mark -

void wd_transfers_queue_download(wi_string_t *path, wi_file_offset_t offset) {
	wd_user_t			*user = wd_users_user_for_thread();
	wi_string_t			*realpath;
	wd_transfer_t		*transfer;
	wi_fs_stat_t		sb;
	
	realpath = wi_string_by_resolving_aliases_in_path(wd_files_real_path(path));
	
	if(!wi_fs_stat_path(realpath, &sb)) {
		wi_log_error(WI_STR("Could not open %@: %m"), realpath);
		wd_reply_error();

		return;
	}
	
	if(wd_transfers_queue_is_full(user)) {
		wd_reply(523, WI_STR("Queue Limit Exceeded"));
		
		return;
	}
	
	transfer				= wi_autorelease(wd_transfer_init_download_with_user(wd_transfer_alloc(), user));
	transfer->path			= wi_retain(path);
	transfer->realpath		= wi_retain(realpath);
	transfer->size			= sb.size;
	transfer->offset		= offset;
	transfer->transferred	= offset;
	
	wd_transfers_queue_transfer(transfer);
}



/* The name of a partial file is as good as that of the complete one, which it gets at the end */
wi_boolean_t wd_transfers_upload_path_is_valid(wi_string_t *path) {
	wi_string_t		*name;
	
	name = wi_string_last_path_component(path);
	
	if(wi_string_has_suffix(name, WI_STR("." WD_TRANSFERS_PARTIAL_EXTENSION)))
		name = wi_string_substring_to_index(name, wi_string_length(name) - strlen("." WD_TRANSFERS_PARTIAL_EXTENSION));
	
	return (wi_string_length(name) > 0 && wd_files_path_is_valid(name) && wd_files_name_can_be_created(name));
}



void wd_transfers_queue_upload(wi_string_t *path, wi_file_offset_t size, wi_string_t *checksum) {
	wd_user_t			*user = wd_users_user_for_thread();
	wi_string_t			*filepath, *realpath;
	wd_transfer_t		*transfer;
	wi_fs_stat_t		sb;
	wi_boolean_t		valid;
	
	filepath = realpath = wi_string_by_resolving_aliases_in_path(wd_files_real_path(path));
	
	if(!wi_string_has_suffix(realpath, WI_STR("." WD_TRANSFERS_PARTIAL_EXTENSION)))
		realpath = wi_string_by_appending_path_extension(realpath, WI_STR(WD_TRANSFERS_PARTIAL_EXTENSION));
	
	wd_transfers_end_abandoned_upload(user, realpath);
	
	/* only now, as the old transfer may have completed the file */
	if(wi_fs_stat_path(filepath, &sb)) {
		wd_reply(521, WI_STR("File or Directory Exists"));

		return;
	}
	
	if(wd_transfers_queue_is_full(user)) {
		wd_reply(523, WI_STR("Queue Limit Exceeded"));
		
		return;
	}
	
	transfer				= wi_autorelease(wd_transfer_init_upload_with_user(wd_transfer_alloc(), user));
	transfer->path			= wi_retain(path);
	transfer->realpath		= wi_retain(realpath);
	transfer->size			= size;
	transfer->checksum		= wi_retain(checksum);
	
	/* Later there is no way to tell the client which upload has failed, so find out now. The file does not stay
	   open while the transfer is queued, as there may be many. */
	if(!wd_transfer_open(transfer)) {
		wd_reply(500, WI_STR("Command Failed"));
		
		return;
	}
	
	valid = wd_transfer_checksum_is_valid(transfer);
	wd_transfer_close(transfer);
	
	if(!valid) {
		wd_reply(522, WI_STR("Checksum Mismatch"));
		
		return;
	}
	
	wd_transfers_queue_transfer(transfer);
}



/* Only the thread of the user adds transfers, so there can't be more of them later */
static wi_boolean_t wd_transfers_queue_is_full(wd_user_t *user) {
	wi_enumerator_t		*enumerator;
	wd_transfer_t		*transfer;
	wi_uinteger_t		count = 0;
	
	wi_array_rdlock(wd_transfers);
	
	enumerator = wi_array_data_enumerator(wd_transfers);
	
	while((transfer = wi_enumerator_next_data(enumerator))) {
		if(transfer->user == user)
			count++;
	}
	
	wi_array_unlock(wd_transfers);
	
	return (count >= WD_TRANSFERS_MAX_QUEUED);
}



static void wd_transfers_queue_transfer(wd_transfer_t *transfer) {
	wi_boolean_t		exists;
	
	wi_lock_lock(wd_transfers_update_queue_lock);
	wi_array_wrlock(wd_transfers);
	
	exists = (transfer->type == WD_TRANSFER_UPLOAD && wd_transfers_upload_exists(transfer));
	
	if(!exists)
		wi_mutable_array_add_data(wd_transfers, transfer);
	
	wi_array_unlock(wd_transfers);
	
	if(!exists)
		wd_transfers_update_queue();
	
	wi_lock_unlock(wd_transfers_update_queue_lock);
	
	if(exists) {
		wi_log_warn(WI_STR("Could not receive %@ from %@: Transfer exists"),
			transfer->path, wd_user_identifier(transfer->user));
		wd_reply(500, WI_STR("Command Failed"));
	}
}



/* Transfers that the client was told to start but did not would block the queue for others */
static void wd_transfers_expire(wi_timer_t *timer) {
	wd_transfer_t			*transfer;
	wi_time_interval_t		interval;
	wi_uinteger_t			i, count;
	wi_boolean_t			update = false;
	
	interval = wi_monotonic_time_interval();
	
	wi_lock_lock(wd_transfers_update_queue_lock);
	wi_array_wrlock(wd_transfers);
	
	count = wi_array_count(wd_transfers);
	
	for(i = count; i > 0; i--) {
		transfer = WI_ARRAY(wd_transfers, i - 1);
		
		if(wd_transfer_has_expired(transfer)) {
			wd_transfers_move_user_to_end_of_queue(transfer->user, interval);
			wd_transfer_send_end(transfer, 500);
			wi_mutable_array_remove_data_at_index(wd_transfers, i - 1);
			
			update = true;
		}
	}
	
	wi_array_unlock(wd_transfers);
	
	if(update)
		wd_transfers_update_queue();
	
	wi_lock_unlock(wd_transfers_update_queue_lock);
}



/* Otherwise a user who never starts its transfers would keep the place that it reserved. Must be called with the
   transfers locked. */
static void wd_transfers_move_user_to_end_of_queue(wd_user_t *user, wi_time_interval_t interval) {
	wi_enumerator_t		*enumerator;
	wd_transfer_t		*transfer;
	
	enumerator = wi_array_data_enumerator(wd_transfers);
	
	while((transfer = wi_enumerator_next_data(enumerator))) {
		if(transfer->user == user && wd_transfer_state(transfer) == WD_TRANSFER_QUEUED)
			transfer->queue_time = interval;
	}
}



void wd_transfers_remove_user(wd_user_t *user) {
	wd_transfer_t			*transfer;
	wi_boolean_t			update = false;
	wi_uinteger_t			i, count;
	wd_transfer_state_t		state;

	wi_lock_lock(wd_transfers_update_queue_lock);
	wi_array_wrlock(wd_transfers);
	
	count = wi_array_count(wd_transfers);
	
	for(i = 0; i < count; i++) {
		transfer = WI_ARRAY(wd_transfers, i);
		
		if(transfer->user == user) {
			state = wd_transfer_state(transfer);
			
			if(state == WD_TRANSFER_RUNNING) {
				wi_array_unlock(wd_transfers);
				
				wd_transfer_set_state(transfer, WD_TRANSFER_STOP);
				
				if(wi_condition_lock_lock_when_condition(transfer->state_lock, WD_TRANSFER_STOPPED, 1.0))
					wi_condition_lock_unlock(transfer->state_lock);
				
				wi_array_wrlock(wd_transfers);
			}
			else if(state == WD_TRANSFER_QUEUED || state == WD_TRANSFER_WAITING) {
				wi_mutable_array_remove_data_at_index(wd_transfers, i);

				count--;
				i--;
				update = true;
			}
		}
	}
	
	wi_array_unlock(wd_transfers);
	
	if(update)
		wd_transfers_update_queue();

	wi_lock_unlock(wd_transfers_update_queue_lock);
}



/* Only one connection gets a transfer, and only from the address of the user who asked for it, or for IPv6 from the
   same network, as the address may have changed since the login */
wd_transfer_t * wd_transfers_claim_transfer(wi_string_t *hash, wi_socket_t *socket) {
	wi_enumerator_t		*enumerator;
	wd_transfer_t		*transfer, *claimed_transfer = NULL;

	wi_lock_lock(wd_transfers_update_queue_lock);
	wi_array_rdlock(wd_transfers);
	
	enumerator = wi_array_data_enumerator(wd_transfers);
	
	while((transfer = wi_enumerator_next_data(enumerator))) {
		if(wd_transfer_can_be_claimed(transfer, hash, socket))
			claimed_transfer = wi_autorelease(wi_retain(transfer));
	}
	
	if(claimed_transfer)
		wd_transfer_begin(claimed_transfer, socket);

	wi_array_unlock(wd_transfers);
	wi_lock_unlock(wd_transfers_update_queue_lock);

	return claimed_transfer;
}



#pragma mark -

static void wd_transfers_update_queue(void) {
	wi_mutable_set_t		*users;
	wi_mutable_array_t		*sorted_users, *transfers_queue, *failed_transfers;
	wd_transfer_t			*transfer;
	wd_message_t			*message;
	wd_user_t				*user;
	wd_account_t			*account;
	wd_transfer_state_t		state;
	wi_uinteger_t			position;
	wi_uinteger_t			i, count;
	wi_uinteger_t			total_downloads, total_uploads, active_downloads, active_uploads;
	wi_boolean_t			queue, queued, opened;
	
	wi_array_wrlock(wd_transfers);
	
	total_downloads		= wd_settings->totaldownloads;
	total_uploads		= wd_settings->totaluploads;
	active_downloads	= 0;
	active_uploads		= 0;
	
	failed_transfers	= wi_array_init(wi_mutable_array_alloc());

	users				= wi_set_init(wi_mutable_set_alloc());
	count				= wi_array_count(wd_transfers);
	
	for(i = 0; i < count; i++) {
		transfer = WI_ARRAY(wd_transfers, i);
		
		if(wd_transfer_state(transfer) == WD_TRANSFER_QUEUED) {
			wi_mutable_array_add_data(wd_user_transfers_queue(transfer->user), transfer);
			wi_mutable_set_add_data(users, transfer->user);
		}
		
		wd_user_clear_downloads(transfer->user);
		wd_user_clear_uploads(transfer->user);
	}
	
	for(i = 0; i < count; i++) {
		transfer = WI_ARRAY(wd_transfers, i);
		
		state = wd_transfer_state(transfer);
		
		if(state == WD_TRANSFER_WAITING || state == WD_TRANSFER_RUNNING) {
			if(transfer->type == WD_TRANSFER_DOWNLOAD) {
				active_downloads++;
				wd_user_increase_downloads(transfer->user);
			} else {
				active_uploads++;
				wd_user_increase_uploads(transfer->user);
			}
		}
	}

	count = wi_set_count(users);
	
	if(count > 0) {
		sorted_users = wi_autorelease(wi_mutable_copy(wi_set_all_data(users)));
		
		wi_mutable_array_sort(sorted_users, wd_transfers_compare_user);
		
		position = 1;
		
		while(count > 0) {
			for(i = 0; i < count; i++) {
				user = WI_ARRAY(sorted_users, i);
				transfers_queue = wd_user_transfers_queue(user);
				transfer = WI_ARRAY(transfers_queue, 0);
				
				account = wd_user_account(user);
				
				if(transfer->type == WD_TRANSFER_DOWNLOAD) {
					queue = (wd_transfers_limit_is_reached(active_downloads, total_downloads) ||
							 wd_transfers_limit_is_reached(wd_user_downloads(user), wd_transfers_limit(wd_settings->clientdownloads, account->download_limit)));
				} else {
					queue = (wd_transfers_limit_is_reached(active_uploads, total_uploads) ||
							 wd_transfers_limit_is_reached(wd_user_uploads(user), wd_transfers_limit(wd_settings->clientuploads, account->upload_limit)));
				}
				
				if(queue) {
					if(transfer->queue != position) {
						transfer->queue = position;
						
						message = wd_message_with_number(401);
						wd_message_add_string(message, transfer->path);
						wd_message_add_field(message, WI_STR("%u"), transfer->queue);
						wd_transfer_send_message(transfer, message);
					}

					position++;
				} else {
					queued = (transfer->queue > 0);
					transfer->queue = 0;
					transfer->waiting_time = wi_monotonic_time_interval();
					
					wd_transfer_set_state(transfer, WD_TRANSFER_WAITING);
					
					opened = wd_transfer_open(transfer);
					
					/* the partial file may be another one than when the upload was queued */
					if(opened && transfer->type == WD_TRANSFER_UPLOAD)
						opened = (!wd_transfers_upload_exists(transfer) && wd_transfer_checksum_is_valid(transfer));
					
					/* An error only belongs to a file as the direct reply to its request. After a time in the queue,
					   clients of Wired 1.1 learn which download has failed if it starts and ends without data. An
					   upload can't fail this way: clients take it for finished once they have sent everything. */
					if(opened || (queued && transfer->type == WD_TRANSFER_DOWNLOAD && !wd_transfer_has_end_message(transfer))) {
						if(transfer->type == WD_TRANSFER_DOWNLOAD) {
							active_downloads++;
							wd_user_increase_downloads(user);
						} else {
							active_uploads++;
							wd_user_increase_uploads(user);
						}
						
						message = wd_message_with_number(400);
						wd_message_add_string(message, transfer->path);
						wd_message_add_field(message, WI_STR("%llu"), transfer->offset);
						wd_message_add_string(message, transfer->hash);
						wd_transfer_send_message(transfer, message);
					} else {
						wd_transfer_remove_created_file(transfer);
						wd_transfer_send_failure(transfer, queued);
						
						wi_mutable_array_add_data(failed_transfers, transfer);
					}
				}
				
				wi_mutable_array_remove_data_at_index(transfers_queue, 0);
				
				if(wi_array_count(transfers_queue) == 0) {
					wi_mutable_array_remove_data_at_index(sorted_users, i);
					
					i--;
					count--;
				}
			}
		}
	}
	
	wi_mutable_array_remove_data_in_array(wd_transfers, failed_transfers);
	wi_array_unlock(wd_transfers);
	
	wi_release(users);
	wi_release(failed_transfers);
}



/* The lower one of two limits, where 0 means none */
static wi_uinteger_t wd_transfers_limit(wi_uinteger_t limit1, wi_uinteger_t limit2) {
	if(limit1 == 0 || limit2 == 0)
		return WI_MAX(limit1, limit2);
	
	return WI_MIN(limit1, limit2);
}



/* The part of a limit for each of the transfers; it must not become 0, which means none */
static wi_uinteger_t wd_transfers_share(wi_uinteger_t limit, wi_uinteger_t count) {
	return (limit > 0) ? WI_MAX(limit / WI_MAX(count, 1), 1) : 0;
}



/* The same file may have several names, for example in upper and lower case. Must be called with the transfers locked. */
/* After its connection was cut, a client resumes an upload at once, but the old transfer may still have data to write.
   Two threads must never write to a file, so the old one has to be gone before the new one starts. */
static void wd_transfers_end_abandoned_upload(wd_user_t *user, wi_string_t *realpath) {
	wi_time_interval_t		interval;
	struct stat				sb;
	wi_boolean_t			abandoned;
	
	if(stat(wi_string_cstring(realpath), &sb) < 0)
		return;
	
	interval = wi_monotonic_time_interval();
	
	/* the request can arrive before the end of the old connection does */
	while(wd_transfers_stop_abandoned_upload(user, sb.st_dev, sb.st_ino, &abandoned) &&
		  wi_monotonic_time_interval() - interval < (abandoned ? WD_TRANSFERS_END_TIMEOUT : WD_TRANSFERS_ABANDON_TIMEOUT))
		wi_thread_sleep(0.01);
}



/* Returns false if there is none (any longer) */
/* Returns false if the account has no upload to the file. Sets the last argument if there is one that is about to end. */
static wi_boolean_t wd_transfers_stop_abandoned_upload(wd_user_t *user, uint64_t device, uint64_t inode, wi_boolean_t *abandoned) {
	wi_enumerator_t		*enumerator;
	wd_transfer_t		*transfer;
	wd_transfer_state_t	state;
	wi_boolean_t		result = false;
	
	*abandoned = false;
	
	/* transfers get their sockets and states with this lock held, and leave the array before the socket is closed */
	wi_lock_lock(wd_transfers_update_queue_lock);
	wi_array_rdlock(wd_transfers);
	
	enumerator = wi_array_data_enumerator(wd_transfers);
	
	while(!*abandoned && (transfer = wi_enumerator_next_data(enumerator))) {
		if(transfer->type != WD_TRANSFER_UPLOAD || transfer->device != device || transfer->inode != inode ||
		   !wi_is_equal(wd_user_login(transfer->user), wd_user_login(user)))
			continue;
		
		result = true;
		state = wd_transfer_state(transfer);
		
		if(state == WD_TRANSFER_RUNNING &&
		   (!wd_transfers_user_is_connected(transfer->user) || wd_transfers_socket_is_disconnected(transfer->socket))) {
			wd_transfer_set_state(transfer, WD_TRANSFER_STOP);
			shutdown(wi_socket_descriptor(transfer->socket), SHUT_RDWR);
			
			*abandoned = true;
		}
		else if(state == WD_TRANSFER_STOP || state == WD_TRANSFER_STOPPED) {
			*abandoned = true;
		}
		else if(state == WD_TRANSFER_QUEUED || state == WD_TRANSFER_WAITING) {
			/* the thread of the user removes it */
			*abandoned = !wd_transfers_user_is_connected(transfer->user);
		}
	}
	
	wi_array_unlock(wd_transfers);
	wi_lock_unlock(wd_transfers_update_queue_lock);
	
	return result;
}



static wi_boolean_t wd_transfers_user_is_connected(wd_user_t *user) {
	return (wd_user_state(user) == WD_USER_LOGGED_IN && !wd_transfers_socket_is_disconnected(wd_user_socket(user)));
}



/* Also if there is data left to read */
static wi_boolean_t wd_transfers_socket_is_disconnected(wi_socket_t *socket) {
	struct pollfd	pollfd;
	
	pollfd.fd		= wi_socket_descriptor(socket);
	pollfd.events	= POLLIN;
	pollfd.revents	= 0;
	
#ifdef POLLRDHUP
	pollfd.events	|= POLLRDHUP;
#endif
	
	if(poll(&pollfd, 1, 0) <= 0)
		return false;
	
#ifdef POLLRDHUP
	if(pollfd.revents & POLLRDHUP)
		return true;
#endif
	
	return ((pollfd.revents & (POLLHUP | POLLERR)) != 0);
}



static wi_boolean_t wd_transfers_upload_exists(wd_transfer_t *transfer) {
	wi_enumerator_t		*enumerator;
	wd_transfer_t		*other_transfer;
	
	enumerator = wi_array_data_enumerator(wd_transfers);
	
	while((other_transfer = wi_enumerator_next_data(enumerator))) {
		if(other_transfer != transfer && other_transfer->type == WD_TRANSFER_UPLOAD &&
		   other_transfer->device == transfer->device && other_transfer->inode == transfer->inode)
			return true;
	}
	
	return false;
}



static wi_boolean_t wd_transfers_limit_is_reached(wi_uinteger_t count, wi_uinteger_t limit) {
	return (limit > 0 && count >= limit);
}



static wi_integer_t wd_transfers_compare_user(wi_runtime_instance_t *instance1, wi_runtime_instance_t *instance2) {
	wd_user_t			*user1 = instance1;
	wd_user_t			*user2 = instance2;
	wd_transfer_t		*transfer1, *transfer2;
	
	transfer1 = WI_ARRAY(wd_user_transfers_queue(user1), 0);
	transfer2 = WI_ARRAY(wd_user_transfers_queue(user2), 0);
	
	if(transfer1->queue_time > transfer2->queue_time)
		return 1;
	else if(transfer2->queue_time > transfer1->queue_time)
		return -1;
	
	return 0;
}



#pragma mark -

wd_transfer_t * wd_transfer_alloc(void) {
	return wi_runtime_create_instance(wd_transfer_runtime_id, sizeof(wd_transfer_t));
}



static wd_transfer_t * wd_transfer_init_with_user(wd_transfer_t *transfer, wd_user_t *user) {
	transfer->state			= WD_TRANSFER_QUEUED;
	transfer->queue_time	= wi_monotonic_time_interval();
	transfer->user			= wi_retain(user);
	transfer->hash			= wi_retain(wi_data_sha1(wi_data_with_random_bytes(1024)));
	transfer->state_lock	= wi_condition_lock_init_with_condition(wi_condition_lock_alloc(), transfer->state);
	transfer->fd			= -1;
	
	/* only transfers of the command that this thread executes are created */
	transfer->tag			= wi_retain(wd_command_tag());

	return transfer;
}



static wd_transfer_t * wd_transfer_init_download_with_user(wd_transfer_t *transfer, wd_user_t *user) {
	transfer				= wd_transfer_init_with_user(transfer, user);
	transfer->type			= WD_TRANSFER_DOWNLOAD;
	
	return transfer;
}



static wd_transfer_t * wd_transfer_init_upload_with_user(wd_transfer_t *transfer, wd_user_t *user) {
	transfer				= wd_transfer_init_with_user(transfer, user);
	transfer->type			= WD_TRANSFER_UPLOAD;
	
	return transfer;
}



/* One that needs no place in the queue. Whoever creates it opens the file. */
wd_transfer_t * wd_transfer_for_picture(wd_user_t *user, wd_transfer_type_t type, uint64_t number, wi_string_t *name, wi_string_t *realpath, wi_file_offset_t size) {
	wd_transfer_t	*transfer;
	
	transfer				= wd_transfer_init_with_user(wd_transfer_alloc(), user);
	transfer->type			= type;
	transfer->picture		= number;
	transfer->path			= wi_retain(name);
	transfer->realpath		= wi_retain(realpath);
	transfer->size			= size;
	transfer->waiting_time	= wi_monotonic_time_interval();
	
	wd_transfer_set_state(transfer, WD_TRANSFER_WAITING);
	
	return wi_autorelease(transfer);
}



static void wd_transfer_dealloc(wi_runtime_instance_t *instance) {
	wd_transfer_t		*transfer = instance;

	wi_release(transfer->socket);
	wi_release(transfer->user);
	wi_release(transfer->hash);
	wi_release(transfer->tag);

	wi_release(transfer->path);
	wi_release(transfer->realpath);
	wi_release(transfer->checksum);

	wi_release(transfer->state_lock);

	wd_transfer_close(transfer);
}



static wi_string_t * wd_transfer_description(wi_runtime_instance_t *instance) {
	wd_transfer_t		*transfer = instance;
	
	return wi_string_with_format(WI_STR("<%@ %p>{path = %@, user = %@}"),
		wi_runtime_class_name(transfer),
		transfer,
		transfer->path,
		transfer->user);
}



#pragma mark -

static void wd_transfer_set_state(wd_transfer_t *transfer, wd_transfer_state_t state) {
	wi_condition_lock_lock(transfer->state_lock);
	transfer->state = state;
	wi_condition_lock_unlock_with_condition(transfer->state_lock, transfer->state);
}



wd_transfer_state_t wd_transfer_state(wd_transfer_t *transfer) {
	wd_transfer_state_t		state;
	
	wi_condition_lock_lock(transfer->state_lock);
	state = transfer->state;
	wi_condition_lock_unlock(transfer->state_lock);
	
	return state;
}



wi_boolean_t wd_transfer_can_be_claimed(wd_transfer_t *transfer, wi_string_t *hash, wi_socket_t *socket) {
	return (wi_string_length(hash) == wi_string_length(transfer->hash) &&
			CRYPTO_memcmp(wi_string_cstring(hash), wi_string_cstring(transfer->hash), wi_string_length(hash)) == 0 &&
			wd_transfer_state(transfer) == WD_TRANSFER_WAITING && !wd_transfer_has_expired(transfer) &&
			wi_is_equal(wd_connections_client_for_ip(wi_address_string(wi_socket_address(socket))),
						wd_connections_client_for_ip(wd_user_ip(transfer->user))));
}



/* Whether the client has not connected in time */
wi_boolean_t wd_transfer_has_expired(wd_transfer_t *transfer) {
	return (wd_transfer_state(transfer) == WD_TRANSFER_WAITING &&
			wi_monotonic_time_interval() - transfer->waiting_time > WD_TRANSFERS_WAITING_INTERVAL);
}



void wd_transfer_begin(wd_transfer_t *transfer, wi_socket_t *socket) {
	transfer->socket = wi_retain(socket);
	wd_transfer_set_state(transfer, WD_TRANSFER_RUNNING);
}



/* Without waiting for its thread */
void wd_transfer_stop(wd_transfer_t *transfer) {
	wd_transfer_set_state(transfer, WD_TRANSFER_STOP);
}



static uint32_t wd_transfer_speed(ssize_t bytes, wi_time_interval_t interval) {
	double		speed;
	
	speed = (interval > 0.0) ? bytes / interval : bytes;
	
	return (speed < UINT32_MAX) ? speed : UINT32_MAX;
}



/* Waits until the bytes sent or received since then are within the limits, which may change meanwhile */
static void wd_transfer_limit_speed(wd_transfer_t *transfer, ssize_t bytes, wi_time_interval_t then) {
	wi_pool_t		*pool;
	wd_account_t	*account;
	wi_uinteger_t	limit;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	while(wd_transfer_state(transfer) == WD_TRANSFER_RUNNING) {
		account = wd_user_account(transfer->user);
		
		if(transfer->type == WD_TRANSFER_DOWNLOAD)
			limit = wd_transfers_limit(account->download_speed, wd_transfers_share(wd_settings->totaldownloadspeed, wd_current_downloads));
		else
			limit = wd_transfers_limit(account->upload_speed, wd_transfers_share(wd_settings->totaluploadspeed, wd_current_uploads));
		
		transfer->speed = wd_transfer_speed(bytes, wi_monotonic_time_interval() - then);
		
		if(limit == 0 || transfer->speed <= limit)
			break;
		
		wi_thread_sleep(0.01);
		wi_pool_drain(pool);
	}
	
	wi_release(pool);
}



#pragma mark -

static void wd_transfer_send_message(wd_transfer_t *transfer, wd_message_t *message) {
	if(transfer->tag)
		wd_message_add_attribute(message, WD_FEATURE_TRANSFERS, WI_STR("tag=%@"), transfer->tag);
	
	wd_sreply_message(transfer->user, message);
}



/* Whether the client is told how a transfer has ended. Wired 1.1 has nothing for this. */
static wi_boolean_t wd_transfer_has_end_message(wd_transfer_t *transfer) {
	return ((wd_user_features(transfer->user) & WD_FEATURE_TRANSFERS) != 0);
}



/* For each transfer that the client was told about, once. The code is 0 or that of an error. */
static void wd_transfer_send_end(wd_transfer_t *transfer, uint32_t code) {
	wd_message_t	*message;
	
	if(!wd_transfer_has_end_message(transfer))
		return;
	
	message = wd_message_with_number(405);
	wd_message_add_string(message, transfer->path);
	wd_message_add_field(message, WI_STR("%u"), transfer->type == WD_TRANSFER_UPLOAD);
	wd_message_add_field(message, WI_STR("%u"), code);
	wd_transfer_send_message(transfer, message);
}



/* A transfer that was not queued fails while its command is still executed, by the same thread */
static void wd_transfer_send_failure(wd_transfer_t *transfer, wi_boolean_t queued) {
	if(queued && wd_transfer_has_end_message(transfer))
		wd_transfer_send_end(transfer, 500);
	else if(queued || !wd_command_fail(500))
		wd_sreply(transfer->user, 500, WI_STR("Command Failed"));
}



#pragma mark -

/* The input may already hold the beginning of an upload */
void wd_transfer_loop(wd_transfer_t *transfer, wd_input_t *input) {
	uint32_t	code;
	
	code = wd_transfer_run(transfer, input);

	wi_lock_lock(wd_transfers_update_queue_lock);

	wi_array_wrlock(wd_transfers);
	wi_mutable_array_remove_data(wd_transfers, transfer);
	wi_array_unlock(wd_transfers);
	
	/* only now, so that the client can request the same file again at once */
	wd_transfer_send_end(transfer, code);

	wd_transfers_update_queue();

	wi_lock_unlock(wd_transfers_update_queue_lock);
}



/* Returns 0 if everything was transferred, or an error */
uint32_t wd_transfer_run(wd_transfer_t *transfer, wd_input_t *input) {
	if(transfer->fd < 0) {
		wd_transfer_set_state(transfer, WD_TRANSFER_STOPPED);
		
		return 500;
	}
	
	return (transfer->type == WD_TRANSFER_DOWNLOAD) ? wd_transfer_download(transfer) : wd_transfer_upload(transfer, input);
}



/* Opening a pipe would block, and a device is nothing to transfer */
static wi_boolean_t wd_transfer_open(wd_transfer_t *transfer) {
	struct stat		sb;
	int				flags;
	wi_boolean_t	created = false;
	
	flags = (transfer->type == WD_TRANSFER_DOWNLOAD) ? O_RDONLY : O_WRONLY | O_APPEND | O_CREAT;
	flags |= O_NONBLOCK | O_CLOEXEC;
	
	if(transfer->type == WD_TRANSFER_UPLOAD) {
		transfer->fd = open(wi_string_cstring(transfer->realpath), flags | O_EXCL, 0666);
		created = (transfer->fd >= 0);
	}
	
	if(!created)
		transfer->fd = open(wi_string_cstring(transfer->realpath), flags, 0666);
	
	if(transfer->fd < 0 || fstat(transfer->fd, &sb) < 0) {
		wi_log_error(WI_STR("Could not open %@: %s"),
			transfer->realpath, strerror(errno));

		return false;
	}
	
	if(!S_ISREG(sb.st_mode)) {
		wi_log_error(WI_STR("Could not open %@: Not a regular file"), transfer->realpath);
		
		wd_transfer_close(transfer);
		
		return false;
	}
	
	/* an upload continues where the file ends */
	if(transfer->type == WD_TRANSFER_UPLOAD) {
		/* an upload that was queued is opened again */
		transfer->created		= (created || (transfer->created &&
									transfer->device == (uint64_t) sb.st_dev && transfer->inode == (uint64_t) sb.st_ino));
		transfer->device		= sb.st_dev;
		transfer->inode			= sb.st_ino;
		transfer->offset		= sb.st_size;
		transfer->transferred	= sb.st_size;
	}
	
	return true;
}



static wi_boolean_t wd_transfer_checksum_is_valid(wd_transfer_t *transfer) {
	return (transfer->offset < WD_FILES_CHECKSUM_SIZE ||
			wi_is_equal(wi_fs_sha1_for_path(transfer->realpath, WD_FILES_CHECKSUM_SIZE), transfer->checksum));
}



/* Whether the path still leads to the file that was opened for the upload */
static wi_boolean_t wd_transfer_file_is_unchanged(wd_transfer_t *transfer) {
	struct stat		sb;
	
	return (stat(wi_string_cstring(transfer->realpath), &sb) == 0 &&
			(uint64_t) sb.st_dev == transfer->device && (uint64_t) sb.st_ino == transfer->inode);
}



static void wd_transfer_close(wd_transfer_t *transfer) {
	if(transfer->fd >= 0)
		close(transfer->fd);
	
	transfer->fd = -1;
}



/* A refused upload must leave nothing behind, but a file that was there before or that others use has to stay. Must be
   called with the transfers locked. */
static void wd_transfer_remove_created_file(wd_transfer_t *transfer) {
	struct stat		sb;
	
	if(transfer->created && !wd_transfers_upload_exists(transfer) && wd_transfer_file_is_unchanged(transfer) &&
	   stat(wi_string_cstring(transfer->realpath), &sb) == 0 && sb.st_size == 0)
		unlink(wi_string_cstring(transfer->realpath));
}



/* Returns 0 if everything was sent, or an error */
static uint32_t wd_transfer_download(wd_transfer_t *transfer) {
	wi_pool_t				*pool;
	char					buffer[WD_TRANSFER_BUFFER_SIZE];
	wi_time_interval_t		timeout, interval, speedinterval, statusinterval;
	wi_socket_state_t		state;
	ssize_t					bytes, speedbytes, statsbytes;
	int						result;

	pool = wi_pool_init(wi_pool_alloc());
	
	/* start download */
	wi_log_info(WI_STR("Sending \"%@\" to %@"),
		transfer->path,
		wd_user_identifier(transfer->user));
	
	wi_socket_set_direction(transfer->socket, WI_SOCKET_WRITE);
	
	speedinterval = statusinterval = wi_monotonic_time_interval();
	speedbytes = statsbytes = 0;

	/* seek to offset */
	lseek(transfer->fd, transfer->offset, SEEK_SET);

	/* update status */
	wi_lock_lock(wd_status_lock);
	wd_current_downloads++;
	wd_total_downloads++;
	wd_write_status(true);
	wi_lock_unlock(wd_status_lock);

	while(wd_transfer_state(transfer) == WD_TRANSFER_RUNNING && transfer->transferred < transfer->size) {
		/* read data */
		bytes = read(transfer->fd, buffer, sizeof(buffer));

		if(bytes <= 0) {
			if(bytes < 0) {
				wi_log_error(WI_STR("Could not read download from %@: %s"),
					transfer->realpath, strerror(errno));
			}
			
			break;
		}

		/* wait to write */
		timeout = 0.0;
		
		do {
			state = wi_socket_wait(transfer->socket, 0.1);
			
			if(state == WI_SOCKET_TIMEOUT) {
				timeout += 0.1;
				
				if(timeout >= 30.0)
					break;
			}
		} while(state == WI_SOCKET_TIMEOUT && wd_transfer_state(transfer) == WD_TRANSFER_RUNNING);

		if(state == WI_SOCKET_ERROR) {
			wi_log_error(WI_STR("Could not wait for download to %@: %m"),
				wd_user_ip(transfer->user));

			break;
		}
		
		if(timeout >= 30.0) {
			wi_log_error(WI_STR("Timed out waiting to write download to %@"),
				wd_user_ip(transfer->user));
			
			break;
		}
		
		/* stopped while waiting, so reading or writing now would block */
		if(state != WI_SOCKET_READY)
			break;
		
		if((wi_file_offset_t) bytes > transfer->size - transfer->transferred)
			bytes = transfer->size - transfer->transferred;

		/* write data */
		result = wi_socket_write_buffer(transfer->socket, 30.0, buffer, bytes);
		
		if(result <= 0) {
			if(result < 0) {
				wi_log_error(WI_STR("Could not write download to %@: %m"),
					wd_user_ip(transfer->user));
			}
			
			break;
		}
		
		/* update counters */
		interval = wi_monotonic_time_interval();
		transfer->transferred += bytes;
		speedbytes += bytes;
		statsbytes += bytes;

		wd_transfer_limit_speed(transfer, speedbytes, speedinterval);
		
		if(interval - speedinterval > 30.0) {
			speedbytes = 0;
			speedinterval = interval;
		}

		/* update status */
		if(interval - statusinterval > wd_current_downloads) {
			wi_lock_lock(wd_status_lock);
			wd_downloads_traffic += statsbytes;
			wd_write_status(false);
			wi_lock_unlock(wd_status_lock);

			statsbytes = 0;
			statusinterval = interval;
		}
		
		wi_pool_drain(pool);
	}

	wi_log_info(WI_STR("Sent %@/%@ (%llu/%llu bytes) of \"%@\" to %@"),
		wd_files_string_for_bytes(transfer->transferred - transfer->offset),
		wd_files_string_for_bytes(transfer->size - transfer->offset),
		transfer->transferred - transfer->offset,
		transfer->size - transfer->offset,
		transfer->path,
		wd_user_identifier(transfer->user));
	
	/* update status */
	wd_transfer_set_state(transfer, WD_TRANSFER_STOPPED);

	wi_lock_lock(wd_status_lock);
	wd_current_downloads--;
	wd_downloads_traffic += statsbytes;
	wd_write_status(true);
	wi_lock_unlock(wd_status_lock);

	wi_release(pool);
	
	return (transfer->transferred == transfer->size) ? 0 : 500;
}



/* Returns 0 if everything was received and the file has its final name, or an error */
static uint32_t wd_transfer_upload(wd_transfer_t *transfer, wd_input_t *input) {
	wi_pool_t				*pool;
	char					buffer[WD_TRANSFER_BUFFER_SIZE];
	wi_time_interval_t		timeout, interval, speedinterval, statusinterval, waitinterval, waited = 0.0;
	wi_socket_state_t		state;
	ssize_t					speedbytes, statsbytes;
	int						bytes;
	uint32_t				code = 500;

	pool = wi_pool_init(wi_pool_alloc());

	/* start upload */
	wi_log_info(WI_STR("Receiving \"%@\" from %@"),
		transfer->path,
		wd_user_identifier(transfer->user));
	
	wi_socket_set_direction(transfer->socket, WI_SOCKET_READ);

	speedinterval = statusinterval = wi_monotonic_time_interval();
	speedbytes = statsbytes = 0;

	/* update status */
	wi_lock_lock(wd_status_lock);
	wd_current_uploads++;
	wd_total_uploads++;
	wd_write_status(true);
	wi_lock_unlock(wd_status_lock);

	while(wd_transfer_state(transfer) == WD_TRANSFER_RUNNING && transfer->transferred < transfer->size) {
		/* wait to read */
		timeout = 0.0;
		waitinterval = wi_monotonic_time_interval();
		
		do {
			state = wd_input_has_data(input) ? WI_SOCKET_READY : wi_socket_wait(transfer->socket, 0.1);
			
			if(state == WI_SOCKET_TIMEOUT) {
				timeout += 0.1;
				
				if(timeout >= 30.0)
					break;
			}
		} while(state == WI_SOCKET_TIMEOUT && wd_transfer_state(transfer) == WD_TRANSFER_RUNNING);
		
		if(state == WI_SOCKET_ERROR) {
			wi_log_error(WI_STR("Could not wait for upload from %@: %m"),
				wd_user_ip(transfer->user));

			break;
		}
		
		if(timeout >= 30.0) {
			wi_log_error(WI_STR("Timed out waiting to read upload from %@"),
				wd_user_ip(transfer->user));
			
			break;
		}
		
		/* stopped while waiting, so reading or writing now would block */
		if(state != WI_SOCKET_READY)
			break;

		/* read data */
		bytes = wd_input_read_buffer(input, 30.0, buffer, sizeof(buffer));
		
		if(bytes <= 0) {
			if(bytes < 0) {
				wi_log_error(WI_STR("Could not read upload from %@: %m"),
					wd_user_ip(transfer->user));
			}
			
			break;
		}
		
		/* how long the server itself has slept because of a limit is not the fault of the client */
		waited += wi_monotonic_time_interval() - waitinterval;
		
		if(transfer->picture > 0 && waited > WD_TRANSFER_PICTURE_TIME(transfer->size)) {
			wi_log_info(WI_STR("Stopped the upload of a picture from %@, which was too slow"),
				wd_user_ip(transfer->user));
			
			break;
		}
		
		if((wi_file_offset_t) bytes > transfer->size - transfer->transferred)
			bytes = transfer->size - transfer->transferred;

		/* write data */
		if(!wd_storage_write_descriptor(transfer->fd, buffer, bytes)) {
			wi_log_error(WI_STR("Could not write upload to %@: %s"),
				transfer->realpath, strerror(errno));
			
			break;
		}

		/* update counters */
		interval = wi_monotonic_time_interval();
		transfer->transferred += bytes;
		speedbytes += bytes;
		statsbytes += bytes;

		wd_transfer_limit_speed(transfer, speedbytes, speedinterval);
		
		if(interval - speedinterval > 30.0) {
			speedbytes = 0;
			speedinterval = interval;
		}

		/* update status */
		if(interval - statusinterval > wd_current_uploads) {
			wi_lock_lock(wd_status_lock);
			wd_uploads_traffic += statsbytes;
			wd_write_status(false);
			wi_lock_unlock(wd_status_lock);

			statsbytes = 0;
			statusinterval = interval;
		}
		
		wi_pool_drain(pool);
	}

	wi_log_info(WI_STR("Received %@/%@ (%llu/%llu bytes) of \"%@\" from %@"),
		wd_files_string_for_bytes(transfer->transferred - transfer->offset),
		wd_files_string_for_bytes(transfer->size - transfer->offset),
		transfer->transferred - transfer->offset,
		transfer->size - transfer->offset,
		transfer->path,
		wd_user_identifier(transfer->user));

	/* update status */
	wd_transfer_set_state(transfer, WD_TRANSFER_STOPPED);
	
	wi_lock_lock(wd_status_lock);
	wd_current_uploads--;
	wd_uploads_traffic += statsbytes;
	wd_write_status(true);
	wi_lock_unlock(wd_status_lock);

	if(transfer->transferred == transfer->size)
		code = (transfer->picture > 0) ? 0 : wd_transfer_finish_upload(transfer);
	
	if(transfer->picture == 0 && (code == 0 || transfer->transferred > transfer->offset))
		wd_events_add_upload(transfer->user, transfer->path, transfer->transferred, code == 0);

	wi_release(pool);
	
	return code;
}



/* The name may have been taken meanwhile, and an upload must not replace anything. Protocol 1.1 has no way to tell
   the client: an error here would look like the reply to whatever it has requested last. Returns 0 or an error. */
static uint32_t wd_transfer_finish_upload(wd_transfer_t *transfer) {
	wi_string_t		*path;
	uint32_t		code;
	
	path = wi_string_by_deleting_path_extension(transfer->realpath);
	
	if(!wd_transfer_file_is_unchanged(transfer)) {
		wi_log_warn(WI_STR("Could not move %@ to %@: The file was deleted or replaced during the upload"),
			transfer->realpath, path);
		
		return 500;
	}
	
	if(wi_fs_rename_path_without_replacing(transfer->realpath, path)) {
		path = wi_string_by_appending_path_extension(transfer->path, WI_STR(WD_TRANSFERS_PARTIAL_EXTENSION));

		wd_files_move_comment(path, transfer->path);
		wd_newfiles_add(transfer->path);
		
		return 0;
	}
	
	code = (wi_error_code() == EEXIST) ? 521 : 500;
	
	wi_log_warn(WI_STR("Could not move %@ to %@: %m"),
		transfer->realpath, path);
	
	return code;
}
