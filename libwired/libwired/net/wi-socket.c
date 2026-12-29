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

#include <sys/param.h>
#include <sys/types.h>
#include <sys/time.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <poll.h>
#include <math.h>
#include <limits.h>

#ifdef HAVE_NETINET_IN_SYSTM_H
#include <netinet/in_systm.h>
#endif

#ifdef HAVE_NETINET_IP_H
#include <netinet/ip.h>
#endif

#include <netinet/tcp.h>
#include <netdb.h>
#include <net/if.h>
#include <fcntl.h>
#include <unistd.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>

#ifdef HAVE_OPENSSL_SSL_H
#include <openssl/err.h>
#include <openssl/ssl.h>
#endif

#ifdef HAVE_IFADDRS_H
#include <ifaddrs.h>
#endif

#include <wired/wi-array.h>
#include <wired/wi-assert.h>
#include <wired/wi-address.h>
#include <wired/wi-date.h>
#include <wired/wi-macros.h>
#include <wired/wi-lock.h>
#include <wired/wi-private.h>
#include <wired/wi-rsa.h>
#include <wired/wi-socket.h>
#include <wired/wi-string.h>
#include <wired/wi-system.h>
#include <wired/wi-thread.h>
#include <wired/wi-x509.h>

#define _WI_SOCKET_BUFFER_MAX_SIZE		262144

/* how long an address may take to answer before the next one is tried as well */
#define _WI_SOCKET_CONNECT_DELAY		0.25

#define _WI_SOCKET_TLS_SECURITY_LEVEL	2
#define _WI_SOCKET_TLS_CIPHERS			"HIGH"

/* always appended, so that no cipher list can enable suites without encryption,
   authentication or forward secrecy */
#define _WI_SOCKET_TLS_EXCLUDED_CIPHERS	":!aNULL:!eNULL:!EXPORT:!LOW:!MEDIUM:!RC4:!3DES:!MD5:!PSK:!SRP:!kRSA"


#ifdef _WIN32
/* Here all of these are for sockets, which are no files on Windows */
#define close(sd)						wi_windows_closesocket(sd)
#define read(sd, buffer, length)		wi_windows_recv(sd, buffer, length)
#define write(sd, buffer, length)		wi_windows_send(sd, buffer, length)
#endif

struct _wi_socket_tls {
	wi_runtime_base_t					base;
	
#ifdef HAVE_OPENSSL_SSL_H
	wi_socket_tls_type_t				type;
	wi_string_t							*ciphers;
	wi_x509_t							*x509;
	wi_rsa_t							*rsa;
	wi_boolean_t						legacy;
	
	/* never changed once connections use it, only replaced */
	SSL_CTX								*ssl_ctx;
	wi_lock_t							*ssl_ctx_lock;
#endif
};


#ifdef HAVE_OPENSSL_SSL_H

enum _wi_socket_tls_operation {
	_WI_SOCKET_TLS_HANDSHAKE,
	_WI_SOCKET_TLS_READ,
	_WI_SOCKET_TLS_WRITE
};
typedef enum _wi_socket_tls_operation	_wi_socket_tls_operation_t;

#endif


struct _wi_socket {
	wi_runtime_base_t					base;
	
	wi_address_t						*address;
	wi_socket_type_t					type;
	wi_uinteger_t						direction;
	int									sd;
	
	/* the descriptor and ssl stay valid until the last use has ended, even if the socket is closed before */
	wi_lock_t							*lock;
	wi_uinteger_t						uses;
#ifdef _WIN32
	/* how many of the uses only wake the others */
	wi_uinteger_t						cancels;
#endif
#ifdef _WIN32
	/* a thread that connects it looks by itself whether it was closed */
	wi_boolean_t						connecting;
#endif
	wi_boolean_t						closed;

#ifdef HAVE_OPENSSL_SSL_H
	SSL									*ssl;
	wi_lock_t							*ssl_lock;
	wi_lock_t							*ssl_write_lock;
	wi_boolean_t						ssl_ended;
#endif
	
	void								*data;
	
	wi_mutable_string_t					*buffer;
	
	wi_boolean_t						interactive;
	wi_boolean_t						close;
#ifdef _WIN32
	wi_boolean_t						nonblocking;
#endif
};


#ifdef HAVE_OPENSSL_SSL_H
static void								_wi_socket_tls_dealloc(wi_runtime_instance_t *);

static wi_boolean_t						_wi_socket_tls_set_context(wi_socket_tls_t *, wi_string_t *, wi_x509_t *, wi_rsa_t *);
static wi_boolean_t						_wi_socket_tls_set_cipher_list(SSL_CTX *, wi_string_t *);
static int								_wi_socket_tls_client_hello(SSL *, int *, void *);
static void								_wi_socket_tls_info(const SSL *, int, int);

static wi_boolean_t						_wi_socket_tls_handshake(wi_socket_t *, wi_socket_tls_t *, wi_socket_tls_type_t, wi_time_interval_t);
static wi_integer_t						_wi_socket_tls_perform(wi_socket_t *, _wi_socket_tls_operation_t, wi_time_interval_t, void *, size_t);
static wi_boolean_t						_wi_socket_tls_wait(wi_socket_t *, int, wi_time_interval_t);
static SSL *							_wi_socket_tls_lock_ssl(wi_socket_t *);
static void								_wi_socket_tls_unlock_ssl(wi_socket_t *);
static wi_x509_t *						_wi_socket_tls_peer_certificate(wi_socket_t *);
#endif

static void								_wi_socket_dealloc(wi_runtime_instance_t *);
static wi_string_t *					_wi_socket_description(wi_runtime_instance_t *);

static wi_boolean_t						_wi_socket_begin_use(wi_socket_t *);
static void								_wi_socket_end_use(wi_socket_t *);
static wi_boolean_t						_wi_socket_is_closed(wi_socket_t *);
static wi_boolean_t						_wi_socket_is_interrupted(void);

static wi_boolean_t						_wi_socket_set_option_int(wi_socket_t *, int, int, int);
static wi_boolean_t						_wi_socket_get_option_int(wi_socket_t *, int, int, int *);

static wi_boolean_t						_wi_socket_has_buffered_data(wi_socket_t *);
static wi_boolean_t						_wi_socket_connect(wi_socket_t *, wi_time_interval_t);
static wi_socket_t *					_wi_socket_connect_first(wi_socket_t **, wi_uinteger_t, wi_time_interval_t);
static int								_wi_socket_better_connect_error(int, int);
#ifdef _WIN32
static void								_wi_socket_cancel_waits(wi_socket_t *);
#endif
static wi_integer_t						_wi_socket_write_buffer(wi_socket_t *, wi_time_interval_t, const void *, size_t);
static wi_integer_t						_wi_socket_read_buffer(wi_socket_t *, wi_time_interval_t, void *, size_t);
static void								_wi_socket_append_string(wi_socket_t *, wi_string_t *);

static short							_wi_socket_poll_events(wi_boolean_t, wi_boolean_t);
static int								_wi_socket_poll_timeout(wi_time_interval_t);


#ifdef HAVE_OPENSSL_SSL_H

static wi_runtime_id_t					_wi_socket_tls_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				_wi_socket_tls_runtime_class = {
	"wi_socket_tls_t",
	_wi_socket_tls_dealloc,
	NULL,
	NULL,
	NULL,
	NULL
};

#endif

wi_socket_interrupt_func_t				*wi_socket_interrupt_callback = NULL;

static wi_runtime_id_t					_wi_socket_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				_wi_socket_runtime_class = {
	"wi_socket_t",
	_wi_socket_dealloc,
	NULL,
	NULL,
	_wi_socket_description,
	NULL
};



void wi_socket_register(void) {
#ifdef HAVE_OPENSSL_SSL_H
	_wi_socket_tls_runtime_id = wi_runtime_register_class(&_wi_socket_tls_runtime_class);
#endif
	
	_wi_socket_runtime_id = wi_runtime_register_class(&_wi_socket_runtime_class);
}



void wi_socket_initialize(void) {
#ifdef _WIN32
	wi_windows_start_sockets();
#endif
	
#ifdef HAVE_OPENSSL_SSL_H
	/* other threads may still be using OpenSSL when the process exits */
#ifdef _WIN32
	/* OpenSSL of MSYS2 looks for its settings in ..\etc\ssl beside the folder of the program, which can be that of the downloads,
	   and they can name a library to load */
	OPENSSL_init_ssl(OPENSSL_INIT_NO_ATEXIT | OPENSSL_INIT_NO_LOAD_CONFIG, NULL);
#else
	OPENSSL_init_ssl(OPENSSL_INIT_NO_ATEXIT, NULL);
#endif
#endif
}



#pragma mark -

void wi_socket_exit_thread(void) {
#ifdef HAVE_OPENSSL_SSL_H
	OPENSSL_thread_stop();
#endif
}



#pragma mark -

#ifdef HAVE_OPENSSL_SSL_H

wi_runtime_id_t wi_socket_tls_runtime_id(void) {
	return _wi_socket_tls_runtime_id;
}



#pragma mark -

wi_socket_tls_t * wi_socket_tls_alloc(void) {
	return wi_runtime_create_instance(_wi_socket_tls_runtime_id, sizeof(wi_socket_tls_t));
}



wi_socket_tls_t * wi_socket_tls_init_with_type(wi_socket_tls_t *tls, wi_socket_tls_type_t type) {
	tls->type			= type;
	tls->ssl_ctx_lock	= wi_lock_init(wi_lock_alloc());
	
	if(!_wi_socket_tls_set_context(tls, WI_STR(_WI_SOCKET_TLS_CIPHERS), NULL, NULL)) {
		wi_release(tls);
		
		return NULL;
	}
	
	return tls;
}



static void _wi_socket_tls_dealloc(wi_runtime_instance_t *instance) {
	wi_socket_tls_t		*tls = instance;
	
	SSL_CTX_free(tls->ssl_ctx);
	
	wi_release(tls->ssl_ctx_lock);
	wi_release(tls->ciphers);
	wi_release(tls->x509);
	wi_release(tls->rsa);
}



#pragma mark -

wi_boolean_t wi_socket_tls_set_certificate(wi_socket_tls_t *tls, wi_x509_t *x509, wi_rsa_t *rsa) {
	return _wi_socket_tls_set_context(tls, tls->ciphers, x509, rsa);
}



wi_boolean_t wi_socket_tls_set_ciphers(wi_socket_tls_t *tls, wi_string_t *ciphers) {
	if(!_wi_socket_tls_set_context(tls, ciphers, tls->x509, tls->rsa)) {
		_wi_socket_tls_set_context(tls, WI_STR(_WI_SOCKET_TLS_CIPHERS), tls->x509, tls->rsa);
		
		wi_error_set_libwired_error(WI_ERROR_SOCKET_NOVALIDCIPHER);

		return false;
	}
	
	return true;
}



/* Accepts TLS 1.0 and 1.1 from clients that offer nothing newer. All others get the same as without it. */

wi_boolean_t wi_socket_tls_set_legacy(wi_socket_tls_t *tls, wi_boolean_t legacy) {
	WI_ASSERT(tls->type == WI_SOCKET_TLS_SERVER, "Outgoing connections always need TLS 1.2");
	
	tls->legacy = legacy;
	
	return _wi_socket_tls_set_context(tls, tls->ciphers, tls->x509, tls->rsa);
}



/* other threads can be in a handshake, which reads the context, so a change needs a new one */

static wi_boolean_t _wi_socket_tls_set_context(wi_socket_tls_t *tls, wi_string_t *ciphers, wi_x509_t *x509, wi_rsa_t *rsa) {
	SSL_CTX		*ssl_ctx, *old_ssl_ctx;
	
	ERR_clear_error();
	
	ssl_ctx = SSL_CTX_new((tls->type == WI_SOCKET_TLS_SERVER) ? TLS_server_method() : TLS_client_method());
	
	if(!ssl_ctx ||
	   SSL_CTX_set_min_proto_version(ssl_ctx, TLS1_2_VERSION) != 1 ||
	   !_wi_socket_tls_set_cipher_list(ssl_ctx, ciphers) ||
	   (x509 && SSL_CTX_use_cert_and_key(ssl_ctx, wi_x509_x509(x509), wi_rsa_pkey(rsa), NULL, 1) != 1)) {
		wi_error_set_openssl_error();
		
		SSL_CTX_free(ssl_ctx);
		
		return false;
	}
	
	if(tls->legacy)
		SSL_CTX_set_client_hello_cb(ssl_ctx, _wi_socket_tls_client_hello, NULL);
	
	SSL_CTX_set_dh_auto(ssl_ctx, 1);
	
	/* connections are never resumed, and a peer that closes with an unread ticket
	   in its receive buffer would reset the connection and lose data */
	SSL_CTX_set_session_cache_mode(ssl_ctx, SSL_SESS_CACHE_OFF);
	SSL_CTX_set_num_tickets(ssl_ctx, 0);
	
	/* Wired 1.x peers close without a close_notify alert. A truncated connection is still
	   noticed, as messages end with a separator and the size of transfers is known. */
	SSL_CTX_set_options(ssl_ctx, SSL_OP_NO_TICKET | SSL_OP_NO_RENEGOTIATION | SSL_OP_IGNORE_UNEXPECTED_EOF);
	SSL_CTX_set_info_callback(ssl_ctx, _wi_socket_tls_info);
	
	wi_retain(ciphers);
	wi_release(tls->ciphers);
	tls->ciphers = ciphers;
	
	wi_retain(x509);
	wi_release(tls->x509);
	tls->x509 = x509;
	
	wi_retain(rsa);
	wi_release(tls->rsa);
	tls->rsa = rsa;
	
	wi_lock_lock(tls->ssl_ctx_lock);
	old_ssl_ctx		= tls->ssl_ctx;
	tls->ssl_ctx	= ssl_ctx;
	wi_lock_unlock(tls->ssl_ctx_lock);
	
	/* connections have their own reference */
	SSL_CTX_free(old_ssl_ctx);
	
	return true;
}



static wi_boolean_t _wi_socket_tls_set_cipher_list(SSL_CTX *ssl_ctx, wi_string_t *ciphers) {
	wi_string_t		*string;
	wi_boolean_t	result;
	
	string = wi_string_with_format(WI_STR("%@%s"), ciphers, _WI_SOCKET_TLS_EXCLUDED_CIPHERS);
	result = (SSL_CTX_set_cipher_list(ssl_ctx, wi_string_cstring(string)) == 1);
	
	/* a cipher list can contain @SECLEVEL */
	if(SSL_CTX_get_security_level(ssl_ctx) < _WI_SOCKET_TLS_SECURITY_LEVEL)
		SSL_CTX_set_security_level(ssl_ctx, _WI_SOCKET_TLS_SECURITY_LEVEL);
	
	return result;
}



/* The maximum version stays, because OpenSSL uses it to recognize clients that were forced to an older one. The own
   cipher list may only have suites for TLS 1.2, so it is not used. */

static int _wi_socket_tls_client_hello(SSL *ssl, int *alert, void *context) {
	const unsigned char		*versions;
	size_t					length;
	
	if(SSL_client_hello_get0_legacy_version(ssl) >= TLS1_2_VERSION ||
	   SSL_client_hello_get0_ext(ssl, TLSEXT_TYPE_supported_versions, &versions, &length))
		return SSL_CLIENT_HELLO_SUCCESS;
	
	/* the signatures of these versions use SHA-1, which level 1 already refuses */
	SSL_set_security_level(ssl, 0);
	
	if(SSL_set_min_proto_version(ssl, TLS1_VERSION) != 1 ||
	   SSL_set_cipher_list(ssl, _WI_SOCKET_TLS_CIPHERS _WI_SOCKET_TLS_EXCLUDED_CIPHERS) != 1) {
		*alert = SSL_AD_INTERNAL_ERROR;
		
		return SSL_CLIENT_HELLO_ERROR;
	}
	
	return SSL_CLIENT_HELLO_SUCCESS;
}



#pragma mark -

/* with the option above, neither the results of reads nor SSL_get_shutdown() tell a close_notify alert from a connection that
   was cut or has failed */
static void _wi_socket_tls_info(const SSL *ssl, int where, int alert) {
	wi_socket_t		*socket;
	
	if(where == SSL_CB_READ_ALERT && (alert & 0xFF) == SSL_AD_CLOSE_NOTIFY) {
		socket = SSL_get_app_data(ssl);
		socket->ssl_ended = true;
	}
}



static wi_boolean_t _wi_socket_tls_handshake(wi_socket_t *socket, wi_socket_tls_t *tls, wi_socket_tls_type_t type, wi_time_interval_t timeout) {
	SSL				*ssl;
	wi_boolean_t	result = false;
	
	if(!_wi_socket_begin_use(socket))
		return false;
	
	/* the locks mark this as a TLS socket, nothing is sent in plain text from here on */
	wi_lock_lock(socket->lock);
	socket->ssl_lock		= wi_lock_init(wi_lock_alloc());
	socket->ssl_write_lock	= wi_lock_init(wi_lock_alloc());
	wi_lock_unlock(socket->lock);
	
	/* stays non-blocking, so that ssl_lock is never held while waiting for the peer */
	if(!wi_socket_set_blocking(socket, false))
		goto end;
	
#ifdef SO_NOSIGPIPE
	_wi_socket_set_option_int(socket, SOL_SOCKET, SO_NOSIGPIPE, 1);
#endif
	
	ERR_clear_error();
	
	wi_lock_lock(tls->ssl_ctx_lock);
	ssl = SSL_new(tls->ssl_ctx);
	wi_lock_unlock(tls->ssl_ctx_lock);
	
	if(!ssl || SSL_set_fd(ssl, socket->sd) != 1) {
		wi_error_set_openssl_error();
		
		SSL_free(ssl);
		
		goto end;
	}
	
	SSL_set_app_data(ssl, socket);
	
	if(type == WI_SOCKET_TLS_SERVER)
		SSL_set_accept_state(ssl);
	else
		SSL_set_connect_state(ssl);
	
	wi_lock_lock(socket->ssl_lock);
	socket->ssl = ssl;
	wi_lock_unlock(socket->ssl_lock);
	
	result = (_wi_socket_tls_perform(socket, _WI_SOCKET_TLS_HANDSHAKE, timeout, NULL, 0) == 1);
	
end:
	_wi_socket_end_use(socket);
	
	return result;
}



static wi_integer_t _wi_socket_tls_perform(wi_socket_t *socket, _wi_socket_tls_operation_t operation, wi_time_interval_t timeout, void *buffer, size_t length) {
	wi_time_interval_t	deadline;
	int					result = 0, error;
	
	if(length > INT_MAX) {
		wi_error_set_errno(EINVAL);
		
		return -1;
	}
	
	if(timeout <= 0.0)
		timeout = wi_socket_timeout(socket);
	
	deadline = (timeout > 0.0) ? wi_monotonic_time_interval() + timeout : 0.0;
	
	while(true) {
		wi_lock_lock(socket->ssl_lock);
		
		if(!socket->ssl || _wi_socket_is_closed(socket)) {
			wi_lock_unlock(socket->ssl_lock);
			wi_error_set_libwired_error(WI_ERROR_SOCKET_EOF);
			
			return -1;
		}
		
		ERR_clear_error();
		errno = 0;
#ifdef _WIN32
		wi_windows_clear_socket_error();
#endif
		
		switch(operation) {
			case _WI_SOCKET_TLS_HANDSHAKE:
				result = SSL_do_handshake(socket->ssl);
				break;
				
			case _WI_SOCKET_TLS_READ:
				result = SSL_read(socket->ssl, buffer, length);
				break;
				
			case _WI_SOCKET_TLS_WRITE:
				result = SSL_write(socket->ssl, buffer, length);
				break;
		}
		
		error = SSL_get_error(socket->ssl, result);
		
#ifdef _WIN32
		if(error == SSL_ERROR_SYSCALL)
			wi_windows_set_errno_from_socket();
#endif
		
		if(error != SSL_ERROR_NONE && error != SSL_ERROR_WANT_READ && error != SSL_ERROR_WANT_WRITE)
			wi_error_set_openssl_ssl_error_with_result(socket->ssl, result);
		
		wi_lock_unlock(socket->ssl_lock);
		
		if(error == SSL_ERROR_NONE)
			return result;
		
		if(error == SSL_ERROR_ZERO_RETURN)
			return 0;
		
		if(error != SSL_ERROR_WANT_READ && error != SSL_ERROR_WANT_WRITE)
			return -1;
		
		if(!_wi_socket_tls_wait(socket, error, deadline))
			return -1;
		
		/* a large write may take longer than the timeout as long as it makes progress */
		if(operation == _WI_SOCKET_TLS_WRITE && timeout > 0.0)
			deadline = wi_monotonic_time_interval() + timeout;
	}
}



static wi_boolean_t _wi_socket_tls_wait(wi_socket_t *socket, int error, wi_time_interval_t deadline) {
	wi_time_interval_t	interval = 0.0;
	wi_socket_state_t	state;
	
	do {
		if(deadline > 0.0) {
			interval = deadline - wi_monotonic_time_interval();
			
			if(interval <= 0.0) {
				wi_error_set_errno(ETIMEDOUT);
				
				return false;
			}
		}
		
		if(wi_socket_interrupt_callback) {
			if(_wi_socket_is_interrupted()) {
				wi_error_set_errno(EINTR);
				
				return false;
			}
			
			/* a signal just before the wait does not end it */
			interval = (deadline > 0.0) ? WI_MIN(interval, 1.0) : 1.0;
		}
		
		state = wi_socket_wait_descriptor(socket->sd, interval, (error == SSL_ERROR_WANT_READ), (error == SSL_ERROR_WANT_WRITE));
		
		if(state == WI_SOCKET_ERROR && wi_error_code() != EINTR)
			return false;
	} while(state != WI_SOCKET_READY);
	
	return true;
}



/* returns NULL, and does not lock anything, if there is no TLS connection */

static SSL * _wi_socket_tls_lock_ssl(wi_socket_t *socket) {
	if(!_wi_socket_begin_use(socket))
		return NULL;
	
	if(socket->ssl_lock) {
		wi_lock_lock(socket->ssl_lock);
		
		if(socket->ssl)
			return socket->ssl;
		
		wi_lock_unlock(socket->ssl_lock);
	}
	
	_wi_socket_end_use(socket);
	
	return NULL;
}



static void _wi_socket_tls_unlock_ssl(wi_socket_t *socket) {
	wi_lock_unlock(socket->ssl_lock);
	
	_wi_socket_end_use(socket);
}



static wi_x509_t * _wi_socket_tls_peer_certificate(wi_socket_t *socket) {
	SSL		*ssl;
	X509	*x509;
	
	ssl = _wi_socket_tls_lock_ssl(socket);
	
	if(!ssl)
		return NULL;
	
	x509 = SSL_get1_peer_certificate(ssl);
	
	_wi_socket_tls_unlock_ssl(socket);
	
	return x509 ? wi_autorelease(wi_x509_init_with_x509(wi_x509_alloc(), x509)) : NULL;
}

#endif



#pragma mark -

wi_runtime_id_t wi_socket_runtime_id(void) {
	return _wi_socket_runtime_id;
}



#pragma mark -

wi_socket_t * wi_socket_with_address(wi_address_t *address, wi_socket_type_t type) {
	return wi_autorelease(wi_socket_init_with_address(wi_socket_alloc(), address, type));
}



#pragma mark -

wi_socket_t * wi_socket_alloc(void) {
	wi_socket_t		*socket;
	
	socket = wi_runtime_create_instance(_wi_socket_runtime_id, sizeof(wi_socket_t));
	socket->lock = wi_lock_init(wi_lock_alloc());
	
	return socket;
}



wi_socket_t * wi_socket_init_with_address(wi_socket_t *_socket, wi_address_t *address, wi_socket_type_t type) {
	_socket->address	= wi_copy(address);
	_socket->close		= true;
	_socket->buffer		= wi_string_init_with_capacity(wi_mutable_string_alloc(), WI_SOCKET_BUFFER_SIZE);
	_socket->type		= type;

	_socket->sd			= socket(wi_address_family(_socket->address), _socket->type, 0);
	
	if(_socket->sd < 0) {
		wi_error_set_errno(errno);
		
		wi_release(_socket);
		
		return NULL;
	}
	
#ifdef SO_NOSIGPIPE
	/* the sockets of clients inherit it, for which it can't be set any more if they have closed the connection already */
	_wi_socket_set_option_int(_socket, SOL_SOCKET, SO_NOSIGPIPE, 1);
#endif
	
	/* a server can use its port again while old connections are in TIME_WAIT, which UDP does not have; without
	   SO_REUSEPORT, a second server can't share the port */
	if(_socket->type == WI_SOCKET_TCP && !_wi_socket_set_option_int(_socket, SOL_SOCKET, SO_REUSEADDR, 1)) {
		wi_release(_socket);
		
		return NULL;
	}

	return _socket;
}



wi_socket_t * wi_socket_init_with_descriptor(wi_socket_t *socket, int sd) {
	socket->sd			= sd;
	socket->buffer		= wi_string_init_with_capacity(wi_mutable_string_alloc(), WI_SOCKET_BUFFER_SIZE);
	
	return socket;
}



static void _wi_socket_dealloc(wi_runtime_instance_t *instance) {
	wi_socket_t		*socket = instance;
	
	wi_socket_close(socket);
	
	wi_release(socket->address);
	wi_release(socket->buffer);
	wi_release(socket->lock);
	
#ifdef HAVE_OPENSSL_SSL_H
	wi_release(socket->ssl_lock);
	wi_release(socket->ssl_write_lock);
#endif
}



static wi_string_t * _wi_socket_description(wi_runtime_instance_t *instance) {
	wi_socket_t		*socket = instance;

	return wi_string_with_format(WI_STR("<%@ %p>{sd = %d, address = %@}"),
		wi_runtime_class_name(socket),
		socket,
		socket->sd,
		socket->address);
}



#pragma mark -

static wi_boolean_t _wi_socket_begin_use(wi_socket_t *socket) {
	wi_boolean_t	result = false;
	
	wi_lock_lock(socket->lock);
	
	if(socket->closed) {
		wi_error_set_libwired_error(WI_ERROR_SOCKET_EOF);
	}
	else if(socket->sd < 0) {
		wi_error_set_errno(EBADF);
	}
	else {
		socket->uses++;
		result = true;
	}
	
	wi_lock_unlock(socket->lock);
	
	return result;
}



static void _wi_socket_end_use(wi_socket_t *socket) {
	wi_lock_lock(socket->lock);
	
	if(--socket->uses == 0 && socket->closed) {
#ifdef HAVE_OPENSSL_SSL_H
		SSL_free(socket->ssl);
		
		ERR_clear_error();
		
		socket->ssl = NULL;
#endif
		
		if(socket->close && socket->sd >= 0) {
			close(socket->sd);
			
			socket->sd = -1;
		}
	}
	
	wi_lock_unlock(socket->lock);
}



static wi_boolean_t _wi_socket_is_interrupted(void) {
	return (wi_socket_interrupt_callback && (*wi_socket_interrupt_callback)());
}



static wi_boolean_t _wi_socket_is_closed(wi_socket_t *socket) {
	wi_boolean_t	closed;
	
	wi_lock_lock(socket->lock);
	closed = socket->closed;
	wi_lock_unlock(socket->lock);
	
	return closed;
}



static wi_boolean_t _wi_socket_set_option_int(wi_socket_t *socket, int level, int name, int option) {
	if(setsockopt(socket->sd, level, name, &option, sizeof(option)) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	return true;
}



static wi_boolean_t _wi_socket_get_option_int(wi_socket_t *socket, int level, int name, int *option) {
	socklen_t		length;
	
	length = sizeof(*option);
	
	if(getsockopt(socket->sd, level, name, option, &length) < 0) {
		wi_error_set_errno(errno);
		
		*option = 0;
		
		return false;
	}
	
	return true;
}



#pragma mark -

wi_address_t * wi_socket_address(wi_socket_t *socket) {
	return socket->address;
}



/* The own end of a connection, or the address and port that listen() got */
wi_address_t * wi_socket_local_address(wi_socket_t *socket) {
	struct sockaddr_storage		ss;
	socklen_t					length = sizeof(ss);
	
	if(getsockname(socket->sd, (struct sockaddr *) &ss, &length) < 0) {
		wi_error_set_errno(errno);
		
		return NULL;
	}
	
	return wi_autorelease(wi_address_init_with_sa(wi_address_alloc(), (struct sockaddr *) &ss));
}



int wi_socket_descriptor(wi_socket_t *socket) {
	int		sd;
	
	wi_lock_lock(socket->lock);
	sd = socket->sd;
	wi_lock_unlock(socket->lock);
	
	return sd;
}



void * wi_socket_ssl(wi_socket_t *socket) {
#ifdef HAVE_OPENSSL_SSL_H
	return socket->ssl;
#else
	return NULL;
#endif
}



wi_rsa_t * wi_socket_ssl_public_key(wi_socket_t *socket) {
#ifdef HAVE_OPENSSL_SSL_H
	wi_x509_t	*x509;
	EVP_PKEY	*pkey;
	
	ERR_clear_error();
	
	x509 = _wi_socket_tls_peer_certificate(socket);
	pkey = x509 ? X509_get_pubkey(wi_x509_x509(x509)) : NULL;
	
	if(!pkey) {
		wi_error_set_openssl_error();
		
		return NULL;
	}
	
	return wi_autorelease(wi_rsa_init_with_pkey(wi_rsa_alloc(), pkey));
#else
	return NULL;
#endif
}



wi_string_t * wi_socket_cipher_version(wi_socket_t *socket) {
#ifdef HAVE_OPENSSL_SSL_H
	SSL				*ssl;
	wi_string_t		*string;
	
	ssl = _wi_socket_tls_lock_ssl(socket);
	
	if(!ssl)
		return NULL;
	
	string = wi_string_with_cstring(SSL_get_version(ssl));
	
	_wi_socket_tls_unlock_ssl(socket);
	
	return string;
#else
	return NULL;
#endif
}



/* Whether this is a TLS connection with a version older than 1.2 */
wi_boolean_t wi_socket_is_legacy(wi_socket_t *socket) {
#ifdef HAVE_OPENSSL_SSL_H
	SSL				*ssl;
	wi_boolean_t	legacy;
	
	ssl = _wi_socket_tls_lock_ssl(socket);
	
	if(!ssl)
		return false;
	
	legacy = (SSL_version(ssl) < TLS1_2_VERSION);
	
	_wi_socket_tls_unlock_ssl(socket);
	
	return legacy;
#else
	return false;
#endif
}



/* Whether a read has found that the peer ends the connection properly, and not because of an error. Reads can return 0 without
   that as well. */
wi_boolean_t wi_socket_is_ended_by_peer(wi_socket_t *socket) {
#ifdef HAVE_OPENSSL_SSL_H
	wi_boolean_t	result;
	
	if(!_wi_socket_tls_lock_ssl(socket))
		return false;
	
	result = socket->ssl_ended;
	
	_wi_socket_tls_unlock_ssl(socket);
	
	return result;
#else
	return false;
#endif
}



wi_string_t * wi_socket_cipher_name(wi_socket_t *socket) {
#ifdef HAVE_OPENSSL_SSL_H
	SSL				*ssl;
	wi_string_t		*string;
	
	ssl = _wi_socket_tls_lock_ssl(socket);
	
	if(!ssl)
		return NULL;
	
	string = wi_string_with_cstring(SSL_get_cipher_name(ssl));
	
	_wi_socket_tls_unlock_ssl(socket);
	
	return string;
#else
	return NULL;
#endif
}



wi_uinteger_t wi_socket_cipher_bits(wi_socket_t *socket) {
#ifdef HAVE_OPENSSL_SSL_H
	SSL				*ssl;
	wi_uinteger_t	bits;
	
	ssl = _wi_socket_tls_lock_ssl(socket);
	
	if(!ssl)
		return 0;
	
	bits = SSL_get_cipher_bits(ssl, NULL);
	
	_wi_socket_tls_unlock_ssl(socket);
	
	return bits;
#else
	return 0;
#endif
}



wi_string_t * wi_socket_certificate_name(wi_socket_t *socket) {
#ifdef HAVE_OPENSSL_SSL_H
	wi_x509_t	*x509;
	EVP_PKEY	*pkey;
	const char	*name;
	
	x509 = _wi_socket_tls_peer_certificate(socket);
	pkey = x509 ? X509_get0_pubkey(wi_x509_x509(x509)) : NULL;
	name = pkey ? EVP_PKEY_get0_type_name(pkey) : NULL;
	
	return name ? wi_string_with_cstring(name) : NULL;
#else
	return NULL;
#endif
}



wi_uinteger_t wi_socket_certificate_bits(wi_socket_t *socket) {
#ifdef HAVE_OPENSSL_SSL_H
	wi_x509_t	*x509;
	EVP_PKEY	*pkey;
	
	x509 = _wi_socket_tls_peer_certificate(socket);
	pkey = x509 ? X509_get0_pubkey(wi_x509_x509(x509)) : NULL;
	
	return pkey ? EVP_PKEY_get_bits(pkey) : 0;
#else
	return 0;
#endif
}



wi_string_t * wi_socket_certificate_hostname(wi_socket_t *socket) {
#ifdef HAVE_OPENSSL_SSL_H
	const X509_NAME		*name;
	wi_x509_t			*x509;
	wi_string_t			*string;
	unsigned char		*hostname;
	int					index, length;
	
	x509 = _wi_socket_tls_peer_certificate(socket);
	
	if(!x509)
		return NULL;
	
	name	= X509_get_subject_name(wi_x509_x509(x509));
	index	= X509_NAME_get_index_by_NID(name, NID_commonName, -1);
	
	if(index < 0)
		return NULL;
	
	length = ASN1_STRING_to_UTF8(&hostname, X509_NAME_ENTRY_get_data(X509_NAME_get_entry(name, index)));
	
	if(length < 0) {
		wi_error_set_openssl_error();
		
		return NULL;
	}
	
	string = wi_string_with_bytes(hostname, length);
	
	OPENSSL_free(hostname);
	
	return string;
#else
	return NULL;
#endif
}



wi_string_t * wi_socket_certificate_fingerprint(wi_socket_t *socket) {
#ifdef HAVE_OPENSSL_SSL_H
	wi_x509_t	*x509;
	
	x509 = _wi_socket_tls_peer_certificate(socket);
	
	return x509 ? wi_x509_fingerprint(x509) : NULL;
#else
	return NULL;
#endif
}



#pragma mark -

void wi_socket_set_port(wi_socket_t *socket, wi_uinteger_t port) {
	wi_address_set_port(socket->address, port);
}



wi_uinteger_t wi_socket_port(wi_socket_t *socket) {
	return wi_address_port(socket->address);
}



void wi_socket_set_direction(wi_socket_t *socket, wi_uinteger_t direction) {
	socket->direction = direction;
}



wi_uinteger_t wi_socket_direction(wi_socket_t *socket) {
	return socket->direction;
}



void wi_socket_set_data(wi_socket_t *socket, void *data) {
	socket->data = data;
}



void * wi_socket_data(wi_socket_t *socket) {
	return socket->data;
}




#ifdef _WIN32

/* Windows doesn't tell whether a socket is blocking */

wi_boolean_t wi_socket_set_blocking(wi_socket_t *socket, wi_boolean_t blocking) {
	if(wi_windows_set_blocking(socket->sd, blocking) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	socket->nonblocking = !blocking;
	
	return true;
}



wi_boolean_t wi_socket_blocking(wi_socket_t *socket) {
	return !socket->nonblocking;
}

#else

wi_boolean_t wi_socket_set_blocking(wi_socket_t *socket, wi_boolean_t blocking) {
	int		flags;

	flags = fcntl(socket->sd, F_GETFL);

	if(flags < 0) {
		wi_error_set_errno(errno);

		return false;
	}

	if(blocking)
		flags &= ~O_NONBLOCK;
	else
		flags |= O_NONBLOCK;

	if(fcntl(socket->sd, F_SETFL, flags) < 0) {
		wi_error_set_errno(errno);

		return false;
	}
	
	return true;
}



wi_boolean_t wi_socket_blocking(wi_socket_t *socket) {
	int		flags;
	
	flags = fcntl(socket->sd, F_GETFL);
		
	if(flags < 0) {
		wi_error_set_errno(errno);

		return false;
	}
	
	return !(flags & O_NONBLOCK);
}

#endif



wi_boolean_t wi_socket_set_timeout(wi_socket_t *socket, wi_time_interval_t interval) {
	struct timeval		tv;
	
	tv = wi_dtotv(interval);
	
	if(setsockopt(socket->sd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv)) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}

	if(setsockopt(socket->sd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv)) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	return true;
}



wi_time_interval_t wi_socket_timeout(wi_socket_t *socket) {
	struct timeval		tv;
	socklen_t			length;
	
	length = sizeof(tv);
	
	if(getsockopt(socket->sd, SOL_SOCKET, SO_RCVTIMEO, &tv, &length) < 0) {
		wi_error_set_errno(errno);
		
		return 0.0;
	}
	
	return wi_tvtod(tv);
}



void wi_socket_set_interactive(wi_socket_t *socket, wi_boolean_t interactive) {
	_wi_socket_set_option_int(socket, IPPROTO_TCP, TCP_NODELAY, interactive ? 1 : 0);
	
#if defined(IPTOS_LOWDELAY) && defined(IPTOS_THROUGHPUT)
	if(wi_address_family(socket->address) == WI_ADDRESS_IPV4)
		_wi_socket_set_option_int(socket, IPPROTO_IP, IP_TOS, interactive ? IPTOS_LOWDELAY : IPTOS_THROUGHPUT);
#endif
	
	socket->interactive = interactive;
}



wi_boolean_t wi_socket_interactive(wi_socket_t *socket) {
	return socket->interactive;
}



int wi_socket_error(wi_socket_t *socket) {
	int		error;
	
	WI_ASSERT(socket->type == WI_SOCKET_TCP, "%@ is not a TCP socket", socket);
	
	if(!_wi_socket_get_option_int(socket, SOL_SOCKET, SO_ERROR, &error))
		return errno;
	
	return error;
}



#pragma mark -

static wi_boolean_t _wi_socket_has_buffered_data(wi_socket_t *socket) {
#ifdef HAVE_OPENSSL_SSL_H
	wi_boolean_t	pending;
#endif
	
	if(wi_string_length(socket->buffer) > 0)
		return true;
	
#ifdef HAVE_OPENSSL_SSL_H
	if(socket->ssl_lock && (socket->direction & WI_SOCKET_READ)) {
		wi_lock_lock(socket->ssl_lock);
		pending = (socket->ssl && SSL_pending(socket->ssl) > 0);
		wi_lock_unlock(socket->ssl_lock);
		
		return pending;
	}
#endif
	
	return false;
}



wi_socket_t * wi_socket_wait_multiple(wi_array_t *array, wi_time_interval_t timeout) {
	wi_array_t			*sockets;
	wi_socket_t			*socket, *waiting_socket = NULL;
	struct pollfd		*fds;
	wi_uinteger_t		i, count, prepared;
	int					state;

	/* another thread can change the array while this one waits */
	wi_array_rdlock(array);
	sockets = wi_autorelease(wi_copy(array));
	wi_array_unlock(array);
	
	count	= wi_array_count(sockets);
	fds		= wi_malloc((count + 1) * sizeof(struct pollfd));
	
	for(prepared = 0; prepared < count && !waiting_socket; prepared++) {
		socket = WI_ARRAY(sockets, prepared);
		
		if(_wi_socket_has_buffered_data(socket))
			waiting_socket = socket;
		
		fds[prepared].fd		= -1;
		fds[prepared].events	= _wi_socket_poll_events((socket->direction & WI_SOCKET_READ), (socket->direction & WI_SOCKET_WRITE));
		fds[prepared].revents	= 0;
		
		/* poll() ignores the negative descriptor of any other socket */
		if(fds[prepared].events != 0 && _wi_socket_begin_use(socket))
			fds[prepared].fd = socket->sd;
	}
	
	if(!waiting_socket) {
		state = poll(fds, count, _wi_socket_poll_timeout(timeout));
		
		if(state < 0)
			wi_error_set_errno(errno);
		
		for(i = 0; state > 0 && !waiting_socket && i < count; i++) {
			if(fds[i].revents != 0)
				waiting_socket = WI_ARRAY(sockets, i);
		}
	}
	
	for(i = 0; i < prepared; i++) {
		if(fds[i].fd >= 0)
			_wi_socket_end_use(WI_ARRAY(sockets, i));
	}
	
	wi_free(fds);
	
	return waiting_socket;
}



wi_socket_state_t wi_socket_wait(wi_socket_t *socket, wi_time_interval_t timeout) {
	wi_socket_state_t	state;
	
	if(_wi_socket_has_buffered_data(socket))
		return WI_SOCKET_READY;
	
	if(!_wi_socket_begin_use(socket))
		return WI_SOCKET_ERROR;
	
	state = wi_socket_wait_descriptor(socket->sd,
									  timeout,
									  (socket->direction & WI_SOCKET_READ),
									  (socket->direction & WI_SOCKET_WRITE));
	
	_wi_socket_end_use(socket);
	
	return state;
}



wi_socket_state_t wi_socket_wait_descriptor(int sd, wi_time_interval_t timeout, wi_boolean_t read, wi_boolean_t write) {
	struct pollfd	fd;
	int				state;
	
	fd.fd		= sd;
	fd.events	= _wi_socket_poll_events(read, write);
	fd.revents	= 0;
	
	/* poll() would ignore a descriptor that was closed by another thread, and wait */
	if(sd < 0) {
		wi_error_set_errno(EBADF);
		
		return WI_SOCKET_ERROR;
	}
	
	state = poll(&fd, 1, _wi_socket_poll_timeout(timeout));
	
	if(state < 0) {
		wi_error_set_errno(errno);
		
		return WI_SOCKET_ERROR;
	}
	
	if(state == 0)
		return WI_SOCKET_TIMEOUT;
	
	if(fd.revents & POLLNVAL) {
		wi_error_set_errno(EBADF);
		
		return WI_SOCKET_ERROR;
	}
	
	return WI_SOCKET_READY;
}



static short _wi_socket_poll_events(wi_boolean_t read, wi_boolean_t write) {
	return (read ? POLLIN : 0) | (write ? POLLOUT : 0);
}



static int _wi_socket_poll_timeout(wi_time_interval_t timeout) {
	if(timeout <= 0.0)
		return -1;
	
	return (timeout < INT_MAX / 1000) ? (int) ceil(timeout * 1000.0) : INT_MAX;
}



#pragma mark -

/* Sets the own address of a socket that is not connected yet. The system chooses the port. */
wi_boolean_t wi_socket_bind(wi_socket_t *socket, wi_address_t *address) {
	wi_address_t	*local_address;
	
	local_address = wi_autorelease(wi_copy(address));
	wi_address_set_port(local_address, 0);
	
	if(bind(socket->sd, wi_address_sa(local_address), wi_address_sa_length(local_address)) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	return true;
}



wi_boolean_t wi_socket_listen(wi_socket_t *socket) {
	struct sockaddr				*sa;
	wi_address_t				*address;
	wi_uinteger_t				port;
	socklen_t					length;
	
	port	= wi_address_port(socket->address);
	sa		= wi_address_sa(socket->address);
	length	= wi_address_sa_length(socket->address);
	
	/* IPv4 has its own socket on the same port */
	if(wi_address_family(socket->address) == WI_ADDRESS_IPV6)
		_wi_socket_set_option_int(socket, IPPROTO_IPV6, IPV6_V6ONLY, 1);
	
	if(bind(socket->sd, sa, length) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}

	if(socket->type == WI_SOCKET_TCP) {
		if(listen(socket->sd, SOMAXCONN) < 0) {
			wi_error_set_errno(errno);

			return false;
		}
	}
	
	if(port == 0) {
		address = wi_socket_local_address(socket);
		
		if(address) {
			wi_release(socket->address);
			socket->address = wi_retain(address);
		}
	}
	
	socket->direction = WI_SOCKET_READ;
	
	return true;
}



wi_boolean_t wi_socket_connect(wi_socket_t *socket, wi_time_interval_t timeout) {
	wi_boolean_t	result;
	
	if(!_wi_socket_begin_use(socket))
		return false;
	
	result = _wi_socket_connect(socket, timeout);
	
	_wi_socket_end_use(socket);
	
	return result;
}



static wi_boolean_t _wi_socket_connect(wi_socket_t *socket, wi_time_interval_t timeout) {
	if(timeout > 0.0)
		return (_wi_socket_connect_first(&socket, 1, timeout) != NULL);
	
	if(connect(socket->sd, wi_address_sa(socket->address), wi_address_sa_length(socket->address)) < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	socket->direction = WI_SOCKET_READ;
	
	return true;
}



/* Connects the first of these sockets that gets an answer, in the manner of RFC 8305, and closes the others. Closing
   a socket ends its attempt; the time limit applies to all of them together. */
wi_socket_t * wi_socket_connect_multiple(wi_array_t *array, wi_time_interval_t timeout) {
	wi_socket_t			**sockets, *socket;
	wi_uinteger_t		i, count, used = 0;
	
	count	= wi_array_count(array);
	sockets	= wi_malloc((count + 1) * sizeof(wi_socket_t *));
	
	for(i = 0; i < count; i++) {
		if(_wi_socket_begin_use(WI_ARRAY(array, i)))
			sockets[used++] = WI_ARRAY(array, i);
	}
	
	socket = _wi_socket_connect_first(sockets, used, timeout);
	
	for(i = 0; i < used; i++) {
		_wi_socket_end_use(sockets[i]);
		
		if(sockets[i] != socket)
			wi_socket_close(sockets[i]);
	}
	
	wi_free(sockets);
	
	return socket;
}



#ifdef _WIN32

static void _wi_socket_set_connecting(wi_socket_t **sockets, wi_uinteger_t count, wi_boolean_t connecting) {
	wi_uinteger_t	i;
	
	for(i = 0; i < count; i++) {
		wi_lock_lock(sockets[i]->lock);
		sockets[i]->connecting = connecting;
		wi_lock_unlock(sockets[i]->lock);
	}
}

#endif



static wi_socket_t * _wi_socket_connect_first(wi_socket_t **sockets, wi_uinteger_t count, wi_time_interval_t timeout) {
	wi_socket_t			*socket, *connected_socket = NULL;
	struct pollfd		*fds;
	wi_time_interval_t	time, deadline, next_time;
	wi_uinteger_t		i, started = 0, active = 0;
	int					state, err, best_err = 0;
	
	if(count == 0)
		return NULL;
	
#ifdef _WIN32
	_wi_socket_set_connecting(sockets, count, true);
#endif
	
	fds			= wi_malloc(count * sizeof(struct pollfd));
	time		= wi_monotonic_time_interval();
	deadline	= time + timeout;
	next_time	= time;
	
	while(!connected_socket && (active > 0 || started < count)) {
		time = wi_monotonic_time_interval();
		
		if(time >= deadline) {
			best_err = _wi_socket_better_connect_error(best_err, ETIMEDOUT);
			
			break;
		}
		
		if(started < count && (time >= next_time || active == 0)) {
			socket = sockets[started];
			
			fds[started].fd			= -1;
			fds[started].events		= POLLOUT;
			fds[started].revents	= 0;
			
			started++;
			
			if(_wi_socket_is_closed(socket)) {
				best_err = _wi_socket_better_connect_error(best_err, ECONNABORTED);
				
				continue;
			}
			
			wi_socket_set_blocking(socket, false);
			
			if(connect(socket->sd, wi_address_sa(socket->address), wi_address_sa_length(socket->address)) == 0) {
				connected_socket = socket;
			}
			else if(errno == EINPROGRESS || errno == EINTR) {
				fds[started - 1].fd = socket->sd;
				active++;
				next_time = time + _WI_SOCKET_CONNECT_DELAY;
			}
			else {
				best_err = _wi_socket_better_connect_error(best_err, errno);
			}
			
			continue;
		}
		
		/* the end of the wait also shows whether a socket was closed, which poll() doesn't notice */
		time = WI_MIN(deadline, (started < count) ? next_time : time + _WI_SOCKET_CONNECT_DELAY) - time;
		state = poll(fds, started, _wi_socket_poll_timeout(WI_MAX(time, 0.001)));
		
		if(state < 0 && errno != EINTR) {
			best_err = errno;
			
			break;
		}
		
		/* a signal does not end the attempt unless the program wants it to */
		if(state <= 0 && _wi_socket_is_interrupted()) {
			best_err = EINTR;
			
			break;
		}
		
		for(i = 0; i < started && !connected_socket; i++) {
			if(fds[i].fd < 0)
				continue;
			
			if(_wi_socket_is_closed(sockets[i]))
				err = ECONNABORTED;
			else if(state > 0 && fds[i].revents != 0)
				err = wi_socket_error(sockets[i]);
			else
				continue;
			
			if(err == 0) {
				connected_socket = sockets[i];
			} else {
				best_err = _wi_socket_better_connect_error(best_err, err);
				fds[i].fd = -1;
				active--;
				
				/* no reason to wait any longer for the next one */
				next_time = 0.0;
			}
		}
	}
	
	wi_free(fds);
	
#ifdef _WIN32
	_wi_socket_set_connecting(sockets, count, false);
#endif
	
	if(connected_socket) {
		wi_socket_set_blocking(connected_socket, true);
		connected_socket->direction = WI_SOCKET_READ;
	} else {
		wi_error_set_errno(best_err);
	}
	
	return connected_socket;
}



/* A server that refuses says more than one that doesn't answer, and that more than a network that is missing */
static int _wi_socket_better_connect_error(int err1, int err2) {
	int		errs[] = { ECONNREFUSED, ETIMEDOUT };
	int		i;
	
	for(i = 0; i < 2; i++) {
		if(err1 == errs[i] || err2 == errs[i])
			return errs[i];
	}
	
	return err2;
}



#ifdef HAVE_OPENSSL_SSL_H

wi_boolean_t wi_socket_connect_tls(wi_socket_t *socket, wi_socket_tls_t *tls, wi_time_interval_t timeout) {
	return _wi_socket_tls_handshake(socket, tls, WI_SOCKET_TLS_CLIENT, timeout);
}

#endif



wi_socket_t * wi_socket_accept_multiple(wi_array_t *array, wi_time_interval_t timeout, wi_address_t **address) {
	wi_socket_t		*socket;
	
	*address = NULL;
	socket = wi_socket_wait_multiple(array, 0.0);
	
	if(!socket)
		return NULL;
	
	return wi_socket_accept(socket, timeout, address);
}



wi_socket_t * wi_socket_accept(wi_socket_t *accept_socket, wi_time_interval_t timeout, wi_address_t **address) {
	wi_socket_t					*socket;
	struct sockaddr_storage		ss;
	socklen_t					length;
	int							sd;
	
	*address = NULL;
	length = sizeof(ss);
	sd = accept(accept_socket->sd, (struct sockaddr *) &ss, &length);
	
	if(sd < 0) {
		wi_error_set_errno(errno);
		
		return NULL;
	}
	
	/* there is no address if the client has already disconnected */
	if(length > 0)
		*address = wi_autorelease(wi_address_init_with_sa(wi_address_alloc(), (struct sockaddr *) &ss));
	
	if(!*address) {
		close(sd);
		wi_error_set_errno(ECONNABORTED);
		
		return NULL;
	}

	socket = wi_socket_init_with_descriptor(wi_socket_alloc(), sd);

	socket->close		= true;
	socket->address		= wi_retain(*address);
	socket->type		= accept_socket->type;
	socket->direction	= WI_SOCKET_READ;
	socket->interactive	= accept_socket->interactive;
	
	return wi_autorelease(socket);
}



#ifdef HAVE_OPENSSL_SSL_H

wi_boolean_t wi_socket_accept_tls(wi_socket_t *socket, wi_socket_tls_t *tls, wi_time_interval_t timeout) {
	return _wi_socket_tls_handshake(socket, tls, WI_SOCKET_TLS_SERVER, timeout);
}

#endif



#ifdef _WIN32

/* On Windows this only ends waits that have begun, and nothing else would wake a thread that was just about to wait. So this
   goes on until the others are done with the socket. The limit is for a thread that closes a socket that it uses itself. */
static void _wi_socket_cancel_waits(wi_socket_t *socket) {
	wi_time_interval_t	end;
	wi_boolean_t		waiting;
	
	end = wi_monotonic_time_interval() + 1.0;
	
	wi_lock_lock(socket->lock);
	socket->cancels++;
	wi_lock_unlock(socket->lock);
	
	while(wi_monotonic_time_interval() < end) {
		wi_lock_lock(socket->lock);
		waiting = (socket->uses > socket->cancels && !socket->connecting);
		wi_lock_unlock(socket->lock);
		
		if(!waiting)
			break;
		
		wi_windows_cancel(socket->sd);
		wi_thread_sleep(0.002);
	}
	
	wi_lock_lock(socket->lock);
	socket->cancels--;
	wi_lock_unlock(socket->lock);
}

#endif



void wi_socket_close(wi_socket_t *socket) {
	wi_boolean_t	used;
#ifdef HAVE_OPENSSL_SSL_H
	SSL				*ssl;
	
	ssl = _wi_socket_tls_lock_ssl(socket);
	
	if(ssl) {
		if(!(SSL_get_shutdown(ssl) & SSL_RECEIVED_SHUTDOWN))
			SSL_shutdown(ssl);
		
		ERR_clear_error();
		
		_wi_socket_tls_unlock_ssl(socket);
	}
#endif
	
	wi_lock_lock(socket->lock);
	
	if(socket->closed) {
		wi_lock_unlock(socket->lock);
		
		return;
	}
	
	used			= (socket->uses > 0);
	socket->closed	= true;
	socket->uses++;
	
	wi_lock_unlock(socket->lock);
	
	/* wakes the threads that wait for the socket, the last of them closes the descriptor */
	if(used && socket->close) {
		shutdown(socket->sd, SHUT_RDWR);
		
#ifdef _WIN32
		_wi_socket_cancel_waits(socket);
#endif
	}
	
	_wi_socket_end_use(socket);
}



#pragma mark -

wi_integer_t wi_socket_sendto_format(wi_socket_t *socket, wi_string_t *fmt, ...) {
	wi_string_t		*string;
	int				bytes;
	va_list			ap;

	va_start(ap, fmt);
	string = wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	va_end(ap);

	bytes = wi_socket_sendto_buffer(socket, wi_string_cstring(string), wi_string_length(string));
	
	wi_release(string);

	return bytes;
}



wi_integer_t wi_socket_sendto_data(wi_socket_t *socket, wi_data_t *data) {
	return wi_socket_sendto_buffer(socket, wi_data_bytes(data), wi_data_length(data));
}



wi_integer_t wi_socket_sendto_buffer(wi_socket_t *socket, const char *buffer, size_t length) {
	wi_address_t	*address;
	wi_integer_t	bytes;
	
	address		= wi_socket_address(socket);
	bytes		= sendto(socket->sd, buffer, length, 0, wi_address_sa(address), wi_address_sa_length(address));
	
	if(bytes < 0) {
		wi_error_set_errno(errno);
		
		return -1;
	}
	
	return bytes;
}



wi_integer_t wi_socket_recvfrom_multiple(wi_array_t *array, char *buffer, size_t length, wi_address_t **address) {
	wi_socket_t		*socket;
	
	*address	= NULL;
	socket		= wi_socket_wait_multiple(array, 0.0);
	
	if(!socket)
		return -1;
	
	return wi_socket_recvfrom(socket, buffer, length, address);
}



wi_integer_t wi_socket_recvfrom(wi_socket_t *socket, char *buffer, size_t length, wi_address_t **address) {
	struct sockaddr_storage		ss;
	socklen_t					sslength;
	wi_integer_t				bytes;
	
	sslength	= sizeof(ss);
	bytes		= recvfrom(socket->sd, buffer, length, 0, (struct sockaddr *) &ss, &sslength);
	*address	= NULL;

	if(bytes < 0) {
		wi_error_set_errno(errno);
		
		return -1;
	}
	
	if(sslength > 0)
		*address = wi_autorelease(wi_address_init_with_sa(wi_address_alloc(), (struct sockaddr *) &ss));

	return bytes;
}



#pragma mark -

wi_integer_t wi_socket_write_format(wi_socket_t *socket, wi_time_interval_t timeout, wi_string_t *fmt, ...) {
	wi_string_t		*string;
	wi_integer_t	bytes;
	va_list			ap;

	va_start(ap, fmt);
	string = wi_string_init_with_format_and_arguments(wi_string_alloc(), fmt, ap);
	va_end(ap);
	
	bytes = wi_socket_write_buffer(socket, timeout, wi_string_cstring(string), wi_string_length(string));
	
	wi_release(string);

	return bytes;
}



wi_integer_t wi_socket_write_buffer(wi_socket_t *socket, wi_time_interval_t timeout, const void *buffer, size_t length) {
	wi_integer_t		bytes;
	
	WI_ASSERT(buffer != NULL, "buffer of length %lu should not be NULL", length);
	
	if(length == 0)
		return 0;
	
	if(!_wi_socket_begin_use(socket))
		return -1;
	
	bytes = _wi_socket_write_buffer(socket, timeout, buffer, length);
	
	_wi_socket_end_use(socket);
	
	return bytes;
}



static wi_integer_t _wi_socket_write_buffer(wi_socket_t *socket, wi_time_interval_t timeout, const void *buffer, size_t length) {
	wi_socket_state_t	state;
	wi_uinteger_t		offset;
	wi_integer_t		bytes;
	
#ifdef HAVE_OPENSSL_SSL_H
	if(socket->ssl_lock) {
		wi_lock_lock(socket->ssl_write_lock);
		
		bytes = _wi_socket_tls_perform(socket, _WI_SOCKET_TLS_WRITE, timeout, (void *) buffer, length);
		
		/* OpenSSL can't send anything else after an unfinished write, so let the reader notice */
		if(bytes <= 0)
			shutdown(socket->sd, SHUT_RDWR);
		
		wi_lock_unlock(socket->ssl_write_lock);
		
#ifdef _WIN32
		/* without the lock, as other threads that write have to fail as well before they are done */
		if(bytes <= 0)
			_wi_socket_cancel_waits(socket);
#endif
		
		return bytes;
	} else {
#endif
		offset = 0;
		
		while(offset < length) {
			if(timeout > 0.0) {
				state = wi_socket_wait_descriptor(socket->sd, timeout, false, true);

				if(state != WI_SOCKET_READY) {
					if(state == WI_SOCKET_TIMEOUT)
						wi_error_set_errno(ETIMEDOUT);
					
					return -1;
				}
			}

			bytes = write(socket->sd, buffer + offset, length - offset);
			
			if(bytes > 0) {
				offset += bytes;
			} else {
				if(bytes < 0)
					wi_error_set_errno(errno);
				else
					wi_error_set_libwired_error(WI_ERROR_SOCKET_EOF);
				
				return bytes;
			}
		}
		
		return offset;
#ifdef HAVE_OPENSSL_SSL_H
	}
#endif
	
	return 0;
}



wi_string_t * wi_socket_read_string(wi_socket_t *socket, wi_time_interval_t timeout) {
	wi_mutable_string_t		*string;
	char					buffer[WI_SOCKET_BUFFER_SIZE];
	int						bytes = -1;
	
	string = wi_autorelease(wi_string_init_with_capacity(wi_mutable_string_alloc(), WI_SOCKET_BUFFER_SIZE));
	bytes = wi_socket_read_buffer(socket, timeout, buffer, WI_SOCKET_BUFFER_SIZE);
	
	if(bytes < 0)
		return NULL;
	
	wi_mutable_string_append_bytes(string, buffer, bytes);

	wi_runtime_make_immutable(string);

	return string;
}



wi_string_t * wi_socket_read_to_string(wi_socket_t *socket, wi_time_interval_t timeout, wi_string_t *separator) {
	wi_string_t		*string, *substring;
	wi_uinteger_t	index, length, separator_length;
	
	index				= 0;
	separator_length	= wi_string_length(separator);
	
	while(true) {
		length	= wi_string_length(socket->buffer);
		index	= wi_string_index_of_string_in_range(socket->buffer, separator, 0, wi_make_range(index, length - index));
		
		if(index != WI_NOT_FOUND) {
			substring = wi_string_substring_to_index(socket->buffer, index + separator_length);
			
			wi_mutable_string_delete_characters_to_index(socket->buffer, index + separator_length);
			
			return substring;
		}
		
		if(length > _WI_SOCKET_BUFFER_MAX_SIZE) {
			wi_error_set_libwired_error_with_format(WI_ERROR_SOCKET_OVERFLOW, WI_STR("Buffer is %lu bytes"), length);
			
			wi_mutable_string_set_string(socket->buffer, WI_STR(""));
		
			return NULL;
		}
		
		/* search only the new part, and the beginning of a separator in front of it */
		index	= (length >= separator_length) ? length - separator_length + 1 : 0;
		string	= wi_socket_read_string(socket, timeout);
		
		if(!string || wi_string_length(string) == 0)
			return string;
		
		_wi_socket_append_string(socket, string);
	}
}



static void _wi_socket_append_string(wi_socket_t *socket, wi_string_t *string) {
	const char		*p, *end, *nul;
	
	p		= wi_string_cstring(string);
	end		= p + wi_string_length(string);
	
	/* NUL is not valid in text, and would hide the rest of it from C functions */
	while(p < end) {
		nul = memchr(p, '\0', end - p);
		
		if(!nul)
			nul = end;
		
		wi_mutable_string_append_bytes(socket->buffer, p, nul - p);
		
		p = nul + 1;
	}
}



/* returns as soon as there is any data, with up to length bytes */

wi_integer_t wi_socket_read_buffer(wi_socket_t *socket, wi_time_interval_t timeout, void *buffer, size_t length) {
	wi_integer_t		bytes;
	
	WI_ASSERT(buffer != NULL, "buffer of length %lu should not be NULL", length);
	
	if(!_wi_socket_begin_use(socket))
		return -1;
	
	bytes = _wi_socket_read_buffer(socket, timeout, buffer, length);
	
	_wi_socket_end_use(socket);
	
	return bytes;
}



/* waits for all length bytes; returns 0 if the connection was closed before the first one, and -1 if it was closed later */

wi_integer_t wi_socket_read_full_buffer(wi_socket_t *socket, wi_time_interval_t timeout, void *buffer, size_t length) {
	wi_uinteger_t		offset = 0;
	wi_integer_t		bytes;
	
	while(offset < length) {
		bytes = wi_socket_read_buffer(socket, timeout, (char *) buffer + offset, length - offset);
		
		if(bytes <= 0)
			return (offset > 0) ? -1 : bytes;
		
		offset += bytes;
	}
	
	return offset;
}



static wi_integer_t _wi_socket_read_buffer(wi_socket_t *socket, wi_time_interval_t timeout, void *buffer, size_t length) {
	wi_socket_state_t	state;
	wi_integer_t		bytes;
	
#ifdef HAVE_OPENSSL_SSL_H
	if(socket->ssl_lock) {
		return _wi_socket_tls_perform(socket, _WI_SOCKET_TLS_READ, timeout, buffer, length);
	} else {
#endif
		if(timeout > 0.0) {
			state = wi_socket_wait_descriptor(socket->sd, timeout, true, false);
			
			if(state != WI_SOCKET_READY) {
				if(state == WI_SOCKET_TIMEOUT)
					wi_error_set_errno(ETIMEDOUT);
				
				return -1;
			}
		}
		
		bytes = read(socket->sd, buffer, length);
		
		if(bytes <= 0) {
			if(bytes < 0)
				wi_error_set_errno(errno);
			else
				wi_error_set_libwired_error(WI_ERROR_SOCKET_EOF);
		}
		
		return bytes;
#ifdef HAVE_OPENSSL_SSL_H
	}
#endif
	
	return 0;
}
