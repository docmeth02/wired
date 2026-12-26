/* $Id$ */

/*
 *  Copyright (c) 2008-2009 Axel Andersson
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

#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>

#include <wired/wired.h>

WI_TEST_EXPORT void						wi_test_ip(void);
WI_TEST_EXPORT void						wi_test_ip_netmask(void);
WI_TEST_EXPORT void						wi_test_ip_ipv6(void);
WI_TEST_EXPORT void						wi_test_ip_ipv6_prefix(void);
WI_TEST_EXPORT void						wi_test_ip_ipv6_scope(void);
WI_TEST_EXPORT void						wi_test_ip_ipv4_mapped(void);
WI_TEST_EXPORT void						wi_test_ip_version(void);
WI_TEST_EXPORT void						wi_test_ip_string(void);


void wi_test_ip(void) {
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("127.0.0.1"), WI_STR("127.0.0.1")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("127.0.0.1"), WI_STR("127.0.0.*")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("255.0.0.1"), WI_STR("127.0.0.*")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("127.0.0.1"), WI_STR("127.0.0.0/24")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("255.0.0.1"), WI_STR("127.0.0.0/24")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("::1"), WI_STR("0000:0000:0000:0000:0000:0000:0000:0001")), "");
}



void wi_test_ip_netmask(void) {
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("10.1.2.3"), WI_STR("10.0.0.0/8")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("10.1.2.3"), WI_STR("10.1.0.0/255.255.0.0")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("10.1.2.3"), WI_STR("10.1.2.3/32")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("10.1.2.3"), WI_STR("10.1.2.4/32")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("10.1.2.3"), WI_STR("0.0.0.0/0")), "");
	
	/* a malformed pattern must not match everyone */
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("10.1.2.3"), WI_STR("10.1.2.4/33")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("10.1.2.3"), WI_STR("192.168.0.0/abc")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("10.1.2.3"), WI_STR("192.168.0.0/")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("10.1.2.3"), WI_STR("192.168.0.0/a.b.c.d")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("0.0.0.1"), WI_STR("nonsense/8")), "");
}



void wi_test_ip_ipv6(void) {
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("fe80::1:2"), WI_STR("fe80:0:0:0:0:0:1:2")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("FE80::1"), WI_STR("fe80::1")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("1::2"), WI_STR("::1:0:2")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("::1"), WI_STR(":::")), "");
}



void wi_test_ip_ipv6_prefix(void) {
	wi_string_t		*invalid[] = {
		WI_STR("2001:db8::/"), WI_STR("2001:db8::/129"), WI_STR("2001:db8::/-1"), WI_STR("2001:db8::/abc"),
		WI_STR("2001:db8::/32x"), WI_STR("2001:db8::/ 32"), WI_STR("2001:db8::/0x20"), WI_STR("2001:db8::/032"),
		WI_STR("2001:db8::/4294967296"), WI_STR("2001:db8::/32/32"), WI_STR("2001:db8::/ffff::"), WI_STR("2001:db8::/255.0.0.0"),
		WI_STR("/0"), WI_STR("/"), WI_STR(""), WI_STR(":::/0"), WI_STR("nonsense/0"), WI_STR("2001:db8:*"), WI_STR("*"), WI_STR("*.*.*.*"),
		WI_STR("0.0.0.0/0"), WI_STR("[2001:db8::]/32")
	};
	struct in6_addr	address;
	char			string[INET6_ADDRSTRLEN];
	wi_uinteger_t	i, bits;
	
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("2001:db8::1:2"), WI_STR("2001:db8::/64")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("2001:db8:0:1::1"), WI_STR("2001:db8::/64")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("2001:db8::1:2"), WI_STR("2001:0DB8:0:0:ffff::/64")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("2001:db8::1"), WI_STR("::/0")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("10.1.2.3"), WI_STR("::/0")), "");
	
	/* an address that differs only in one bit is in the network if that bit is behind the prefix */
	for(i = 0; i < 128; i++) {
		WI_TEST_ASSERT_EQUALS(inet_pton(AF_INET6, "2001:db8:1234:5678:9abc:def0:1234:5678", &address), 1, "");
		address.s6_addr[i / 8] ^= 0x80 >> (i % 8);
		inet_ntop(AF_INET6, &address, string, sizeof(string));
		
		for(bits = 0; bits <= 128; bits++) {
			WI_TEST_ASSERT_EQUALS(wi_ip_matches_string(wi_string_with_cstring(string),
				wi_string_with_format(WI_STR("2001:db8:1234:5678:9abc:def0:1234:5678/%lu"), bits)), (i >= bits), "bit %lu, prefix %lu", i, bits);
		}
	}
	
	for(i = 0; i < WI_ARRAY_SIZE(invalid); i++) {
		WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("2001:db8::1"), invalid[i]), "%@", invalid[i]);
		WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("::"), invalid[i]), "%@", invalid[i]);
	}
}



void wi_test_ip_ipv6_scope(void) {
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("fe80::1%en0"), WI_STR("fe80::1")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("fe80::1%en0"), WI_STR("fe80::1%en0")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("fe80::1%en0"), WI_STR("fe80::/10")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("fe80::1%en0"), WI_STR("fe80::%en0/64")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("fe80::1%en0"), WI_STR("fe80::1%en1")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("fe80::1"), WI_STR("fe80::1%en1")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("fe80::1"), WI_STR("fe80::1%")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("fe80::1%en0"), WI_STR("%en0")), "");
}



void wi_test_ip_ipv4_mapped(void) {
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("::ffff:10.1.2.3"), WI_STR("10.1.2.3")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("::ffff:10.1.2.3"), WI_STR("10.1.*.*")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("::ffff:10.1.2.3"), WI_STR("10.0.0.0/8")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("10.1.2.3"), WI_STR("::ffff:10.1.2.3")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("10.1.2.3"), WI_STR("::ffff:a01:203")), "");
	WI_TEST_ASSERT_TRUE(wi_ip_matches_string(WI_STR("10.1.2.3"), WI_STR("::ffff:10.1.0.0/112")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("10.2.2.3"), WI_STR("::ffff:10.1.0.0/112")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("::ffff:10.1.2.3"), WI_STR("::/0")), "");
	
	/* the prefix of the IPv4 network, which would match all IPv4 addresses */
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("10.1.2.3"), WI_STR("::ffff:192.168.0.0/16")), "");
	WI_TEST_ASSERT_FALSE(wi_ip_matches_string(WI_STR("::1"), WI_STR("::ffff:192.168.0.0/16")), "");
}



void wi_test_ip_version(void) {
	WI_TEST_ASSERT_EQUALS(wi_ip_version(WI_STR("10.1.2.3")), WI_IP_IPV4, "");
	WI_TEST_ASSERT_EQUALS(wi_ip_version(WI_STR("2001:db8::1")), WI_IP_IPV6, "");
	WI_TEST_ASSERT_EQUALS(wi_ip_version(WI_STR("fe80::1%en0")), WI_IP_IPV6, "");
	WI_TEST_ASSERT_EQUALS(wi_ip_version(WI_STR("::ffff:10.1.2.3")), WI_IP_IPV4, "");
	WI_TEST_ASSERT_EQUALS(wi_ip_version(WI_STR("10.1.2")), WI_IP_NULL, "");
	WI_TEST_ASSERT_EQUALS(wi_ip_version(WI_STR("abc.de")), WI_IP_NULL, "");
	WI_TEST_ASSERT_EQUALS(wi_ip_version(WI_STR("")), WI_IP_NULL, "");
}



void wi_test_ip_string(void) {
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_ip_string(WI_STR("10.1.2.3")), WI_STR("10.1.2.3"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_ip_string(WI_STR("::ffff:10.1.2.3")), WI_STR("10.1.2.3"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_ip_string(WI_STR("2001:0DB8:0:0::0:1")), WI_STR("2001:db8::1"), "");
	WI_TEST_ASSERT_EQUAL_INSTANCES(wi_ip_string(WI_STR("FE80:0::1%en0")), WI_STR("fe80::1%en0"), "");
	WI_TEST_ASSERT_NULL(wi_ip_string(WI_STR("localhost")), "");
	WI_TEST_ASSERT_NULL(wi_ip_string(WI_STR("[::1]")), "");
	WI_TEST_ASSERT_NULL(wi_ip_string(WI_STR("")), "");
}
