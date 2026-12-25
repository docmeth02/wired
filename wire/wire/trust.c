/* $Id$ */

/*
 *  Copyright (c) 2004-2007 Axel Andersson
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

#include <errno.h>
#include <unistd.h>
#include <wired/wired.h>

#include "files.h"
#include "main.h"
#include "trust.h"
#include "windows.h"

static wi_string_t *					wr_trust_path(void);
static wi_string_t *					wr_trust_server(wi_string_t *, wi_uinteger_t);
static wi_boolean_t						wr_trust_line_is_for_server(wi_string_t *, wi_string_t *);
static wi_string_t *					wr_trust_contents(void);
static wi_boolean_t						wr_trust_write(wi_string_t *, wi_boolean_t, wi_string_t *);


/* the last certificate that was refused, and the server that presented it */
static wi_string_t						*wr_trust_refused_server;
static wi_string_t						*wr_trust_refused_fingerprint;


wi_boolean_t wr_trust_check(wi_string_t *host, wi_uinteger_t port, wi_string_t *fingerprint) {
	wi_enumerator_t		*enumerator;
	wi_string_t			*server, *contents, *line, *trusted;
	
	if(!fingerprint) {
		wr_printf_prefix(WI_STR("The server did not present a usable certificate, not connecting"));
		
		return false;
	}
	
	server		= wr_trust_server(host, port);
	contents	= wr_trust_contents();
	
	if(!contents) {
		wr_printf_prefix(WI_STR("Could not read %@: %m, not connecting"), wr_trust_path());
		
		return false;
	}
	
	enumerator = wi_array_data_enumerator(wi_string_components_separated_by_string(contents, WI_STR("\n")));
	
	while((line = wi_enumerator_next_data(enumerator))) {
		if(!wr_trust_line_is_for_server(line, server))
			continue;
		
		trusted = wi_string_substring_from_index(line, wi_string_index_of_string(line, WI_STR(" "), 0) + 1);
		
		if(wi_is_equal(trusted, fingerprint))
			return true;
		
		wr_printf_prefix(WI_STR("WARNING: The certificate of %@ has changed, not connecting"), server);
		wr_printf_block(WI_STR("Trusted:   %@"), trusted);
		wr_printf_block(WI_STR("Presented: %@"), fingerprint);
		wr_printf_block(WI_STR("The server has a new certificate, or someone is intercepting the connection."));
		wr_printf_block(WI_STR("Login and password were not sent. Compare the fingerprint with the one the"));
		wr_printf_block(WI_STR("administrator of the server gives you. If they match, use /trust to accept"));
		wr_printf_block(WI_STR("the new certificate, and connect again."));
		
		wi_release(wr_trust_refused_server);
		wr_trust_refused_server = wi_retain(server);
		
		wi_release(wr_trust_refused_fingerprint);
		wr_trust_refused_fingerprint = wi_retain(fingerprint);
		
		return false;
	}
	
	/* a single append, so that several running clients do not lose each other's lines */
	line = wi_string_with_format(WI_STR("%s%@ %@\n"),
		(wi_string_length(contents) == 0 || wi_string_has_suffix(contents, WI_STR("\n"))) ? "" : "\n",
		server,
		fingerprint);
	
	if(!wr_trust_write(wr_trust_path(), true, line)) {
		wr_printf_prefix(WI_STR("Could not write to %@: %m, not connecting"), wr_trust_path());
		
		return false;
	}
	
	wr_printf_prefix(WI_STR("First connection to %@, trusting its certificate from now on. SHA-256 fingerprint:"), server);
	wr_printf_block(WI_STR("%@"), fingerprint);
	
	return true;
}



void wr_trust_accept(void) {
	wi_enumerator_t			*enumerator;
	wi_mutable_string_t		*string;
	wi_string_t				*contents, *line, *path, *temporary_path;
	
	if(!wr_trust_refused_server) {
		wr_printf_prefix(WI_STR("trust: No certificate has been refused"));
		
		return;
	}
	
	path			= wr_trust_path();
	temporary_path	= wi_string_with_format(WI_STR("%@.%d"), path, getpid());
	contents		= wr_trust_contents();
	string			= wi_mutable_string();
	
	if(!contents) {
		wr_printf_prefix(WI_STR("trust: %@: %m"), path);
		
		return;
	}
	
	enumerator = wi_array_data_enumerator(wi_string_components_separated_by_string(contents, WI_STR("\n")));
	
	while((line = wi_enumerator_next_data(enumerator))) {
		if(wi_string_length(line) > 0 && !wr_trust_line_is_for_server(line, wr_trust_refused_server))
			wi_mutable_string_append_format(string, WI_STR("%@\n"), line);
	}
	
	wi_mutable_string_append_format(string, WI_STR("%@ %@\n"), wr_trust_refused_server, wr_trust_refused_fingerprint);
	
	if(!wr_trust_write(temporary_path, false, string) || !wi_fs_rename_path(temporary_path, path)) {
		wr_printf_prefix(WI_STR("trust: %@: %m"), path);
		
		return;
	}
	
	wr_printf_prefix(WI_STR("Trusting the new certificate of %@:"), wr_trust_refused_server);
	wr_printf_block(WI_STR("%@"), wr_trust_refused_fingerprint);
	
	wi_release(wr_trust_refused_server);
	wr_trust_refused_server = NULL;
	
	wi_release(wr_trust_refused_fingerprint);
	wr_trust_refused_fingerprint = NULL;
}



#pragma mark -

static wi_string_t * wr_trust_path(void) {
	return wi_string_by_appending_path_component(wr_files_wire_path(), WI_STR(WR_TRUST_FILE));
}



static wi_string_t * wr_trust_server(wi_string_t *host, wi_uinteger_t port) {
	wi_string_t		*ip, *name;
	
	ip = wi_ip_string(host);
	name = ip ? ip : wi_string_lowercase_string(host);
	
	if(wi_string_contains_string(name, WI_STR(":"), 0))
		name = wi_string_with_format(WI_STR("[%@]"), name);
	
	return wi_string_with_format(WI_STR("%@:%lu"), name, port);
}



static wi_boolean_t wr_trust_line_is_for_server(wi_string_t *line, wi_string_t *server) {
	wi_url_t		*url;
	wi_uinteger_t	index;
	
	index = wi_string_index_of_string(line, WI_STR(" "), 0);
	
	if(index == WI_NOT_FOUND || index == 0)
		return false;
	
	url = wi_url_with_string(wi_string_substring_to_index(line, index));
	
	/* somebody may have edited the file */
	if(!wi_url_host(url))
		return false;
	
	return wi_is_equal(wr_trust_server(wi_url_host(url), wi_url_port(url)), server);
}



/* returns an empty string if there is no file yet, and NULL on errors */
static wi_string_t * wr_trust_contents(void) {
	wi_mutable_string_t		*string;
	wi_file_t				*file;
	char					buffer[WI_FILE_BUFFER_SIZE];
	wi_integer_t			bytes;
	
	string	= wi_mutable_string();
	file	= wi_file_for_reading(wr_trust_path());
	
	if(!file)
		return (wi_error_code() == ENOENT) ? string : NULL;
	
	while((bytes = wi_file_read_buffer(file, buffer, sizeof(buffer))) > 0)
		wi_mutable_string_append_bytes(string, buffer, bytes);
	
	return (bytes == 0) ? string : NULL;
}



static wi_boolean_t wr_trust_write(wi_string_t *path, wi_boolean_t append, wi_string_t *string) {
	wi_file_t		*file;
	
	file = wr_files_private_file(path, append);
	
	return (file && wi_file_write_buffer(file, wi_string_cstring(string), wi_string_length(string)) == (wi_integer_t) wi_string_length(string));
}
