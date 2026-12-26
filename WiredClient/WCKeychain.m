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

#import "WCKeychain.h"

@interface WCKeychain(Private)

- (NSMutableDictionary *)_queryForURL:(WIURL *)url;

@end


@implementation WCKeychain(Private)

- (NSMutableDictionary *)_queryForURL:(WIURL *)url {
	NSMutableDictionary		*query;
	
	query = [NSMutableDictionary dictionaryWithObject:(id) kSecClassInternetPassword forKey:(id) kSecClass];
	
	// --- items saved by older versions have a protocol that kSecAttrProtocol can't express, so don't match on it
	[query setObject:[url host] ? [url host] : @"" forKey:(id) kSecAttrServer];
	[query setObject:[url user] ? [url user] : @"" forKey:(id) kSecAttrAccount];
	[query setObject:[url path] ? [url path] : @"" forKey:(id) kSecAttrPath];
	
	if([url port] != WCControlPort)
		[query setObject:[NSNumber numberWithUnsignedInteger:[url port]] forKey:(id) kSecAttrPort];
	
	return query;
}

@end


@implementation WCKeychain

+ (WCKeychain *)keychain {
	static WCKeychain	*sharedKeychain;

	if(!sharedKeychain)
		sharedKeychain = [[self alloc] init];

	return sharedKeychain;
}



#pragma mark -

- (NSString *)passwordForBookmark:(NSDictionary *)bookmark {
	WIURL	*url;
	
	url = [WIURL URLWithScheme:@"wired" hostpair:[bookmark objectForKey:WCBookmarksAddress]];
	[url setUser:[bookmark objectForKey:WCBookmarksLogin]];
	[url setPath:[bookmark objectForKey:WCBookmarksIdentifier]];
	
	return [self passwordForURL:url];
}



- (void)setPassword:(NSString *)password forBookmark:(NSDictionary *)bookmark {
	WIURL	*url;
	
	url = [WIURL URLWithScheme:@"wired" hostpair:[bookmark objectForKey:WCBookmarksAddress]];
	[url setUser:[bookmark objectForKey:WCBookmarksLogin]];
	[url setPath:[bookmark objectForKey:WCBookmarksIdentifier]];
	
	[self setPassword:password forURL:url];
}



- (void)deletePasswordForBookmark:(NSDictionary *)bookmark {
	WIURL	*url;
	
	url = [WIURL URLWithScheme:@"wired" hostpair:[bookmark objectForKey:WCBookmarksAddress]];
	[url setUser:[bookmark objectForKey:WCBookmarksLogin]];
	[url setPath:[bookmark objectForKey:WCBookmarksIdentifier]];
	
	[self deletePasswordForURL:url];
}



#pragma mark -

- (NSString *)passwordForURL:(WIURL *)url {
	NSMutableDictionary		*query;
	NSData					*data = NULL;
	OSStatus				err;
	
	query = [self _queryForURL:url];
	[query setObject:[NSNumber numberWithBool:YES] forKey:(id) kSecReturnData];
	
	err = SecItemCopyMatching((CFDictionaryRef) query, (CFTypeRef *) &data);
	
	if(err != errSecSuccess)
		return NULL;
	
	[data autorelease];

	return [NSString stringWithData:data encoding:NSUTF8StringEncoding];
}



- (void)setPassword:(NSString *)password forURL:(WIURL *)url {
	NSMutableDictionary		*query;
	NSData					*data;
	OSStatus				err;

	query	= [self _queryForURL:url];
	data	= [password dataUsingEncoding:NSUTF8StringEncoding];
	err		= SecItemUpdate((CFDictionaryRef) query, (CFDictionaryRef) [NSDictionary dictionaryWithObject:data forKey:(id) kSecValueData]);
	
	if(err == errSecItemNotFound) {
		[query setObject:data forKey:(id) kSecValueData];
		
		err = SecItemAdd((CFDictionaryRef) query, NULL);
	}
	
	if(err != errSecSuccess)
		NSLog(@"*** -[%@ %@]: %@", [self class], NSStringFromSelector(_cmd), [NSError errorWithDomain:NSOSStatusErrorDomain code:err userInfo:NULL]);
}



- (void)deletePasswordForURL:(WIURL *)url {
	OSStatus	err;

	err = SecItemDelete((CFDictionaryRef) [self _queryForURL:url]);

	if(err != errSecSuccess && err != errSecItemNotFound)
		NSLog(@"*** -[%@ %@]: %@", [self class], NSStringFromSelector(_cmd), [NSError errorWithDomain:NSOSStatusErrorDomain code:err userInfo:NULL]);
}

@end
