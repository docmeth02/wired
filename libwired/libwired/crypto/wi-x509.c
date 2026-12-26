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

#include "config.h"

#ifndef HAVE_OPENSSL_SHA_H

int wi_x509_dummy = 0;

#else

#include <wired/wi-data.h>
#include <wired/wi-private.h>
#include <wired/wi-string.h>
#include <wired/wi-system.h>
#include <wired/wi-x509.h>

#include <openssl/bn.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/x509.h>
#include <openssl/x509v3.h>

#include <sys/param.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#define _WI_X509_SERIAL_BITS			127
#define _WI_X509_VALID_DAYS				3650

struct _wi_x509 {
	wi_runtime_base_t					base;
	
	X509								*x509;
};

static void								_wi_x509_dealloc(wi_runtime_instance_t *);
static wi_string_t *					_wi_x509_description(wi_runtime_instance_t *);

static wi_boolean_t						_wi_x509_set_names(X509 *, wi_string_t *);
static wi_boolean_t						_wi_x509_set_extensions(X509 *);
static wi_boolean_t						_wi_x509_write_pem(FILE *, X509 *, EVP_PKEY *);

static wi_runtime_id_t					_wi_x509_runtime_id = WI_RUNTIME_ID_NULL;
static wi_runtime_class_t				_wi_x509_runtime_class = {
	"wi_x509_t",
	_wi_x509_dealloc,
	NULL,
	NULL,
	_wi_x509_description,
	NULL
};



void wi_x509_register(void) {
	_wi_x509_runtime_id = wi_runtime_register_class(&_wi_x509_runtime_class);
}



void wi_x509_initialize(void) {
}



#pragma mark -

wi_runtime_id_t wi_x509_runtime_id(void) {
	return _wi_x509_runtime_id;
}



#pragma mark -

wi_x509_t * wi_x509_alloc(void) {
	return wi_runtime_create_instance_with_options(_wi_x509_runtime_id, sizeof(wi_x509_t), WI_RUNTIME_OPTION_IMMUTABLE);
}



wi_x509_t * wi_x509_init_with_common_name(wi_x509_t *x509, wi_rsa_t *rsa, wi_string_t *common_name) {
	BIGNUM			*bn;
	wi_boolean_t	result;
	
	ERR_clear_error();
	
	x509->x509 = X509_new();
	bn = BN_new();
	
	result = (x509->x509 && bn &&
			  X509_set_version(x509->x509, X509_VERSION_3) == 1 &&
			  BN_rand(bn, _WI_X509_SERIAL_BITS, BN_RAND_TOP_ONE, BN_RAND_BOTTOM_ANY) == 1 &&
			  BN_to_ASN1_INTEGER(bn, X509_get_serialNumber(x509->x509)) &&
			  X509_time_adj_ex(X509_getm_notBefore(x509->x509), 0, 0, NULL) &&
			  X509_time_adj_ex(X509_getm_notAfter(x509->x509), _WI_X509_VALID_DAYS, 0, NULL) &&
			  X509_set_pubkey(x509->x509, wi_rsa_pkey(rsa)) == 1 &&
			  _wi_x509_set_names(x509->x509, common_name) &&
			  _wi_x509_set_extensions(x509->x509) &&
			  X509_sign(x509->x509, wi_rsa_pkey(rsa), EVP_sha256()) > 0);
	
	BN_free(bn);
	
	if(!result) {
		wi_error_set_openssl_error();
		
		wi_release(x509);
		
		return NULL;
	}
	
	return x509;
}



static wi_boolean_t _wi_x509_set_names(X509 *x509, wi_string_t *common_name) {
	X509_NAME		*name;
	GENERAL_NAMES	*alternative_names;
	GENERAL_NAME	*alternative_name;
	ASN1_IA5STRING	*string;
	wi_boolean_t	result;
	
	name				= X509_NAME_new();
	alternative_names	= GENERAL_NAMES_new();
	alternative_name	= GENERAL_NAME_new();
	string				= ASN1_IA5STRING_new();
	
	result = (name && alternative_names && alternative_name && string &&
			  X509_NAME_add_entry_by_NID(name,
										 NID_commonName,
										 MBSTRING_ASC,
										 (const unsigned char *) wi_string_cstring(common_name),
										 WI_MIN(wi_string_length(common_name), ub_common_name),
										 -1,
										 0) == 1 &&
			  X509_set_subject_name(x509, name) == 1 &&
			  X509_set_issuer_name(x509, name) == 1 &&
			  ASN1_STRING_set(string, wi_string_cstring(common_name), wi_string_length(common_name)) == 1);
	
	if(result) {
		GENERAL_NAME_set0_value(alternative_name, GEN_DNS, string);
		string = NULL;
		
		result = (sk_GENERAL_NAME_push(alternative_names, alternative_name) > 0);
		
		if(result) {
			alternative_name = NULL;
			
			result = (X509_add1_ext_i2d(x509, NID_subject_alt_name, alternative_names, 0, X509V3_ADD_DEFAULT) == 1);
		}
	}
	
	X509_NAME_free(name);
	GENERAL_NAMES_free(alternative_names);
	GENERAL_NAME_free(alternative_name);
	ASN1_IA5STRING_free(string);
	
	return result;
}



static wi_boolean_t _wi_x509_set_extensions(X509 *x509) {
	static const struct {
		int			nid;
		const char	*value;
	} extensions[] = {
		{ NID_basic_constraints,		"critical,CA:FALSE" },
		{ NID_key_usage,				"critical,digitalSignature,keyEncipherment" },
		{ NID_ext_key_usage,			"serverAuth" },
		{ NID_subject_key_identifier,	"hash" },
	};
	X509V3_CTX		ctx;
	X509_EXTENSION	*extension;
	wi_uinteger_t	i;
	wi_boolean_t	result;
	
	X509V3_set_ctx(&ctx, x509, x509, NULL, NULL, 0);
	
	for(i = 0; i < WI_ARRAY_SIZE(extensions); i++) {
		extension	= X509V3_EXT_conf_nid(NULL, &ctx, extensions[i].nid, extensions[i].value);
		result		= (extension && X509_add_ext(x509, extension, -1) == 1);
		
		X509_EXTENSION_free(extension);
		
		if(!result)
			return false;
	}
	
	return true;
}



wi_x509_t * wi_x509_init_with_pem_file(wi_x509_t *x509, wi_string_t *path) {
	FILE		*fp;
	
	fp = fopen(wi_string_cstring(path), "r");
	
	if(!fp) {
		wi_error_set_errno(errno);
		
		wi_release(x509);
		
		return NULL;
	}
	
	ERR_clear_error();
	
	x509->x509 = PEM_read_X509(fp, NULL, NULL, NULL);
	
	fclose(fp);
	
	if(!x509->x509) {
		wi_error_set_openssl_error();
		
		wi_release(x509);
		
		return NULL;
	}
	
	return x509;
}



wi_x509_t * wi_x509_init_with_x509(wi_x509_t *x509, void *_x509) {
	x509->x509 = _x509;
	
	return x509;
}



static void _wi_x509_dealloc(wi_runtime_instance_t *instance) {
	wi_x509_t		*x509 = instance;
	
	X509_free(x509->x509);
}



static wi_string_t * _wi_x509_description(wi_runtime_instance_t *instance) {
	wi_x509_t		*x509 = instance;
	
	return wi_string_with_format(WI_STR("<%@ %p>{x509 = %p}"),
        wi_runtime_class_name(x509),
		x509,
		x509->x509);
}



#pragma mark -

void * wi_x509_x509(wi_x509_t *x509) {
	return x509->x509;
}



wi_string_t * wi_x509_fingerprint(wi_x509_t *x509) {
	wi_mutable_string_t		*string;
	unsigned char			buffer[EVP_MAX_MD_SIZE];
	unsigned int			i, length;
	
	ERR_clear_error();
	
	if(X509_digest(x509->x509, EVP_sha256(), buffer, &length) != 1) {
		wi_error_set_openssl_error();
		
		return NULL;
	}
	
	string = wi_mutable_string();
	
	for(i = 0; i < length; i++)
		wi_mutable_string_append_format(string, WI_STR("%02x"), buffer[i]);
	
	wi_runtime_make_immutable(string);
	
	return string;
}



#pragma mark -

/* Stores a private key and its certificate for the owner only, and never replaces an existing file */
wi_boolean_t wi_x509_write_to_pem_file(wi_x509_t *x509, wi_rsa_t *rsa, wi_string_t *path, uid_t uid, gid_t gid) {
	char			temporary_path[MAXPATHLEN];
	FILE			*fp;
	int				fd;
	wi_boolean_t	result = false;
	
	if(snprintf(temporary_path, sizeof(temporary_path), "%s.XXXXXX", wi_string_cstring(path)) >= (int) sizeof(temporary_path)) {
		wi_error_set_errno(ENAMETOOLONG);
		
		return false;
	}
	
	/* creates the file with mode 0600 */
	fd = mkstemp(temporary_path);
	
	if(fd < 0) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	fp = fdopen(fd, "w");
	
	if(!fp) {
		wi_error_set_errno(errno);
		close(fd);
	}
	else {
		if(_wi_x509_write_pem(fp, x509->x509, wi_rsa_pkey(rsa))) {
			result = ((geteuid() != 0 || fchown(fd, uid, gid) == 0) &&
					  fsync(fd) == 0 &&
					  link(temporary_path, wi_string_cstring(path)) == 0);
			
			if(!result)
				wi_error_set_errno(errno);
		}
		
		fclose(fp);
	}
	
	(void) unlink(temporary_path);
	
	return result;
}



static wi_boolean_t _wi_x509_write_pem(FILE *fp, X509 *x509, EVP_PKEY *pkey) {
	ERR_clear_error();
	
	if(PEM_write_PrivateKey(fp, pkey, NULL, NULL, 0, NULL, NULL) != 1 || PEM_write_X509(fp, x509) != 1) {
		wi_error_set_openssl_error();
		
		return false;
	}
	
	if(fflush(fp) != 0) {
		wi_error_set_errno(errno);
		
		return false;
	}
	
	return true;
}

#endif
