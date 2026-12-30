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

#include <wired/wired.h>
#include <string.h>
#include <errno.h>

#include "client.h"
#include "files.h"
#include "main.h"
#include "terminal.h"
#include "text.h"
#include "transfers.h"
#include "windows.h"

static void							wr_transfer_dealloc(wi_runtime_instance_t *);

static wr_tid_t						wr_transfer_tid(void);

static wi_string_t *				wr_transfer_local_path(wr_transfer_t *, wr_file_t *);
static wi_boolean_t					wr_transfer_path_is_link(wi_string_t *);
static void							wr_transfer_download_add_files(wr_transfer_t *, wi_array_t *);
static void							wr_transfer_upload_remove_files(wr_transfer_t *, wi_array_t *);
static void							wr_transfer_close_connection(wr_transfer_t *);
static void							wr_transfer_skip_file(wr_transfer_t *);
static void							wr_transfer_next_file(wr_transfer_t *);


wi_string_t							*wr_download_path;
wi_mutable_array_t					*wr_transfers;

static wi_runtime_id_t				wr_transfer_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wr_transfer_runtime_class = {
	"wr_transfer_t",
	wr_transfer_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};



void wr_transfers_init(void) {
	wr_transfer_runtime_id = wi_runtime_register_class(&wr_transfer_runtime_class);

	wr_transfers = wi_array_init(wi_mutable_array_alloc());

	wr_transfers_set_download_path(WI_STR("~/Downloads"));
}



void wr_transfers_clear(void) {
	wi_mutable_array_remove_all_data(wr_transfers);
}



#pragma mark -

void wr_runloop_download_callback(wi_socket_t *socket) {
	wr_transfer_t	*transfer;
	wi_string_t		*remote_path;
	char			buf[8192];
	wi_integer_t	bytes;
	
	transfer = wr_transfers_transfer_with_socket(socket);
	
	if(!transfer)
		return;
	
	bytes = wi_socket_read_buffer(socket, 0.1, buf, sizeof(buf));
	
	/* an incomplete TLS record */
	if(bytes < 0 && wi_error_domain() == WI_ERROR_DOMAIN_ERRNO && wi_error_code() == ETIMEDOUT)
		return;
	
	remote_path = wi_array_first_data(transfer->remote_paths);
	
	if(bytes > 0) {
		transfer->activity_time = wi_monotonic_time_interval();
		
		if((wi_file_offset_t) bytes > transfer->file_size - transfer->file_transferred) {
			wr_printf_prefix(WI_STR("Transfer of \"%@\" failed: The server sent more than the size of the file"),
				remote_path);
			
			wr_transfer_skip_file(transfer);
			
			return;
		}

		transfer->file_transferred += bytes;
		transfer->total_transferred += bytes;
		wr_received_bytes += bytes;
		
		if(wi_file_write_buffer(transfer->file, buf, bytes) != bytes) {
			wr_printf_prefix(WI_STR("Could not write to %@: %m"),
				wi_array_first_data(transfer->local_paths));

			wr_transfer_stop(transfer);
		} else {
			wr_draw_transfers(false);
		}
	} else {
		if(transfer->file_transferred == transfer->file_size)
			transfer->state = WR_TRANSFER_FINISHED;
		else if(bytes < 0)
			wr_printf_prefix(WI_STR("Transfer of \"%@\" failed: %m"), remote_path);
		else
			wr_printf_prefix(WI_STR("Transfer of \"%@\" stopped"), remote_path);

		wr_transfer_skip_file(transfer);
	}
}



void wr_runloop_upload_callback(wi_socket_t *socket) {
	wr_transfer_t	*transfer;
	wi_string_t		*remote_path;
	char			buf[8192];
	wi_integer_t	bytes;

	transfer = wr_transfers_transfer_with_socket(socket);
	
	if(!transfer)
		return;
	
	remote_path = wi_array_first_data(transfer->remote_paths);
	
	if(transfer->file_transferred == transfer->file_size) {
		/* the server closes the connection when it has got everything */
		bytes = wi_socket_read_buffer(socket, 0.1, buf, sizeof(buf));
		
		if(bytes > 0 || (bytes < 0 && wi_error_domain() == WI_ERROR_DOMAIN_ERRNO && wi_error_code() == ETIMEDOUT))
			return;

		if(bytes == 0)
			transfer->state = WR_TRANSFER_FINISHED;
		else
			wr_printf_prefix(WI_STR("Transfer of \"%@\" failed: %m"), remote_path);
		
		wr_transfer_skip_file(transfer);
		
		return;
	}
	
	bytes = wi_file_read_buffer(transfer->file, buf, WI_MIN(sizeof(buf), transfer->file_size - transfer->file_transferred));
	
	if(bytes <= 0) {
		if(bytes < 0) {
			wr_printf_prefix(WI_STR("Could not read from %@: %m"),
				wi_array_first_data(transfer->local_paths));
		} else {
			wr_printf_prefix(WI_STR("Transfer of \"%@\" stopped, the file has become shorter"),
				remote_path);
		}
		
		wr_transfer_skip_file(transfer);
		
		return;
	}
	
	bytes = wi_socket_write_buffer(socket, 15.0, buf, bytes);
	
	if(bytes <= 0) {
		wr_printf_prefix(WI_STR("Transfer of \"%@\" failed: %m"), remote_path);
		
		wr_transfer_stop(transfer);
		
		return;
	}
	
	transfer->activity_time = wi_monotonic_time_interval();
	transfer->file_transferred += bytes;
	transfer->total_transferred += bytes;
	wr_transferred_bytes += bytes;
	
	if(transfer->file_transferred == transfer->file_size)
		wi_socket_set_direction(socket, WI_SOCKET_READ);
	
	wr_draw_transfers(false);
}



#pragma mark -

/* the server has replied with an error */
void wr_transfers_request_failed(wr_request_t request) {
	wr_transfer_t		*transfer;
	
	transfer = wr_transfers_transfer_with_request(request);
	
	if(!transfer)
		return;
	
	if(transfer->recursive && !transfer->listed) {
		wr_printf_prefix(WI_STR("Could not list \"%@\", transfer stopped"), transfer->master_path);
		
		wr_transfer_stop(transfer);
	}
	else if(wi_array_count(transfer->remote_paths) > 0) {
		wr_transfer_skip_file(transfer);
	}
	else {
		wr_transfer_stop(transfer);
	}
}



/* the server has gone on to the next command, but a file that was requested may still be queued */
void wr_transfers_request_ignored(wr_request_t request) {
	wr_transfer_t		*transfer;
	
	transfer = wr_transfers_transfer_with_request(request);
	
	if(transfer && !transfer->file) {
		wr_printf_prefix(WI_STR("Transfer of \"%@\" failed: Invalid reply from server"), transfer->master_path);
		
		wr_transfers_request_failed(request);
	}
}



/* the server could not open a file whose turn has come */
void wr_transfers_queued_failed(void) {
	wr_transfer_t		*transfer;
	
	transfer = wr_transfers_queued_transfer();
	
	if(transfer)
		wr_transfer_skip_file(transfer);
}



void wr_transfers_stop_stalled(void) {
	wi_enumerator_t		*enumerator;
	wr_transfer_t		*transfer;
	
	enumerator = wi_array_data_enumerator(wr_transfers);
	
	while((transfer = wi_enumerator_next_data(enumerator))) {
		if(transfer->state == WR_TRANSFER_RUNNING &&
		   wi_monotonic_time_interval() - transfer->activity_time > WR_TRANSFERS_TIMEOUT) {
			wr_printf_prefix(WI_STR("Transfer of \"%@\" failed: No data for %.0f seconds"),
				wi_array_first_data(transfer->remote_paths), WR_TRANSFERS_TIMEOUT);
			
			wr_transfer_skip_file(transfer);
			
			/* the list of transfers has changed */
			return;
		}
	}
}



#pragma mark -

void wr_transfers_set_download_path(wi_string_t *download_path) {
	if(wi_is_equal(download_path, wr_download_path))
		return;
	
	wi_release(wr_download_path);
	wr_download_path = wi_retain(download_path);
	
	wr_printf_prefix(WI_STR("Using download path %@"), download_path);
}



#pragma mark -

void wr_transfers_download(wi_string_t *path) {
	wr_transfer_t		*transfer;
	
	transfer = wi_autorelease(wr_transfer_init_download(wr_transfer_alloc()));
	
	/* the root folder has no name of its own */
	transfer->name = wi_retain(wi_is_equal(path, WI_STR("/")) ? wr_host : wi_string_last_path_component(path));
	transfer->master_path = wi_retain(path);
	
	wi_mutable_array_add_data(wr_transfers, transfer);
	
	if(transfer->tid == 1)
		wr_transfer_start(transfer);
}



void wr_transfers_upload(wi_string_t *path) {
	wr_transfer_t		*transfer;
	wr_file_t			*file;
	
	transfer = wi_autorelease(wr_transfer_init_upload(wr_transfer_alloc()));
	transfer->source_path = wi_retain(wr_files_local_path(path));
	transfer->name = wi_retain(wi_string_last_path_component(transfer->source_path));
	transfer->master_path = wi_retain(wr_files_full_path(transfer->name));
	
	file = wi_autorelease(wr_file_init_with_local_path(wr_file_alloc(), transfer->source_path));
	
	if(!file) {
		wr_printf_prefix(WI_STR("put: Could not open %@: %m"),
			transfer->source_path);
		
		return;
	}
	
	if(!wr_transfer_upload_add_file(transfer, file)) {
		wr_printf_prefix(WI_STR("put: Could not add files from %@: %m"),
			transfer->source_path);
		
		return;
	}
	
	wi_mutable_array_add_data(wr_transfers, transfer);
	
	if(transfer->tid == 1)
		wr_transfer_start(transfer);
}



#pragma mark -

wr_transfer_t * wr_transfer_alloc(void) {
	return wi_runtime_create_instance(wr_transfer_runtime_id, sizeof(wr_transfer_t));
}



wr_transfer_t * wr_transfer_init(wr_transfer_t *transfer) {
	transfer->tid = wr_transfer_tid();
	transfer->remote_paths = wi_array_init(wi_mutable_array_alloc());
	transfer->local_paths = wi_array_init(wi_mutable_array_alloc());
	transfer->files = wi_array_init(wi_mutable_array_alloc());
	transfer->listing = wi_array_init(wi_mutable_array_alloc());
	
	return transfer;
}



wr_transfer_t * wr_transfer_init_download(wr_transfer_t *transfer) {
	transfer = wr_transfer_init(transfer);
	
	transfer->type  = WR_TRANSFER_DOWNLOAD;
	
	return transfer;
}



wr_transfer_t * wr_transfer_init_upload(wr_transfer_t *transfer) {
	transfer = wr_transfer_init(transfer);
	
	transfer->type  = WR_TRANSFER_UPLOAD;
	
	return transfer;
}



static void wr_transfer_dealloc(wi_runtime_instance_t *instance) {
	wr_transfer_t		*transfer = instance;
	
	wr_transfer_close_connection(transfer);

	wi_release(transfer->name);
	wi_release(transfer->master_path);
	wi_release(transfer->source_path);
	wi_release(transfer->remote_paths);
	wi_release(transfer->local_paths);
	wi_release(transfer->files);
	wi_release(transfer->listing);
}



#pragma mark -

static wr_tid_t wr_transfer_tid(void) {
	wr_transfer_t		*transfer;

	if(wi_array_count(wr_transfers) > 0) {
		transfer = wi_array_last_data(wr_transfers);
		
		return transfer->tid + 1;
	}

	return 1;
}



#pragma mark -

/* the server has sent the listing of the folder */
void wr_transfer_add_listing(wr_transfer_t *transfer) {
	if(transfer->type == WR_TRANSFER_DOWNLOAD)
		wr_transfer_download_add_files(transfer, transfer->listing);
	else
		wr_transfer_upload_remove_files(transfer, transfer->listing);
	
	wi_mutable_array_remove_all_data(transfer->listing);
	
	transfer->listed = true;
	
	wr_transfer_start_next_or_stop(transfer);
}



static void wr_transfer_download_add_files(wr_transfer_t *transfer, wi_array_t *files) {
	wi_enumerator_t	*enumerator;
	wr_file_t		*file;
	
	enumerator = wi_array_data_enumerator(files);
	
	while((file = wi_enumerator_next_data(enumerator)))
		wr_transfer_download_add_file(transfer, file);
}



void wr_transfer_download_add_file(wr_transfer_t *transfer, wr_file_t *file) {
	wi_string_t		*local_path;
	
	local_path = wr_transfer_local_path(transfer, file);
	
	if(!local_path) {
		wr_printf_prefix(WI_STR("get: Skipping \"%@\", it could be written outside of the download directory"),
			wr_file_path(file));
		
		transfer->skipped++;
		
		return;
	}

	if(wr_file_type(file) == WR_FILE_FILE) {
		wi_mutable_array_add_data(transfer->remote_paths, wr_file_path(file));
		wi_mutable_array_add_data(transfer->local_paths, local_path);
		wi_mutable_array_add_data(transfer->files, file);
		
		transfer->total_size += wr_file_size(file);
	}
	else if(!wi_fs_path_exists(local_path, NULL) && !wi_fs_create_directory(local_path, 0755)) {
		wr_printf_prefix(WI_STR("get: Unable to create directory at %@: %m"),
			local_path);
		
		transfer->skipped++;
	}
	
	/* the server does not list what is in it */
	if(wr_file_type(file) != WR_FILE_FILE && wr_file_size(file) > 0 &&
	   wi_array_count(wi_string_path_components(wr_file_path(file))) >=
	   wi_array_count(wi_string_path_components(transfer->master_path)) + WR_FILES_MAX_LEVEL) {
		wr_printf_prefix(WI_STR("get: Skipping the contents of \"%@\", it is more than %u folders deep"),
			wr_file_path(file), WR_FILES_MAX_LEVEL);
		
		transfer->skipped++;
	}
}



/*
	Returns where to store a file, and creates the folders above it. The paths come from
	the server, so they may only add plain names to the download folder. Returns NULL if
	they contain anything else.
*/

static wi_string_t * wr_transfer_local_path(wr_transfer_t *transfer, wr_file_t *file) {
	wi_mutable_array_t	*names;
	wi_string_t			*path, *prefix, *name;
	wi_uinteger_t		i, count;
	
	names	= wi_mutable_array();
	path	= wr_file_path(file);
	
	wi_mutable_array_add_data(names, transfer->name);
	
	if(!wi_is_equal(path, transfer->master_path)) {
		prefix = transfer->master_path;
		
		if(!wi_string_has_suffix(prefix, WI_STR("/")))
			prefix = wi_string_by_appending_string(prefix, WI_STR("/"));
		
		if(!transfer->recursive || !wi_string_has_prefix(path, prefix))
			return NULL;
		
		wi_mutable_array_add_data_from_array(names, wi_string_components_separated_by_string(
			wi_string_substring_from_index(path, wi_string_length(prefix)), WI_STR("/")));
	}
	
	count = wi_array_count(names);
	
	for(i = 0; i < count; i++) {
		name = WI_ARRAY(names, i);
		
		if(wi_string_length(name) == 0 || wi_is_equal(name, WI_STR(".")) || wi_is_equal(name, WI_STR("..")) ||
		   wi_string_contains_string(name, WI_STR("/"), 0))
			return NULL;
	}
	
	path = wr_files_local_path(wr_download_path);
	
	for(i = 0; i < count; i++) {
		wi_fs_create_directory(path, 0755);
		
		path = wi_string_by_appending_path_component(path, wr_text_printable_line(WI_ARRAY(names, i)));
		
		if(wr_transfer_path_is_link(path))
			return NULL;
	}
	
	if(wr_transfer_path_is_link(wi_string_by_appending_string(path, WI_STR(WR_TRANSFERS_SUFFIX))))
		return NULL;
	
	return path;
}



static wi_boolean_t wr_transfer_path_is_link(wi_string_t *path) {
	wi_fs_stat_t	sb;
	
	return (wi_fs_lstat_path(path, &sb) && S_ISLNK(sb.mode));
}



wi_boolean_t wr_transfer_upload_add_file(wr_transfer_t *transfer, wr_file_t *file) {
	WI_FTS			*fts = NULL;
	WI_FTSENT		*p;
	wi_string_t		*local_path, *remote_path;
	wr_file_t		*fts_file;
	char			*paths[2];
	
	if(wr_file_type(file) == WR_FILE_FILE) {
		wi_mutable_array_add_data(transfer->local_paths, wr_file_path(file));
		wi_mutable_array_add_data(transfer->remote_paths, wr_files_full_path(transfer->name));
		wi_mutable_array_add_data(transfer->files, file);
		
		transfer->total_size += wr_file_size(file);
	} else {
		transfer->recursive = true;

		paths[0] = (char *) wi_string_cstring(wr_file_path(file));
		paths[1] = NULL;
		
		errno = 0;
		fts = wi_fts_open(paths, WI_FTS_NOSTAT | WI_FTS_LOGICAL, NULL);
		
		if(!fts)
			return false;
		
		if(fts && errno != 0) {
			wi_fts_close(fts);
			
			return false;
		}
		
		wr_send_ping(WR_REQUEST_FOLDERS);
		
		while((p = wi_fts_read(fts))) {
			if(p->fts_level > WR_FILES_MAX_LEVEL) {
				if(p->fts_info != WI_FTS_DP && p->fts_name[0] != '.') {
					wr_printf_prefix(WI_STR("put: Skipping %s, it is more than %u folders deep"),
						p->fts_path, WR_FILES_MAX_LEVEL);
					
					transfer->skipped++;
				}
				
				wi_fts_set(fts, p, WI_FTS_SKIP);
				
				continue;
			}
			
			switch(p->fts_info) {
				case WI_FTS_DC:
					errno = ELOOP;
					
					wr_printf_prefix(WI_STR("put: Could not read %s: %s"),
						p->fts_path, strerror(errno));
					
					transfer->skipped++;
					
					continue;
					break;
					
				case WI_FTS_DP:
					continue;
					break;
					
				case WI_FTS_DNR:
				case WI_FTS_ERR:
					wr_printf_prefix(WI_STR("put: Could not read %s: %s"),
						p->fts_path, strerror(p->fts_errno));
					
					transfer->skipped++;
					
					continue;
					break;
			}
			
			if(p->fts_name[0] == '.') {
				wi_fts_set(fts, p, WI_FTS_SKIP);
				
				continue;
			}
			
			local_path = wi_string_with_cstring(p->fts_path);
			remote_path = wi_string_by_normalizing_path(wi_string_by_appending_path_component(transfer->master_path,
				wi_string_substring_from_index(local_path, wi_string_length(transfer->source_path))));
			
			if(p->fts_info == WI_FTS_D) {
				wr_send_command(WI_STR("FOLDER %#@"), remote_path);
			} else {
				fts_file = wr_file_init_with_local_path(wr_file_alloc(), local_path);
				
				if(!fts_file) {
					wr_printf_prefix(WI_STR("put: Could not open %@: %m"), local_path);
					
					transfer->skipped++;
					
					continue;
				}
				
				wi_mutable_array_add_data(transfer->local_paths, local_path);
				wi_mutable_array_add_data(transfer->remote_paths, remote_path);

				transfer->total_size += wr_file_size(fts_file);
				wi_mutable_array_add_data(transfer->files, fts_file);
				wi_release(fts_file);
			}
		}
		
		wi_fts_close(fts);
		
		wr_send_ping(WR_REQUEST_NONE);
	}
	
	return true;
}



static void wr_transfer_upload_remove_files(wr_transfer_t *transfer, wi_array_t *files) {
	wi_enumerator_t		*enumerator;
	wr_file_t			*file;
	wi_uinteger_t		i, count;
	
	count = wi_array_count(transfer->remote_paths);
	enumerator = wi_array_data_enumerator(files);
	
	while((file = wi_enumerator_next_data(enumerator))) {
		for(i = 0; i < count; i++) {
			if(wi_is_equal(wr_file_path(file), WI_ARRAY(transfer->remote_paths, i))) {
				transfer->total_size -= wr_file_size(WI_ARRAY(transfer->files, i));
				
				wi_mutable_array_remove_data_at_index(transfer->remote_paths, i);
				wi_mutable_array_remove_data_at_index(transfer->local_paths, i);
				wi_mutable_array_remove_data_at_index(transfer->files, i);
				
				count--;
				
				break;
			}
		}
	}
}



#pragma mark -

void wr_transfer_start(wr_transfer_t *transfer) {
	if(transfer->state != WR_TRANSFER_WAITING)
		return;
	
	if(transfer->type == WR_TRANSFER_DOWNLOAD) {
		wr_transfer_send_request(transfer, wi_string_with_format(WI_STR("STAT %#@"),
			wi_array_count(transfer->remote_paths) == 0
				? transfer->master_path
				: wi_array_first_data(transfer->remote_paths)));
	}
	else if(transfer->recursive && !transfer->listed) {
		wr_transfer_send_request(transfer, wi_string_with_format(WI_STR("LISTRECURSIVE %#@"), transfer->master_path));
	}
	else {
		wr_transfer_request(transfer);
	}
}



void wr_transfer_send_request(wr_transfer_t *transfer, wi_string_t *command) {
	transfer->state = WR_TRANSFER_REQUESTED;
	transfer->request = wr_request_number();
	
	wr_send_ping(transfer->request);
	wr_send_command(WI_STR("%@"), command);
	wr_send_ping(WR_REQUEST_NONE);
}



void wr_transfer_start_next_or_stop(wr_transfer_t *transfer) {
	if(wi_array_count(transfer->remote_paths) > 0) {
		transfer->state = WR_TRANSFER_WAITING;
		
		wr_transfer_start(transfer);
	} else {
		if(transfer->recursive) {
			wr_printf_prefix(WI_STR("Finished directory %@ of \"%@\"%@"),
				transfer->type == WR_TRANSFER_DOWNLOAD ? WI_STR("download") : WI_STR("upload"),
				transfer->master_path,
				transfer->skipped == 0
					? WI_STR("")
					: wi_string_with_format(WI_STR(", but %@ not transferred"),
						transfer->skipped == 1
							? WI_STR("1 item was")
							: wi_string_with_format(WI_STR("%lu items were"), transfer->skipped)));
		}

		wr_transfer_stop(transfer);
	}
}



void wr_transfer_request(wr_transfer_t *transfer) {
	wi_string_t			*local_path;
	wi_fs_stat_t		sb;

	if(wi_array_count(transfer->local_paths) == 0) {
		wr_transfer_start_next_or_stop(transfer);
		
		return;
	}
	
	local_path				= wi_array_first_data(transfer->local_paths);
	transfer->file_offset	= 0;

	if(transfer->type == WR_TRANSFER_DOWNLOAD) {
		if(wi_fs_stat_path(local_path, &sb)) {
			if(transfer->recursive) {
				transfer->total_transferred += sb.size;
				transfer->total_offset += sb.size;
			} else {
				wr_printf_prefix(WI_STR("get: File already exists at %@"),
					 local_path);
			}
			
			wr_transfer_next_file(transfer);
			
			return;
		}
		
		transfer->file_size = wr_file_size(wi_array_first_data(transfer->files));
		
		local_path = wi_string_by_appending_string(local_path, WI_STR(WR_TRANSFERS_SUFFIX));
		
		/* resume if the beginning is the same, which can't be checked for files smaller than the checksum covers */
		if(wi_fs_stat_path(local_path, &sb) && sb.size >= WR_CHECKSUM_SIZE) {
			if(sb.size > transfer->file_size || !wi_is_equal(transfer->checksum, wi_fs_sha1_for_path(local_path, WR_CHECKSUM_SIZE))) {
				wr_printf_prefix(WI_STR("get: Checksum mismatch, %@ is a part of another file"),
					local_path);
				
				wr_transfer_skip_file(transfer);
				
				return;
			}

			transfer->file_offset = sb.size;
		}
		
		transfer->file = wi_retain(wi_file_for_updating(local_path));
		
		if(!transfer->file || !wi_file_truncate(transfer->file, transfer->file_offset)) {
			wr_printf_prefix(WI_STR("get: Could not open %@: %m"),
				local_path);
			
			wr_transfer_skip_file(transfer);
			
			return;
		}
	
		wr_transfer_send_request(transfer, wi_string_with_format(WI_STR("GET %#@%c%llu"),
			wi_array_first_data(transfer->remote_paths),	WR_FIELD_SEPARATOR,
			transfer->file_offset));
	} else {
		transfer->file = wi_retain(wi_file_for_reading(local_path));
		 
		if(!transfer->file || !wi_fs_stat_path(local_path, &sb)) {
			wr_printf_prefix(WI_STR("put: Could not open %@: %m"),
				local_path);
			
			wr_transfer_skip_file(transfer);
			
			return;
		}

		transfer->file_size = sb.size;
		
		wr_transfer_send_request(transfer, wi_string_with_format(WI_STR("PUT %#@%c%llu%c%#@"),
			wi_array_first_data(transfer->remote_paths),	WR_FIELD_SEPARATOR,
			transfer->file_size,							WR_FIELD_SEPARATOR,
			wi_fs_sha1_for_path(local_path, WR_CHECKSUM_SIZE)));
	}
}



void wr_transfer_open(wr_transfer_t *transfer, wi_file_offset_t offset, wi_string_t *key) {
	wi_address_t		*address;
	wi_string_t			*remote_path;
	
	remote_path = wi_array_first_data(transfer->remote_paths);
	
	/* the server chooses where to resume an upload, but a download has to continue the local file */
	if(transfer->type == WR_TRANSFER_DOWNLOAD ? (offset != transfer->file_offset) : (offset > transfer->file_size)) {
		wr_printf_prefix(WI_STR("Transfer of \"%@\" failed: Invalid offset from server"), remote_path);
		
		wr_transfer_skip_file(transfer);
		
		return;
	}
	
	address = wi_autorelease(wi_copy(wr_address));
	wi_address_set_port(address, wi_address_port(address) + 1);
	
	transfer->state				= WR_TRANSFER_RUNNING;
	transfer->total_offset		+= offset;
	transfer->file_transferred	= offset;
	transfer->total_transferred	+= offset;
	transfer->start_time		= wi_monotonic_time_interval();
	transfer->activity_time		= transfer->start_time;
	transfer->socket			= wi_socket_init_with_address(wi_socket_alloc(), address, WI_SOCKET_TCP);
	
	if(!transfer->socket ||
	   !wi_socket_connect(transfer->socket, 15.0) ||
	   !wi_socket_connect_tls(transfer->socket, wr_socket_tls, 15.0)) {
		wr_printf_prefix(WI_STR("Could not connect to %@: %m"), wi_address_string(address));
		
		wr_transfer_skip_file(transfer);
		
		return;
	}
	
	/* the key must not go to anyone else than the server of the control connection */
	if(!wi_is_equal(wi_socket_certificate_fingerprint(transfer->socket), wr_fingerprint)) {
		wr_printf_prefix(WI_STR("WARNING: The certificate for transfers differs from the one of the server, transfer of \"%@\" stopped"),
			remote_path);
		
		wr_transfer_stop(transfer);
		
		return;
	}
	
	wi_socket_set_interactive(transfer->socket, false);
	wi_file_seek(transfer->file, offset);
	
	if(transfer->type == WR_TRANSFER_DOWNLOAD) {
		wi_socket_set_direction(transfer->socket, WI_SOCKET_READ);
		wr_runloop_add_socket(transfer->socket, wr_runloop_download_callback);
	} else {
		wi_socket_set_direction(transfer->socket, offset == transfer->file_size ? WI_SOCKET_READ : WI_SOCKET_WRITE);
		wr_runloop_add_socket(transfer->socket, wr_runloop_upload_callback);
	}
	
	wr_send_command_on_socket(transfer->socket, WI_STR("TRANSFER %#@"), key);
	
	wr_printf_prefix(WI_STR("Starting transfer of \"%@\""), remote_path);
	
	wr_draw_transfers(true);
}



/* finishes the current file, whether it was transferred or not, and goes on with the next one */
static void wr_transfer_skip_file(wr_transfer_t *transfer) {
	wi_string_t		*local_path;
	
	if(transfer->state == WR_TRANSFER_FINISHED) {
		local_path = wi_array_first_data(transfer->local_paths);
		
		if(transfer->type == WR_TRANSFER_DOWNLOAD &&
		   !wi_fs_rename_path(wi_string_by_appending_string(local_path, WI_STR(WR_TRANSFERS_SUFFIX)), local_path)) {
			wr_printf_prefix(WI_STR("Could not rename %@: %m"), local_path);
		} else {
			wr_printf_prefix(WI_STR("Transfer of \"%@\" completed"),
				wi_array_first_data(transfer->remote_paths));
		}
	} else {
		transfer->skipped++;
	}
	
	wr_transfer_next_file(transfer);
}



static void wr_transfer_next_file(wr_transfer_t *transfer) {
	wr_transfer_close_connection(transfer);
	
	wi_mutable_array_remove_data_at_index(transfer->remote_paths, 0);
	wi_mutable_array_remove_data_at_index(transfer->local_paths, 0);
	wi_mutable_array_remove_data_at_index(transfer->files, 0);
	
	wr_transfer_start_next_or_stop(transfer);
}



static void wr_transfer_close_connection(wr_transfer_t *transfer) {
	wi_release(transfer->file);
	transfer->file = NULL;

	wi_release(transfer->checksum);
	transfer->checksum = NULL;

	if(transfer->socket) {
		wr_runloop_remove_socket(transfer->socket);
		wi_socket_close(transfer->socket);
		wi_release(transfer->socket);
		transfer->socket = NULL;
	}
}



void wr_transfer_stop(wr_transfer_t *transfer) {
	/* also closes the connection */
	wi_mutable_array_remove_data(wr_transfers, transfer);

	transfer = wi_array_first_data(wr_transfers);

	if(transfer) {
		wi_thread_sleep(0.1);
		
		wr_transfer_start(transfer);
	}

	wr_terminal_redraw();
}



#pragma mark -

wr_transfer_t * wr_transfers_transfer_with_tid(wr_tid_t tid) {
	wi_enumerator_t	*enumerator;
	wr_transfer_t   *transfer;

	enumerator = wi_array_data_enumerator(wr_transfers);
	
	while((transfer = wi_enumerator_next_data(enumerator))) {
		if(transfer->tid == tid)
			return transfer;
	}

	return NULL;
}



/* the transfer that waits for the reply to the request */
wr_transfer_t * wr_transfers_transfer_with_request(wr_request_t request) {
	wi_enumerator_t	*enumerator;
	wr_transfer_t   *transfer;

	if(request < WR_REQUEST_NUMBERED)
		return NULL;

	enumerator = wi_array_data_enumerator(wr_transfers);
	
	while((transfer = wi_enumerator_next_data(enumerator))) {
		if(transfer->request == request && transfer->state == WR_TRANSFER_REQUESTED)
			return transfer;
	}

	return NULL;
}



/* the transfer that waits until the server starts it */
wr_transfer_t * wr_transfers_queued_transfer(void) {
	wi_enumerator_t	*enumerator;
	wr_transfer_t   *transfer;

	enumerator = wi_array_data_enumerator(wr_transfers);
	
	while((transfer = wi_enumerator_next_data(enumerator))) {
		if(transfer->file && (transfer->state == WR_TRANSFER_REQUESTED || transfer->state == WR_TRANSFER_QUEUED))
			return transfer;
	}

	return NULL;
}



wr_transfer_t * wr_transfers_transfer_with_remote_path(wi_string_t *remote_path) {
	wi_enumerator_t	*enumerator, *path_enumerator;
	wi_string_t		*path;
	wr_transfer_t   *transfer;

	enumerator = wi_array_data_enumerator(wr_transfers);
	
	while((transfer = wi_enumerator_next_data(enumerator))) {
		if(wi_is_equal(transfer->master_path, remote_path))
			return transfer;

		path_enumerator = wi_array_data_enumerator(transfer->remote_paths);
		
		while((path = wi_enumerator_next_data(path_enumerator))) {
			if(wi_is_equal(path, remote_path))
				return transfer;
		}
	}

	return NULL;
}



wr_transfer_t * wr_transfers_transfer_with_socket(wi_socket_t *socket) {
	wi_enumerator_t	*enumerator;
	wr_transfer_t   *transfer;

	enumerator = wi_array_data_enumerator(wr_transfers);
	
	while((transfer = wi_enumerator_next_data(enumerator))) {
		if(transfer->socket == socket)
			return transfer;
	}

	return NULL;
}
