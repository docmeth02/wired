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

#include <sys/stat.h>
#include <fnmatch.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <wired/wired.h>

#include "client.h"
#include "commands.h"
#include "files.h"
#include "main.h"
#include "text.h"
#include "windows.h"

struct _wr_file {
	wi_runtime_base_t				base;
	
	wr_file_type_t					type;
	wi_file_offset_t				size;
	
	wi_string_t						*name;
	wi_string_t						*path;
};


static wi_boolean_t					wr_files_list(wi_string_t *, wi_time_interval_t);
static wi_array_t *					wr_files_paths_for_pattern(wi_string_t *);
static wi_array_t *					wr_files_matching_paths(wi_string_t *, wi_string_t *);
static wi_boolean_t					wr_files_has_wildcards(wi_string_t *);
static wi_string_t *				wr_files_unescaped_pattern(wi_string_t *);

static void							wr_file_dealloc(wi_runtime_instance_t *);
static wi_string_t *				wr_file_description(wi_runtime_instance_t *);

wi_string_t *						wr_files_cwd;
wi_mutable_array_t					*wr_files;

/* the listing that wire waits for */
wr_request_t						wr_files_request = WR_REQUEST_LISTING;

static wi_string_t					*wr_files_server;

static wi_runtime_id_t				wr_file_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t			wr_file_runtime_class = {
	"wr_file_t",
	wr_file_dealloc,
	NULL,
	NULL,
	wr_file_description,
	NULL
};


void wr_files_init(void) {
	wr_file_runtime_id = wi_runtime_register_class(&wr_file_runtime_class);

	wr_files = wi_array_init(wi_mutable_array_alloc());
	
	wr_files_cwd = wi_string_init_with_cstring(wi_string_alloc(), "/");
}



void wr_files_clear(void) {
	wi_mutable_array_remove_all_data(wr_files);
}



wi_boolean_t wr_files_is_request(wr_request_t request) {
	return (request == WR_REQUEST_LISTING || request == wr_files_request);
}



/* the working directory is kept when connecting to the same server again */
void wr_files_reset_cwd(wi_string_t *host, wi_uinteger_t port) {
	wi_string_t		*server;
	
	server = wi_string_with_format(WI_STR("%@:%lu"), host, port);
	
	if(wi_is_equal(server, wr_files_server))
		return;
	
	wi_release(wr_files_server);
	wr_files_server = wi_retain(server);
	
	wi_release(wr_files_cwd);
	wr_files_cwd = wi_retain(WI_STR("/"));
}



/* gets the files into wr_files while the user can't type, returns false if they did not arrive completely */
static wi_boolean_t wr_files_list(wi_string_t *path, wi_time_interval_t timeout) {
	wr_files_request = wr_request_number();
	
	wr_send_ping(wr_files_request);
	wr_send_command(WI_STR("LIST %@"), path);
	wr_send_ping(WR_REQUEST_NONE);
	
	if(!wr_runloop_run_for_message(411, timeout)) {
		/* also drops what still arrives */
		wr_files_request = WR_REQUEST_LISTING;
		wr_files_clear();
		
		return false;
	}
	
	return true;
}



#pragma mark -

/* names of folders end with a slash */
wi_array_t * wr_file_completions(wi_string_t *text, wi_boolean_t directories) {
	wi_enumerator_t		*enumerator;
	wi_mutable_array_t	*array;
	wi_string_t			*directory_path, *name, *path;
	wr_file_t			*file;
	wi_boolean_t		root;
	
	array = wi_mutable_array();
	
	if(wi_string_has_suffix(text, WI_STR("/"))) {
		directory_path	= text;
		name			= WI_STR("");
	} else {
		directory_path	= wi_string_by_deleting_last_path_component(text);
		name			= wi_string_last_path_component(text);
	}
	
	if(!wr_files_list(wr_files_full_path(directory_path), 3.0))
		return array;
	
	root		= wi_is_equal(name, WI_STR("/"));
	enumerator	= wi_array_data_enumerator(wr_files);
	
	while((file = wi_enumerator_next_data(enumerator))) {
		if(file->type == WR_FILE_FILE && directories)
			continue;
		
		/* the user could not see what the name contains */
		if(!wi_is_equal(wr_text_printable_line(file->name), file->name))
			continue;
		
		if(root || wi_string_index_of_string(file->name, name, WI_STRING_SMART_CASE_INSENSITIVE) == 0) {
			path = wi_string_by_appending_path_component(directory_path, file->name);
			
			if(file->type != WR_FILE_FILE)
				path = wi_string_by_appending_string(path, WI_STR("/"));
			
			wi_mutable_array_add_data(array, path);
		}
	}
	
	return array;
}



wi_array_t * wr_local_file_completions(wi_string_t *text) {
	wi_enumerator_t		*enumerator;
	wi_mutable_array_t	*array;
	wi_array_t			*names;
	wi_string_t			*directory, *path, *prefix, *name, *match;
	wi_uinteger_t		index;
	wi_boolean_t		is_directory;
	
	array		= wi_mutable_array();
	index		= wi_string_index_of_string(text, WI_STR("/"), WI_STRING_BACKWARDS);
	directory	= (index == WI_NOT_FOUND) ? WI_STR("") : wi_string_substring_to_index(text, index + 1);
	prefix		= (index == WI_NOT_FOUND) ? text : wi_string_substring_from_index(text, index + 1);
	path		= (index == WI_NOT_FOUND) ? WI_STR(".") : wr_files_local_path(directory);
	names		= wi_fs_directory_contents_at_path(path);
	
	if(!names)
		return array;
	
	enumerator = wi_array_data_enumerator(names);
	
	while((name = wi_enumerator_next_data(enumerator))) {
		if(!wi_string_has_prefix(name, prefix))
			continue;
		
		match = wi_string_by_appending_string(directory, name);
		
		if(wi_fs_path_exists(wi_string_by_appending_path_component(path, name), &is_directory) && is_directory)
			match = wi_string_by_appending_string(match, WI_STR("/"));
		
		wi_mutable_array_add_data(array, match);
	}
	
	return array;
}



#pragma mark -

wi_string_t * wr_files_full_path(wi_string_t *path) {
	wi_string_t		*fullpath;
	
	if(wi_string_has_prefix(path, WI_STR("/")))
		fullpath = wi_autorelease(wi_copy(path));
	else
		fullpath = wi_string_by_appending_path_component(wr_files_cwd, path);

	return wi_string_by_normalizing_path(fullpath);
}



/*
	Returns the paths on the server for patterns with the wildcards *, ? and []. A backslash
	makes the next character literal. Returns no paths at all if a folder could not be listed,
	so that a command never works on a part of them, or on the wrong ones.
*/

wi_array_t * wr_files_full_paths(wi_array_t *patterns) {
	wi_enumerator_t		*enumerator;
	wi_mutable_array_t	*array;
	wi_array_t			*paths;
	wi_string_t			*pattern;
	
	array		= wi_mutable_array();
	enumerator	= wi_array_data_enumerator(patterns);
	
	while((pattern = wi_enumerator_next_data(enumerator))) {
		if(wi_string_length(pattern) == 0)
			continue;
		
		paths = wr_files_paths_for_pattern(pattern);
		
		if(!paths) {
			if(wr_connected)
				wr_printf_prefix(WI_STR("%@: The server did not list the files for \"%@\", nothing done"), wr_last_command, pattern);
			
			return wi_array();
		}
		
		wi_mutable_array_add_data_from_array(array, paths);
	}
	
	return array;
}



static wi_array_t * wr_files_paths_for_pattern(wi_string_t *pattern) {
	wi_enumerator_t		*enumerator, *path_enumerator;
	wi_mutable_array_t	*paths, *next_paths;
	wi_array_t			*matches;
	wi_string_t			*component, *path;
	
	paths = wi_mutable_array();
	wi_mutable_array_add_data(paths, wi_string_has_prefix(pattern, WI_STR("/")) ? WI_STR("/") : wr_files_cwd);
	
	enumerator = wi_array_data_enumerator(wi_string_components_separated_by_string(pattern, WI_STR("/")));
	
	while((component = wi_enumerator_next_data(enumerator))) {
		if(wi_string_length(component) == 0)
			continue;
		
		next_paths		= wi_mutable_array();
		path_enumerator	= wi_array_data_enumerator(paths);
		
		while((path = wi_enumerator_next_data(path_enumerator))) {
			if(wr_files_has_wildcards(component)) {
				matches = wr_files_matching_paths(path, component);
				
				if(!matches)
					return NULL;
				
				wi_mutable_array_add_data_from_array(next_paths, matches);
			} else {
				wi_mutable_array_add_data(next_paths, wr_files_full_path(
					wi_string_by_appending_path_component(path, wr_files_unescaped_pattern(component))));
			}
		}
		
		paths = next_paths;
	}
	
	/* let the server say that there is no such file */
	if(wi_array_count(paths) == 0)
		wi_mutable_array_add_data(paths, wr_files_full_path(wr_files_unescaped_pattern(pattern)));
	
	return paths;
}



/* a file with exactly the name that was typed takes precedence over files that match it as a pattern */
static wi_array_t * wr_files_matching_paths(wi_string_t *directory, wi_string_t *pattern) {
	wi_enumerator_t		*enumerator;
	wi_mutable_array_t	*paths;
	wi_string_t			*name, *path;
	wr_file_t			*file;
	
	if(!wr_files_list(directory, 15.0))
		return NULL;
	
	paths		= wi_mutable_array();
	name		= wr_files_unescaped_pattern(pattern);
	enumerator	= wi_array_data_enumerator(wr_files);
	
	while((file = wi_enumerator_next_data(enumerator))) {
		path = wi_string_by_appending_path_component(directory, file->name);
		
		if(wi_is_equal(file->name, name))
			return wi_array_with_data(path, NULL);
		
		if(fnmatch(wi_string_cstring(pattern), wi_string_cstring(file->name), FNM_PERIOD) == 0)
			wi_mutable_array_add_data(paths, path);
	}
	
	return paths;
}



static wi_boolean_t wr_files_has_wildcards(wi_string_t *pattern) {
	const char		*p;
	
	for(p = wi_string_cstring(pattern); *p; p++) {
		if(*p == '\\' && *(p + 1))
			p++;
		else if(strchr(WR_FILES_WILDCARDS, *p))
			return true;
	}
	
	return false;
}



static wi_string_t * wr_files_unescaped_pattern(wi_string_t *pattern) {
	wi_mutable_string_t		*string;
	const char				*p;
	
	string = wi_mutable_string();
	
	for(p = wi_string_cstring(pattern); *p; p++) {
		if(*p == '\\' && *(p + 1))
			p++;
		
		wi_mutable_string_append_bytes(string, p, 1);
	}
	
	return string;
}



/* for paths from the user only; expands ~ to $HOME, unlike libwired, which looks it up in the user database */
wi_string_t * wr_files_local_path(wi_string_t *path) {
	if(wi_is_equal(path, WI_STR("~")) || wi_string_has_prefix(path, WI_STR("~/")))
		path = wi_string_by_appending_string(wr_files_home_path(), wi_string_substring_from_index(path, 1));
	else
		path = wi_string_by_expanding_tilde_in_path(path);
	
	return wi_string_by_normalizing_path(path);
}



wi_string_t * wr_files_home_path(void) {
	wi_string_t		*path;
	
	path = wi_getenv(WI_STR("HOME"));
	
	if(path && wi_string_has_prefix(path, WI_STR("/")))
		return path;
	
	return wi_user_home();
}



wi_string_t * wr_files_wire_path(void) {
	return wi_string_by_appending_path_component(wr_files_home_path(), WI_STR(WR_WIRE_PATH));
}



/* opens a file for writing that only the user can read, also if it exists with other permissions */
wi_file_t * wr_files_private_file(wi_string_t *path, wi_boolean_t append) {
	wi_file_t		*file;
	mode_t			mask;
	
	mask = umask(077);
	file = wi_autorelease(wi_file_init_with_path(wi_file_alloc(), path, WI_FILE_WRITING | (append ? WI_FILE_UPDATING : 0)));
	umask(mask);
	
	if(!file || !wi_fs_set_mode_for_path(path, 0600))
		return NULL;
	
	return file;
}



wi_string_t * wr_files_string_for_size(wi_file_offset_t size) {
	double      kb, mb, gb, tb, pb;

	if(size < 1024) {
		return wi_string_with_format(WI_STR("%llu %@"),
			size,
			size == 1
				? WI_STR("byte")
				: WI_STR("bytes"));
	}

	kb = size / 1024.0;

	if(kb < 1000.0)
		return wi_string_with_format(WI_STR("%.1f KB"), kb);

	mb = kb / 1024;

	if(mb < 1000.0)
		return wi_string_with_format(WI_STR("%.1f MB"), mb);

	gb = mb / 1024;

    if(gb < 1000.0)
		return wi_string_with_format(WI_STR("%.1f GB"), gb);

	tb = gb / 1024;

	if(tb < 1000.0)
		return wi_string_with_format(WI_STR("%.1f TB"), tb);

	pb = tb / 1024;

	if(pb < 1000.0)
		return wi_string_with_format(WI_STR("%.1f PB"), pb);

	return wi_string_with_cstring("");
}



wi_string_t * wr_files_string_for_count(wi_uinteger_t count) {
	return wi_string_with_format(WI_STR("%lu %@"),
		count,
		count == 1
			? WI_STR("item")
			: WI_STR("items"));
}



#pragma mark -

wr_file_t * wr_file_alloc(void) {
	return wi_runtime_create_instance(wr_file_runtime_id, sizeof(wr_file_t));
}



wr_file_t * wr_file_init_with_arguments(wr_file_t *file, wi_array_t *arguments) {
	file->type = wi_string_uint32(WI_ARRAY(arguments, 1));
	file->size = wi_string_uint64(WI_ARRAY(arguments, 2));
	file->path = wi_retain(WI_ARRAY(arguments, 0));
	file->name = wi_retain(wi_string_last_path_component(file->path));

	return file;
}



wr_file_t * wr_file_init_with_local_path(wr_file_t *file, wi_string_t *path) {
	wi_fs_stat_t		sb;
	
	if(!wi_fs_stat_path(path, &sb)) {
		wi_release(file);
		
		return NULL;
	}
	
	file->type = S_ISDIR(sb.mode) ? WR_FILE_DIRECTORY : WR_FILE_FILE;
	file->size = sb.size;
	file->path = wi_retain(path);
	file->name = wi_retain(wi_string_last_path_component(file->path));
	
	return file;
}



static void wr_file_dealloc(wi_runtime_instance_t *instance) {
	wr_file_t		*file = instance;
	
	wi_release(file->name);
	wi_release(file->path);
}



static wi_string_t * wr_file_description(wi_runtime_instance_t *instance) {
	wr_file_t		*file = instance;
	
	return wi_string_with_format(WI_STR("<%@ %p>{path = %@}"),
		wi_runtime_class_name(file),
		file,
		file->path);
}



#pragma mark -

wr_file_type_t wr_file_type(wr_file_t *file) {
	return file->type;
}



wi_file_offset_t wr_file_size(wr_file_t *file) {
	return file->size;
}



wi_string_t * wr_file_name(wr_file_t *file) {
	return file->name;
}



wi_string_t * wr_file_path(wr_file_t *file) {
	return file->path;
}
