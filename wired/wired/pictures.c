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

#include <sys/param.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <wired/wired.h>

#include "attachments.h"
#include "boards.h"
#include "history.h"
#include "main.h"
#include "news.h"
#include "pictureheaders.h"
#include "pictures.h"
#include "ratelimits.h"
#include "rights.h"
#include "server.h"
#include "settings.h"
#include "storage.h"
#include "text.h"

/* Pictures are files with their number as the name, in a folder that only the server can read. The database knows those of
   stored entries. All others are only known here, so nothing on the disk tells who has sent them to whom. Their files have
   another name, by which they are found and deleted when the server starts again.
   
   A file that should be known to the database but isn't may belong to a newer one, in whose place an older copy was put. Such
   files are never deleted, but moved to a folder beside this one, and back if a database knows them again. */

/* in the folder, so that no other one is taken for it */
#define WD_PICTURES_MARK				".wired-pictures"

/* after the number of a picture that the database doesn't know yet, and after the folder for those that it doesn't know */
#define WD_PICTURES_NEW_SUFFIX			".new"
#define WD_PICTURES_OLD_SUFFIX			".old"

/* seconds until a picture must be used, and for which one is kept that no stored entry has */
#define WD_PICTURES_UNUSED_TIME			600.0
#define WD_PICTURES_KEEP_TIME			86400.0

/* between searches for what has to be deleted, and for files that somebody else has deleted */
#define WD_PICTURES_CLEAN_UP_INTERVAL	60.0
#define WD_PICTURES_SEARCH_INTERVAL		3600.0

/* transfers in each direction that an account, or the address of a guest, can have at the same time */
#define WD_PICTURES_MAX_TRANSFERS		4

/* pictures of one of them that are in no message yet, and the part of the space that these may take: together, and those of
   one */
#define WD_PICTURES_MAX_UNUSED			16
#define WD_PICTURES_UNUSED_SPACE(space)	((space) / 2)
#define WD_PICTURES_SENDER_SPACE(space)	((space) / 8)

/* bytes of the disk that pictures leave to everything else */
#define WD_PICTURES_FREE_SPACE			100000000

/* rows that are read from the database at the same time */
#define WD_PICTURES_BATCH				100

/* in place of the identity of a sender */
#define WD_PICTURES_GUESTS				"guests"


enum _wd_picture_state {
	WD_PICTURE_UPLOADING				= 0,
	WD_PICTURE_READY,
	
	/* belongs to a command that is still executed */
	WD_PICTURE_TAKEN,
	
	/* in a message that was not stored */
	WD_PICTURE_DELIVERED
};
typedef enum _wd_picture_state			wd_picture_state_t;

/* One that the database doesn't know */
struct _wd_picture {
	wi_runtime_base_t					base;
	
	wd_store_picture_t					*attributes;
	wd_picture_state_t					state;
	
	/* when it came into this state */
	wi_time_interval_t					time;
	
	/* who has sent it, until it is delivered */
	wd_user_t							*user;
	
	/* who can request it then, and the private chat in which it was said, or 0 */
	wi_mutable_set_t					*readers;
	wd_cid_t							chat;
};
typedef struct _wd_picture				wd_picture_t;

/* returns false with the reason if it fails */
typedef wi_boolean_t					wd_pictures_file_func_t(wd_store_picture_t *, wi_string_t **);


static void								wd_picture_dealloc(wi_runtime_instance_t *);
static wd_picture_t *					wd_pictures_picture_with_number(uint64_t);
static wi_string_t *					wd_pictures_key_for_reader(wd_user_t *);
static wi_string_t *					wd_pictures_sender(wd_user_t *);

static void								wd_pictures_thread(wi_runtime_instance_t *);
static void								wd_pictures_expire(void);
static void								wd_pictures_expire_transfers(void);
static wi_boolean_t						wd_pictures_delete_useless(void);
static void								wd_pictures_check_files(void);
static void								wd_pictures_find_deleted_files(void);
static void								wd_pictures_make_room(void);
static wi_boolean_t						wd_pictures_space(int64_t *, int64_t, wi_string_t **);
static wd_picture_t *					wd_pictures_take_oldest(wi_string_t *, uint64_t);
static void								wd_pictures_forget(wd_picture_t *);
static wi_boolean_t						wd_pictures_remove_file_of_picture(wd_store_picture_t *, wi_string_t **);
static wi_boolean_t						wd_pictures_file_was_deleted(wd_store_picture_t *);
static wi_boolean_t						wd_pictures_files_were_checked(void);
static void								wd_pictures_news_have_changed(wd_store_picture_t *, wi_boolean_t *);

static wi_boolean_t						wd_pictures_prepare_folder(void);
static wi_boolean_t						wd_pictures_mark_folder(wi_string_t *, wi_string_t *);
static wi_boolean_t						wd_pictures_claim_folder(wi_string_t *, wi_string_t *);
static wi_boolean_t						wd_pictures_folder_has_mark(wi_string_t *, wi_string_t *);
static wi_string_t *					wd_pictures_mark_path(wi_string_t *);
static wi_string_t *					wd_pictures_parent_folder(wi_string_t *);
static wi_boolean_t						wd_pictures_folder_is_public(wi_string_t *);
static wi_boolean_t						wd_pictures_folder_is_empty(wi_string_t *);
static wi_boolean_t						wd_pictures_sort_files(void);
static wi_boolean_t						wd_pictures_sort_known_files(uint64_t *);
static wi_boolean_t						wd_pictures_sort_old_files(uint64_t *);
static wi_boolean_t						wd_pictures_take_back(wd_store_picture_t *, wi_string_t *);
static wi_boolean_t						wd_pictures_restore_attachment(wi_string_t *, wi_string_t *);
static wi_boolean_t						wd_pictures_is_waiting(uint64_t);
static wi_boolean_t						wd_pictures_delete_waiting_file(wd_store_picture_t *, wi_string_t **);
static wi_boolean_t						wd_pictures_parse_file_name(const char *, uint64_t *, wi_boolean_t *);
static wi_boolean_t						wd_pictures_move_to_old_folder(wi_string_t *);
static wi_boolean_t						wd_pictures_copy_to_old_folder(wi_string_t *, wi_string_t *, int *);
static wi_string_t *					wd_pictures_old_folder(void);
static wi_string_t *					wd_pictures_old_path(uint64_t);
static void								wd_pictures_check_attachment(uint64_t, wi_string_t *, wi_string_t *);
static wi_boolean_t						wd_pictures_has_copy(uint64_t, wi_string_t *);
static wi_boolean_t						wd_pictures_free_space(uint64_t *);
static wi_string_t *					wd_pictures_path(uint64_t);
static wi_string_t *					wd_pictures_new_path(uint64_t);
static int								wd_pictures_open_file(uint64_t);
static void								wd_pictures_delete_file(uint64_t);
static wi_boolean_t						wd_pictures_delete_files_with_error(uint64_t, wi_string_t **);
static wi_boolean_t						wd_pictures_remove_attachment(wi_string_t *);

static uint32_t							wd_pictures_reserve(wd_picture_t *, wd_transfer_t *, uint64_t);
static wi_boolean_t						wd_pictures_user_can_transfer(wd_user_t *, wd_transfer_type_t);
static wi_boolean_t						wd_pictures_users_are_same(wd_user_t *, wd_user_t *);
static uint32_t							wd_pictures_find(uint64_t, wd_store_picture_t **);
static void								wd_pictures_receive(wd_transfer_t *, wd_input_t *);
static uint32_t							wd_pictures_check_content(wd_transfer_t *, wd_picture_header_t *);
static bool								wd_pictures_read_bytes(void *, uint64_t, void *, size_t);
static void								wd_pictures_send(wd_transfer_t *, wd_input_t *);
static wi_boolean_t						wd_pictures_open(wd_transfer_t *);
static void								wd_pictures_send_end(wd_transfer_t *, uint32_t, const wd_picture_header_t *);
static void								wd_pictures_add_dimensions(wd_message_t *, uint32_t, uint32_t);

static wi_boolean_t						wd_pictures_enumerate_files_of_board(uint64_t, wd_pictures_file_func_t *);
static wi_boolean_t						wd_pictures_can_remove_file_of_picture(wd_store_picture_t *, wi_string_t **);
static wi_boolean_t						wd_pictures_remove_file_of_picture_on_board(wd_store_picture_t *, wi_string_t **);

static wi_string_t *					wd_pictures_visible_path(wd_store_picture_t *);
static wi_string_t *					wd_pictures_attribute(wi_array_t *, wi_boolean_t);
static wi_string_t *					wd_pictures_fallback_lines(wi_array_t *, wi_boolean_t);


/* protects everything here. Comes after all other locks but those of a single user, and is never held while something is
   written or sent. */
static wi_lock_t						*wd_pictures_lock;

static wi_mutable_array_t				*wd_pictures;
static wi_mutable_array_t				*wd_pictures_transfers;

/* the condition tells whether there is something to delete */
static wi_condition_lock_t				*wd_pictures_condition;
static _Atomic wi_boolean_t				wd_pictures_should_check_files;

/* the folder is there, belongs to this database, and has nothing that is not known. It and its mark stay the same until the
   server is started again. */
static wi_lock_t						*wd_pictures_folder_lock;
static wi_string_t						*wd_pictures_folder;
static wi_string_t						*wd_pictures_folder_mark;
static _Atomic wi_boolean_t				wd_pictures_are_prepared;
static wi_boolean_t						wd_pictures_folder_was_refused;

/* deleted pictures that are still on the disk, as somebody or something keeps the server from deleting them; only used at
   the start and by the thread for pictures */
static wi_uinteger_t					wd_pictures_remaining_count;
static int64_t							wd_pictures_remaining_size;

/* the same for files that should not be public any more */
static wi_uinteger_t					wd_pictures_remaining_files_count;

/* where the files were checked, as nobody has deleted what was missing by then */
static wd_attachments_place_t			wd_pictures_checked_place;

static wi_runtime_id_t					wd_picture_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				wd_picture_runtime_class = {
	"wd_picture_t",
	wd_picture_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_pictures_init(void) {
	wd_picture_runtime_id	= wi_runtime_register_class(&wd_picture_runtime_class);
	wd_pictures_lock		= wi_lock_init(wi_lock_alloc());
	wd_pictures				= wi_array_init(wi_mutable_array_alloc());
	wd_pictures_transfers	= wi_array_init(wi_mutable_array_alloc());
	wd_pictures_folder_lock	= wi_lock_init(wi_lock_alloc());
	wd_pictures_condition	= wi_condition_lock_init_with_condition(wi_condition_lock_alloc(), 0);
	
	wd_attachments_init();
}



/* Before anybody can log in, as this deletes what a crash has left */
void wd_pictures_start(void) {
	wd_pictures_prepare_folder();
	wd_pictures_delete_useless();
	wd_pictures_check_files();
	wd_pictures_make_room();
}



void wd_pictures_schedule(void) {
	if(!wi_thread_create_thread(wd_pictures_thread, NULL))
		wi_log_fatal(WI_STR("Could not create a thread for pictures: %m"));
}



/* Soon, and in another thread, as deleting files takes time */
void wd_pictures_clean_up(void) {
	wi_condition_lock_lock(wd_pictures_condition);
	wi_condition_lock_unlock_with_condition(wd_pictures_condition, 1);
}



/* After somebody has deleted files that could be attachments, or the settings have changed */
void wd_pictures_files_have_changed(void) {
	wd_pictures_should_check_files = true;
	wd_pictures_clean_up();
}



/* By a user, which must not be forgotten if the server ends now */
void wd_pictures_files_were_deleted(void) {
	wd_pictures_find_deleted_files();
	wd_pictures_files_have_changed();
}



/* Whether new clients can send and get pictures now */
wi_boolean_t wd_pictures_are_available(void) {
	if(!wd_settings->pictures || !wd_pictures_prepare_folder())
		return false;
	
	if(!wd_pictures_files_were_checked())
		wd_pictures_clean_up();
	
	return true;
}



#pragma mark -

static void wd_picture_dealloc(wi_runtime_instance_t *instance) {
	wd_picture_t	*picture = instance;
	
	wi_release(picture->attributes);
	wi_release(picture->user);
	wi_release(picture->readers);
}



/* Must be called with the lock held */
static wd_picture_t * wd_pictures_picture_with_number(uint64_t number) {
	wd_picture_t	*picture;
	wi_uinteger_t	i, count = wi_array_count(wd_pictures);
	
	for(i = 0; i < count; i++) {
		picture = WI_ARRAY(wd_pictures, i);
		
		if(picture->attributes->number == number)
			return picture;
	}
	
	return NULL;
}



/* All sessions of a member are the same reader. A guest is one only as long as the connection lasts. */
static wi_string_t * wd_pictures_key_for_reader(wd_user_t *user) {
	wi_string_t		*identity = wd_user_is_member(user) ? wd_user_identity(user) : NULL;
	
	return identity ? identity : wd_user_session(user);
}



/* Whom the bytes are counted for */
static wi_string_t * wd_pictures_sender(wd_user_t *user) {
	wi_string_t		*identity = wd_user_is_member(user) ? wd_user_identity(user) : NULL;
	
	return identity ? identity : WI_STR(WD_PICTURES_GUESTS);
}



#pragma mark -

static void wd_pictures_thread(wi_runtime_instance_t *argument) {
	wi_pool_t			*pool;
	wi_time_interval_t	interval, clean_up_time, search_time;
	wi_boolean_t		requested;
	
	pool = wi_pool_init(wi_pool_alloc());
	clean_up_time = search_time = wi_monotonic_time_interval();
	
	while(wd_running) {
		requested = wi_condition_lock_lock_when_condition(wd_pictures_condition, 1, 1.0);
		
		if(requested)
			wi_condition_lock_unlock_with_condition(wd_pictures_condition, 0);
		
		wd_pictures_expire_transfers();
		
		interval = wi_monotonic_time_interval();
		
		if(interval - search_time >= WD_PICTURES_SEARCH_INTERVAL)
			wd_pictures_should_check_files = true;
		
		if(requested || interval - clean_up_time >= WD_PICTURES_CLEAN_UP_INTERVAL) {
			clean_up_time = interval;
			
			wd_pictures_expire();
			wd_pictures_prepare_folder();
			wd_pictures_delete_useless();
			
			if(wd_pictures_should_check_files || !wd_pictures_files_were_checked()) {
				search_time = interval;
				wd_pictures_should_check_files = false;
				wd_pictures_check_files();
			}
			
			wd_pictures_make_room();
		}
		
		wi_pool_drain(pool);
	}
	
	wi_release(pool);
}



/* Those that were not used, and those that were said to nobody but the ones who have received them */
static void wd_pictures_expire(void) {
	wi_mutable_array_t	*expired;
	wd_picture_t		*picture;
	wi_time_interval_t	age;
	wi_uinteger_t		i;
	
	expired = wi_mutable_array();
	
	wi_lock_lock(wd_pictures_lock);
	
	for(i = wi_array_count(wd_pictures); i > 0; i--) {
		picture	= WI_ARRAY(wd_pictures, i - 1);
		age		= wi_monotonic_time_interval() - picture->time;
		
		if((picture->state == WD_PICTURE_READY && age >= WD_PICTURES_UNUSED_TIME) ||
		   (picture->state == WD_PICTURE_DELIVERED && age >= WD_PICTURES_KEEP_TIME)) {
			wi_mutable_array_add_data(expired, picture);
			wi_mutable_array_remove_data_at_index(wd_pictures, i - 1);
		}
	}
	
	wi_lock_unlock(wd_pictures_lock);
	
	for(i = 0; i < wi_array_count(expired); i++)
		wd_pictures_forget(WI_ARRAY(expired, i));
}



/* Those whose client has not connected in time */
static void wd_pictures_expire_transfers(void) {
	wi_mutable_array_t	*expired;
	wd_transfer_t		*transfer;
	wd_picture_t		*picture;
	wi_uinteger_t		i;
	
	expired = wi_mutable_array();
	
	wi_lock_lock(wd_pictures_lock);
	
	for(i = wi_array_count(wd_pictures_transfers); i > 0; i--) {
		transfer = WI_ARRAY(wd_pictures_transfers, i - 1);
		
		if(wd_transfer_has_expired(transfer)) {
			wi_mutable_array_add_data(expired, transfer);
			wi_mutable_array_remove_data_at_index(wd_pictures_transfers, i - 1);
			
			picture = (transfer->type == WD_TRANSFER_UPLOAD) ? wd_pictures_picture_with_number(transfer->picture) : NULL;
			
			if(picture)
				wi_mutable_array_remove_data(wd_pictures, picture);
		}
	}
	
	wi_lock_unlock(wd_pictures_lock);
	
	for(i = 0; i < wi_array_count(expired); i++) {
		transfer = WI_ARRAY(expired, i);
		
		if(transfer->type == WD_TRANSFER_UPLOAD)
			wd_pictures_send_end(transfer, 500, NULL);
	}
}



/* Those that the database has marked, or whose entries it has deleted. Returns false if some may still be there. */
static wi_boolean_t wd_pictures_delete_useless(void) {
	wi_pool_t			*pool;
	wi_array_t			*pictures;
	wi_mutable_array_t	*deleted_pictures;
	wi_string_t			*error, *first_error = NULL;
	wd_store_picture_t	*picture;
	uint64_t			number = 0;
	int64_t				remaining_size = 0;
	wi_uinteger_t		i, remaining_count = 0;
	wi_boolean_t		deleted, news_have_changed = false, result = true;
	
	/* without the folder, a file that is missing is not gone */
	if(!wd_pictures_are_prepared || wd_storage_is_missing(wd_pictures_mark_path(wd_pictures_folder)))
		return false;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	while((pictures = wd_store_useless_pictures(number, WD_PICTURES_BATCH)) && wi_array_count(pictures) > 0) {
		deleted_pictures = wi_mutable_array();
		
		for(i = 0; i < wi_array_count(pictures); i++) {
			picture	= WI_ARRAY(pictures, i);
			number	= picture->number;
			error	= NULL;
			
			/* one that waits for its public file is still in the other folder */
			deleted = (wd_pictures_is_waiting(number)
				? wd_pictures_delete_waiting_file(picture, &error)
				: wd_pictures_delete_files_with_error(number, &error));
			
			/* nobody shall see the public file any more, even if the other one stays */
			if(picture->file && !wd_attachments_remove(picture->file, &error))
				deleted = false;
			
			if(deleted) {
				wi_mutable_array_add_data(deleted_pictures, picture);
			} else {
				remaining_count++;
				remaining_size += picture->size;
				
				if(!first_error)
					first_error = wi_retain(error);
			}
		}
		
		/* one that comes back after the database has forgotten it would be kept */
		wd_storage_sync_folder(wd_pictures_folder);
		
		for(i = 0; i < wi_array_count(deleted_pictures); i++) {
			picture = WI_ARRAY(deleted_pictures, i);
			
			if(wd_store_finish_picture(picture->number))
				wd_pictures_news_have_changed(picture, &news_have_changed);
			else
				result = false;
		}
		
		wi_pool_drain(pool);
	}
	
	/* this is tried every minute, which is not worth a message each time */
	if(remaining_count > wd_pictures_remaining_count) {
		wi_log_error(WI_STR("Could not delete %lu deleted pictures, which is tried again: %@"), remaining_count, first_error);
		
		result = false;
	}
	
	if(pictures) {
		wd_pictures_remaining_count	= remaining_count;
		wd_pictures_remaining_size	= remaining_size;
	} else {
		result = false;
	}
	
	wi_release(first_error);
	wi_release(pool);
	
	if(news_have_changed)
		wd_news_write_file();
	
	return result;
}



/* Whoever deletes the file of a public picture deletes the picture. If the whole folder is gone or no longer wanted, the
   picture only has no file any more. The same is true for what is missing when the server starts, as the files can be those
   of an older copy then. */
static void wd_pictures_check_files(void) {
	wi_pool_t				*pool;
	wi_array_t				*pictures;
	wd_store_picture_t		*picture;
	wd_attachments_place_t	place;
	wi_string_t				*error, *first_error = NULL;
	uint64_t				number = 0;
	wi_uinteger_t			i, remaining_count = 0;
	wi_boolean_t			news_have_changed = false;
	
	if(!wd_pictures_are_prepared)
		return;
	
	if(wd_settings->pictures && wi_fs_path_exists(wd_settings->files, NULL))
		wd_attachments_prepare();
	
	/* a volume can be missing for a while */
	if(!wd_attachments_get_place(&place))
		return;
	
	wd_pictures_find_deleted_files();
	
	pool = wi_pool_init(wi_pool_alloc());
	
	while((pictures = wd_store_pictures_with_file(number, WD_PICTURES_BATCH)) && wi_array_count(pictures) > 0) {
		for(i = 0; i < wi_array_count(pictures); i++) {
			picture	= WI_ARRAY(pictures, i);
			number	= picture->number;
			
			switch(wd_attachments_state(picture->file)) {
				case WD_ATTACHMENT_FOUND:
					if(wd_attachments_are_enabled() && (picture->board == 0 || !wd_boards_board_is_restricted(picture->board)))
						break;
					
					error = NULL;
					
					if(wd_pictures_remove_file_of_picture(picture, &error)) {
						wd_pictures_news_have_changed(picture, &news_have_changed);
					} else {
						remaining_count++;
						
						if(!first_error)
							first_error = wi_retain(error);
					}
					break;
				
				case WD_ATTACHMENT_DELETED:
					if(wd_pictures_files_were_checked() || wd_pictures_is_waiting(number))
						break;
					
					wi_log_info(WI_STR("The file \"%@\" is missing, but no user has deleted it: Picture %llu stays"), picture->file, number);
					
					/* fall through */
				case WD_ATTACHMENT_UNKNOWN:
					if(wd_store_clear_file_of_picture(number))
						wd_pictures_news_have_changed(picture, &news_have_changed);
					break;
			}
		}
		
		wi_pool_drain(pool);
	}
	
	if(remaining_count > wd_pictures_remaining_files_count)
		wi_log_error(WI_STR("Could not delete %lu files that are not public any more, which is tried again: %@"), remaining_count, first_error);
	
	wd_pictures_remaining_files_count = remaining_count;
	
	wi_release(first_error);
	wi_release(pool);
	
	if(news_have_changed)
		wd_news_write_file();
	
	if(!pictures)
		return;
	
	wi_lock_lock(wd_pictures_lock);
	wd_pictures_checked_place = place;
	wi_lock_unlock(wd_pictures_lock);
	
	wd_attachments_enumerate(wd_pictures_check_attachment);
	wd_pictures_delete_useless();
}



static void wd_pictures_find_deleted_files(void) {
	wi_pool_t				*pool;
	wi_array_t				*pictures;
	wd_store_picture_t		*picture;
	uint64_t				number = 0;
	wi_uinteger_t			i;
	
	if(!wd_pictures_files_were_checked())
		return;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	while((pictures = wd_store_pictures_with_file(number, WD_PICTURES_BATCH)) && wi_array_count(pictures) > 0) {
		for(i = 0; i < wi_array_count(pictures); i++) {
			picture	= WI_ARRAY(pictures, i);
			number	= picture->number;
			
			if(wd_pictures_file_was_deleted(picture))
				wd_store_delete_picture(number);
		}
		
		wi_pool_drain(pool);
	}
	
	wi_release(pool);
}



/* The oldest ones go until all others fit. Whoever has more than half of the space only loses the own ones, so that nobody can
   push out the pictures of all others. */
static void wd_pictures_make_room(void) {
	wi_pool_t			*pool;
	wd_picture_t		*picture;
	wi_string_t			*sender;
	int64_t				size, limit;
	uint64_t			oldest;
	
	if(!wd_pictures_are_prepared)
		return;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	/* others would not make up for those that can't be deleted */
	while((limit = wd_settings->picturespace) > 0 && wd_pictures_space(&size, limit / 2, &sender) &&
		  size - wd_pictures_remaining_size > limit) {
		if(!wd_store_space_of_pictures(sender, &size, &oldest))
			break;
		
		picture = wd_pictures_take_oldest(sender, oldest);
		
		if(picture) {
			wd_pictures_forget(picture);
		}
		else if(oldest > 0 && wd_store_delete_picture(oldest)) {
			wi_log_info(WI_STR("Deleted picture %llu to make room for newer ones"), oldest);
			
			/* deleting more would not help */
			if(!wd_pictures_delete_useless())
				break;
		} else {
			break;
		}
		
		wi_pool_drain(pool);
	}
	
	wi_release(pool);
}



/* The bytes of all pictures, and the sender of more than so many of them, or NULL */
static wi_boolean_t wd_pictures_space(int64_t *size, int64_t limit, wi_string_t **sender) {
	wi_mutable_dictionary_t	*sizes;
	wi_enumerator_t			*enumerator;
	wd_picture_t			*picture;
	wi_string_t				*key;
	wi_number_t				*number;
	int64_t					sender_size;
	wi_uinteger_t			i;
	
	sizes = wd_store_space_of_senders();
	
	if(!sizes)
		return false;
	
	wi_lock_lock(wd_pictures_lock);
	
	for(i = 0; i < wi_array_count(wd_pictures); i++) {
		picture = WI_ARRAY(wd_pictures, i);
		
		/* the database may have it already */
		if(picture->state != WD_PICTURE_TAKEN) {
			number		= wi_dictionary_data_for_key(sizes, picture->attributes->sender);
			sender_size	= picture->attributes->size + (number ? wi_number_int64(number) : 0);
			
			wi_mutable_dictionary_set_data_for_key(sizes, wi_number_with_int64(sender_size), picture->attributes->sender);
		}
	}
	
	wi_lock_unlock(wd_pictures_lock);
	
	*size		= 0;
	*sender		= NULL;
	enumerator	= wi_dictionary_key_enumerator(sizes);
	
	while((key = wi_enumerator_next_data(enumerator))) {
		sender_size	= wi_number_int64(wi_dictionary_data_for_key(sizes, key));
		*size		+= sender_size;
		
		if(sender_size > limit)
			*sender = key;
	}
	
	return true;
}



/* The oldest one that was delivered without being stored, if it comes before this number of a stored one, or 0 */
static wd_picture_t * wd_pictures_take_oldest(wi_string_t *sender, uint64_t number) {
	wd_picture_t	*picture, *oldest = NULL;
	wi_uinteger_t	i;
	
	wi_lock_lock(wd_pictures_lock);
	
	for(i = 0; i < wi_array_count(wd_pictures); i++) {
		picture = WI_ARRAY(wd_pictures, i);
		
		if(picture->state == WD_PICTURE_DELIVERED && (!sender || wi_is_equal(picture->attributes->sender, sender)) &&
		   (number == 0 || picture->attributes->number < number)) {
			number	= picture->attributes->number;
			oldest	= picture;
		}
	}
	
	if(oldest) {
		wi_autorelease(wi_retain(oldest));
		wi_mutable_array_remove_data(wd_pictures, oldest);
	}
	
	wi_lock_unlock(wd_pictures_lock);
	
	return oldest;
}



/* After it was removed from the list */
static void wd_pictures_forget(wd_picture_t *picture) {
	if(picture->attributes->file)
		wd_pictures_remove_attachment(picture->attributes->file);
	
	wd_pictures_delete_file(picture->attributes->number);
}



/* Returns false if the file may still be there. As long as the database knows it, this is tried again. If it fails although it
   looked possible, the file is found later as one without a picture. */
static wi_boolean_t wd_pictures_remove_file_of_picture(wd_store_picture_t *picture, wi_string_t **error) {
	if(!wd_attachments_can_remove(picture->file, error))
		return false;
	
	if(!wd_store_clear_file_of_picture(picture->number)) {
		*error = WI_STR("The database can't be changed");
		
		return false;
	}
	
	return wd_attachments_remove(picture->file, error);
}



/* By somebody who wants the picture to be gone. When the server removes the file itself, the database knows it before. */
static wi_boolean_t wd_pictures_file_was_deleted(wd_store_picture_t *picture) {
	wd_store_result_t	result;
	
	/* in this order, as the folder can be created in between */
	if(!picture->file || wd_attachments_state(picture->file) != WD_ATTACHMENT_DELETED || !wd_pictures_files_were_checked())
		return false;
	
	picture = wd_store_picture(picture->number, &result);
	
	return (picture && picture->file && !wd_pictures_is_waiting(picture->number));
}



static wi_boolean_t wd_pictures_files_were_checked(void) {
	wd_attachments_place_t	place;
	wi_boolean_t			result;
	
	if(!wd_attachments_get_place(&place))
		return false;
	
	wi_lock_lock(wd_pictures_lock);
	
	result = (place.device == wd_pictures_checked_place.device && place.files == wd_pictures_checked_place.files &&
			  place.created_folders == wd_pictures_checked_place.created_folders);
	
	wi_lock_unlock(wd_pictures_lock);
	
	return result;
}



/* The path is a part of the text in the file of the news, which has to be written again */
static void wd_pictures_news_have_changed(wd_store_picture_t *picture, wi_boolean_t *news_have_changed) {
	if(picture->file && picture->board > 0) {
		wd_server_lock_publishing();
		
		if(picture->board == wd_boards_news_board()) {
			wd_news_have_changed();
			*news_have_changed = true;
		}
		
		wd_server_unlock_publishing();
	}
}



#pragma mark -

/* Returns false if it can't be used, for which it is tried again */
static wi_boolean_t wd_pictures_prepare_folder(void) {
	wi_string_t		*mark, *path;
	
	wi_lock_lock(wd_pictures_folder_lock);
	
	if(!wd_pictures_are_prepared) {
		mark = wd_store_mark_of_pictures();
		path = wd_settings->picturefolder;
		
		if(mark && wd_pictures_mark_folder(path, mark)) {
			if(!wd_pictures_folder) {
				wd_pictures_folder		= wi_retain(path);
				wd_pictures_folder_mark	= wi_retain(mark);
			}
			
			wd_attachments_set_mark(mark);
			
			if(wd_pictures_sort_files())
				wd_pictures_are_prepared = true;
		}
	}
	
	wi_lock_unlock(wd_pictures_folder_lock);
	
	return (wd_pictures_are_prepared && wd_store_is_available());
}



/* A folder with something else is never used, as files in there will be moved and deleted */
static wi_boolean_t wd_pictures_mark_folder(wi_string_t *path, wi_string_t *mark) {
	if(wd_pictures_folder_is_public(path)) {
		if(!wd_pictures_folder_was_refused) {
			wd_pictures_folder_was_refused = true;
			
			wi_log_error(WI_STR("%@ is among the files that users can see: Nobody can send pictures until \"picture folder\" in the "
								"config is another folder"), path);
		}
		
		return false;
	}
	
	if(wd_pictures_claim_folder(path, mark))
		return true;
	
	if(!wd_pictures_folder_was_refused) {
		wd_pictures_folder_was_refused = true;
		
		wi_log_error(WI_STR("%@ does not belong to this database: Nobody can send pictures until \"picture folder\" in the config is "
							"another folder, or this one is moved away"), path);
	}
	
	return false;
}



/* Creates it if necessary. Returns false if it belongs to somebody else. */
static wi_boolean_t wd_pictures_claim_folder(wi_string_t *path, wi_string_t *mark) {
	wi_string_t		*mark_path = wd_pictures_mark_path(path);
	
	if(mkdir(wi_string_cstring(path), 0700) < 0 && errno != EEXIST) {
		wi_log_error(WI_STR("Could not create %@: %s"), path, strerror(errno));
		
		return false;
	}
	
	if(wd_storage_is_missing(mark_path) && wd_pictures_folder_is_empty(path) && !wd_storage_write_file(mark_path, mark, 0600)) {
		wi_log_error(WI_STR("Could not write %@: %m"), mark_path);
		
		return false;
	}
	
	if(!wd_pictures_folder_has_mark(path, mark) || chmod(wi_string_cstring(path), 0700) < 0)
		return false;
	
	wd_storage_sync_folder(path);
	wd_storage_sync_folder(wd_pictures_parent_folder(path));
	
	return true;
}



static wi_boolean_t wd_pictures_folder_has_mark(wi_string_t *path, wi_string_t *mark) {
	return wi_is_equal(wd_storage_read_file(wd_pictures_mark_path(path)), mark);
}



static wi_string_t * wd_pictures_mark_path(wi_string_t *path) {
	return wi_string_by_appending_path_component(path, WI_STR(WD_PICTURES_MARK));
}



/* The path can be relative */
static wi_string_t * wd_pictures_parent_folder(wi_string_t *path) {
	wi_string_t		*parent = wi_string_by_deleting_last_path_component(path);
	
	return (wi_string_length(parent) > 0) ? parent : WI_STR(".");
}



/* Whether it is in the files area, or that itself. It may not be there yet. */
static wi_boolean_t wd_pictures_folder_is_public(wi_string_t *path) {
	char		folder[MAXPATHLEN], files[MAXPATHLEN];
	size_t		length;
	
	if(!realpath(wi_string_cstring(path), folder) && !realpath(wi_string_cstring(wd_pictures_parent_folder(path)), folder))
		return false;
	
	if(!realpath(wi_string_cstring(wd_settings->files), files))
		return false;
	
	length = strcmp(files, "/") == 0 ? 0 : strlen(files);
	
	return (strncmp(folder, files, length) == 0 && (folder[length] == '/' || folder[length] == '\0'));
}



/* Apart from what the system may have put there */
static wi_boolean_t wd_pictures_folder_is_empty(wi_string_t *path) {
	DIR				*directory;
	struct dirent	*entry;
	wi_boolean_t	empty = true;
	
	directory = opendir(wi_string_cstring(path));
	
	if(!directory)
		return false;
	
	while(empty && (entry = readdir(directory)))
		empty = (entry->d_name[0] == '.');
	
	closedir(directory);
	
	return empty;
}



/* Before pictures are used. Returns false if the database fails meanwhile. */
static wi_boolean_t wd_pictures_sort_files(void) {
	uint64_t		highest = 0;
	
	/* the files there may be the only copy, or that of one that is deleted now */
	wd_attachments_enumerate(wd_pictures_check_attachment);
	
	if(!wd_pictures_sort_known_files(&highest) || !wd_pictures_sort_old_files(&highest))
		return false;
	
	/* a new picture must not get the number of one that another database knows */
	return wd_store_skip_numbers(highest);
}



/* Those that were not used before the server ended, that only a few had received, or whose entries are gone, are deleted */
static wi_boolean_t wd_pictures_sort_known_files(uint64_t *highest) {
	wi_pool_t			*pool;
	DIR					*directory;
	struct dirent		*entry;
	wd_store_picture_t	*picture;
	wd_store_result_t	result = WD_STORE_DONE;
	uint64_t			number;
	wi_uinteger_t		moved = 0;
	wi_boolean_t		is_new;
	
	directory = opendir(wi_string_cstring(wd_pictures_folder));
	
	if(!directory) {
		wi_log_error(WI_STR("Could not open %@: %s"), wd_pictures_folder, strerror(errno));
		
		return false;
	}
	
	pool = wi_pool_init(wi_pool_alloc());
	
	while(result != WD_STORE_FAILED && (entry = readdir(directory))) {
		if(!wd_pictures_parse_file_name(entry->d_name, &number, &is_new))
			continue;
		
		*highest	= WI_MAX(*highest, number);
		picture		= wd_store_picture(number, &result);
		
		if((picture && (picture->entry == 0 || picture->deleted)) || (is_new && result == WD_STORE_NOT_FOUND))
			wd_pictures_delete_file(number);
		else if(is_new && picture)
			(void) rename(wi_string_cstring(wd_pictures_new_path(number)), wi_string_cstring(wd_pictures_path(number)));
		else if(result == WD_STORE_NOT_FOUND && wd_pictures_move_to_old_folder(wd_pictures_path(number)))
			moved++;
		
		wi_pool_drain(pool);
	}
	
	wi_release(pool);
	closedir(directory);
	
	if(moved > 0)
		wi_log_warn(WI_STR("Moved %lu pictures that the database doesn't know to %@"), moved, wd_pictures_old_folder());
	
	return (result != WD_STORE_FAILED);
}



/* This gets back what the database knows, and leaves everything else to the administrator */
static wi_boolean_t wd_pictures_sort_old_files(uint64_t *highest) {
	wi_pool_t			*pool;
	wi_string_t			*folder = wd_pictures_old_folder(), *path;
	DIR					*directory;
	struct dirent		*entry;
	struct stat			sb;
	wd_store_picture_t	*picture;
	wd_store_result_t	result = WD_STORE_DONE;
	uint64_t			number;
	wi_uinteger_t		returned = 0, left = 0;
	wi_boolean_t		is_new;
	
	if(wd_storage_is_missing(folder) || !wd_pictures_claim_folder(folder, wd_pictures_folder_mark) ||
	   !(directory = opendir(wi_string_cstring(folder))))
		return true;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	while(result != WD_STORE_FAILED && (entry = readdir(directory))) {
		if(entry->d_name[0] != '.')
			left++;
		
		if(!wd_pictures_parse_file_name(entry->d_name, &number, &is_new) || is_new)
			continue;
		
		*highest	= WI_MAX(*highest, number);
		picture		= wd_store_picture(number, &result);
		path		= wi_string_by_appending_path_component(folder, wi_string_with_cstring(entry->d_name));
		
		if(picture && picture->entry > 0 && !picture->deleted && lstat(wi_string_cstring(path), &sb) == 0 && S_ISREG(sb.st_mode) &&
		   (uint64_t) sb.st_size == picture->size && wd_storage_is_missing(wd_pictures_path(number)) && wd_pictures_take_back(picture, path)) {
			returned++;
			left--;
		}
		
		wi_pool_drain(pool);
	}
	
	wi_release(pool);
	closedir(directory);
	
	if(returned > 0)
		wi_log_info(WI_STR("Got %lu pictures that the database knows back from %@"), returned, folder);
	
	if(left > 0)
		wi_log_info(WI_STR("%@ has %lu files that the database doesn't know: You can delete them if you don't need another database"), folder, left);
	
	return (result != WD_STORE_FAILED);
}



/* Its public file comes first, as one that is missing would look like one that somebody has deleted, and the picture would be
   deleted as well. If this fails, it is tried again at the next start. */
static wi_boolean_t wd_pictures_take_back(wd_store_picture_t *picture, wi_string_t *path) {
	if(picture->file && !wd_pictures_restore_attachment(path, picture->file)) {
		wi_log_warn(WI_STR("Picture %llu stays in %@ until the next start, as its public file could not be created"),
			picture->number, wd_pictures_old_folder());
		
		return false;
	}
	
	if(wi_fs_rename_path_without_replacing(path, wd_pictures_path(picture->number)))
		return true;
	
	wi_log_error(WI_STR("Could not move %@ to %@: %m"), path, wd_pictures_folder);
	
	return false;
}



/* Returns true also if there will be none. What is there already can be from an attempt that was interrupted, also in the
   middle of the file. */
static wi_boolean_t wd_pictures_restore_attachment(wi_string_t *source, wi_string_t *file) {
	wi_string_t		*path = wd_attachments_path(file);
	
	if(!wd_attachments_are_enabled())
		return true;
	
	switch(wd_attachments_state(file)) {
		case WD_ATTACHMENT_UNKNOWN:
			return true;
		
		case WD_ATTACHMENT_FOUND:
			if(wd_storage_files_are_equal(source, path))
				return true;
			
			if(!wd_pictures_move_to_old_folder(path))
				return false;
			break;
		
		case WD_ATTACHMENT_DELETED:
			break;
	}
	
	return wd_attachments_create_file(source, file);
}



/* Whether the database knows the picture, but could not get it back yet */
static wi_boolean_t wd_pictures_is_waiting(uint64_t number) {
	return (wd_storage_is_missing(wd_pictures_path(number)) && wd_storage_is_missing(wd_pictures_new_path(number)) &&
			!wd_storage_is_missing(wd_pictures_old_path(number)));
}



/* A file of another size is a picture of another database with the same number. Returns false with what has failed if the
   file of this one is still there. */
static wi_boolean_t wd_pictures_delete_waiting_file(wd_store_picture_t *picture, wi_string_t **error) {
	wi_string_t		*path = wd_pictures_old_path(picture->number), *folder = wd_pictures_old_folder();
	struct stat		sb;
	
	if(access(wi_string_cstring(wd_pictures_mark_path(folder)), R_OK) == 0) {
		if(!wd_pictures_folder_has_mark(folder, wd_pictures_folder_mark))
			return true;
		
		if(lstat(wi_string_cstring(path), &sb) == 0) {
			if(!S_ISREG(sb.st_mode) || (uint64_t) sb.st_size != picture->size)
				return true;
			
			if(unlink(wi_string_cstring(path)) == 0) {
				wd_storage_sync_folder(folder);
				
				return true;
			}
		}
	}
	
	if(errno == ENOENT)
		return true;
	
	*error = wi_string_with_format(WI_STR("%@: %s"), path, strerror(errno));
	
	return false;
}



static wi_boolean_t wd_pictures_parse_file_name(const char *name, uint64_t *number, wi_boolean_t *is_new) {
	wi_string_t		*string = wi_string_with_cstring(name);
	
	*is_new = wi_string_has_suffix(string, WI_STR(WD_PICTURES_NEW_SUFFIX));
	
	if(*is_new)
		string = wi_string_substring_to_index(string, wi_string_length(string) - strlen(WD_PICTURES_NEW_SUFFIX));
	
	return wd_text_parse_number(wi_string_cstring(string), INT64_MAX / 2, number);
}



/* What can't be moved stays where it is */
static wi_boolean_t wd_pictures_move_to_old_folder(wi_string_t *path) {
	wi_string_t		*folder = wd_pictures_old_folder(), *new_path;
	int				error;
	
	if(!wd_pictures_claim_folder(folder, wd_pictures_folder_mark)) {
		wi_log_error(WI_STR("Could not move %@, as %@ is not the folder of this server"), path, folder);
		
		return false;
	}
	
	new_path = wi_string_by_appending_path_component(folder, wi_string_last_path_component(path));
	
	if(wi_fs_rename_path_without_replacing(path, new_path))
		return true;
	
	error = wi_error_code();
	
	/* the files area can be on another volume. The copy is also there if the server crashed before it deleted the file. */
	if((error == EXDEV && wd_pictures_copy_to_old_folder(path, new_path, &error)) || wd_storage_files_are_equal(path, new_path)) {
		wd_storage_sync_folder(folder);
		
		if(unlink(wi_string_cstring(path)) == 0)
			return true;
		
		error = errno;
	}
	
	wi_log_error(WI_STR("Could not move %@ to %@: %s"), path, folder, strerror(error));
	
	return false;
}



/* It only gets its name when it is complete and on the disk */
static wi_boolean_t wd_pictures_copy_to_old_folder(wi_string_t *path, wi_string_t *new_path, int *error) {
	wi_string_t		*temporary;
	
	temporary = wi_string_by_appending_path_component(wd_pictures_old_folder(),
		wi_string_with_format(WI_STR(".%@"), wi_string_last_path_component(new_path)));
	
	/* a crash can have left a part of it */
	(void) unlink(wi_string_cstring(temporary));
	
	if(!wd_storage_copy_file(path, temporary, 0600)) {
		*error = errno;
		
		return false;
	}
	
	if(!wi_fs_rename_path_without_replacing(temporary, new_path)) {
		*error = wi_error_code();
		(void) unlink(wi_string_cstring(temporary));
		
		return false;
	}
	
	return true;
}



static wi_string_t * wd_pictures_old_folder(void) {
	return wi_string_by_appending_string(wd_pictures_folder, WI_STR(WD_PICTURES_OLD_SUFFIX));
}



static wi_string_t * wd_pictures_old_path(uint64_t number) {
	return wi_string_with_format(WI_STR("%@/%llu"), wd_pictures_old_folder(), number);
}



/* A crash can leave one there, and so can a picture that lost its file while the volume was missing. If it is no copy of the
   picture, it can be one that only another database knows, or somebody else has put it there. */
static void wd_pictures_check_attachment(uint64_t number, wi_string_t *file, wi_string_t *path) {
	wd_store_picture_t	*picture;
	wd_store_result_t	result;
	wi_boolean_t		known;
	
	/* the database gets to know it before it is removed there */
	wi_lock_lock(wd_pictures_lock);
	known = (wd_pictures_picture_with_number(number) != NULL);
	wi_lock_unlock(wd_pictures_lock);
	
	if(known)
		return;
	
	picture = wd_store_picture(number, &result);
	
	if(result == WD_STORE_FAILED || (picture && wi_is_equal(picture->file, file)))
		return;
	
	if(wd_pictures_has_copy(number, path) || (picture && picture->deleted)) {
		if(unlink(wi_string_cstring(path)) == 0)
			wi_log_info(WI_STR("Deleted %@, which belongs to no picture"), path);
	}
	else if(wd_pictures_move_to_old_folder(path)) {
		wi_log_warn(WI_STR("Moved %@, which belongs to no picture, to %@"), path, wd_pictures_old_folder());
	}
}



static wi_boolean_t wd_pictures_has_copy(uint64_t number, wi_string_t *path) {
	wi_string_t		*paths[] = { wd_pictures_path(number), wd_pictures_new_path(number), wd_pictures_old_path(number) };
	wi_uinteger_t	i;
	
	for(i = 0; i < WI_ARRAY_SIZE(paths); i++) {
		if(wd_storage_files_are_equal(path, paths[i]))
			return true;
	}
	
	return false;
}



static wi_boolean_t wd_pictures_free_space(uint64_t *size) {
	struct statvfs	sb;
	
	if(statvfs(wi_string_cstring(wd_pictures_folder), &sb) < 0) {
		wi_log_error(WI_STR("Could not get the free space of %@: %s"), wd_pictures_folder, strerror(errno));
		
		return false;
	}
	
	*size = (uint64_t) sb.f_bavail * sb.f_frsize;
	
	return true;
}



static wi_string_t * wd_pictures_path(uint64_t number) {
	return wi_string_with_format(WI_STR("%@/%llu"), wd_pictures_folder, number);
}



static wi_string_t * wd_pictures_new_path(uint64_t number) {
	return wi_string_with_format(WI_STR("%@/%llu%s"), wd_pictures_folder, number, WD_PICTURES_NEW_SUFFIX);
}



/* For reading. It can get its other name at any time. */
static int wd_pictures_open_file(uint64_t number) {
	wi_string_t		*paths[] = { wd_pictures_path(number), wd_pictures_new_path(number), wd_pictures_path(number) };
	wi_uinteger_t	i;
	int				fd = -1;
	
	for(i = 0; i < WI_ARRAY_SIZE(paths) && fd < 0; i++)
		fd = open(wi_string_cstring(paths[i]), O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
	
	return fd;
}



/* In the order in which it can be renamed */
static void wd_pictures_delete_file(uint64_t number) {
	wi_string_t		*error = NULL;
	
	if(!wd_pictures_delete_files_with_error(number, &error))
		wi_log_error(WI_STR("Could not delete %@"), error);
}



/* Returns false with what has failed if one is still there */
static wi_boolean_t wd_pictures_delete_files_with_error(uint64_t number, wi_string_t **error) {
	wi_string_t		*paths[] = { wd_pictures_new_path(number), wd_pictures_path(number) };
	wi_uinteger_t	i;
	wi_boolean_t	result = true;
	
	for(i = 0; i < WI_ARRAY_SIZE(paths); i++) {
		if(unlink(wi_string_cstring(paths[i])) < 0 && errno != ENOENT) {
			*error = wi_string_with_format(WI_STR("%@: %s"), paths[i], strerror(errno));
			result = false;
		}
	}
	
	return result;
}



/* Returns false if the file may still be there */
static wi_boolean_t wd_pictures_remove_attachment(wi_string_t *file) {
	wi_string_t		*error = NULL;
	
	if(wd_attachments_remove(file, &error))
		return true;
	
	wi_log_error(WI_STR("Could not delete %@"), error);
	
	return false;
}



#pragma mark -

/* Functions for a command return 0 or the number of an error. The user is that of this thread. */
uint32_t wd_pictures_attach(wi_string_t *name, uint64_t size, wi_uinteger_t *retry) {
	wd_user_t			*user = wd_users_user_for_thread();
	wd_picture_t		*picture;
	wd_store_picture_t	*attributes;
	wd_transfer_t		*transfer;
	wd_message_t		*message;
	uint64_t			number, free_space;
	uint32_t			code;
	
	*retry = 0;
	
	if(!wd_settings->pictures || !(wd_user_rights(user) & WD_RIGHT_SEND_PICTURES))
		return 516;
	
	if(wi_string_length(name) == 0 || wi_string_length(name) > WD_PICTURES_NAME_LIMIT || !wd_text_is_valid(name, false) ||
	   size == 0 || size > wd_settings->picturesize)
		return 542;
	
	/* a name must not look like that of another kind of file */
	name = wd_text_by_removing_invisible(name);
	
	if(wi_string_length(name) == 0)
		return 542;
	
	if(!wd_pictures_are_available() || !wd_pictures_free_space(&free_space))
		return 500;
	
	if(!wd_ratelimits_count(WD_RATELIMIT_ATTACHMENTS, user, retry) ||
	   !wd_ratelimits_count_amount(WD_RATELIMIT_ATTACHED_SIZE, user, (size + 999) / 1000, retry))
		return 541;
	
	if(!wd_store_take_number(&number))
		return 500;
	
	attributes			= wd_store_new_picture();
	attributes->number	= number;
	attributes->size	= size;
	attributes->name	= wi_retain(name);
	attributes->sender	= wi_retain(wd_pictures_sender(user));
	
	picture				= wi_autorelease(wi_runtime_create_instance(wd_picture_runtime_id, sizeof(wd_picture_t)));
	picture->attributes	= wi_retain(attributes);
	picture->state		= WD_PICTURE_UPLOADING;
	picture->time		= wi_monotonic_time_interval();
	picture->user		= wi_retain(user);
	
	transfer			= wd_transfer_for_picture(user, WD_TRANSFER_UPLOAD, number, name, wd_pictures_new_path(number), size);
	code				= wd_pictures_reserve(picture, transfer, free_space);
	
	if(code != 0)
		return code;
	
	message = wd_message_with_number(403);
	wd_message_add_field(message, WI_STR("%llu"), number);
	wd_message_add_string(message, transfer->hash);
	wd_reply_message(message);
	
	return 0;
}



/* What is not in a message yet may only take a half of the space, or it would push out all that is. A single sender may only
   take a smaller part, but always a first one as long as there is any space. */
static uint32_t wd_pictures_reserve(wd_picture_t *picture, wd_transfer_t *transfer, uint64_t free_space) {
	wd_picture_t	*other_picture;
	uint64_t		size, sender_size, uploading_size, limit = wd_settings->picturespace;
	wi_uinteger_t	i, unused = 0;
	uint32_t		code = 0;
	
	size = sender_size = uploading_size = picture->attributes->size;
	
	wi_lock_lock(wd_pictures_lock);
	
	for(i = 0; i < wi_array_count(wd_pictures); i++) {
		other_picture = WI_ARRAY(wd_pictures, i);
		
		if(other_picture->state != WD_PICTURE_DELIVERED) {
			size += other_picture->attributes->size;
			
			if(wd_pictures_users_are_same(other_picture->user, picture->user)) {
				sender_size += other_picture->attributes->size;
				unused++;
			}
		}
		
		if(other_picture->state == WD_PICTURE_UPLOADING)
			uploading_size += other_picture->attributes->size;
	}
	
	if(unused >= WD_PICTURES_MAX_UNUSED || !wd_pictures_user_can_transfer(picture->user, WD_TRANSFER_UPLOAD) ||
	   (limit > 0 && (unused == 0 ? size > limit
								  : size > WD_PICTURES_UNUSED_SPACE(limit) || sender_size > WD_PICTURES_SENDER_SPACE(limit)))) {
		code = 541;
	}
	else if(uploading_size + WD_PICTURES_FREE_SPACE > free_space) {
		code = 500;
	} else {
		wi_mutable_array_add_data(wd_pictures, picture);
		wi_mutable_array_add_data(wd_pictures_transfers, transfer);
	}
	
	wi_lock_unlock(wd_pictures_lock);
	
	if(code == 500)
		wi_log_warn(WI_STR("Refused a picture, as the disk is almost full"));
	
	return code;
}



/* Must be called with the lock held */
static wi_boolean_t wd_pictures_user_can_transfer(wd_user_t *user, wd_transfer_type_t type) {
	wd_transfer_t	*transfer;
	wi_uinteger_t	i, count = 0;
	
	for(i = 0; i < wi_array_count(wd_pictures_transfers); i++) {
		transfer = WI_ARRAY(wd_pictures_transfers, i);
		
		if(transfer->type == type && wd_pictures_users_are_same(transfer->user, user))
			count++;
	}
	
	return (count < WD_PICTURES_MAX_TRANSFERS);
}



/* Or sessions of the same one */
static wi_boolean_t wd_pictures_users_are_same(wd_user_t *user, wd_user_t *other_user) {
	return (user == other_user || wi_is_equal(wd_user_sender(user), wd_user_sender(other_user)));
}



uint32_t wd_pictures_request(uint64_t number) {
	wd_user_t			*user = wd_users_user_for_thread();
	wd_store_picture_t	*picture;
	wd_transfer_t		*transfer;
	wd_message_t		*message;
	struct stat			sb;
	int					fd;
	uint32_t			code;
	
	code = wd_pictures_find(number, &picture);
	
	if(code != 0)
		return code;
	
	fd = wd_pictures_open_file(number);
	
	if(fd < 0)
		return 540;
	
	if(fstat(fd, &sb) < 0 || (uint64_t) sb.st_size != picture->size)
		code = 540;
	
	close(fd);
	
	if(code != 0)
		return code;
	
	transfer = wd_transfer_for_picture(user, WD_TRANSFER_DOWNLOAD, number, picture->name, wd_pictures_path(number), picture->size);
	
	wi_lock_lock(wd_pictures_lock);
	
	if(wd_pictures_user_can_transfer(user, WD_TRANSFER_DOWNLOAD))
		wi_mutable_array_add_data(wd_pictures_transfers, transfer);
	else
		code = 541;
	
	wi_lock_unlock(wd_pictures_lock);
	
	if(code != 0)
		return code;
	
	message = wd_message_with_number(403);
	wd_message_add_field(message, WI_STR("%llu"), number);
	wd_message_add_string(message, transfer->hash);
	wd_message_add_attribute(message, WD_FEATURE_PICTURES, WI_STR("type=%s"), wd_picture_type_name(picture->type));
	wd_message_add_attribute(message, WD_FEATURE_PICTURES, WI_STR("size=%llu"), picture->size);
	wd_message_add_attribute(message, WD_FEATURE_PICTURES, WI_STR("name=%@"), picture->name);
	wd_pictures_add_dimensions(message, picture->width, picture->height);
	wd_reply_message(message);
	
	return 0;
}



/* Whoever can't see the message must not get to know whether there is such a picture */
static uint32_t wd_pictures_find(uint64_t number, wd_store_picture_t **result) {
	wd_user_t			*user = wd_users_user_for_thread();
	wd_picture_t		*picture;
	wd_store_picture_t	*attributes = NULL;
	wd_store_result_t	store_result;
	wi_boolean_t		known, readable;
	
	if(!wd_settings->pictures || !wd_pictures_are_prepared)
		return 540;
	
	wi_lock_lock(wd_pictures_lock);
	
	picture	= wd_pictures_picture_with_number(number);
	known	= (picture && picture->state != WD_PICTURE_TAKEN);
	
	if(known && picture->state == WD_PICTURE_DELIVERED && wi_set_contains_data(picture->readers, wd_pictures_key_for_reader(user)))
		attributes = wi_autorelease(wi_retain(picture->attributes));
	
	wi_lock_unlock(wd_pictures_lock);
	
	if(!known) {
		attributes = wd_store_picture(number, &store_result);
		
		if(store_result == WD_STORE_FAILED)
			return 500;
		
		if(attributes) {
			wd_server_lock_publishing();
			
			readable = (attributes->entry > 0 && !attributes->deleted && wd_user_state(user) == WD_USER_LOGGED_IN &&
						(attributes->board > 0 ? wd_boards_user_can_read(user, attributes->board) : (wd_history_time() > 0 && wd_history_user_can_read_entry(user, attributes->entry))));
			
			wd_server_unlock_publishing();
			
			if(!readable)
				return 540;
			
			/* whoever has deleted the file wants the picture to be gone */
			if(wd_pictures_file_was_deleted(attributes)) {
				wd_pictures_files_have_changed();
				
				return 540;
			}
		}
	}
	
	*result = attributes;
	
	return attributes ? 0 : 540;
}



#pragma mark -

wd_transfer_t * wd_pictures_claim_transfer(wi_string_t *hash, wi_socket_t *socket) {
	wd_transfer_t	*transfer, *claimed_transfer = NULL;
	wi_uinteger_t	i;
	
	wi_lock_lock(wd_pictures_lock);
	
	for(i = 0; i < wi_array_count(wd_pictures_transfers) && !claimed_transfer; i++) {
		transfer = WI_ARRAY(wd_pictures_transfers, i);
		
		if(wd_transfer_can_be_claimed(transfer, hash, socket)) {
			claimed_transfer = wi_autorelease(wi_retain(transfer));
			wd_transfer_begin(claimed_transfer, socket);
		}
	}
	
	wi_lock_unlock(wd_pictures_lock);
	
	return claimed_transfer;
}



void wd_pictures_transfer(wd_transfer_t *transfer, wd_input_t *input) {
	if(transfer->type == WD_TRANSFER_UPLOAD)
		wd_pictures_receive(transfer, input);
	else
		wd_pictures_send(transfer, input);
}



static void wd_pictures_receive(wd_transfer_t *transfer, wd_input_t *input) {
	wd_picture_t		*picture;
	wd_picture_header_t	header;
	uint32_t			code = 500;
	
	if(wd_pictures_open(transfer))
		code = wd_transfer_run(transfer, input);
	
	if(code == 0)
		code = wd_pictures_check_content(transfer, &header);
	
	wi_lock_lock(wd_pictures_lock);
	
	wi_mutable_array_remove_data(wd_pictures_transfers, transfer);
	
	/* it is gone if the user has left */
	picture = wd_pictures_picture_with_number(transfer->picture);
	
	if(picture && code == 0) {
		picture->attributes->type	= header.type;
		picture->attributes->width	= header.width;
		picture->attributes->height	= header.height;
		picture->state				= WD_PICTURE_READY;
		picture->time				= wi_monotonic_time_interval();
	}
	else if(picture) {
		wi_mutable_array_remove_data(wd_pictures, picture);
		picture = NULL;
	}
	
	wi_lock_unlock(wd_pictures_lock);
	
	if(!picture)
		wd_pictures_delete_file(transfer->picture);
	
	wd_pictures_send_end(transfer, code, &header);
}



/* What the client says about it does not count. It is never decoded here. */
static uint32_t wd_pictures_check_content(wd_transfer_t *transfer, wd_picture_header_t *header) {
	if(!wd_picture_header_read(wd_pictures_read_bytes, &transfer->fd, transfer->size, header)) {
		wi_log_info(WI_STR("Refused \"%@\" from %@: It is no picture of a known format, or too large"),
			transfer->path, wd_user_identifier(transfer->user));
		
		return 542;
	}
	
	/* an entry must not have a picture that a crash has damaged */
	if(fsync(transfer->fd) < 0) {
		wi_log_error(WI_STR("Could not write %@: %s"), transfer->realpath, strerror(errno));
		
		return 500;
	}
	
	wd_storage_sync_folder(wd_pictures_folder);
	
	return 0;
}



static bool wd_pictures_read_bytes(void *context, uint64_t offset, void *buffer, size_t length) {
	return (pread(*(int *) context, buffer, length, offset) == (ssize_t) length);
}



/* What the user may see can have changed since the request */
static void wd_pictures_send(wd_transfer_t *transfer, wd_input_t *input) {
	wd_store_picture_t	*picture;
	
	if(wd_pictures_find(transfer->picture, &picture) == 0 && wd_pictures_open(transfer))
		wd_transfer_run(transfer, input);
	
	wi_lock_lock(wd_pictures_lock);
	wi_mutable_array_remove_data(wd_pictures_transfers, transfer);
	wi_lock_unlock(wd_pictures_lock);
}



static wi_boolean_t wd_pictures_open(wd_transfer_t *transfer) {
	const char	*path = wi_string_cstring(transfer->realpath);
	
	transfer->fd = (transfer->type == WD_TRANSFER_UPLOAD)
		? open(path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600)
		: wd_pictures_open_file(transfer->picture);
	
	if(transfer->fd >= 0)
		return true;
	
	wi_log_error(WI_STR("Could not open %@: %s"), transfer->realpath, strerror(errno));
	
	return false;
}



static void wd_pictures_send_end(wd_transfer_t *transfer, uint32_t code, const wd_picture_header_t *header) {
	wd_message_t	*message;
	
	message = wd_message_with_number(404);
	wd_message_add_field(message, WI_STR("%llu"), transfer->picture);
	wd_message_add_field(message, WI_STR("%u"), code);
	
	if(code == 0) {
		wd_message_add_attribute(message, WD_FEATURE_PICTURES, WI_STR("type=%s"), wd_picture_type_name(header->type));
		wd_pictures_add_dimensions(message, header->width, header->height);
	}
	
	wd_sreply_message(transfer->user, message);
}



static void wd_pictures_add_dimensions(wd_message_t *message, uint32_t width, uint32_t height) {
	wd_message_add_attribute(message, WD_FEATURE_PICTURES, WI_STR("width=%u"), width);
	wd_message_add_attribute(message, WD_FEATURE_PICTURES, WI_STR("height=%u"), height);
}



/* When the session ends: what was not used by then never will be */
void wd_pictures_remove_user(wd_user_t *user) {
	wi_mutable_array_t	*unused;
	wd_transfer_t		*transfer;
	wd_picture_t		*picture;
	wi_uinteger_t		i;
	
	unused = wi_mutable_array();
	
	wi_lock_lock(wd_pictures_lock);
	
	for(i = wi_array_count(wd_pictures_transfers); i > 0; i--) {
		transfer = WI_ARRAY(wd_pictures_transfers, i - 1);
		
		if(transfer->user != user)
			continue;
		
		/* the thread of a transfer that has begun removes it, and the file */
		if(wd_transfer_state(transfer) == WD_TRANSFER_WAITING)
			wi_mutable_array_remove_data_at_index(wd_pictures_transfers, i - 1);
		else if(wd_transfer_state(transfer) == WD_TRANSFER_RUNNING)
			wd_transfer_stop(transfer);
	}
	
	for(i = wi_array_count(wd_pictures); i > 0; i--) {
		picture = WI_ARRAY(wd_pictures, i - 1);
		
		if(picture->user == user && (picture->state == WD_PICTURE_UPLOADING || picture->state == WD_PICTURE_READY)) {
			if(picture->state == WD_PICTURE_READY)
				wi_mutable_array_add_data(unused, picture);
			
			wi_mutable_array_remove_data_at_index(wd_pictures, i - 1);
		}
	}
	
	wi_lock_unlock(wd_pictures_lock);
	
	for(i = 0; i < wi_array_count(unused); i++)
		wd_pictures_forget(WI_ARRAY(unused, i));
}



/* When the last user has left the private chat */
void wd_pictures_remove_chat(wd_cid_t cid) {
	wi_mutable_array_t	*pictures;
	wd_picture_t		*picture;
	wi_uinteger_t		i;
	
	pictures = wi_mutable_array();
	
	wi_lock_lock(wd_pictures_lock);
	
	for(i = wi_array_count(wd_pictures); i > 0; i--) {
		picture = WI_ARRAY(wd_pictures, i - 1);
		
		if(picture->state == WD_PICTURE_DELIVERED && picture->chat == cid) {
			wi_mutable_array_add_data(pictures, picture);
			wi_mutable_array_remove_data_at_index(wd_pictures, i - 1);
		}
	}
	
	wi_lock_unlock(wd_pictures_lock);
	
	for(i = 0; i < wi_array_count(pictures); i++)
		wd_pictures_forget(WI_ARRAY(pictures, i));
}



#pragma mark -

/* For a message. After that, they must be given back, stored or delivered. The string has their numbers. */
uint32_t wd_pictures_take(wi_string_t *string, wi_array_t **pictures) {
	wd_user_t			*user = wd_users_user_for_thread();
	wi_array_t			*strings;
	wi_mutable_array_t	*attributes, *taken;
	wi_mutable_set_t	*numbers;
	wd_picture_t		*picture;
	uint64_t			number;
	wi_uinteger_t		i;
	uint32_t			code = 0;
	
	if(!wd_settings->pictures || !(wd_user_rights(user) & WD_RIGHT_SEND_PICTURES))
		return 516;
	
	strings		= wi_string_components_separated_by_string(string, WI_STR(WD_GROUP_SEPARATOR_STR));
	attributes	= wi_mutable_array();
	taken		= wi_mutable_array();
	numbers		= wi_mutable_set();
	
	if(wi_array_count(strings) > wd_settings->messagepictures)
		return 542;
	
	wi_lock_lock(wd_pictures_lock);
	
	for(i = 0; i < wi_array_count(strings) && code != 542; i++) {
		if(!wd_text_parse_number(wi_string_cstring(WI_ARRAY(strings, i)), INT64_MAX, &number) ||
		   wi_set_contains_data(numbers, wi_number_with_int64(number))) {
			code = 542;
			
			break;
		}
		
		wi_mutable_set_add_data(numbers, wi_number_with_int64(number));
		
		picture = wd_pictures_picture_with_number(number);
		
		if(picture && picture->user == user && picture->state == WD_PICTURE_READY) {
			wi_mutable_array_add_data(taken, picture);
			wi_mutable_array_add_data(attributes, picture->attributes);
		} else {
			code = 540;
		}
	}
	
	for(i = 0; i < wi_array_count(taken) && code == 0; i++) {
		picture			= WI_ARRAY(taken, i);
		picture->state	= WD_PICTURE_TAKEN;
	}
	
	wi_lock_unlock(wd_pictures_lock);
	
	*pictures = attributes;
	
	return code;
}



/* If the message was not sent. None of this does anything if there are no pictures, for which NULL can stand. */
void wd_pictures_give_back(wi_array_t *pictures) {
	wd_picture_t	*picture;
	wi_uinteger_t	i;
	
	if(!pictures)
		return;
	
	wd_pictures_remove_files(pictures);
	
	wi_lock_lock(wd_pictures_lock);
	
	for(i = 0; i < wi_array_count(pictures); i++) {
		picture = wd_pictures_picture_with_number(((wd_store_picture_t *) WI_ARRAY(pictures, i))->number);
		
		if(picture)
			picture->state = WD_PICTURE_READY;
	}
	
	wi_lock_unlock(wd_pictures_lock);
}



/* For a message that everybody can see, before it is sent. A picture without a file is no error, as new clients don't need it. */
void wd_pictures_add_files(wi_array_t *pictures) {
	wd_store_picture_t	*picture;
	wi_uinteger_t		i, count = pictures ? wi_array_count(pictures) : 0;
	
	for(i = 0; i < count; i++) {
		picture			= WI_ARRAY(pictures, i);
		picture->file	= wi_retain(wd_attachments_add(wd_pictures_new_path(picture->number), picture->number, picture->name, picture->type));
	}
}



void wd_pictures_remove_files(wi_array_t *pictures) {
	wd_store_picture_t	*picture;
	wi_uinteger_t		i, count = pictures ? wi_array_count(pictures) : 0;
	
	for(i = 0; i < count; i++) {
		picture = WI_ARRAY(pictures, i);
		
		if(picture->file) {
			wd_pictures_remove_attachment(picture->file);
			wi_release(picture->file);
			picture->file = NULL;
		}
	}
}



/* From now on, the database knows them */
void wd_pictures_were_stored(wi_array_t *pictures) {
	wd_picture_t	*picture;
	uint64_t		number;
	wi_uinteger_t	i;
	
	if(!pictures)
		return;
	
	for(i = 0; i < wi_array_count(pictures); i++) {
		number = ((wd_store_picture_t *) WI_ARRAY(pictures, i))->number;
		
		/* it can be deleted by now */
		if(rename(wi_string_cstring(wd_pictures_new_path(number)), wi_string_cstring(wd_pictures_path(number))) < 0 && errno != ENOENT)
			wi_log_error(WI_STR("Could not rename %@: %s"), wd_pictures_new_path(number), strerror(errno));
	}
	
	wi_lock_lock(wd_pictures_lock);
	
	for(i = 0; i < wi_array_count(pictures); i++) {
		picture = wd_pictures_picture_with_number(((wd_store_picture_t *) WI_ARRAY(pictures, i))->number);
		
		if(picture)
			wi_mutable_array_remove_data(wd_pictures, picture);
	}
	
	wi_lock_unlock(wd_pictures_lock);
	
	wd_pictures_clean_up();
}



/* In a message that was not stored, to these users. The chat is a private one, or 0. */
void wd_pictures_were_delivered(wi_array_t *pictures, wi_array_t *users, wd_cid_t cid) {
	wi_mutable_set_t	*readers;
	wd_picture_t		*picture;
	wi_uinteger_t		i;
	
	if(!pictures)
		return;
	
	readers = wi_mutable_set();
	
	wi_array_rdlock(users);
	
	for(i = 0; i < wi_array_count(users); i++)
		wi_mutable_set_add_data(readers, wd_pictures_key_for_reader(WI_ARRAY(users, i)));
	
	wi_array_unlock(users);
	
	wi_lock_lock(wd_pictures_lock);
	
	for(i = 0; i < wi_array_count(pictures); i++) {
		picture = wd_pictures_picture_with_number(((wd_store_picture_t *) WI_ARRAY(pictures, i))->number);
		
		if(picture) {
			picture->state		= WD_PICTURE_DELIVERED;
			picture->time		= wi_monotonic_time_interval();
			picture->chat		= cid;
			picture->readers	= wi_retain(readers);
			
			wi_release(picture->user);
			picture->user		= NULL;
		}
	}
	
	wi_lock_unlock(wd_pictures_lock);
	
	wd_pictures_clean_up();
}



/* So that nothing has to be changed if the files would stay */
wi_boolean_t wd_pictures_can_remove_files_of_board(uint64_t board) {
	return wd_pictures_enumerate_files_of_board(board, wd_pictures_can_remove_file_of_picture);
}



/* Before it is announced that not everybody can read the board any more. The news file is not written here. Returns false if
   a file may still be there. */
wi_boolean_t wd_pictures_remove_files_of_board(uint64_t board) {
	return wd_pictures_enumerate_files_of_board(board, wd_pictures_remove_file_of_picture_on_board);
}



/* With all of them, also if the function has returned false for one. Then the first error is logged, and the result is false. */
static wi_boolean_t wd_pictures_enumerate_files_of_board(uint64_t board, wd_pictures_file_func_t *function) {
	wi_pool_t			*pool;
	wi_array_t			*pictures;
	wi_string_t			*error, *first_error = NULL;
	wd_store_picture_t	*picture;
	uint64_t			number = 0;
	wi_uinteger_t		i, failed_count = 0;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	while((pictures = wd_store_pictures_with_file(number, WD_PICTURES_BATCH)) && wi_array_count(pictures) > 0) {
		for(i = 0; i < wi_array_count(pictures); i++) {
			picture	= WI_ARRAY(pictures, i);
			number	= picture->number;
			error	= NULL;
			
			if(picture->board == board && !(*function)(picture, &error)) {
				failed_count++;
				
				if(!first_error)
					first_error = wi_retain(error);
			}
		}
		
		wi_pool_drain(pool);
	}
	
	if(failed_count > 0)
		wi_log_error(WI_STR("Could not delete the public files of %lu pictures on board %llu: %@"), failed_count, board, first_error);
	
	wi_release(first_error);
	wi_release(pool);
	
	return (pictures && failed_count == 0);
}



static wi_boolean_t wd_pictures_can_remove_file_of_picture(wd_store_picture_t *picture, wi_string_t **error) {
	return wd_attachments_can_remove(picture->file, error);
}



static wi_boolean_t wd_pictures_remove_file_of_picture_on_board(wd_store_picture_t *picture, wi_string_t **error) {
	wi_boolean_t	news_have_changed;
	
	if(!wd_pictures_remove_file_of_picture(picture, error))
		return false;
	
	wd_pictures_news_have_changed(picture, &news_have_changed);
	
	return true;
}



#pragma mark -

/* For an entry that is changed. NULL if none is left. */
wi_array_t * wd_pictures_by_removing_deleted(wi_array_t *pictures) {
	wi_mutable_array_t	*present_pictures;
	wd_store_picture_t	*picture;
	wi_uinteger_t		i, count = pictures ? wi_array_count(pictures) : 0;
	
	present_pictures = wi_mutable_array();
	
	for(i = 0; i < count; i++) {
		picture = WI_ARRAY(pictures, i);
		
		if(picture->deleted)
			continue;
		
		/* the search for deleted files may not have been there yet */
		if(wd_pictures_file_was_deleted(picture) && wd_store_delete_picture(picture->number)) {
			wd_pictures_clean_up();
			
			continue;
		}
		
		wi_mutable_array_add_data(present_pictures, picture);
	}
	
	return (wi_array_count(present_pictures) > 0) ? present_pictures : NULL;
}



/* To its text, which must be there already */
void wd_pictures_add_to_message(wd_message_t *message, wi_array_t *pictures) {
	if(!pictures)
		return;
	
	wd_message_add_pictures(message,
							wd_pictures_attribute(pictures, true), wd_pictures_attribute(pictures, false),
							wd_pictures_fallback_lines(pictures, true), wd_pictures_fallback_lines(pictures, false));
}



static wi_string_t * wd_pictures_attribute(wi_array_t *pictures, wi_boolean_t paths) {
	wi_mutable_string_t	*string;
	wd_store_picture_t	*picture;
	wi_string_t			*path;
	wi_uinteger_t		i;
	
	string = wi_mutable_string_with_format(WI_STR("pictures="));
	
	for(i = 0; i < wi_array_count(pictures); i++) {
		picture	= WI_ARRAY(pictures, i);
		path	= paths ? wd_pictures_visible_path(picture) : NULL;
		
		wi_mutable_string_append_format(string, WI_STR("%s%llu%c%s%c%llu%c%@%c%@%c%u%c%u"),
			(i > 0) ? WD_GROUP_SEPARATOR_STR : "",
			picture->number,							WD_RECORD_SEPARATOR,
			wd_picture_type_name(picture->type),		WD_RECORD_SEPARATOR,
			picture->size,								WD_RECORD_SEPARATOR,
			picture->name,								WD_RECORD_SEPARATOR,
			path ? path : WI_STR(""),					WD_RECORD_SEPARATOR,
			picture->width,								WD_RECORD_SEPARATOR,
			picture->height);
	}
	
	return string;
}



/* The text for those who don't know pictures */
wi_string_t * wd_pictures_fallback_text(wi_string_t *text, wi_array_t *pictures, wi_boolean_t paths) {
	return pictures ? wd_text_by_appending_lines(text, wd_pictures_fallback_lines(pictures, paths)) : text;
}



static wi_string_t * wd_pictures_fallback_lines(wi_array_t *pictures, wi_boolean_t paths) {
	wi_mutable_string_t	*string;
	wd_store_picture_t	*picture;
	wi_string_t			*path;
	wi_uinteger_t		i;
	
	string = wi_mutable_string();
	
	for(i = 0; i < wi_array_count(pictures); i++) {
		picture	= WI_ARRAY(pictures, i);
		path	= paths ? wd_pictures_visible_path(picture) : NULL;
		
		wi_mutable_string_append_format(string, WI_STR("%s[Picture] %@"), (i > 0) ? "\n" : "", path ? path : picture->name);
	}
	
	return string;
}



/* In the files area, or NULL if it is not there */
static wi_string_t * wd_pictures_visible_path(wd_store_picture_t *picture) {
	if(!picture->file || picture->deleted || !wd_attachments_are_enabled())
		return NULL;
	
	return wi_string_with_format(WI_STR("/%@"), picture->file);
}
