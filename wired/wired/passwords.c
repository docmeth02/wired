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

#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/rand.h>
#include <wired/wired.h>

#include "passwords.h"

/*
	Clients send the SHA-1 digest of a password in hexadecimal, or nothing for an empty password. This token is
	as good as the password itself, so the users file holds a slow, salted hash of it:
	
		$pbkdf2-sha256$i=<iterations>$<salt in base64>$<hash in base64>
	
	Tokens written by older versions and by other programs are accepted as well.
*/

#define WD_PASSWORD_PREFIX				"$pbkdf2-sha256$i="
#define WD_PASSWORD_ITERATIONS			600000
#define WD_PASSWORD_MAX_ITERATIONS		10000000
#define WD_PASSWORD_SALT_SIZE			16
#define WD_PASSWORD_HASH_SIZE			32

#define WD_PASSWORD_EMPTY_TOKEN			"da39a3ee5e6b4b0d3255bfef95601890afd80709"


struct _wd_password_hash {
	int									iterations;
	unsigned char						salt[WD_PASSWORD_SALT_SIZE];
	unsigned char						hash[WD_PASSWORD_HASH_SIZE];
};
typedef struct _wd_password_hash		wd_password_hash_t;


static wi_boolean_t						wd_password_parse(wi_string_t *, wd_password_hash_t *);
static wi_boolean_t						wd_password_decode(const char *, size_t, unsigned char *, size_t);
static void								wd_password_derive(wi_string_t *, const wd_password_hash_t *, unsigned char *);


wi_string_t * wd_password_with_token(wi_string_t *token) {
	wd_password_hash_t	password;
	unsigned char		salt[EVP_ENCODE_LENGTH(WD_PASSWORD_SALT_SIZE)], hash[EVP_ENCODE_LENGTH(WD_PASSWORD_HASH_SIZE)];
	
	if(wd_password_is_empty(token))
		return WI_STR("");
	
	password.iterations = WD_PASSWORD_ITERATIONS;
	
	if(RAND_bytes(password.salt, sizeof(password.salt)) != 1)
		wi_log_fatal(WI_STR("Could not create random bytes"));
	
	wd_password_derive(token, &password, password.hash);
	
	EVP_EncodeBlock(salt, password.salt, sizeof(password.salt));
	EVP_EncodeBlock(hash, password.hash, sizeof(password.hash));
	
	return wi_string_with_format(WI_STR("%s%d$%s$%s"), WD_PASSWORD_PREFIX, password.iterations, salt, hash);
}



/* Whether it is what a client sends for a password that is not empty */
wi_boolean_t wd_password_is_token(wi_string_t *string) {
	return (wi_string_length(string) == strlen(WD_PASSWORD_EMPTY_TOKEN) &&
			strspn(wi_string_cstring(string), "0123456789abcdefABCDEF") == wi_string_length(string) &&
			!wd_password_is_empty(string));
}



wi_boolean_t wd_password_is_empty(wi_string_t *password) {
	return (!password ||
			wi_string_length(password) == 0 ||
			wi_string_case_insensitive_compare(password, WI_STR(WD_PASSWORD_EMPTY_TOKEN)) == 0);
}



wi_boolean_t wd_password_is_hashed(wi_string_t *password) {
	return (password && wi_string_has_prefix(password, WI_STR("$")));
}



/* A mismatch always takes the time of one hash, also without an account, so that it tells nothing about the reason */
wi_boolean_t wd_password_matches_token(wi_string_t *password, wi_string_t *token) {
	wd_password_hash_t	expected;
	unsigned char		hash[WD_PASSWORD_HASH_SIZE];
	wi_boolean_t		hashed, matches;
	
	if(password && wd_password_is_empty(password) && wd_password_is_empty(token))
		return true;
	
	hashed = wd_password_parse(password, &expected);
	
	if(!hashed)
		memset(&expected, 0, sizeof(expected));
	
	if(expected.iterations == 0)
		expected.iterations = WD_PASSWORD_ITERATIONS;
	
	wd_password_derive(token, &expected, hash);
	
	if(hashed)
		return (CRYPTO_memcmp(hash, expected.hash, sizeof(hash)) == 0);
	
	if(wd_password_is_empty(password) || wd_password_is_hashed(password))
		return false;
	
	matches = (wi_string_length(password) == wi_string_length(token) &&
			   CRYPTO_memcmp(wi_string_cstring(password), wi_string_cstring(token), wi_string_length(token)) == 0);
	
	return matches;
}



#pragma mark -

static wi_boolean_t wd_password_parse(wi_string_t *string, wd_password_hash_t *password) {
	const char		*p, *salt, *hash;
	char			*end;
	long			iterations;
	
	if(!string || !wi_string_has_prefix(string, WI_STR(WD_PASSWORD_PREFIX)))
		return false;
	
	p = wi_string_cstring(string) + strlen(WD_PASSWORD_PREFIX);
	iterations = strtol(p, &end, 10);
	
	if(iterations < 1 || iterations > WD_PASSWORD_MAX_ITERATIONS || *end != '$')
		return false;
	
	salt = end + 1;
	hash = strchr(salt, '$');
	
	if(!hash)
		return false;
	
	password->iterations = (int) iterations;
	
	return (wd_password_decode(salt, hash - salt, password->salt, sizeof(password->salt)) &&
			wd_password_decode(hash + 1, strlen(hash + 1), password->hash, sizeof(password->hash)));
}



static wi_boolean_t wd_password_decode(const char *base64, size_t length, unsigned char *buffer, size_t size) {
	unsigned char	decoded[EVP_DECODE_LENGTH(EVP_ENCODE_LENGTH(WD_PASSWORD_HASH_SIZE))];
	size_t			encoded_length = 4 * ((size + 2) / 3);
	
	if(length != encoded_length || EVP_DecodeBlock(decoded, (const unsigned char *) base64, (int) length) < (int) size)
		return false;
	
	memcpy(buffer, decoded, size);
	
	return true;
}



static void wd_password_derive(wi_string_t *token, const wd_password_hash_t *password, unsigned char *hash) {
	if(PKCS5_PBKDF2_HMAC(wi_string_cstring(token), (int) wi_string_length(token),
						 password->salt, sizeof(password->salt), password->iterations,
						 EVP_sha256(), WD_PASSWORD_HASH_SIZE, hash) != 1)
		wi_log_fatal(WI_STR("Could not hash a password"));
}
