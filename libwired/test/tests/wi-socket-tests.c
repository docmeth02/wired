/* $Id$ */

/*
 *  Copyright (c) 2007-2009 Axel Andersson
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

#include <sys/resource.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <arpa/inet.h>
#include <errno.h>
#include <signal.h>
#include <string.h>
#include <unistd.h>

#ifdef WI_SSL
#include <openssl/err.h>
#include <openssl/ssl.h>
#endif

#include <wired/wired.h>

#include "test.h"

#ifdef _WIN32
/* sockets are no files on Windows */
#define close(sd)						wi_windows_closesocket(sd)
#define read(sd, buffer, length)		wi_windows_recv(sd, buffer, length)
#define write(sd, buffer, length)		wi_windows_send(sd, buffer, length)
#define socketpair(a, b, c, sds)		wi_windows_socketpair(sds)
#endif

WI_TEST_EXPORT void						wi_test_host_connect_addresses(void);
WI_TEST_EXPORT void						wi_test_host_unknown(void);
WI_TEST_EXPORT void						wi_test_socket_read_to_string(void);
WI_TEST_EXPORT void						wi_test_socket_many_descriptors(void);
WI_TEST_EXPORT void						wi_test_socket_errors(void);
WI_TEST_EXPORT void						wi_test_socket_read_buffer(void);
WI_TEST_EXPORT void						wi_test_socket_listen(void);
WI_TEST_EXPORT void						wi_test_socket_connect_interrupted(void);
WI_TEST_EXPORT void						wi_test_socket_interrupt_callback(void);
WI_TEST_EXPORT void						wi_test_socket_connect_set_clock(void);
WI_TEST_EXPORT void						wi_test_socket_set_clock(void);
WI_TEST_EXPORT void						wi_test_socket_connect_multiple(void);
WI_TEST_EXPORT void						wi_test_socket_connect_multiple_close(void);
WI_TEST_EXPORT void						wi_test_socket_close_waiting(void);
WI_TEST_EXPORT void						wi_test_socket_tls_loopback(void);
WI_TEST_EXPORT void						wi_test_socket_tls_versions(void);
WI_TEST_EXPORT void						wi_test_socket_tls_weak_ciphers(void);
WI_TEST_EXPORT void						wi_test_socket_tls_cipher_lists(void);
WI_TEST_EXPORT void						wi_test_socket_tls_certificates(void);
WI_TEST_EXPORT void						wi_test_socket_tls_reload(void);
WI_TEST_EXPORT void						wi_test_socket_tls_legacy(void);
WI_TEST_EXPORT void						wi_test_socket_tls_legacy_refused(void);
WI_TEST_EXPORT void						wi_test_socket_tls_legacy_modern_clients(void);
WI_TEST_EXPORT void						wi_test_socket_tls_close(void);
WI_TEST_EXPORT void						wi_test_socket_tls_write_failure(void);
WI_TEST_EXPORT void						wi_test_socket_tls_ended_by_peer(void);

static wi_socket_t *					_wi_test_socket_pair(int *);
static wi_address_t *					_wi_test_socket_silent_address(void);
static wi_boolean_t						_wi_test_socket_interrupt(void);
static wi_boolean_t						_wi_test_socket_set_clock(void);
static void								_wi_test_socket_close_thread(wi_runtime_instance_t *);

static wi_time_interval_t				_wi_test_socket_interrupt_time;
static int								_wi_test_socket_offset;


#ifdef WI_SSL

#define _WI_TEST_SOCKET_TIMEOUT			10.0
#define _WI_TEST_SOCKET_TLS_SIZE		1000000
#define _WI_TEST_SOCKET_THREADS			4
#define _WI_TEST_SOCKET_ROUNDS			10
#define _WI_TEST_SOCKET_OLD_CIPHERS		"ALL:NULL:!MD5:@STRENGTH"

enum _wi_test_socket_ending {
	_WI_TEST_SOCKET_CLOSES,
	_WI_TEST_SOCKET_CUTS,
	_WI_TEST_SOCKET_ALERTS
};
typedef enum _wi_test_socket_ending		_wi_test_socket_ending_t;

struct _wi_test_socket_peer {
	wi_socket_tls_type_t				type;
	int									min_version;
	int									max_version;
	const char							*ciphers;
	
	/* these are for one test, which sets them itself */
	const char							*signatures;
	wi_boolean_t						fallback;
	
	unsigned char						server_random[SSL3_RANDOM_SIZE];
};
typedef struct _wi_test_socket_peer		_wi_test_socket_peer_t;

static void								_wi_test_socket_initialize(void);
static wi_socket_tls_t *				_wi_test_socket_tls(wi_socket_tls_type_t, wi_string_t *);
static void								_wi_test_socket_connect(wi_thread_func_t *);
static void								_wi_test_socket_wait_for_thread(void);
static void								_wi_test_socket_thread_finished(void);

static void								_wi_test_socket_echo_thread(wi_runtime_instance_t *);
static void								_wi_test_socket_write_thread(wi_runtime_instance_t *);
static void								_wi_test_socket_peer_thread(wi_runtime_instance_t *);
static void								_wi_test_socket_silent_thread(wi_runtime_instance_t *);
static void								_wi_test_socket_ending_thread(wi_runtime_instance_t *);
static void								_wi_test_socket_flood_thread(wi_runtime_instance_t *);
static void								_wi_test_socket_read_thread(wi_runtime_instance_t *);
static void								_wi_test_socket_reload_thread(wi_runtime_instance_t *);

static wi_boolean_t						_wi_test_socket_handshake(wi_socket_tls_type_t, wi_string_t *, int, int, const char *);

static wi_rsa_t							*_wi_test_socket_rsa;
static wi_x509_t						*_wi_test_socket_x509;
static wi_socket_tls_t					*_wi_test_socket_server_tls;
static wi_socket_t						*_wi_test_socket;
static wi_time_interval_t				_wi_test_socket_read_delay;
static wi_data_t						*_wi_test_socket_data;
static _wi_test_socket_peer_t			_wi_test_socket_peer;
static _wi_test_socket_ending_t			_wi_test_socket_ending;

/* of the last successful handshake */
static wi_string_t						*_wi_test_socket_version;
static wi_boolean_t						_wi_test_socket_legacy;

static wi_condition_lock_t				*_wi_test_socket_running_lock;
static wi_condition_lock_t				*_wi_test_socket_closed_lock;

#endif



static wi_socket_t * _wi_test_socket_pair(int *peer) {
	wi_socket_t		*socket;
	int				sds[2];
	
	WI_TEST_ASSERT_EQUALS(socketpair(AF_UNIX, SOCK_STREAM, 0, sds), 0, "");
	
	socket = wi_autorelease(wi_socket_init_with_descriptor(wi_socket_alloc(), sds[0]));
	wi_socket_set_direction(socket, WI_SOCKET_READ);
	
	*peer = sds[1];
	
	return socket;
}



void wi_test_host_connect_addresses(void) {
	wi_array_t			*all, *addresses;
	wi_uinteger_t		i;
	
	addresses = wi_host_connect_addresses(wi_host_with_string(WI_STR("localhost")));
	
	WI_TEST_ASSERT_NOT_NULL(addresses, "%m");
	WI_TEST_ASSERT_EQUAL_INSTANCES(addresses, wi_host_addresses(wi_host_with_string(WI_STR("localhost"))), "");
	
	/* in the hosts file of scripts/test-linux.sh */
	all = wi_host_addresses(wi_host_with_string(WI_STR("many-addresses.test")));
	
	if(!all)
		return;
	
	WI_TEST_ASSERT_EQUALS(wi_array_count(all), 40U, "");
	
	addresses = wi_host_connect_addresses(wi_host_with_string(WI_STR("many-addresses.test")));
	
	WI_TEST_ASSERT_EQUALS(wi_array_count(addresses), 8U, "");
	
	for(i = 1; i < 8; i++)
		WI_TEST_ASSERT_TRUE(wi_address_family(WI_ARRAY(addresses, i)) != wi_address_family(WI_ARRAY(addresses, i - 1)), "");
}



/* a name that does not exist must not become the addresses of this computer */
void wi_test_host_unknown(void) {
	WI_TEST_ASSERT_NULL(wi_host_addresses(wi_host_with_string(WI_STR("unknown.invalid"))), "");
}



void wi_test_socket_read_to_string(void) {
	wi_socket_t		*socket;
	int				peer;
	
	socket = _wi_test_socket_pair(&peer);
	
	/* NUL bytes are dropped, and don't take the rest of the text with them */
	WI_TEST_ASSERT_EQUALS(write(peer, "a\0b\4c\4\0\0d", 9), 9, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_socket_read_to_string(socket, 1.0, WI_STR("\4")), WI_STR("ab\4"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_socket_read_to_string(socket, 1.0, WI_STR("\4")), WI_STR("c\4"), "");
	WI_TEST_ASSERT_NULL(wi_socket_read_to_string(socket, 0.05, WI_STR("\4")), "");
	WI_TEST_ASSERT_EQUALS(wi_error_code(), ETIMEDOUT, "");
	
	/* the first half of the separator is already in the buffer */
	WI_TEST_ASSERT_EQUALS(write(peer, "\r", 1), 1, "");
	WI_TEST_ASSERT_NULL(wi_socket_read_to_string(socket, 0.05, WI_STR("\r\n")), "");
	WI_TEST_ASSERT_EQUALS(write(peer, "\n", 1), 1, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_socket_read_to_string(socket, 1.0, WI_STR("\r\n")), WI_STR("d\r\n"), "");
	
	close(peer);
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_socket_read_to_string(socket, 1.0, WI_STR("\4")), WI_STR(""), "");
}



void wi_test_socket_many_descriptors(void) {
#ifndef _WIN32
	struct rlimit	rl;
	wi_socket_t		*socket;
	int				peer, sd;
	
	/* select() can't handle descriptors this large */
	sd = FD_SETSIZE + 100;
	
	WI_TEST_ASSERT_EQUALS(getrlimit(RLIMIT_NOFILE, &rl), 0, "");
	
	if(rl.rlim_cur <= (rlim_t) sd) {
		rl.rlim_cur = sd + 1;
		WI_TEST_ASSERT_EQUALS(setrlimit(RLIMIT_NOFILE, &rl), 0, "");
	}
	
	socket = _wi_test_socket_pair(&peer);
	WI_TEST_ASSERT_EQUALS(dup2(wi_socket_descriptor(socket), sd), sd, "");
	socket = wi_autorelease(wi_socket_init_with_descriptor(wi_socket_alloc(), sd));
	wi_socket_set_direction(socket, WI_SOCKET_READ);
	
	WI_TEST_ASSERT_EQUALS(wi_socket_wait(socket, 0.01), WI_SOCKET_TIMEOUT, "");
	WI_TEST_ASSERT_NULL(wi_socket_wait_multiple(wi_array_with_data(socket, NULL), 0.01), "");
	WI_TEST_ASSERT_EQUALS(write(peer, "a", 1), 1, "");
	WI_TEST_ASSERT_EQUALS(wi_socket_wait(socket, 1.0), WI_SOCKET_READY, "");
	WI_TEST_ASSERT_EQUALS(wi_socket_wait_multiple(wi_array_with_data(socket, NULL), 1.0), socket, "");
	
	close(sd);
	close(peer);
#endif
}



void wi_test_socket_errors(void) {
	wi_socket_t		*socket;
	wi_address_t	*address;
	char			buffer[1];
	int				peer;
	
	socket = wi_autorelease(wi_socket_init_with_descriptor(wi_socket_alloc(), -1));
	wi_socket_set_direction(socket, WI_SOCKET_READ);
	
	/* another thread can close a socket at any time, so all of this has to fail */
	WI_TEST_ASSERT_EQUALS(wi_socket_wait(socket, 1.0), WI_SOCKET_ERROR, "");
	WI_TEST_ASSERT_EQUALS(wi_socket_read_buffer(socket, 1.0, buffer, sizeof(buffer)), -1, "");
	WI_TEST_ASSERT_EQUALS(wi_socket_write_buffer(socket, 1.0, "a", 1), -1, "");
	WI_TEST_ASSERT_EQUALS(wi_error_code(), EBADF, "");
	
	WI_TEST_ASSERT_NULL(wi_socket_accept(socket, 1.0, &address), "");
	WI_TEST_ASSERT_NULL(address, "");
	WI_TEST_ASSERT_EQUALS(wi_socket_recvfrom(socket, buffer, sizeof(buffer), &address), -1, "");
	WI_TEST_ASSERT_NULL(address, "");
	
	socket = _wi_test_socket_pair(&peer);
	WI_TEST_ASSERT_EQUALS(wi_socket_write_buffer(socket, 1.0, "", 0), 0, "");
	close(peer);
}



void wi_test_socket_read_buffer(void) {
	wi_socket_t		*socket;
	char			buffer[8];
	int				peer;
	
	socket = _wi_test_socket_pair(&peer);
	
	WI_TEST_ASSERT_EQUALS(write(peer, "abc", 3), 3, "");
	WI_TEST_ASSERT_EQUALS(wi_socket_read_buffer(socket, 1.0, buffer, sizeof(buffer)), 3, "%m");
	
	WI_TEST_ASSERT_EQUALS(write(peer, "0123456789", 10), 10, "");
	WI_TEST_ASSERT_EQUALS(wi_socket_read_full_buffer(socket, 1.0, buffer, sizeof(buffer)), (wi_integer_t) sizeof(buffer), "%m");
	
	/* closed after 2 of 8 bytes, and then before the first one */
	close(peer);
	WI_TEST_ASSERT_EQUALS(wi_socket_read_full_buffer(socket, 1.0, buffer, sizeof(buffer)), -1, "");
	WI_TEST_ASSERT_EQUALS(wi_error_code(), WI_ERROR_SOCKET_EOF, "");
	WI_TEST_ASSERT_EQUALS(wi_socket_read_full_buffer(socket, 1.0, buffer, sizeof(buffer)), 0, "");
}



void wi_test_socket_listen(void) {
	wi_socket_type_t	types[] = { WI_SOCKET_TCP, WI_SOCKET_UDP };
	wi_socket_t			*socket1, *socket2, *client, *server;
	wi_address_t		*address, *client_address;
	wi_uinteger_t		i;
	char				buffer[1];
	
	for(i = 0; i < WI_ARRAY_SIZE(types); i++) {
		address = wi_autorelease(wi_address_init_with_ipv4_address(wi_address_alloc(), htonl(INADDR_LOOPBACK)));
		socket1 = wi_socket_with_address(address, types[i]);
		
		WI_TEST_ASSERT_TRUE(wi_socket_listen(socket1), "%m");
		
		/* the port is taken */
		address = wi_socket_address(socket1);
		socket2 = wi_socket_with_address(address, types[i]);
		
		WI_TEST_ASSERT_FALSE(wi_socket_listen(socket2), "");
		WI_TEST_ASSERT_EQUALS(wi_error_code(), EADDRINUSE, "");
		
		if(types[i] == WI_SOCKET_TCP) {
			/* the side that closes first keeps the connection in TIME_WAIT */
			client = wi_socket_with_address(address, WI_SOCKET_TCP);
			
			WI_TEST_ASSERT_TRUE(wi_socket_connect(client, 5.0), "%m");
			
			server = wi_socket_accept(socket1, 5.0, &client_address);
			
			WI_TEST_ASSERT_NOT_NULL(server, "%m");
			
			wi_socket_close(server);
			WI_TEST_ASSERT_EQUALS(wi_socket_read_buffer(client, 5.0, buffer, sizeof(buffer)), 0, "");
			wi_socket_close(client);
		}
		
		wi_socket_close(socket1);
		
		socket2 = wi_socket_with_address(address, types[i]);
		WI_TEST_ASSERT_TRUE(wi_socket_listen(socket2), "%m");
		wi_socket_close(socket2);
		
		/* IPv4 and IPv6 can use the same port */
		socket1 = wi_socket_with_address(wi_address_wildcard_for_family(WI_ADDRESS_IPV6), types[i]);
		
		if(socket1 && wi_socket_listen(socket1)) {
			address = wi_autorelease(wi_copy(wi_address_wildcard_for_family(WI_ADDRESS_IPV4)));
			wi_address_set_port(address, wi_socket_port(socket1));
			socket2 = wi_socket_with_address(address, types[i]);
			
			WI_TEST_ASSERT_TRUE(wi_socket_listen(socket2), "%m");
		}
	}
}



/* the address of a port that doesn't answer */
static wi_address_t * _wi_test_socket_silent_address(void) {
#ifdef _WIN32
	/* a listener with a full queue refuses connections here, but there is nothing at the addresses for documentation */
	wi_address_t	*address;
	
	address = wi_autorelease(wi_address_init_with_ipv4_address(wi_address_alloc(), inet_addr("192.0.2.1")));
	wi_address_set_port(address, 9);
	
	return address;
#else
	wi_socket_t		*socket;
	wi_address_t	*address;
	wi_uinteger_t	i;
	
	/* macOS only assigns 127.0.0.1, so that nothing answers here */
	address = wi_autorelease(wi_address_init_with_ipv4_address(wi_address_alloc(), htonl(INADDR_LOOPBACK + 1)));
	wi_address_set_port(address, 9);
	
	if(!wi_socket_connect(wi_socket_with_address(address, WI_SOCKET_TCP), 0.2) && wi_error_code() == ETIMEDOUT)
		return address;
	
	/* Linux ignores connections to a socket with a full queue */
	address = wi_autorelease(wi_address_init_with_ipv4_address(wi_address_alloc(), htonl(INADDR_LOOPBACK)));
	socket = wi_socket_with_address(address, WI_SOCKET_TCP);
	
	WI_TEST_ASSERT_TRUE(wi_socket_listen(socket), "%m");
	WI_TEST_ASSERT_EQUALS(listen(wi_socket_descriptor(socket), 1), 0, "");
	
	address = wi_socket_address(socket);
	
	for(i = 0; i < 100; i++) {
		if(!wi_socket_connect(wi_socket_with_address(address, WI_SOCKET_TCP), 0.2))
			break;
	}
	
	WI_TEST_ASSERT_EQUALS(wi_error_code(), ETIMEDOUT, "");
	
	return address;
#endif
}



static void _wi_test_socket_signal_handler(int signal) {
}



static wi_boolean_t _wi_test_socket_interrupt(void) {
	return (wi_time_interval() >= _wi_test_socket_interrupt_time);
}



/* called during the wait */
static wi_boolean_t _wi_test_socket_set_clock(void) {
	wi_test_clock_offset = _wi_test_socket_offset;
	
	return false;
}



/* a signal neither ends a connection attempt nor extends it */
void wi_test_socket_connect_interrupted(void) {
#ifndef _WIN32
	wi_socket_t				*socket;
	wi_time_interval_t		interval;
	struct sigaction		action;
	struct itimerval		timer = { { 0, 100000 }, { 0, 100000 } }, no_timer = { { 0, 0 }, { 0, 0 } };
	
	socket = wi_socket_with_address(_wi_test_socket_silent_address(), WI_SOCKET_TCP);
	
	memset(&action, 0, sizeof(action));
	action.sa_handler = _wi_test_socket_signal_handler;
	sigaction(SIGALRM, &action, NULL);
	setitimer(ITIMER_REAL, &timer, NULL);
	
	interval = wi_time_interval();
	
	WI_TEST_ASSERT_FALSE(wi_socket_connect(socket, 1.5), "");
	WI_TEST_ASSERT_EQUALS(wi_error_code(), ETIMEDOUT, "");
	
	interval = wi_time_interval() - interval;
	
	/* the handler stays, a last signal may still arrive */
	setitimer(ITIMER_REAL, &no_timer, NULL);
	
	WI_TEST_ASSERT_TRUE(interval > 1.4 && interval < 5.0, "%f", interval);
#endif
}



/* a program can end the attempt, also when no signal ends the wait */
void wi_test_socket_interrupt_callback(void) {
	wi_socket_t				*socket;
#ifdef WI_SSL
	wi_socket_t				*listen_socket;
	wi_socket_tls_t			*tls;
	wi_address_t			*address;
#endif
	wi_time_interval_t		interval;
	
	socket = wi_socket_with_address(_wi_test_socket_silent_address(), WI_SOCKET_TCP);
	
	wi_socket_interrupt_callback = _wi_test_socket_interrupt;
	interval = wi_time_interval();
	_wi_test_socket_interrupt_time = interval + 0.3;
	
	WI_TEST_ASSERT_FALSE(wi_socket_connect(socket, 10.0), "");
	WI_TEST_ASSERT_EQUALS(wi_error_code(), EINTR, "");
	
	interval = wi_time_interval() - interval;
	wi_socket_interrupt_callback = NULL;
	
	WI_TEST_ASSERT_TRUE(interval < 5.0, "%f", interval);
	
#ifdef WI_SSL
	/* a server that never answers */
	address			= wi_autorelease(wi_address_init_with_ipv4_address(wi_address_alloc(), htonl(INADDR_LOOPBACK)));
	listen_socket	= wi_socket_with_address(address, WI_SOCKET_TCP);
	tls				= _wi_test_socket_tls(WI_SOCKET_TLS_CLIENT, NULL);
	
	WI_TEST_ASSERT_TRUE(wi_socket_listen(listen_socket), "%m");
	
	socket = wi_socket_with_address(wi_socket_address(listen_socket), WI_SOCKET_TCP);
	
	WI_TEST_ASSERT_TRUE(wi_socket_connect(socket, 10.0), "%m");
	
	wi_socket_interrupt_callback = _wi_test_socket_interrupt;
	interval = wi_time_interval();
	_wi_test_socket_interrupt_time = interval + 0.3;
	
	WI_TEST_ASSERT_FALSE(wi_socket_connect_tls(socket, tls, 10.0), "");
	WI_TEST_ASSERT_EQUALS(wi_error_code(), EINTR, "");
	
	interval = wi_time_interval() - interval;
	wi_socket_interrupt_callback = NULL;
	
	WI_TEST_ASSERT_TRUE(interval > 0.2 && interval < 5.0, "%f", interval);
#endif
}



/* a timeout stays as long as it was when somebody sets the clock during the wait */
void wi_test_socket_connect_set_clock(void) {
	static const int		offsets[] = { 3600, -3600 };
	wi_address_t			*address;
	wi_time_interval_t		interval;
	wi_uinteger_t			i;
	
	address = _wi_test_socket_silent_address();
	
	for(i = 0; i < WI_ARRAY_SIZE(offsets); i++) {
		_wi_test_socket_offset = offsets[i];
		wi_socket_interrupt_callback = _wi_test_socket_set_clock;
		interval = wi_monotonic_time_interval();
		
		WI_TEST_ASSERT_FALSE(wi_socket_connect(wi_socket_with_address(address, WI_SOCKET_TCP), 1.0), "");
		WI_TEST_ASSERT_EQUALS(wi_error_code(), ETIMEDOUT, "");
		
		interval = wi_monotonic_time_interval() - interval;
		wi_socket_interrupt_callback = NULL;
		wi_test_clock_offset = 0;
		
		WI_TEST_ASSERT_TRUE(interval > 0.9 && interval < 5.0, "%f with an offset of %d", interval, offsets[i]);
	}
}



void wi_test_socket_set_clock(void) {
#ifdef WI_SSL
	static const int		offsets[] = { 3600, -3600 };
	wi_socket_t				*listen_socket, *socket;
	wi_socket_tls_t			*tls;
	wi_address_t			*address;
	wi_time_interval_t		interval;
	wi_uinteger_t			i;
	
	/* a server that never answers */
	address			= wi_autorelease(wi_address_init_with_ipv4_address(wi_address_alloc(), htonl(INADDR_LOOPBACK)));
	listen_socket	= wi_socket_with_address(address, WI_SOCKET_TCP);
	tls				= _wi_test_socket_tls(WI_SOCKET_TLS_CLIENT, NULL);
	
	WI_TEST_ASSERT_TRUE(wi_socket_listen(listen_socket), "%m");
	
	for(i = 0; i < WI_ARRAY_SIZE(offsets); i++) {
		socket = wi_socket_with_address(wi_socket_address(listen_socket), WI_SOCKET_TCP);
		
		WI_TEST_ASSERT_TRUE(wi_socket_connect(socket, 10.0), "%m");
		
		_wi_test_socket_offset = offsets[i];
		wi_socket_interrupt_callback = _wi_test_socket_set_clock;
		interval = wi_monotonic_time_interval();
		
		WI_TEST_ASSERT_FALSE(wi_socket_connect_tls(socket, tls, 1.5), "");
		WI_TEST_ASSERT_EQUALS(wi_error_code(), ETIMEDOUT, "");
		
		interval = wi_monotonic_time_interval() - interval;
		wi_socket_interrupt_callback = NULL;
		wi_test_clock_offset = 0;
		
		WI_TEST_ASSERT_TRUE(interval > 1.4 && interval < 5.0, "%f with an offset of %d", interval, offsets[i]);
	}
#endif
}



void wi_test_socket_connect_multiple(void) {
	wi_socket_t				*listen_socket, *closed_socket, *silent, *refusing, *listening, *second;
	wi_address_t			*address, *silent_address;
	wi_time_interval_t		interval;
#ifdef _WIN32
	wi_time_interval_t		timeout = 4.0;		/* tries again for two seconds after a refusal */
#else
	wi_time_interval_t		timeout = 1.0;
#endif
	
	address			= wi_autorelease(wi_address_init_with_ipv4_address(wi_address_alloc(), htonl(INADDR_LOOPBACK)));
	listen_socket	= wi_socket_with_address(address, WI_SOCKET_TCP);
	closed_socket	= wi_socket_with_address(address, WI_SOCKET_TCP);
	silent_address	= _wi_test_socket_silent_address();
	
	WI_TEST_ASSERT_TRUE(wi_socket_listen(listen_socket), "%m");
	WI_TEST_ASSERT_TRUE(wi_socket_listen(closed_socket), "%m");
	wi_socket_close(closed_socket);
	
	/* the next address is tried at once after a refusal, and soon if there is no answer */
	refusing	= wi_socket_with_address(wi_socket_address(closed_socket), WI_SOCKET_TCP);
	silent		= wi_socket_with_address(silent_address, WI_SOCKET_TCP);
	listening	= wi_socket_with_address(wi_socket_address(listen_socket), WI_SOCKET_TCP);
	second		= wi_socket_with_address(wi_socket_address(listen_socket), WI_SOCKET_TCP);
	interval	= wi_time_interval();
	
	WI_TEST_ASSERT_EQUALS(wi_socket_connect_multiple(wi_array_with_data(refusing, silent, listening, second, NULL), 10.0), listening, "%m");
	
	interval = wi_time_interval() - interval;
	
	WI_TEST_ASSERT_TRUE(interval > 0.2 && interval < 2.0, "%f", interval);
	WI_TEST_ASSERT_TRUE(wi_socket_descriptor(listening) >= 0, "");
	WI_TEST_ASSERT_TRUE(wi_socket_blocking(listening), "");
	WI_TEST_ASSERT_EQUALS(wi_socket_descriptor(refusing), -1, "");
	WI_TEST_ASSERT_EQUALS(wi_socket_descriptor(silent), -1, "");
	WI_TEST_ASSERT_EQUALS(wi_socket_descriptor(second), -1, "");
	
	/* the refusal says more than the missing answer, and the time limit is that of all together */
	refusing	= wi_socket_with_address(wi_socket_address(closed_socket), WI_SOCKET_TCP);
	silent		= wi_socket_with_address(silent_address, WI_SOCKET_TCP);
	second		= wi_socket_with_address(silent_address, WI_SOCKET_TCP);
	interval	= wi_time_interval();
	
	WI_TEST_ASSERT_NULL(wi_socket_connect_multiple(wi_array_with_data(refusing, silent, second, NULL), timeout), "");
	WI_TEST_ASSERT_EQUALS(wi_error_code(), ECONNREFUSED, "");
	
	interval = wi_time_interval() - interval;
	
	WI_TEST_ASSERT_TRUE(interval > timeout - 0.1 && interval < timeout + 1.0, "%f", interval);
	
	silent = wi_socket_with_address(silent_address, WI_SOCKET_TCP);
	
	WI_TEST_ASSERT_NULL(wi_socket_connect_multiple(wi_array_with_data(silent, NULL), 0.5), "");
	WI_TEST_ASSERT_EQUALS(wi_error_code(), ETIMEDOUT, "");
}



static void _wi_test_socket_close_thread(wi_runtime_instance_t *argument) {
	wi_pool_t		*pool;
	wi_array_t		*sockets = argument;
	wi_uinteger_t	i;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	wi_thread_sleep(0.3);
	
	for(i = 0; i < wi_array_count(sockets); i++)
		wi_socket_close(WI_ARRAY(sockets, i));
	
	wi_release(pool);
}



/* closing a socket ends the wait and the read of another thread, without any limit of time as well */
void wi_test_socket_close_waiting(void) {
	wi_socket_t				*listen_socket, *socket;
	wi_time_interval_t		interval;
	char					buffer[1];
	int						i;
	
	listen_socket = wi_socket_with_address(wi_autorelease(wi_address_init_with_ipv4_address(wi_address_alloc(), htonl(INADDR_LOOPBACK))), WI_SOCKET_TCP);
	WI_TEST_ASSERT_TRUE(wi_socket_listen(listen_socket), "%m");
	
	for(i = 0; i < 3; i++) {
		socket = wi_socket_with_address(wi_socket_address(listen_socket), WI_SOCKET_TCP);
		WI_TEST_ASSERT_TRUE(wi_socket_connect(socket, 5.0), "%m");
		
		WI_TEST_ASSERT_TRUE(wi_thread_create_thread(_wi_test_socket_close_thread, wi_array_with_data(socket, NULL)), "%m");
		
		interval = wi_time_interval();
		
		if(i == 0)
			wi_socket_wait(socket, 5.0);
		else
			WI_TEST_ASSERT_TRUE(wi_socket_read_buffer(socket, (i == 1) ? 5.0 : 0.0, buffer, 1) <= 0, "");
		
		interval = wi_time_interval() - interval;
		
		WI_TEST_ASSERT_TRUE(interval > 0.2 && interval < 2.0, "%f", interval);
		
		/* the other thread may still be closing it */
		wi_thread_sleep(0.2);
		WI_TEST_ASSERT_EQUALS(wi_socket_descriptor(socket), -1, "");
	}
}



/* another thread can end the attempts, also those that have not begun yet */
void wi_test_socket_connect_multiple_close(void) {
	wi_address_t			*address;
	wi_array_t				*sockets;
	wi_time_interval_t		interval;
	
	address = _wi_test_socket_silent_address();
	sockets = wi_array_with_data(
		wi_socket_with_address(address, WI_SOCKET_TCP),
		wi_socket_with_address(address, WI_SOCKET_TCP),
		wi_socket_with_address(address, WI_SOCKET_TCP),
		wi_socket_with_address(address, WI_SOCKET_TCP),
		NULL);
	interval = wi_time_interval();
	
	WI_TEST_ASSERT_TRUE(wi_thread_create_thread(_wi_test_socket_close_thread, sockets), "%m");
	WI_TEST_ASSERT_NULL(wi_socket_connect_multiple(sockets, 10.0), "");
	
	interval = wi_time_interval() - interval;
	
	WI_TEST_ASSERT_TRUE(interval > 0.2 && interval < 1.5, "%f", interval);
}



void wi_test_socket_tls_loopback(void) {
#ifdef WI_SSL
	wi_mutable_data_t	*data;
	char				buffer[8192];
	wi_integer_t		bytes;
	
	_wi_test_socket_initialize();
	
	_wi_test_socket_server_tls = _wi_test_socket_tls(WI_SOCKET_TLS_SERVER, WI_STR(_WI_TEST_SOCKET_OLD_CIPHERS));
	_wi_test_socket_connect(_wi_test_socket_echo_thread);
	
	WI_TEST_ASSERT_TRUE(wi_socket_connect_tls(_wi_test_socket, _wi_test_socket_tls(WI_SOCKET_TLS_CLIENT, NULL), _WI_TEST_SOCKET_TIMEOUT), "%m");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_socket_cipher_version(_wi_test_socket), WI_STR("TLSv1.3"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_socket_certificate_name(_wi_test_socket), WI_STR("RSA"), "");
	WI_TEST_ASSERT_EQUALS(wi_socket_certificate_bits(_wi_test_socket), 2048U, "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_socket_certificate_hostname(_wi_test_socket), WI_STR("localhost"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_socket_certificate_fingerprint(_wi_test_socket), wi_x509_fingerprint(_wi_test_socket_x509), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_rsa_public_key(wi_socket_ssl_public_key(_wi_test_socket)), wi_rsa_public_key(_wi_test_socket_rsa), "");
	
	WI_TEST_ASSERT_EQUALS(wi_socket_read_buffer(_wi_test_socket, 0.1, buffer, sizeof(buffer)), -1, "");
	WI_TEST_ASSERT_EQUALS(wi_error_domain(), WI_ERROR_DOMAIN_ERRNO, "");
	WI_TEST_ASSERT_EQUALS(wi_error_code(), ETIMEDOUT, "");
	
	/* more than the socket buffers hold, so this thread has to read while the other one writes */
	_wi_test_socket_data = wi_data_with_random_bytes(_WI_TEST_SOCKET_TLS_SIZE);
	
	wi_condition_lock_lock(_wi_test_socket_running_lock);
	wi_condition_lock_unlock_with_condition(_wi_test_socket_running_lock, 2);
	WI_TEST_ASSERT_TRUE(wi_thread_create_thread(_wi_test_socket_write_thread, NULL), "%m");
	
	data = wi_mutable_data();
	
	while(wi_data_length(data) < _WI_TEST_SOCKET_TLS_SIZE) {
		bytes = wi_socket_read_buffer(_wi_test_socket, _WI_TEST_SOCKET_TIMEOUT, buffer, sizeof(buffer));
		
		WI_TEST_ASSERT_TRUE(bytes > 0, "%m");
		
		wi_mutable_data_append_bytes(data, buffer, bytes);
	}
	
	WI_TEST_ASSERT_TRUE(wi_is_equal(data, _wi_test_socket_data), "");
	
	wi_socket_close(_wi_test_socket);
	_wi_test_socket_wait_for_thread();
#endif
}



void wi_test_socket_tls_versions(void) {
#ifdef WI_SSL
	_wi_test_socket_initialize();
	
	WI_TEST_ASSERT_TRUE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, TLS1_2_VERSION, TLS1_2_VERSION, "DEFAULT"), "%m");
	WI_TEST_ASSERT_TRUE(_wi_test_socket_handshake(WI_SOCKET_TLS_CLIENT, NULL, TLS1_2_VERSION, TLS1_2_VERSION, "DEFAULT"), "%m");
	WI_TEST_ASSERT_TRUE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, TLS1_3_VERSION, TLS1_3_VERSION, "DEFAULT"), "%m");
	WI_TEST_ASSERT_TRUE(_wi_test_socket_handshake(WI_SOCKET_TLS_CLIENT, NULL, TLS1_3_VERSION, TLS1_3_VERSION, "DEFAULT"), "%m");
	
	WI_TEST_ASSERT_FALSE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, TLS1_VERSION, TLS1_1_VERSION, "ALL"), "");
	WI_TEST_ASSERT_TRUE(wi_string_contains_string(wi_error_string(), WI_STR("unsupported protocol"), 0), "%m");
	WI_TEST_ASSERT_FALSE(_wi_test_socket_handshake(WI_SOCKET_TLS_CLIENT, NULL, TLS1_VERSION, TLS1_1_VERSION, "ALL"), "");
	WI_TEST_ASSERT_TRUE(wi_string_contains_string(wi_error_string(), WI_STR("alert protocol version"), 0), "%m");
#endif
}



void wi_test_socket_tls_weak_ciphers(void) {
#ifdef WI_SSL
	static const char	*weak_ciphers[] = { "eNULL", "aNULL", "kRSA" };
	wi_string_t			*lists[] = { NULL, WI_STR(_WI_TEST_SOCKET_OLD_CIPHERS), WI_STR("ALL:NULL:@SECLEVEL=0") };
	wi_uinteger_t		i, j;
	
	_wi_test_socket_initialize();
	
	for(i = 0; i < WI_ARRAY_SIZE(lists); i++) {
		WI_TEST_ASSERT_TRUE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, lists[i], TLS1_2_VERSION, TLS1_2_VERSION, "DHE+AESGCM"), "%m");
		
		for(j = 0; j < WI_ARRAY_SIZE(weak_ciphers); j++) {
			WI_TEST_ASSERT_FALSE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, lists[i], TLS1_2_VERSION, TLS1_2_VERSION, weak_ciphers[j]), "");
			WI_TEST_ASSERT_TRUE(wi_string_contains_string(wi_error_string(), WI_STR("no shared cipher"), 0), "%m");
			WI_TEST_ASSERT_FALSE(_wi_test_socket_handshake(WI_SOCKET_TLS_CLIENT, lists[i], TLS1_2_VERSION, TLS1_2_VERSION, weak_ciphers[j]), "");
			WI_TEST_ASSERT_TRUE(wi_string_contains_string(wi_error_string(), WI_STR("handshake failure"), 0), "%m");
		}
	}
#endif
}



void wi_test_socket_tls_cipher_lists(void) {
#ifdef WI_SSL
	wi_socket_tls_t		*tls;
	
	_wi_test_socket_initialize();
	
	tls = _wi_test_socket_tls(WI_SOCKET_TLS_SERVER, NULL);
	
	WI_TEST_ASSERT_TRUE(wi_socket_tls_set_ciphers(tls, WI_STR(_WI_TEST_SOCKET_OLD_CIPHERS)), "%m");
	WI_TEST_ASSERT_FALSE(wi_socket_tls_set_ciphers(tls, WI_STR("NULL")), "");
	WI_TEST_ASSERT_EQUALS(wi_error_code(), WI_ERROR_SOCKET_NOVALIDCIPHER, "");
	
	/* the default list is used instead */
	_wi_test_socket_server_tls = tls;
	WI_TEST_ASSERT_TRUE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, TLS1_2_VERSION, TLS1_2_VERSION, "DEFAULT"), "%m");
#endif
}



void wi_test_socket_tls_certificates(void) {
#ifdef WI_SSL
	wi_socket_tls_t		*tls;
	wi_rsa_t			*rsa;
	wi_x509_t			*x509;
	
	_wi_test_socket_initialize();
	
	tls = wi_autorelease(wi_socket_tls_init_with_type(wi_socket_tls_alloc(), WI_SOCKET_TLS_SERVER));
	
	/* key that does not match the certificate */
	rsa = wi_autorelease(wi_rsa_init_with_bits(wi_rsa_alloc(), 2048));
	
	WI_TEST_ASSERT_FALSE(wi_socket_tls_set_certificate(tls, _wi_test_socket_x509, rsa), "");
	WI_TEST_ASSERT_TRUE(wi_string_contains_string(wi_error_string(), WI_STR("mismatch"), 0), "%m");
	
	/* key that is too small */
	rsa = wi_autorelease(wi_rsa_init_with_bits(wi_rsa_alloc(), 1024));
	x509 = wi_autorelease(wi_x509_init_with_common_name(wi_x509_alloc(), rsa, WI_STR("localhost")));
	
	WI_TEST_ASSERT_NOT_NULL(x509, "%m");
	WI_TEST_ASSERT_FALSE(wi_socket_tls_set_certificate(tls, x509, rsa), "");
	WI_TEST_ASSERT_TRUE(wi_string_contains_string(wi_error_string(), WI_STR("key too small"), 0), "%m");
	
	/* a rejected certificate does not get in the way of the next one */
	WI_TEST_ASSERT_TRUE(wi_socket_tls_set_certificate(tls, _wi_test_socket_x509, _wi_test_socket_rsa), "%m");
#endif
}



void wi_test_socket_tls_reload(void) {
#ifdef WI_SSL
	wi_uinteger_t		i;
	
	_wi_test_socket_initialize();
	
	_wi_test_socket_server_tls = _wi_test_socket_tls(WI_SOCKET_TLS_SERVER, NULL);
	
	/* the ciphers change during the handshakes */
	WI_TEST_ASSERT_TRUE(wi_thread_create_thread(_wi_test_socket_reload_thread, NULL), "%m");
	
	for(i = 0; i < _WI_TEST_SOCKET_ROUNDS; i++)
		WI_TEST_ASSERT_TRUE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, TLS1_2_VERSION, TLS1_2_VERSION, "DEFAULT"), "%m");
	
	wi_condition_lock_lock(_wi_test_socket_closed_lock);
	wi_condition_lock_unlock_with_condition(_wi_test_socket_closed_lock, 1);
	
	WI_TEST_ASSERT_TRUE(wi_condition_lock_lock_when_condition(_wi_test_socket_closed_lock, 0, _WI_TEST_SOCKET_TIMEOUT), "");
	wi_condition_lock_unlock(_wi_test_socket_closed_lock);
#endif
}



void wi_test_socket_tls_legacy(void) {
#ifdef WI_SSL
	/* those of the original programs */
	static const char	*ciphers[] = { "ALL:!LOW:!EXP:!MD5", "RC4:ALL:!LOW:!EXP:!MD5", "NULL:RC4:ALL:!LOW:!EXP:!MD5", _WI_TEST_SOCKET_OLD_CIPHERS };
	/* the last one has no suite for these versions */
	wi_string_t			*lists[] = { WI_STR("HIGH"), WI_STR(_WI_TEST_SOCKET_OLD_CIPHERS), WI_STR("NULL"), WI_STR("ECDHE+AESGCM") };
	wi_socket_tls_t		*tls;
	wi_uinteger_t		i, j;
	
	_wi_test_socket_initialize();
	
	tls = _wi_test_socket_tls(WI_SOCKET_TLS_SERVER, NULL);
	_wi_test_socket_server_tls = tls;
	
	WI_TEST_ASSERT_FALSE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, TLS1_VERSION, TLS1_VERSION, "ALL"), "");
	WI_TEST_ASSERT_TRUE(wi_socket_tls_set_legacy(tls, true), "%m");
	
	for(i = 0; i < WI_ARRAY_SIZE(lists); i++) {
		/* both create a new context */
		wi_socket_tls_set_ciphers(tls, lists[i]);
		WI_TEST_ASSERT_TRUE(wi_socket_tls_set_certificate(tls, _wi_test_socket_x509, _wi_test_socket_rsa), "%m");
		
		for(j = 0; j < WI_ARRAY_SIZE(ciphers); j++) {
			WI_TEST_ASSERT_TRUE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, TLS1_VERSION, TLS1_VERSION, ciphers[j]), "%m");
			WI_TEST_ASSERT_TRUE(_wi_test_socket_legacy, "");
			WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_socket_version, WI_STR("TLSv1"), "");
		}
		
		WI_TEST_ASSERT_TRUE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, TLS1_VERSION, TLS1_1_VERSION, "ALL"), "%m");
		WI_TEST_ASSERT_TRUE(_wi_test_socket_legacy, "");
		WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_socket_version, WI_STR("TLSv1.1"), "");
	}
	
	WI_TEST_ASSERT_TRUE(wi_socket_tls_set_legacy(tls, false), "%m");
	WI_TEST_ASSERT_FALSE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, TLS1_VERSION, TLS1_1_VERSION, "ALL"), "");
	WI_TEST_ASSERT_TRUE(wi_string_contains_string(wi_error_string(), WI_STR("unsupported protocol"), 0), "%m");
#endif
}



void wi_test_socket_tls_legacy_refused(void) {
#ifdef WI_SSL
	static const char	*weak_ciphers[] = { "eNULL", "aNULL", "kRSA" };
	static const int	versions[] = { TLS1_VERSION, TLS1_1_VERSION, TLS1_2_VERSION };
	wi_uinteger_t		i, j;
	
	_wi_test_socket_initialize();
	
	_wi_test_socket_server_tls = _wi_test_socket_tls(WI_SOCKET_TLS_SERVER, WI_STR(_WI_TEST_SOCKET_OLD_CIPHERS));
	WI_TEST_ASSERT_TRUE(wi_socket_tls_set_legacy(_wi_test_socket_server_tls, true), "%m");
	
	for(i = 0; i < WI_ARRAY_SIZE(versions); i++) {
		for(j = 0; j < WI_ARRAY_SIZE(weak_ciphers); j++) {
			WI_TEST_ASSERT_FALSE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, versions[i], versions[i], weak_ciphers[j]), "");
			WI_TEST_ASSERT_TRUE(wi_string_contains_string(wi_error_string(), WI_STR("no shared cipher"), 0), "%m");
		}
	}
	
	for(i = 0; i < 2; i++) {
		/* what a newer client looks for when somebody has made it use an older version */
		WI_TEST_ASSERT_TRUE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, versions[i], versions[i], "ALL"), "%m");
		WI_TEST_ASSERT_EQUALS(memcmp(_wi_test_socket_peer.server_random + SSL3_RANDOM_SIZE - 8, "DOWNGRD\0", 8), 0, "");
		
		_wi_test_socket_peer.fallback = true;
		WI_TEST_ASSERT_FALSE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, versions[i], versions[i], "ALL"), "");
		WI_TEST_ASSERT_TRUE(wi_string_contains_string(wi_error_string(), WI_STR("inappropriate fallback"), 0), "%m");
		_wi_test_socket_peer.fallback = false;
	}
#endif
}



void wi_test_socket_tls_legacy_modern_clients(void) {
#ifdef WI_SSL
	wi_uinteger_t		i;
	
	_wi_test_socket_initialize();
	
	_wi_test_socket_server_tls = _wi_test_socket_tls(WI_SOCKET_TLS_SERVER, NULL);
	
	for(i = 0; i < 2; i++) {
		WI_TEST_ASSERT_TRUE(wi_socket_tls_set_legacy(_wi_test_socket_server_tls, (i == 1)), "%m");
		
		_wi_test_socket_peer.signatures = NULL;
		WI_TEST_ASSERT_TRUE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, TLS1_VERSION, TLS1_2_VERSION, "ALL"), "%m");
		WI_TEST_ASSERT_FALSE(_wi_test_socket_legacy, "");
		WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_socket_version, WI_STR("TLSv1.2"), "");
		WI_TEST_ASSERT_TRUE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, TLS1_VERSION, TLS1_3_VERSION, "ALL"), "%m");
		WI_TEST_ASSERT_FALSE(_wi_test_socket_legacy, "");
		WI_TEST_ASSERT_EQUAL_INSTANCES(_wi_test_socket_version, WI_STR("TLSv1.3"), "");
		
		_wi_test_socket_peer.signatures = "RSA+SHA256";
		WI_TEST_ASSERT_TRUE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, TLS1_2_VERSION, TLS1_2_VERSION, "ALL"), "%m");
		
		_wi_test_socket_peer.signatures = "RSA+SHA1";
		WI_TEST_ASSERT_FALSE(_wi_test_socket_handshake(WI_SOCKET_TLS_SERVER, NULL, TLS1_2_VERSION, TLS1_2_VERSION, "ALL"), "");
	}
#endif
}



void wi_test_socket_tls_close(void) {
#ifdef WI_SSL
	wi_time_interval_t	interval;
	wi_uinteger_t		i, j;
	
	_wi_test_socket_initialize();
	
	_wi_test_socket_server_tls = _wi_test_socket_tls(WI_SOCKET_TLS_SERVER, NULL);
	
	for(i = 0; i < _WI_TEST_SOCKET_ROUNDS; i++) {
		wi_condition_lock_lock(_wi_test_socket_closed_lock);
		wi_condition_lock_unlock_with_condition(_wi_test_socket_closed_lock, 0);
		
		_wi_test_socket_connect(_wi_test_socket_silent_thread);
		
		WI_TEST_ASSERT_TRUE(wi_socket_connect_tls(_wi_test_socket, _wi_test_socket_tls(WI_SOCKET_TLS_CLIENT, NULL), _WI_TEST_SOCKET_TIMEOUT), "%m");
		
		wi_condition_lock_lock(_wi_test_socket_running_lock);
		wi_condition_lock_unlock_with_condition(_wi_test_socket_running_lock, 1 + _WI_TEST_SOCKET_THREADS);
		
		for(j = 0; j < _WI_TEST_SOCKET_THREADS; j++)
			WI_TEST_ASSERT_TRUE(wi_thread_create_thread(_wi_test_socket_flood_thread, NULL), "%m");
		
		/* the peer does not read, so the threads end up waiting, in later rounds */
		wi_thread_sleep(i * 0.02);
		
		interval = wi_time_interval();
		wi_socket_close(_wi_test_socket);
		
		WI_TEST_ASSERT_TRUE(wi_time_interval() - interval < 1.0, "");
		WI_TEST_ASSERT_EQUALS(wi_socket_write_buffer(_wi_test_socket, 1.0, "a", 1), -1, "");
		WI_TEST_ASSERT_NULL(wi_socket_cipher_name(_wi_test_socket), "");
		WI_TEST_ASSERT_NULL(wi_socket_certificate_name(_wi_test_socket), "");
		
		/* all writing threads end, although their timeout is much longer */
		WI_TEST_ASSERT_TRUE(wi_condition_lock_lock_when_condition(_wi_test_socket_running_lock, 1, _WI_TEST_SOCKET_TIMEOUT / 2.0), "");
		wi_condition_lock_unlock(_wi_test_socket_running_lock);
		
		WI_TEST_ASSERT_EQUALS(wi_socket_descriptor(_wi_test_socket), -1, "");
		
		wi_condition_lock_lock(_wi_test_socket_closed_lock);
		wi_condition_lock_unlock_with_condition(_wi_test_socket_closed_lock, 1);
		
		_wi_test_socket_wait_for_thread();
	}
#endif
}



/* a write that fails ends the read of another thread, also one that is just about to wait */
void wi_test_socket_tls_write_failure(void) {
#ifdef WI_SSL
	wi_uinteger_t		i;
	char				*buffer;
	
	_wi_test_socket_initialize();
	
	_wi_test_socket_server_tls	= _wi_test_socket_tls(WI_SOCKET_TLS_SERVER, NULL);
	buffer						= wi_malloc(_WI_TEST_SOCKET_TLS_SIZE);
	
	for(i = 0; i < _WI_TEST_SOCKET_ROUNDS; i++) {
		wi_condition_lock_lock(_wi_test_socket_closed_lock);
		wi_condition_lock_unlock_with_condition(_wi_test_socket_closed_lock, 0);
		
		_wi_test_socket_connect(_wi_test_socket_silent_thread);
		
		WI_TEST_ASSERT_TRUE(wi_socket_connect_tls(_wi_test_socket, _wi_test_socket_tls(WI_SOCKET_TLS_CLIENT, NULL), _WI_TEST_SOCKET_TIMEOUT), "%m");
		
		wi_condition_lock_lock(_wi_test_socket_running_lock);
		wi_condition_lock_unlock_with_condition(_wi_test_socket_running_lock, 2);
		
		/* begins to read at about the time at which the write fails */
		_wi_test_socket_read_delay = 0.09 + i * 0.002;
		WI_TEST_ASSERT_TRUE(wi_thread_create_thread(_wi_test_socket_read_thread, NULL), "%m");
		
		/* the peer does not read */
		while(wi_socket_write_buffer(_wi_test_socket, 0.1, buffer, _WI_TEST_SOCKET_TLS_SIZE) > 0)
			;
		
		WI_TEST_ASSERT_TRUE(wi_condition_lock_lock_when_condition(_wi_test_socket_running_lock, 1, _WI_TEST_SOCKET_TIMEOUT / 2.0), "round %lu", i);
		wi_condition_lock_unlock(_wi_test_socket_running_lock);
		
		wi_socket_close(_wi_test_socket);
		
		wi_condition_lock_lock(_wi_test_socket_closed_lock);
		wi_condition_lock_unlock_with_condition(_wi_test_socket_closed_lock, 1);
		
		_wi_test_socket_wait_for_thread();
	}
	
	wi_free(buffer);
#endif
}



void wi_test_socket_tls_ended_by_peer(void) {
#ifdef WI_SSL
	static const _wi_test_socket_ending_t	endings[] = { _WI_TEST_SOCKET_CLOSES, _WI_TEST_SOCKET_CUTS, _WI_TEST_SOCKET_ALERTS };
	/* a record that nobody has encrypted */
	static const char	record[] = "\x17\x03\x03\x00\x20" "0123456789abcdef0123456789abcdef";
	wi_uinteger_t		i;
	wi_integer_t		result;
	char				byte;
	
	_wi_test_socket_initialize();
	
	_wi_test_socket_server_tls = _wi_test_socket_tls(WI_SOCKET_TLS_SERVER, NULL);
	
	for(i = 0; i < WI_ARRAY_SIZE(endings); i++) {
		_wi_test_socket_ending = endings[i];
		_wi_test_socket_connect(_wi_test_socket_ending_thread);
		
		WI_TEST_ASSERT_TRUE(wi_socket_connect_tls(_wi_test_socket, _wi_test_socket_tls(WI_SOCKET_TLS_CLIENT, NULL), _WI_TEST_SOCKET_TIMEOUT), "%m");
		WI_TEST_ASSERT_FALSE(wi_socket_is_ended_by_peer(_wi_test_socket), "");
		
		if(endings[i] == _WI_TEST_SOCKET_ALERTS)
			WI_TEST_ASSERT_EQUALS(write(wi_socket_descriptor(_wi_test_socket), record, sizeof(record) - 1), (ssize_t) sizeof(record) - 1, "");
		
		result = wi_socket_read_buffer(_wi_test_socket, _WI_TEST_SOCKET_TIMEOUT, &byte, sizeof(byte));
		
		if(endings[i] == _WI_TEST_SOCKET_ALERTS) {
			WI_TEST_ASSERT_EQUALS(result, -1, "");
			WI_TEST_ASSERT_TRUE(wi_string_contains_string(wi_error_string(), WI_STR("alert bad record mac"), 0), "%m");
		} else {
			WI_TEST_ASSERT_EQUALS(result, 0, "%m");
		}
		
		WI_TEST_ASSERT_EQUALS(wi_socket_is_ended_by_peer(_wi_test_socket), (endings[i] == _WI_TEST_SOCKET_CLOSES), "%lu", i);
		
		/* another attempt changes nothing */
		WI_TEST_ASSERT_TRUE(wi_socket_read_buffer(_wi_test_socket, _WI_TEST_SOCKET_TIMEOUT, &byte, sizeof(byte)) <= 0, "");
		WI_TEST_ASSERT_EQUALS(wi_socket_is_ended_by_peer(_wi_test_socket), (endings[i] == _WI_TEST_SOCKET_CLOSES), "%lu", i);
		
		wi_socket_close(_wi_test_socket);
		
		WI_TEST_ASSERT_FALSE(wi_socket_is_ended_by_peer(_wi_test_socket), "");
		
		_wi_test_socket_wait_for_thread();
	}
#endif
}



#ifdef WI_SSL

static void _wi_test_socket_initialize(void) {
	if(!_wi_test_socket_rsa) {
		_wi_test_socket_rsa				= wi_rsa_init_with_bits(wi_rsa_alloc(), 2048);
		_wi_test_socket_x509			= wi_x509_init_with_common_name(wi_x509_alloc(), _wi_test_socket_rsa, WI_STR("localhost"));
		_wi_test_socket_running_lock	= wi_condition_lock_init_with_condition(wi_condition_lock_alloc(), 0);
	}
	
	if(!_wi_test_socket_closed_lock)
		_wi_test_socket_closed_lock		= wi_condition_lock_init_with_condition(wi_condition_lock_alloc(), 0);
	
	_wi_test_socket_server_tls = NULL;
	
	_wi_test_socket_peer.signatures	= NULL;
	_wi_test_socket_peer.fallback	= false;
	
	WI_TEST_ASSERT_NOT_NULL(_wi_test_socket_x509, "%m");
}



static wi_socket_tls_t * _wi_test_socket_tls(wi_socket_tls_type_t type, wi_string_t *ciphers) {
	wi_socket_tls_t		*tls;
	
	tls = wi_autorelease(wi_socket_tls_init_with_type(wi_socket_tls_alloc(), type));
	
	WI_TEST_ASSERT_NOT_NULL(tls, "%m");
	
	if(type == WI_SOCKET_TLS_SERVER)
		WI_TEST_ASSERT_TRUE(wi_socket_tls_set_certificate(tls, _wi_test_socket_x509, _wi_test_socket_rsa), "%m");
	
	if(ciphers)
		WI_TEST_ASSERT_TRUE(wi_socket_tls_set_ciphers(tls, ciphers), "%m");
	
	return tls;
}



static void _wi_test_socket_connect(wi_thread_func_t *function) {
	wi_socket_t		*listen_socket, *thread_socket;
	wi_address_t	*address;
	
	address			= wi_autorelease(wi_address_init_with_ipv4_address(wi_address_alloc(), htonl(INADDR_LOOPBACK)));
	listen_socket	= wi_socket_with_address(address, WI_SOCKET_TCP);
	
	WI_TEST_ASSERT_TRUE(wi_socket_listen(listen_socket), "%m");
	
	_wi_test_socket = wi_socket_with_address(wi_socket_address(listen_socket), WI_SOCKET_TCP);
	
	WI_TEST_ASSERT_TRUE(wi_socket_connect(_wi_test_socket, _WI_TEST_SOCKET_TIMEOUT), "%m");
	
	thread_socket = wi_socket_accept(listen_socket, _WI_TEST_SOCKET_TIMEOUT, &address);
	
	WI_TEST_ASSERT_NOT_NULL(thread_socket, "%m");
	
	wi_condition_lock_lock(_wi_test_socket_running_lock);
	wi_condition_lock_unlock_with_condition(_wi_test_socket_running_lock, 1);
	
	WI_TEST_ASSERT_TRUE(wi_thread_create_thread(function, thread_socket), "%m");
}



static void _wi_test_socket_wait_for_thread(void) {
	WI_TEST_ASSERT_TRUE(wi_condition_lock_lock_when_condition(_wi_test_socket_running_lock, 0, _WI_TEST_SOCKET_TIMEOUT), "");
	
	wi_condition_lock_unlock(_wi_test_socket_running_lock);
}



static void _wi_test_socket_thread_finished(void) {
	int		running;
	
	wi_condition_lock_lock(_wi_test_socket_running_lock);
	running = wi_condition_lock_condition(_wi_test_socket_running_lock);
	wi_condition_lock_unlock_with_condition(_wi_test_socket_running_lock, running - 1);
}



static void _wi_test_socket_echo_thread(wi_runtime_instance_t *argument) {
	wi_pool_t		*pool;
	wi_socket_t		*socket = argument;
	char			buffer[8192];
	wi_integer_t	bytes;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	if(wi_socket_accept_tls(socket, _wi_test_socket_server_tls, _WI_TEST_SOCKET_TIMEOUT)) {
		while((bytes = wi_socket_read_buffer(socket, _WI_TEST_SOCKET_TIMEOUT, buffer, sizeof(buffer))) > 0) {
			if(wi_socket_write_buffer(socket, _WI_TEST_SOCKET_TIMEOUT, buffer, bytes) != bytes)
				break;
		}
	}
	
	wi_socket_close(socket);
	
	_wi_test_socket_thread_finished();
	
	wi_release(pool);
}



static void _wi_test_socket_write_thread(wi_runtime_instance_t *argument) {
	wi_pool_t		*pool;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	wi_socket_write_buffer(_wi_test_socket, _WI_TEST_SOCKET_TIMEOUT, wi_data_bytes(_wi_test_socket_data), wi_data_length(_wi_test_socket_data));
	
	_wi_test_socket_thread_finished();
	
	wi_release(pool);
}



static void _wi_test_socket_peer_thread(wi_runtime_instance_t *argument) {
	wi_pool_t		*pool;
	wi_socket_t		*socket = argument;
	SSL_CTX			*ctx;
	SSL				*ssl;
	char			byte;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	wi_socket_set_timeout(socket, _WI_TEST_SOCKET_TIMEOUT);
	
	ctx = SSL_CTX_new(TLS_method());
	SSL_CTX_set_security_level(ctx, 0);
	SSL_CTX_set_min_proto_version(ctx, _wi_test_socket_peer.min_version);
	SSL_CTX_set_max_proto_version(ctx, _wi_test_socket_peer.max_version);
	SSL_CTX_set_cipher_list(ctx, _wi_test_socket_peer.ciphers);
	SSL_CTX_use_certificate(ctx, wi_x509_x509(_wi_test_socket_x509));
	SSL_CTX_use_PrivateKey(ctx, wi_rsa_pkey(_wi_test_socket_rsa));
	SSL_CTX_set_dh_auto(ctx, 1);
	
	if(_wi_test_socket_peer.signatures)
		SSL_CTX_set1_sigalgs_list(ctx, _wi_test_socket_peer.signatures);
	
	if(_wi_test_socket_peer.fallback)
		SSL_CTX_set_mode(ctx, SSL_MODE_SEND_FALLBACK_SCSV);
	
	ssl = SSL_new(ctx);
	SSL_set_fd(ssl, wi_socket_descriptor(socket));
	
	/* closes without a close_notify alert, like Wired 1.x */
	if((_wi_test_socket_peer.type == WI_SOCKET_TLS_SERVER ? SSL_accept(ssl) : SSL_connect(ssl)) == 1)
		SSL_read(ssl, &byte, sizeof(byte));
	
	SSL_get_server_random(ssl, _wi_test_socket_peer.server_random, SSL3_RANDOM_SIZE);
	
	SSL_free(ssl);
	SSL_CTX_free(ctx);
	ERR_clear_error();
	
	wi_socket_close(socket);
	
	_wi_test_socket_thread_finished();
	
	wi_release(pool);
}



/* accepts a connection, and never reads from it */
static void _wi_test_socket_silent_thread(wi_runtime_instance_t *argument) {
	wi_pool_t		*pool;
	wi_socket_t		*socket = argument;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	if(wi_socket_accept_tls(socket, _wi_test_socket_server_tls, _WI_TEST_SOCKET_TIMEOUT)) {
		if(wi_condition_lock_lock_when_condition(_wi_test_socket_closed_lock, 1, 3.0 * _WI_TEST_SOCKET_TIMEOUT))
			wi_condition_lock_unlock(_wi_test_socket_closed_lock);
	}
	
	wi_socket_close(socket);
	
	_wi_test_socket_thread_finished();
	
	wi_release(pool);
}



/* accepts a connection and closes it, or cuts it before, or receives something that ends it with an alert */
static void _wi_test_socket_ending_thread(wi_runtime_instance_t *argument) {
	wi_pool_t		*pool;
	wi_socket_t		*socket = argument;
	char			byte;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	if(wi_socket_accept_tls(socket, _wi_test_socket_server_tls, _WI_TEST_SOCKET_TIMEOUT)) {
		if(_wi_test_socket_ending == _WI_TEST_SOCKET_CUTS)
			shutdown(wi_socket_descriptor(socket), SHUT_RDWR);
		else if(_wi_test_socket_ending == _WI_TEST_SOCKET_ALERTS)
			wi_socket_read_buffer(socket, _WI_TEST_SOCKET_TIMEOUT, &byte, sizeof(byte));
	}
	
	wi_socket_close(socket);
	
	_wi_test_socket_thread_finished();
	
	wi_release(pool);
}



static void _wi_test_socket_flood_thread(wi_runtime_instance_t *argument) {
	wi_pool_t		*pool;
	char			buffer[4096] = { 0 };
	
	pool = wi_pool_init(wi_pool_alloc());
	
	while(wi_socket_write_buffer(_wi_test_socket, 3.0 * _WI_TEST_SOCKET_TIMEOUT, buffer, sizeof(buffer)) > 0) {
		wi_socket_cipher_name(_wi_test_socket);
		wi_socket_certificate_name(_wi_test_socket);
		
		wi_pool_drain(pool);
	}
	
	_wi_test_socket_thread_finished();
	
	wi_release(pool);
}



static void _wi_test_socket_read_thread(wi_runtime_instance_t *argument) {
	wi_pool_t		*pool;
	char			buffer[1];
	
	pool = wi_pool_init(wi_pool_alloc());
	
	wi_thread_sleep(_wi_test_socket_read_delay);
	wi_socket_read_buffer(_wi_test_socket, 0.0, buffer, sizeof(buffer));
	
	_wi_test_socket_thread_finished();
	
	wi_release(pool);
}



static void _wi_test_socket_reload_thread(wi_runtime_instance_t *argument) {
	wi_pool_t		*pool;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	while(!wi_condition_lock_trylock_when_condition(_wi_test_socket_closed_lock, 1)) {
		wi_socket_tls_set_ciphers(_wi_test_socket_server_tls, WI_STR(_WI_TEST_SOCKET_OLD_CIPHERS));
		wi_socket_tls_set_ciphers(_wi_test_socket_server_tls, WI_STR("NULL"));
		
		wi_pool_drain(pool);
	}
	
	wi_condition_lock_unlock_with_condition(_wi_test_socket_closed_lock, 0);
	
	wi_release(pool);
}



/* does a handshake with a plain OpenSSL peer that is limited to the given versions and ciphers */
static wi_boolean_t _wi_test_socket_handshake(wi_socket_tls_type_t type, wi_string_t *ciphers, int min_version, int max_version, const char *peer_ciphers) {
	wi_socket_tls_t		*tls;
	char				byte = 0;
	wi_boolean_t		result;
	
	_wi_test_socket_peer.type			= (type == WI_SOCKET_TLS_SERVER) ? WI_SOCKET_TLS_CLIENT : WI_SOCKET_TLS_SERVER;
	_wi_test_socket_peer.min_version	= min_version;
	_wi_test_socket_peer.max_version	= max_version;
	_wi_test_socket_peer.ciphers		= peer_ciphers;
	
	tls = _wi_test_socket_server_tls ? _wi_test_socket_server_tls : _wi_test_socket_tls(type, ciphers);
	
	_wi_test_socket_connect(_wi_test_socket_peer_thread);
	
	if(type == WI_SOCKET_TLS_SERVER)
		result = wi_socket_accept_tls(_wi_test_socket, tls, _WI_TEST_SOCKET_TIMEOUT);
	else
		result = wi_socket_connect_tls(_wi_test_socket, tls, _WI_TEST_SOCKET_TIMEOUT);
	
	if(result) {
		_wi_test_socket_version	= wi_socket_cipher_version(_wi_test_socket);
		_wi_test_socket_legacy	= wi_socket_is_legacy(_wi_test_socket);
		
		WI_TEST_ASSERT_EQUALS(wi_socket_write_buffer(_wi_test_socket, _WI_TEST_SOCKET_TIMEOUT, &byte, sizeof(byte)), 1, "%m");
		WI_TEST_ASSERT_EQUALS(wi_socket_read_buffer(_wi_test_socket, _WI_TEST_SOCKET_TIMEOUT, &byte, sizeof(byte)), 0, "%m");
		WI_TEST_ASSERT_EQUALS(wi_error_code(), WI_ERROR_SOCKET_EOF, "");
	}
	
	wi_socket_close(_wi_test_socket);
	_wi_test_socket_wait_for_thread();
	
	return result;
}

#endif
