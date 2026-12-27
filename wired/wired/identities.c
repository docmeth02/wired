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

#include <string.h>
#include <openssl/rand.h>
#include <wired/wired.h>

#include "identities.h"
#include "passwords.h"
#include "store.h"

#define WD_IDENTITY_KEY					"id="
#define WD_IDENTITY_SIZE				16

/* the fields in a line that all versions know */
#define WD_IDENTITIES_USER_FIELDS		27
#define WD_IDENTITIES_GROUP_FIELDS		25

/* of an identity that several lines can have until the store can tell to which one it belongs */
#define WD_IDENTITIES_NO_OWNER			-1


static wi_boolean_t						wd_identity_is_field(wi_string_t *);
static wi_string_t *					wd_identity_line(wd_store_type_t, wi_string_t *, wi_string_t *);
static wi_string_t *					wd_identity_other_fields(wd_store_type_t, wi_string_t *);

static wi_dictionary_t *				wd_identities_owners(wd_store_type_t, wi_array_t *);


wi_string_t * wd_identity_random(void) {
	wi_mutable_string_t		*string;
	unsigned char			bytes[WD_IDENTITY_SIZE];
	wi_uinteger_t			i;
	
	if(RAND_bytes(bytes, sizeof(bytes)) != 1)
		wi_log_fatal(WI_STR("Could not create random bytes"));
	
	string = wi_mutable_string();
	
	for(i = 0; i < sizeof(bytes); i++)
		wi_mutable_string_append_format(string, WI_STR("%02x"), bytes[i]);
	
	return string;
}



#pragma mark -

/* Returns NULL if the line has none, or none that this server could have written */
wi_string_t * wd_identity_in_line(wd_store_type_t type, wi_string_t *line) {
	wi_array_t		*fields;
	wi_string_t		*identity;
	wi_uinteger_t	i;
	
	fields = wi_string_components_separated_by_string(line, WI_STR(":"));
	
	for(i = wd_identities_known_fields(type); i < wi_array_count(fields); i++) {
		identity = wd_identity_from_field(WI_ARRAY(fields, i));
		
		if(identity)
			return identity;
	}
	
	return NULL;
}



wi_string_t * wd_identity_from_field(wi_string_t *field) {
	const char		*digits;
	
	if(!wd_identity_is_field(field))
		return NULL;
	
	digits = wi_string_cstring(field) + strlen(WD_IDENTITY_KEY);
	
	if(strlen(digits) != 2 * WD_IDENTITY_SIZE || strspn(digits, "0123456789abcdef") != 2 * WD_IDENTITY_SIZE)
		return NULL;
	
	return wi_string_with_cstring(digits);
}



wi_string_t * wd_identity_field(wi_string_t *identity) {
	return wi_string_with_format(WI_STR("%s%@"), WD_IDENTITY_KEY, identity);
}



static wi_boolean_t wd_identity_is_field(wi_string_t *field) {
	return wi_string_has_prefix(field, WI_STR(WD_IDENTITY_KEY));
}



/* The line with this identity in place of any other */
static wi_string_t * wd_identity_line(wd_store_type_t type, wi_string_t *line, wi_string_t *identity) {
	wi_mutable_array_t	*new_fields;
	wi_array_t			*fields;
	wi_uinteger_t		i, known_count;
	
	fields		= wi_string_components_separated_by_string(line, WI_STR(":"));
	new_fields	= wi_mutable_array();
	known_count	= wd_identities_known_fields(type);
	
	/* old versions did not write all fields */
	for(i = 0; i < known_count; i++)
		wi_mutable_array_add_data(new_fields, (i < wi_array_count(fields)) ? WI_ARRAY(fields, i) : WI_STR(""));
	
	wi_mutable_array_add_data(new_fields, wd_identity_field(identity));
	
	for(i = known_count; i < wi_array_count(fields); i++) {
		if(!wd_identity_is_field(WI_ARRAY(fields, i)))
			wi_mutable_array_add_data(new_fields, WI_ARRAY(fields, i));
	}
	
	return wi_array_components_joined_by_string(new_fields, WI_STR(":"));
}



static wi_string_t * wd_identity_other_fields(wd_store_type_t type, wi_string_t *line) {
	wi_mutable_array_t	*others;
	wi_array_t			*fields;
	wi_uinteger_t		i;
	
	fields = wi_string_components_separated_by_string(line, WI_STR(":"));
	others = wi_mutable_array();
	
	for(i = wd_identities_known_fields(type); i < wi_array_count(fields); i++) {
		if(!wd_identity_is_field(WI_ARRAY(fields, i)))
			wi_mutable_array_add_data(others, WI_ARRAY(fields, i));
	}
	
	return wi_array_components_joined_by_string(others, WI_STR(":"));
}



/* The same for lines with the same password, but only if nobody could guess it with the result: so NULL for one in the old
   format. Empty if there is no password. */
wi_string_t * wd_identity_password_in_line(wd_store_type_t type, wi_string_t *line) {
	wi_array_t		*fields;
	wi_string_t		*password;
	
	fields		= wi_string_components_separated_by_string(line, WI_STR(":"));
	password	= (type == WD_STORE_USER && wi_array_count(fields) > 1) ? WI_ARRAY(fields, 1) : NULL;
	
	if(wd_password_is_empty(password))
		return WI_STR("");
	
	return wd_password_is_hashed(password) ? wi_string_sha1(password) : NULL;
}



/* The line with the identity of a lost account, and with those of its fields that the line does not have */
wi_string_t * wd_identity_restore_line(wd_store_type_t type, wi_string_t *line, const wd_store_account_t *account) {
	wi_mutable_array_t	*new_fields;
	wi_array_t			*fields;
	wi_string_t			*field, *key;
	wi_uinteger_t		i, j, count;
	
	line		= wd_identity_line(type, line, account->identity);
	new_fields	= wi_autorelease(wi_mutable_copy(wi_string_components_separated_by_string(line, WI_STR(":"))));
	fields		= wi_string_components_separated_by_string(account->fields, WI_STR(":"));
	count		= wi_array_count(new_fields);
	
	for(i = 0; i < wi_array_count(fields); i++) {
		field	= WI_ARRAY(fields, i);
		key		= wi_string_with_format(WI_STR("%@="), WI_ARRAY(wi_string_components_separated_by_string(field, WI_STR("=")), 0));
		
		if(wi_string_length(field) == 0)
			continue;
		
		for(j = wd_identities_known_fields(type); j < count; j++) {
			if(wi_string_has_prefix(WI_ARRAY(new_fields, j), key))
				break;
		}
		
		if(j == count)
			wi_mutable_array_add_data(new_fields, field);
	}
	
	return wi_array_components_joined_by_string(new_fields, WI_STR(":"));
}



#pragma mark -

/* Returns NULL if the line is no account */
wi_string_t * wd_identities_name_in_line(wi_string_t *line) {
	wi_uinteger_t	index;
	
	if(wi_string_has_prefix(line, WI_STR("#")))
		return NULL;
	
	index = wi_string_index_of_string(line, WI_STR(":"), 0);
	
	if(index == WI_NOT_FOUND || index == 0)
		return NULL;
	
	return wi_string_substring_to_index(line, index);
}



wi_uinteger_t wd_identities_known_fields(wd_store_type_t type) {
	return (type == WD_STORE_USER) ? WD_IDENTITIES_USER_FIELDS : WD_IDENTITIES_GROUP_FIELDS;
}



/* Gives each account in the contents of a file an identity of its own, where it has none, that of another account or that
   of one that was deleted */
wi_string_t * wd_identities_complete_contents(wd_store_type_t type, wi_string_t *contents) {
	wi_mutable_array_t	*lines;
	wi_dictionary_t		*owners;
	wi_string_t			*line, *identity;
	wi_number_t			*owner;
	wi_integer_t		i;
	
	lines	= wi_autorelease(wi_mutable_copy(wi_string_components_separated_by_string(contents, WI_STR("\n"))));
	owners	= wd_identities_owners(type, lines);
	
	for(i = 0; i < (wi_integer_t) wi_array_count(lines); i++) {
		line = WI_ARRAY(lines, i);
		
		if(!wd_identities_name_in_line(line))
			continue;
		
		identity	= wd_identity_in_line(type, line);
		owner		= identity ? wi_dictionary_data_for_key(owners, identity) : NULL;
		
		if(!owner || (wi_number_integer(owner) != i && wi_number_integer(owner) != WD_IDENTITIES_NO_OWNER))
			wi_mutable_array_replace_data_at_index(lines, wd_identity_line(type, line, wd_identity_random()), i);
	}
	
	return wi_array_components_joined_by_string(lines, WI_STR("\n"));
}



/* The index of the line that each identity belongs to. If another program has copied a line, this is the one with the name
   that the store knows. */
static wi_dictionary_t * wd_identities_owners(wd_store_type_t type, wi_array_t *lines) {
	wi_mutable_dictionary_t		*owners;
	wi_string_t					*name, *identity, *known_name;
	wi_number_t					*owner;
	wd_store_state_t			state;
	wi_uinteger_t				i;
	
	owners = wi_mutable_dictionary();
	
	for(i = 0; i < wi_array_count(lines); i++) {
		name		= wd_identities_name_in_line(WI_ARRAY(lines, i));
		identity	= name ? wd_identity_in_line(type, WI_ARRAY(lines, i)) : NULL;
		
		if(!identity)
			continue;
		
		state = wd_store_account_state(type, identity, &known_name);
		
		if(state == WD_STORE_DELETED)
			continue;
		
		owner = wi_dictionary_data_for_key(owners, identity);
		
		if(state == WD_STORE_UNAVAILABLE)
			owner = wi_number_with_integer(WD_IDENTITIES_NO_OWNER);
		else if(!owner || (state == WD_STORE_KNOWN && wi_is_equal(name, known_name) &&
						   wi_number_integer(owner) != WD_IDENTITIES_NO_OWNER &&
						   !wi_is_equal(wd_identities_name_in_line(WI_ARRAY(lines, wi_number_integer(owner))), known_name)))
			owner = wi_number_with_integer(i);
		
		wi_mutable_dictionary_set_data_for_key(owners, owner, identity);
	}
	
	return owners;
}



/* Tells the store what the file contains now. It also keeps a copy of the fields that older versions drop. */
/* What was set for an account on boards, and what it was denied, does not count for a new identity. An older version drops the
   identity of accounts that it changes. Must be called before the store gets the completed contents. */
void wd_identities_warn_about_new(wd_store_type_t type, wi_string_t *contents, wi_string_t *completed_contents) {
	wi_array_t				*lines, *completed_lines;
	wi_mutable_set_t		*identities;
	wi_string_t				*identity, *name;
	wd_store_account_t		account;
	int64_t					login;
	wi_uinteger_t			i;
	
	if(wi_is_equal(contents, completed_contents))
		return;
	
	lines			= wi_string_components_separated_by_string(contents, WI_STR("\n"));
	completed_lines	= wi_string_components_separated_by_string(completed_contents, WI_STR("\n"));
	identities		= wi_mutable_set();
	
	for(i = 0; i < wi_array_count(completed_lines); i++) {
		identity = wd_identity_in_line(type, WI_ARRAY(completed_lines, i));
		
		if(identity)
			wi_mutable_set_add_data(identities, identity);
	}
	
	for(i = 0; i < wi_array_count(completed_lines); i++) {
		if(wi_is_equal(WI_ARRAY(lines, i), WI_ARRAY(completed_lines, i)))
			continue;
		
		name = wd_identities_name_in_line(WI_ARRAY(completed_lines, i));
		
		if(wd_store_lost_account(type, name, NULL, identities, &account, &login) == WD_STORE_DONE) {
			wi_log_warn(WI_STR("The %s \"%@\" has a new identity: If it is still the same one, run \"wired restore-accounts %s%@\" to put back "
							   "the old one, with its rights and its access to boards"),
				(type == WD_STORE_USER) ? "user" : "group", name, (type == WD_STORE_USER) ? "" : "group:", name);
		}
	}
}



void wd_identities_store_contents(wd_store_type_t type, wi_string_t *contents) {
	wi_array_t				*lines;
	wi_string_t				*line, *name, *identity;
	wd_store_account_t		*accounts;
	wi_uinteger_t			i, count = 0;
	
	lines		= wi_string_components_separated_by_string(contents, WI_STR("\n"));
	accounts	= wi_malloc(wi_array_count(lines) * sizeof(wd_store_account_t));
	
	for(i = 0; i < wi_array_count(lines); i++) {
		line		= WI_ARRAY(lines, i);
		name		= wd_identities_name_in_line(line);
		identity	= name ? wd_identity_in_line(type, line) : NULL;
		
		if(identity) {
			accounts[count].identity	= identity;
			accounts[count].name		= name;
			accounts[count].fields		= wd_identity_other_fields(type, line);
			accounts[count].password	= wd_identity_password_in_line(type, line);
			count++;
		}
	}
	
	wd_store_set_accounts(type, accounts, count);
	
	wi_free(accounts);
}
