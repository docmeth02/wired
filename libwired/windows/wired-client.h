/* The part of libwired that a client needs, for compilers that can't read its headers because POSIX is missing, such as
   that of Swift on Windows. wired-client.c compares it with the real declarations. */

#ifndef WIRED_CLIENT_H
#define WIRED_CLIENT_H 1

#include <stddef.h>
#include <stdint.h>

typedef int32_t						wi_boolean_t;
typedef int64_t						wi_integer_t;
typedef uint64_t					wi_uinteger_t;
typedef double						wi_time_interval_t;
typedef void						wi_runtime_instance_t;

typedef struct _wi_address			wi_address_t;
typedef struct _wi_array			wi_array_t;
typedef struct _wi_host				wi_host_t;
typedef struct _wi_pool				wi_pool_t;
typedef struct _wi_socket			wi_socket_t;
typedef struct _wi_socket_tls		wi_socket_tls_t;
typedef struct _wi_string			wi_string_t;
typedef struct _wi_thread			wi_thread_t;

#ifndef WIRED_CLIENT_CHECK
enum _wi_socket_type {
	WI_SOCKET_TCP					= 1,
	WI_SOCKET_UDP					= 2
};

enum _wi_socket_direction {
	WI_SOCKET_READ					= (1 << 0),
	WI_SOCKET_WRITE					= (1 << 1)
};

enum _wi_socket_tls_type {
	WI_SOCKET_TLS_CLIENT,
	WI_SOCKET_TLS_SERVER
};

enum _wi_socket_state {
	WI_SOCKET_READY,
	WI_SOCKET_ERROR,
	WI_SOCKET_TIMEOUT
};

enum _wi_error_domain {
	WI_ERROR_DOMAIN_NONE			= 0,
	WI_ERROR_DOMAIN_ERRNO,
	WI_ERROR_DOMAIN_GAI,
	WI_ERROR_DOMAIN_REGEX,
	WI_ERROR_DOMAIN_OPENSSL,
	WI_ERROR_DOMAIN_OPENSSL_SSL
};
#endif

typedef enum _wi_socket_type		wi_socket_type_t;
typedef enum _wi_socket_tls_type	wi_socket_tls_type_t;
typedef enum _wi_socket_state		wi_socket_state_t;
typedef enum _wi_error_domain		wi_error_domain_t;

void								wi_initialize(void);
void								wi_release(wi_runtime_instance_t *);
wi_string_t *						wi_error_string(void);
wi_error_domain_t					wi_error_domain(void);
wi_integer_t						wi_error_code(void);

wi_pool_t *							wi_pool_alloc(void);
wi_pool_t *							wi_pool_init(wi_pool_t *);

void								wi_thread_enter_thread(void);
void								wi_thread_exit_thread(void);
wi_thread_t *						wi_thread_current_thread(void);

wi_string_t *						wi_string_with_cstring(const char *);
const char *						wi_string_cstring(wi_string_t *);

wi_host_t *							wi_host_with_string(wi_string_t *);
wi_address_t *						wi_host_address(wi_host_t *);
void								wi_address_set_port(wi_address_t *, wi_uinteger_t);

wi_socket_tls_t *					wi_socket_tls_alloc(void);
wi_socket_tls_t *					wi_socket_tls_init_with_type(wi_socket_tls_t *, wi_socket_tls_type_t);
wi_boolean_t						wi_socket_tls_set_ciphers(wi_socket_tls_t *, wi_string_t *);

wi_socket_t *						wi_socket_alloc(void);
wi_socket_t *						wi_socket_init_with_address(wi_socket_t *, wi_address_t *, wi_socket_type_t);
void								wi_socket_set_interactive(wi_socket_t *, wi_boolean_t);
wi_boolean_t						wi_socket_connect(wi_socket_t *, wi_time_interval_t);
wi_boolean_t						wi_socket_connect_tls(wi_socket_t *, wi_socket_tls_t *, wi_time_interval_t);
void								wi_socket_close(wi_socket_t *);
wi_boolean_t						wi_socket_is_ended_by_peer(wi_socket_t *);
wi_integer_t						wi_socket_read_buffer(wi_socket_t *, wi_time_interval_t, void *, size_t);
wi_integer_t						wi_socket_write_buffer(wi_socket_t *, wi_time_interval_t, const void *, size_t);
void								wi_socket_set_direction(wi_socket_t *, wi_uinteger_t);
wi_socket_state_t					wi_socket_wait(wi_socket_t *, wi_time_interval_t);
wi_integer_t						wi_socket_sendto_buffer(wi_socket_t *, const char *, size_t);
wi_integer_t						wi_socket_recvfrom(wi_socket_t *, char *, size_t, wi_address_t **);
wi_string_t *						wi_socket_cipher_version(wi_socket_t *);
wi_string_t *						wi_socket_cipher_name(wi_socket_t *);
wi_uinteger_t						wi_socket_cipher_bits(wi_socket_t *);
wi_string_t *						wi_socket_certificate_name(wi_socket_t *);
wi_uinteger_t						wi_socket_certificate_bits(wi_socket_t *);
wi_string_t *						wi_socket_certificate_hostname(wi_socket_t *);
wi_string_t *						wi_socket_certificate_fingerprint(wi_socket_t *);

#endif /* WIRED_CLIENT_H */
