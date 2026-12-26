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

#include <sys/types.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <string.h>

#include <wired/wi-array.h>
#include <wired/wi-compat.h>
#include <wired/wi-ip.h>
#include <wired/wi-macros.h>
#include <wired/wi-string.h>

struct _wi_ip {
	wi_ip_version_t				version;
	uint8_t						bytes[16];
	
	/* an IPv4 address that was written as an IPv6 one */
	wi_boolean_t				mapped;
	
	/* the interface of a link-local address */
	wi_string_t					*scope;
};
typedef struct _wi_ip			_wi_ip_t;


static wi_boolean_t				_wi_ip_parse(wi_string_t *, _wi_ip_t *);
static wi_boolean_t				_wi_ip_get_netmask(_wi_ip_t *, wi_string_t *, uint8_t *);
static wi_boolean_t				_wi_ipv4_match_wildcard(_wi_ip_t *, wi_string_t *);



wi_ip_version_t wi_ip_version(wi_string_t *string) {
	_wi_ip_t		ip;
	
	return _wi_ip_parse(string, &ip) ? ip.version : WI_IP_NULL;
}



/* The same for all ways to write an address, or NULL if it is none */
wi_string_t * wi_ip_string(wi_string_t *string) {
	_wi_ip_t		ip;
	char			buffer[INET6_ADDRSTRLEN];
	
	if(!_wi_ip_parse(string, &ip))
		return NULL;
	
	inet_ntop(ip.version == WI_IP_IPV4 ? AF_INET : AF_INET6, ip.bytes, buffer, sizeof(buffer));
	
	if(ip.scope)
		return wi_string_with_format(WI_STR("%s%%%@"), buffer, ip.scope);
	
	return wi_string_with_cstring(buffer);
}



#pragma mark -

/* The pattern is an address, a network with a prefix length, or for IPv4 also one with a netmask or wildcards. One
   that is malformed matches nothing. */
wi_boolean_t wi_ip_matches_string(wi_string_t *string, wi_string_t *pattern) {
	wi_array_t		*array;
	_wi_ip_t		ip, network;
	uint8_t			netmask[16];
	wi_uinteger_t	i, count;
	
	if(!_wi_ip_parse(string, &ip))
		return false;
	
	if(wi_string_contains_string(pattern, WI_STR("*"), 0))
		return (ip.version == WI_IP_IPV4 && _wi_ipv4_match_wildcard(&ip, pattern));
	
	array = wi_string_components_separated_by_string(pattern, WI_STR("/"));
	count = wi_array_count(array);
	
	if(count < 1 || count > 2 || !_wi_ip_parse(WI_ARRAY(array, 0), &network))
		return false;
	
	if(ip.version != network.version)
		return false;
	
	if(network.scope && !wi_is_equal(ip.scope, network.scope))
		return false;
	
	if(count == 1)
		memset(netmask, 0xFF, sizeof(netmask));
	else if(!_wi_ip_get_netmask(&network, WI_ARRAY(array, 1), netmask))
		return false;
	
	for(i = 0; i < sizeof(netmask); i++) {
		if((ip.bytes[i] & netmask[i]) != (network.bytes[i] & netmask[i]))
			return false;
	}
	
	return true;
}



#pragma mark -

static wi_boolean_t _wi_ip_parse(wi_string_t *string, _wi_ip_t *ip) {
	struct in6_addr		address;
	wi_uinteger_t		index;
	
	memset(ip, 0, sizeof(*ip));
	
	if(inet_pton(AF_INET, wi_string_cstring(string), ip->bytes) > 0) {
		ip->version = WI_IP_IPV4;
		
		return true;
	}
	
	index = wi_string_index_of_string(string, WI_STR("%"), 0);
	
	if(index != WI_NOT_FOUND) {
		if(index + 1 == wi_string_length(string))
			return false;
		
		ip->scope	= wi_string_substring_from_index(string, index + 1);
		string		= wi_string_substring_to_index(string, index);
	}
	
	if(inet_pton(AF_INET6, wi_string_cstring(string), &address) <= 0)
		return false;
	
	if(IN6_IS_ADDR_V4MAPPED(&address)) {
		ip->version	= WI_IP_IPV4;
		ip->mapped	= true;
		
		memcpy(ip->bytes, &address.s6_addr[12], 4);
	} else {
		ip->version = WI_IP_IPV6;
		
		memcpy(ip->bytes, address.s6_addr, sizeof(ip->bytes));
	}
	
	return true;
}



static wi_boolean_t _wi_ip_get_netmask(_wi_ip_t *network, wi_string_t *string, uint8_t *netmask) {
	wi_uinteger_t	i, bits, maximum;
	
	memset(netmask, 0, 16);
	
	if(network->version == WI_IP_IPV4 && !network->mapped && inet_pton(AF_INET, wi_string_cstring(string), netmask) > 0)
		return true;
	
	bits	= wi_string_uint32(string);
	maximum	= (network->version == WI_IP_IPV4 && !network->mapped) ? 32 : 128;
	
	/* an invalid number is converted to 0, which would match every address */
	if(bits > maximum || !wi_is_equal(string, wi_string_with_format(WI_STR("%lu"), bits)))
		return false;
	
	/* a shorter prefix would leave the part of the IPv6 addresses that stands for IPv4 */
	if(network->mapped) {
		if(bits < 96)
			return false;
		
		bits -= 96;
	}
	
	for(i = 0; i < bits; i++)
		netmask[i / 8] |= 0x80 >> (i % 8);
	
	return true;
}



static wi_boolean_t _wi_ipv4_match_wildcard(_wi_ip_t *ip, wi_string_t *pattern) {
	wi_array_t		*octets;
	wi_string_t		*octet;
	wi_uinteger_t	i;
	
	octets = wi_string_components_separated_by_string(pattern, WI_STR("."));
	
	if(wi_array_count(octets) != 4)
		return false;
	
	for(i = 0; i < 4; i++) {
		octet = WI_ARRAY(octets, i);
		
		if(!wi_is_equal(octet, WI_STR("*")) && !wi_is_equal(octet, wi_string_with_format(WI_STR("%u"), ip->bytes[i])))
			return false;
	}
	
	return true;
}
