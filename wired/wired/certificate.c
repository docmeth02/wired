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

#include <wired/wired.h>

#include "certificate.h"

/* This file is also part of trackerd, so it must not depend on other parts of wired */

#define WD_CERTIFICATE_KEY_BITS			2048


static void								wd_certificate_clear(wd_certificate_t *);


wi_boolean_t wd_certificate_load(wd_certificate_t *certificate, wi_string_t *path) {
	wd_certificate_clear(certificate);
	
	certificate->key = wi_rsa_init_with_pem_file(wi_rsa_alloc(), path);
	
	if(!certificate->key) {
		wi_log_warn(WI_STR("Could not read RSA key from %@: %m"), path);
		
		return false;
	}
	
	if(wi_rsa_bits(certificate->key) < WD_CERTIFICATE_KEY_BITS) {
		wi_log_error(WI_STR("RSA key in %@ has only %u bits, which is too weak for TLS: Replace the file with a new key of at least %u bits and its certificate"),
			path, wi_rsa_bits(certificate->key), WD_CERTIFICATE_KEY_BITS);
		
		return false;
	}
	
	certificate->x509 = wi_x509_init_with_pem_file(wi_x509_alloc(), path);
	
	if(!certificate->x509) {
		wi_log_warn(WI_STR("Could not read certificate from %@: %m"), path);
		
		return false;
	}
	
	return true;
}



void wd_certificate_create(wd_certificate_t *certificate) {
	wd_certificate_clear(certificate);
	
	certificate->key = wi_rsa_init_with_bits(wi_rsa_alloc(), WD_CERTIFICATE_KEY_BITS);
	
	if(!certificate->key)
		wi_log_fatal(WI_STR("Could not create RSA key: %m"));
	
	certificate->x509 = wi_x509_init_with_common_name(wi_x509_alloc(), certificate->key, wi_process_hostname(wi_process()));
	
	if(!certificate->x509)
		wi_log_fatal(WI_STR("Could not create self-signed certificate: %m"));
}



/* A certificate that stays the same lets clients recognize the server */
void wd_certificate_store(wd_certificate_t *certificate, wi_string_t *path, uid_t user, gid_t group) {
	if(wi_x509_write_to_pem_file(certificate->x509, certificate->key, path, user, group)) {
		wi_log_info(WI_STR("Created a %u-bit RSA key and self-signed certificate for %@ in %@"),
			wi_rsa_bits(certificate->key), wi_process_hostname(wi_process()), path);
	} else {
		wi_log_error(WI_STR("Could not store a certificate in %@, so it is only valid until the next restart: %m"), path);
	}
}



static void wd_certificate_clear(wd_certificate_t *certificate) {
	wi_release(certificate->key);
	wi_release(certificate->x509);
	
	certificate->key = NULL;
	certificate->x509 = NULL;
}
