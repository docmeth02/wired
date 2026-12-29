/* Does not compile if wired-client.h says anything else than the headers of libwired. */

#include <wired/wired.h>

#define WIRED_CLIENT_CHECK
#include "wired-client.h"

_Static_assert(WI_SOCKET_TCP == 1 && WI_SOCKET_UDP == 2, "wi_socket_type_t");
_Static_assert(WI_SOCKET_TLS_CLIENT == 0 && WI_SOCKET_TLS_SERVER == 1, "wi_socket_tls_type_t");
_Static_assert(WI_SOCKET_READY == 0 && WI_SOCKET_ERROR == 1 && WI_SOCKET_TIMEOUT == 2, "wi_socket_state_t");
_Static_assert(WI_SOCKET_READ == 1 && WI_SOCKET_WRITE == 2, "wi_socket_direction_t");
_Static_assert(WI_ERROR_DOMAIN_ERRNO == 1 && WI_ERROR_DOMAIN_GAI == 2 && WI_ERROR_DOMAIN_OPENSSL == 4 && WI_ERROR_DOMAIN_OPENSSL_SSL == 5, "wi_error_domain_t");
