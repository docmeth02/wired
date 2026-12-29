/* $Id$ */

/*
 *  Copyright (c) 2003-2009 Axel Andersson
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

#if HAVE_SYSLOG_FACILITYNAMES
#define SYSLOG_NAMES
#endif

#include <sys/types.h>
#include <sys/time.h>
#include <sys/stat.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <string.h>
#include <ctype.h>
#include <syslog.h>
#include <time.h>
#include <errno.h>

#include <wired/wi-compat.h>
#include <wired/wi-file.h>
#include <wired/wi-lock.h>
#include <wired/wi-log.h>
#include <wired/wi-process.h>
#include <wired/wi-private.h>
#include <wired/wi-string.h>
#include <wired/wi-system.h>

#define _WI_LOG_DATE_SIZE		32
#define _WI_LOG_MAX_LENGTH		4096
#define _WI_LOG_END_LENGTH		1024
#define _WI_LOG_ESCAPE_LENGTH	4


static void						_wi_log_vlog(wi_log_level_t, wi_string_t *, va_list);
static wi_string_t *			_wi_log_copy_escaped_string(wi_string_t *);
static void						_wi_log_shorten_string(wi_mutable_string_t *);
static wi_uinteger_t			_wi_log_offset_in_escape(const char *);
static wi_uinteger_t			_wi_log_printable_character_size(const unsigned char *, wi_uinteger_t);
static void						_wi_log_date(char *);
static void						_wi_log_truncate(const char *);


wi_boolean_t					wi_log_stdout = false;
wi_boolean_t					wi_log_stderr = false;
wi_boolean_t					wi_log_startup = false;
wi_boolean_t					wi_log_tool = false;
wi_boolean_t					wi_log_plain = false;
wi_boolean_t					wi_log_syslog = false;
wi_boolean_t					wi_log_file = false;

wi_log_level_t					wi_log_level = WI_LOG_INFO;
int								wi_log_syslog_facility = LOG_DAEMON;
wi_uinteger_t					wi_log_limit = 0;

wi_string_t						*wi_log_path = NULL;

wi_log_callback_func_t			*wi_log_callback = NULL;

static wi_uinteger_t			_wi_log_lines;
static wi_boolean_t				_wi_log_in_callback;
static wi_recursive_lock_t		*_wi_log_lock;



void wi_log_register(void) {
}



void wi_log_initialize(void) {
	_wi_log_lock = wi_recursive_lock_init(wi_recursive_lock_alloc());
}



#pragma mark -

void wi_log_open(void) {
	wi_string_t		*name;
	
	if(wi_log_syslog) {
		name = wi_process_name(wi_process());
		
		openlog(wi_string_cstring(name), LOG_PID | LOG_NDELAY, wi_log_syslog_facility);
	}
}



void wi_log_close(void) {
	if(wi_log_syslog)
		closelog();
}



#pragma mark -

int wi_log_syslog_facility_with_name(wi_string_t *name) {
#if HAVE_SYSLOG_FACILITYNAMES
	const char		*cstring;
	int				i;
	
	cstring = wi_string_cstring(name);
	
	for(i = 0; facilitynames[i].c_name != NULL; i++) {
		if(strcmp(cstring, facilitynames[i].c_name) == 0)
			break;
	}

	if(!facilitynames[i].c_name) {
		wi_error_set_libwired_error(WI_ERROR_LOG_NOSUCHFACILITY);
		
		return -1;
	}

	return facilitynames[i].c_val;
#else
	wi_error_set_errno(ENOTSUP);
	
	return -1;
#endif
}



#pragma mark -

static void _wi_log_vlog(wi_log_level_t level, wi_string_t *fmt, va_list ap) {
	wi_string_t		*string, *escaped_string;
	FILE			*fp = NULL;
	const char		*cstring, *name, *path, *prefix;
	char			date[_WI_LOG_DATE_SIZE];
	int				priority;
	
	if(_wi_log_in_callback)
		return;
	
	string			= wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	escaped_string	= _wi_log_copy_escaped_string(string);
	cstring			= wi_string_cstring(escaped_string);
	name			= wi_string_cstring(wi_process_name(wi_process()));
	
	_wi_log_date(date);
	
	switch(level) {
		default:
		case WI_LOG_INFO:
			priority = LOG_INFO;
			prefix = "Info";
			break;
			
		case WI_LOG_WARN:
			priority = LOG_WARNING;
			prefix = "Warning";
			break;
			
		case WI_LOG_ERROR:
			priority = LOG_ERR;
			prefix = "Error";
			break;
			
		case WI_LOG_FATAL:
			priority = LOG_CRIT;
			prefix = "Fatal";
			break;
			
		case WI_LOG_DEBUG:
			priority = LOG_DEBUG;
			prefix = "Debug";
			break;
	}

	if(wi_log_stdout || wi_log_stderr) {
		fp = wi_log_stdout ? stdout : stderr;

		fprintf(fp, "%s %s[%u]: %s: %s\n", date, name, (uint32_t) getpid(), prefix, cstring);
	}
	else if(wi_log_tool) {
		fp = (level < WI_LOG_INFO) ? stderr : stdout;

		fprintf(fp, "%s: %s\n", name, cstring);
	}
	else if(wi_log_plain) {
		fp = (level < WI_LOG_INFO) ? stderr : stdout;

		fprintf(fp, "%s\n", cstring);
	}
	else if(level == WI_LOG_FATAL) {
		fp = stderr;

		fprintf(fp, "%s: %s\n", name, cstring);
	}
#ifdef _WIN32
	/* there is no syslog that would have it */
	else if(wi_log_syslog) {
		fp = stderr;

		fprintf(fp, "%s: %s: %s\n", name, prefix, cstring);
	}
#endif

	if(fp)
		fflush(fp);

	if(wi_log_syslog)
		syslog(priority, "%s", cstring);

	if(wi_log_file && wi_log_path) {
		wi_recursive_lock_lock(_wi_log_lock);

		path = wi_string_cstring(wi_log_path);

		fp = fopen(path, "a");

		if(fp) {
			fprintf(fp, "%s %s[%u]: %s: %s\n", date, name, (uint32_t) getpid(), prefix, cstring);
			fclose(fp);
			
			if(_wi_log_lines > 0 && wi_log_limit > 0) {
				if(_wi_log_lines % WI_MAX(wi_log_limit / 10, 1) == 0) {
					_wi_log_truncate(path);
					
					_wi_log_lines = wi_log_limit;
				}
			}
			
			_wi_log_lines++;
		} else {
			fprintf(stderr, "%s: %s: %s\n", name, path, strerror(errno));
		}

		wi_recursive_lock_unlock(_wi_log_lock);
	}

	/* the callback knows the encoding and how the text is shown, so it gets the original */
	if(wi_log_callback) {
		_wi_log_in_callback = true;
		(*wi_log_callback)(level, string);
		_wi_log_in_callback = false;
	}
	
	if(level == WI_LOG_FATAL)
		exit(1);

	wi_release(escaped_string);
	wi_release(string);
}



/* the text can come from a client, which must not be able to add lines or control the terminal of the reader */

static wi_string_t * _wi_log_copy_escaped_string(wi_string_t *string) {
	wi_mutable_string_t		*escaped_string;
	const unsigned char		*bytes;
	wi_uinteger_t			i, length, size;
	
	bytes			= (const unsigned char *) wi_string_cstring(string);
	length			= wi_string_length(string);
	escaped_string	= wi_string_init_with_capacity(wi_mutable_string_alloc(), length);
	
	for(i = 0; i < length; i += WI_MAX(size, 1)) {
		size = _wi_log_printable_character_size(bytes + i, length - i);
		
		if(size > 0)
			wi_mutable_string_append_bytes(escaped_string, bytes + i, size);
		else
			wi_mutable_string_append_format(escaped_string, WI_STR("\\x%02x"), bytes[i]);
	}
	
	_wi_log_shorten_string(escaped_string);
	
	return escaped_string;
}



/* leaves out the middle of what is too long, as the end often says what is wrong, or who it was */

static void _wi_log_shorten_string(wi_mutable_string_t *string) {
	const char			*bytes;
	wi_uinteger_t		start, end, length, offset;
	
	length = wi_string_length(string);
	
	if(length <= _WI_LOG_MAX_LENGTH)
		return;
	
	bytes	= wi_string_cstring(string);
	start	= _WI_LOG_MAX_LENGTH - _WI_LOG_END_LENGTH;
	end		= length - _WI_LOG_END_LENGTH;
	
	/* neither within one of the "\x00" above nor within a character */
	start	-= _wi_log_offset_in_escape(bytes + start);
	offset	= _wi_log_offset_in_escape(bytes + end);
	
	if(offset > 0)
		end += _WI_LOG_ESCAPE_LENGTH - offset;
	
	while((bytes[start] & 0xC0) == 0x80)
		start--;
	
	while((bytes[end] & 0xC0) == 0x80)
		end++;
	
	wi_mutable_string_replace_characters_in_range_with_string(string, wi_make_range(start, end - start),
		wi_string_with_format(WI_STR(" [... %lu bytes left out ...] "), end - start));
}



/* returns 0 if this is not within one; a backslash of the text itself is not escaped, and can be directly before one */

static wi_uinteger_t _wi_log_offset_in_escape(const char *bytes) {
	const unsigned char	*escape;
	wi_uinteger_t		i;
	
	for(i = 1; i < _WI_LOG_ESCAPE_LENGTH; i++) {
		escape = (const unsigned char *) bytes - i;
		
		if(escape[0] == '\\' && escape[1] == 'x' && isxdigit(escape[2]) && isxdigit(escape[3]))
			return i;
	}
	
	return 0;
}



/* returns 0 for control characters and for bytes that are not valid UTF-8 */

static wi_uinteger_t _wi_log_printable_character_size(const unsigned char *bytes, wi_uinteger_t length) {
	wi_uinteger_t	i, size;
	unsigned char	min = 0x80, max = 0xBF;
	
	if(bytes[0] < 0x80)
		return (bytes[0] >= 0x20 && bytes[0] != 0x7F) ? 1 : 0;
	
	if(bytes[0] >= 0xC2 && bytes[0] <= 0xDF)
		size = 2;
	else if(bytes[0] >= 0xE0 && bytes[0] <= 0xEF)
		size = 3;
	else if(bytes[0] >= 0xF0 && bytes[0] <= 0xF4)
		size = 4;
	else
		return 0;
	
	if(size > length)
		return 0;
	
	/* the second byte excludes C1 control characters, overlong forms, surrogates and values beyond U+10FFFF */
	switch(bytes[0]) {
		case 0xC2:
		case 0xE0:
			min = 0xA0;
			break;
			
		case 0xED:
			max = 0x9F;
			break;
			
		case 0xF0:
			min = 0x90;
			break;
			
		case 0xF4:
			max = 0x8F;
			break;
	}
	
	if(bytes[1] < min || bytes[1] > max)
		return 0;
	
	for(i = 2; i < size; i++) {
		if((bytes[i] & 0xC0) != 0x80)
			return 0;
	}
	
	return size;
}



static void _wi_log_date(char *string) {
    struct tm   tm;
	time_t      now;

	now = time(NULL);
	localtime_r(&now, &tm);
	strftime(string, _WI_LOG_DATE_SIZE, "%b %e %H:%M:%S", &tm);
}



static void _wi_log_truncate(const char *path) {
	FILE			*fp = NULL, *tmp = NULL;
	struct stat		sb;
	char			buffer[BUFSIZ];
	wi_integer_t	position, lines;
	int				n, ch = EOF;

	if(stat(path, &sb) < 0 || sb.st_size == 0)
		return;

	fp = fopen(path, "r");

	if(!fp)
		goto end;

	tmp = wi_tmpfile();

	if(!tmp)
		goto end;

	lines = wi_log_limit;

	for(position = sb.st_size - 2; lines > 0 && position >= 0; position--) {
		if(fseeko(fp, position, SEEK_SET) < 0)
			goto end;

		ch = fgetc(fp);

		if(ch == '\n')
			lines--;
		else if(ch == EOF && ferror(fp))
			goto end;
	}

	if(position < 0 && lines > 0 && ch != EOF)
		ungetc(ch, fp);

	while((n = fread(buffer, 1, sizeof(buffer), fp)))
		fwrite(buffer, 1, n, tmp);

	fp = freopen(path, "w", fp);

	if(!fp)
		goto end;

	rewind(tmp);

	while((n = fread(buffer, 1, sizeof(buffer), tmp)))
		fwrite(buffer, 1, n, fp);

end:
	if(fp)
		fclose(fp);

	if(tmp)
		fclose(tmp);
}



#pragma mark -

void wi_log_debug(wi_string_t *fmt, ...) {
	va_list     ap;

	if(wi_log_level >= WI_LOG_DEBUG) {
		va_start(ap, fmt);
		_wi_log_vlog(WI_LOG_DEBUG, fmt, ap);
		va_end(ap);
	}
}



void wi_log_info(wi_string_t *fmt, ...) {
	va_list     ap;

	if(wi_log_level >= WI_LOG_INFO) {
		va_start(ap, fmt);
		_wi_log_vlog(WI_LOG_INFO, fmt, ap);
		va_end(ap);
	}
}



void wi_log_warn(wi_string_t *fmt, ...) {
	va_list     ap;

	if(wi_log_level >= WI_LOG_WARN) {
		va_start(ap, fmt);
		_wi_log_vlog(WI_LOG_WARN, fmt, ap);
		va_end(ap);
	}
}



void wi_log_error(wi_string_t *fmt, ...) {
	va_list     ap;

	if(wi_log_level >= WI_LOG_ERROR) {
		va_start(ap, fmt);
		_wi_log_vlog(WI_LOG_ERROR, fmt, ap);
		va_end(ap);
	}
}



void wi_log_fatal(wi_string_t *fmt, ...) {
	va_list     ap;

	va_start(ap, fmt);
	_wi_log_vlog(WI_LOG_FATAL, fmt, ap);
	va_end(ap);
}
