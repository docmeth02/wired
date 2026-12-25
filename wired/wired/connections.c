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

#include <sys/types.h>
#include <sys/resource.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <string.h>
#include <wired/wired.h>

#include "connections.h"

/* This file is also part of trackerd, so it must not depend on other parts of wired */

/* descriptors for listening sockets, files and trackers; each connection may also need one for a file */
#define WD_CONNECTIONS_RESERVED			64
#define WD_CONNECTIONS_DESCRIPTORS		2

#define WD_INPUT_MAX_SIZE				262144
#define WD_INPUT_SEPARATOR				'\4'


struct _wd_input {
	wi_runtime_base_t					base;
	
	wi_socket_t							*socket;
	
	char								*buffer;
	size_t								length;
	size_t								capacity;
	size_t								searched;
	wi_time_interval_t					message_time;
	
	wi_string_t							*error;
};


static wi_uinteger_t					wd_connections_count_for_client(wi_mutable_dictionary_t *, wi_string_t *);
static void								wd_connections_set_count_for_client(wi_mutable_dictionary_t *, wi_uinteger_t, wi_string_t *);

static void								wd_input_dealloc(wi_runtime_instance_t *);
static wi_string_t *					wd_input_next_message(wd_input_t *);
static void								wd_input_remove_data(wd_input_t *, size_t);


static wi_mutable_dictionary_t			*wd_connections;
static wi_uinteger_t					wd_connections_count;
static wi_uinteger_t					wd_connections_total_limit;
static wi_uinteger_t					wd_connections_client_limit;

/* those of wd_connections that have not logged in or claimed a transfer yet */
static wi_mutable_dictionary_t			*wd_pending_connections;
static wi_uinteger_t					wd_connections_pending_limit;

/* each connection has its own thread */
static _Thread_local wi_boolean_t		wd_connections_thread_is_established;

static wi_runtime_id_t					wd_input_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				wd_input_runtime_class = {
	"wd_input_t",
	wd_input_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};


void wd_connections_init(void) {
	wd_input_runtime_id = wi_runtime_register_class(&wd_input_runtime_class);
	
	wd_connections = wi_dictionary_init(wi_mutable_dictionary_alloc());
	wd_pending_connections = wi_dictionary_init(wi_mutable_dictionary_alloc());
}



void wd_connections_set_limits(wi_uinteger_t total_limit, wi_uinteger_t client_limit, wi_uinteger_t pending_limit) {
	struct rlimit	limit;
	rlim_t			descriptors, available;
	wi_uinteger_t	maximum = total_limit;
	
	descriptors = (rlim_t) total_limit * WD_CONNECTIONS_DESCRIPTORS + WD_CONNECTIONS_RESERVED;
	
	if(getrlimit(RLIMIT_NOFILE, &limit) == 0 && limit.rlim_cur < descriptors) {
		available = limit.rlim_cur;
		limit.rlim_cur = WI_MIN(descriptors, limit.rlim_max);
		
		if(setrlimit(RLIMIT_NOFILE, &limit) == 0)
			available = limit.rlim_cur;
		
		if(available < WD_CONNECTIONS_RESERVED + WD_CONNECTIONS_DESCRIPTORS)
			maximum = 1;
		else
			maximum = (available - WD_CONNECTIONS_RESERVED) / WD_CONNECTIONS_DESCRIPTORS;
	}
	
	wi_dictionary_wrlock(wd_connections);
	wd_connections_total_limit = maximum;
	wd_connections_client_limit = client_limit;
	wd_connections_pending_limit = pending_limit;
	wi_dictionary_unlock(wd_connections);
	
	if(total_limit > maximum) {
		wi_log_warn(WI_STR("Limiting \"total connections\" to %u, the most that the system allows"),
			maximum);
	}
}



#pragma mark -

/* Runs a thread for each connection, which must call wd_connections_remove_ip() at its end. Whoever is over
   a limit is disconnected before the costly TLS handshake. */
void wd_connections_accept(wi_array_t *sockets, wi_thread_func_t *function, _Atomic wi_boolean_t *running) {
	wi_pool_t			*pool;
	wi_socket_t			*socket;
	wi_address_t		*address;
	wi_string_t			*ip;
	
	pool = wi_pool_init(wi_pool_alloc());

	while(*running) {
		wi_pool_drain(pool);

		socket = wi_socket_accept_multiple(sockets, 30.0, &address);

		if(!address) {
			wi_log_error(WI_STR("Could not accept a connection: %m"));
			
			/* don't occupy the processor while the system is out of descriptors */
			wi_thread_sleep(0.1);
			
			continue;
		}
		
		ip = wi_address_string(address);
		
		if(!socket) {
			wi_log_error(WI_STR("Could not accept a connection for %@: %m"), ip);
			
			continue;
		}
		
		if(!wd_connections_add_ip(ip)) {
			wi_socket_close(socket);
			
			continue;
		}
		
		if(!wi_thread_create_thread(function, socket)) {
			wi_log_error(WI_STR("Could not create a thread for %@: %m"), ip);
			
			wd_connections_remove_ip(ip);
			wi_socket_close(socket);
		}
	}
	
	wi_release(pool);
}



wi_boolean_t wd_connections_add_ip(wi_string_t *ip) {
	wi_string_t		*client;
	wi_uinteger_t	count, pending_count;
	wi_boolean_t	result = false;
	
	client = wd_connections_client_for_ip(ip);
	
	wi_dictionary_wrlock(wd_connections);
	
	count = wd_connections_count_for_client(wd_connections, client);
	pending_count = wd_connections_count_for_client(wd_pending_connections, client);
	
	if(wd_connections_count >= wd_connections_total_limit) {
		wi_log_warn(WI_STR("Refused connection from %@: %u connections are open"), ip, wd_connections_count);
	}
	else if(count >= wd_connections_client_limit) {
		wi_log_warn(WI_STR("Refused connection from %@: %u connections from this address are open"), ip, count);
	}
	else if(pending_count >= wd_connections_pending_limit) {
		wi_log_warn(WI_STR("Refused connection from %@: %u connections from this address are not logged in"), ip, pending_count);
	}
	else {
		wd_connections_set_count_for_client(wd_connections, count + 1, client);
		wd_connections_set_count_for_client(wd_pending_connections, pending_count + 1, client);
		wd_connections_count++;
		
		result = true;
	}
	
	wi_dictionary_unlock(wd_connections);
	
	return result;
}



/* The connection of this thread has shown that it belongs to a user */
void wd_connections_establish_ip(wi_string_t *ip) {
	wi_string_t		*client;
	
	if(wd_connections_thread_is_established)
		return;
	
	client = wd_connections_client_for_ip(ip);
	
	wi_dictionary_wrlock(wd_connections);
	wd_connections_set_count_for_client(wd_pending_connections,
		wd_connections_count_for_client(wd_pending_connections, client) - 1, client);
	wi_dictionary_unlock(wd_connections);
	
	wd_connections_thread_is_established = true;
}



void wd_connections_remove_ip(wi_string_t *ip) {
	wi_string_t		*client;
	
	wd_connections_establish_ip(ip);
	
	client = wd_connections_client_for_ip(ip);
	
	wi_dictionary_wrlock(wd_connections);
	wd_connections_set_count_for_client(wd_connections,
		wd_connections_count_for_client(wd_connections, client) - 1, client);
	wd_connections_count--;
	wi_dictionary_unlock(wd_connections);
	
	/* also called by the thread that accepts connections, if it can't create one for them */
	wd_connections_thread_is_established = false;
}



static wi_uinteger_t wd_connections_count_for_client(wi_mutable_dictionary_t *connections, wi_string_t *client) {
	wi_number_t		*number;
	
	number = wi_dictionary_data_for_key(connections, client);
	
	return number ? wi_number_int32(number) : 0;
}



static void wd_connections_set_count_for_client(wi_mutable_dictionary_t *connections, wi_uinteger_t count, wi_string_t *client) {
	if(count > 0)
		wi_mutable_dictionary_set_data_for_key(connections, wi_number_with_int32(count), client);
	else
		wi_mutable_dictionary_remove_data_for_key(connections, client);
}



#pragma mark -

/* What stands for a client: an IPv4 address, but an IPv6 network, because every host there can use a /64 and may
   change its address at any time. All hosts of a link have the same link-local network, but each keeps its address. */
wi_string_t * wd_connections_client_for_ip(wi_string_t *ip) {
	struct in6_addr		address;
	char				string[INET6_ADDRSTRLEN];
	wi_string_t			*client;
	
	client = wi_ip_string(ip);
	
	if(!client)
		return ip;
	
	if(wi_ip_matches_string(client, WI_STR("fe80::/10")) || inet_pton(AF_INET6, wi_string_cstring(client), &address) != 1)
		return client;
	
	memset(&address.s6_addr[8], 0, 8);
	inet_ntop(AF_INET6, &address, string, sizeof(string));
	
	return wi_string_with_cstring(string);
}



wi_boolean_t wd_connections_ip_is_loopback(wi_string_t *ip) {
	return (wi_is_equal(ip, WI_STR("::1")) ||
			wi_string_has_prefix(wd_connections_client_for_ip(ip), WI_STR("127.")));
}



#pragma mark -

wd_input_t * wd_input_with_socket(wi_socket_t *socket) {
	wd_input_t		*input;
	
	input = wi_runtime_create_instance(wd_input_runtime_id, sizeof(wd_input_t));
	input->socket = wi_retain(socket);
	
	return wi_autorelease(input);
}



static void wd_input_dealloc(wi_runtime_instance_t *instance) {
	wd_input_t		*input = instance;
	
	wi_release(input->socket);
	wi_free(input->buffer);
}



/* Returns false if the connection has ended, and no message if none was complete after the timeout */
wi_boolean_t wd_input_read_message(wd_input_t *input, wi_time_interval_t timeout, wi_string_t **message) {
	wi_socket_state_t	state;
	wi_integer_t		bytes;
	
	*message = wd_input_next_message(input);
	
	if(*message)
		return true;
	
	if(input->length >= WD_INPUT_MAX_SIZE) {
		input->error = WI_STR("Message too long");
		
		return false;
	}
	
	state = wi_socket_wait(input->socket, timeout);
	
	if(state != WI_SOCKET_READY)
		return (state == WI_SOCKET_TIMEOUT);
	
	if(input->length == input->capacity) {
		input->capacity = WI_MIN(WI_MAX(input->capacity * 2, BUFSIZ), WD_INPUT_MAX_SIZE);
		input->buffer = wi_realloc(input->buffer, input->capacity);
	}
	
	/* a readable socket may hold only a part of a TLS record */
	bytes = wi_socket_read_buffer(input->socket, timeout, input->buffer + input->length, input->capacity - input->length);
	
	if(bytes < 0)
		return (wi_error_domain() == WI_ERROR_DOMAIN_ERRNO && wi_error_code() == ETIMEDOUT);
	
	if(bytes == 0) {
		input->error = WI_STR("Connection closed");
		
		return false;
	}
	
	if(input->length == 0)
		input->message_time = wi_time_interval();
	
	input->length += bytes;
	
	*message = wd_input_next_message(input);
	
	return true;
}



/* Why the last call of wd_input_read_message() returned false */
wi_string_t * wd_input_error(wd_input_t *input) {
	return input->error ? input->error : wi_error_string();
}



/* How long the other side has been sending an unfinished message */
wi_time_interval_t wd_input_message_time(wd_input_t *input) {
	return (input->length > 0) ? wi_time_interval() - input->message_time : 0.0;
}



/* Strings end at a NUL byte in many places, so none may get through */
static wi_string_t * wd_input_next_message(wd_input_t *input) {
	wi_string_t		*message;
	char			*separator;
	size_t			i, size, length = 0;
	
	if(input->searched == input->length)
		return NULL;
	
	separator = memchr(input->buffer + input->searched, WD_INPUT_SEPARATOR, input->length - input->searched);
	
	if(!separator) {
		input->searched = input->length;
		
		return NULL;
	}
	
	size = separator - input->buffer + 1;
	
	for(i = 0; i < size; i++) {
		if(input->buffer[i] != '\0')
			input->buffer[length++] = input->buffer[i];
	}
	
	message = wi_string_with_bytes(input->buffer, length);
	
	wd_input_remove_data(input, size);
	input->message_time = wi_time_interval();
	
	return message;
}



/* Whether something came along with the last message, for which the socket will not become readable */
wi_boolean_t wd_input_has_data(wd_input_t *input) {
	return (input->length > 0);
}



/* For data that follows a message; the same as wi_socket_read_buffer() otherwise */
wi_integer_t wd_input_read_buffer(wd_input_t *input, wi_time_interval_t timeout, void *buffer, size_t size) {
	if(input->length == 0)
		return wi_socket_read_buffer(input->socket, timeout, buffer, size);
	
	size = WI_MIN(size, input->length);
	memcpy(buffer, input->buffer, size);
	wd_input_remove_data(input, size);
	
	return size;
}



static void wd_input_remove_data(wd_input_t *input, size_t size) {
	input->length -= size;
	input->searched = 0;
	memmove(input->buffer, input->buffer + size, input->length);
}
