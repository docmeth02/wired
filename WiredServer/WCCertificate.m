/* $Id$ */

/*
 *  Copyright (c) 2003-2006 Axel Andersson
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


#import "WCCertificate.h"
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>

@interface WCCertificate(Private)

- (NSData *)_certificateDataFromFile:(NSString *)path;
- (void)_readKeyOfCertificate:(SecCertificateRef)certificate;

@end


@implementation WCCertificate(Private)

- (NSData *)_certificateDataFromFile:(NSString *)path {
	NSString	*string;
	NSRange		begin, end;
	
	string	= [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
	
	if(!string)
		return NULL;
	
	begin	= [string rangeOfString:@"-----BEGIN CERTIFICATE-----"];
	end		= [string rangeOfString:@"-----END CERTIFICATE-----"];
	
	if(begin.location == NSNotFound || end.location == NSNotFound || end.location < NSMaxRange(begin))
		return NULL;
	
	string = [string substringWithRange:NSMakeRange(NSMaxRange(begin), end.location - NSMaxRange(begin))];
	
	return [[[NSData alloc] initWithBase64EncodedString:string
												options:NSDataBase64DecodingIgnoreUnknownCharacters] autorelease];
}



- (void)_readKeyOfCertificate:(SecCertificateRef)certificate {
	NSDictionary	*attributes;
	NSString		*type;
	SecKeyRef		key;
	
	key = SecCertificateCopyKey(certificate);
	
	if(!key)
		return;
	
	attributes	= [(NSDictionary *) SecKeyCopyAttributes(key) autorelease];
	type		= [attributes objectForKey:(id) kSecAttrKeyType];
	_keyBits	= [[attributes objectForKey:(id) kSecAttrKeySizeInBits] unsignedIntegerValue];
	_keyType	= [type isEqualToString:(id) kSecAttrKeyTypeRSA] ? @"RSA" : @"EC";
	
	CFRelease(key);
}

@end


@implementation WCCertificate

- (id)initWithContentsOfFile:(NSString *)path {
	NSMutableArray		*bytes;
	NSData				*data;
	SecCertificateRef	certificate = NULL;
	unsigned char		digest[CC_SHA256_DIGEST_LENGTH];
	NSUInteger			i;
	
	self = [super init];
	
	data = [self _certificateDataFromFile:path];
	
	if(data)
		certificate = SecCertificateCreateWithData(NULL, (CFDataRef) data);
	
	if(!certificate) {
		[self release];
		
		return NULL;
	}
	
	_name = (NSString *) SecCertificateCopySubjectSummary(certificate);
	[self _readKeyOfCertificate:certificate];
	CFRelease(certificate);
	
	CC_SHA256([data bytes], (CC_LONG) [data length], digest);
	bytes = [NSMutableArray array];
	
	for(i = 0; i < sizeof(digest); i++)
		[bytes addObject:[NSString stringWithFormat:@"%02X", digest[i]]];
	
	_fingerprint = [[bytes componentsJoinedByString:@":"] retain];
	
	return self;
}



- (void)dealloc {
	[_name release];
	[_fingerprint release];
	
	[super dealloc];
}



#pragma mark -

- (NSString *)name {
	return _name;
}



- (NSString *)keyType {
	return _keyType;
}



- (NSUInteger)keyBits {
	return _keyBits;
}



- (NSString *)fingerprint {
	return _fingerprint;
}

@end
