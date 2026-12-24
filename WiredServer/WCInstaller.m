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


#import "WCInstaller.h"
#import "WCCertificate.h"
#import "WCConfig.h"
#import "WCSettings.h"
#import <grp.h>

#define WCCertificateKeyBits		2048

@interface WCInstaller(Private)

+ (NSString *)_defaultsPath;
+ (BOOL)_createFolders:(NSError **)error;
+ (BOOL)_copyItem:(NSString *)name fromPath:(NSString *)path error:(NSError **)error;
+ (BOOL)_protectItem:(NSString *)name error:(NSError **)error;
+ (BOOL)_installConfigFromPath:(NSString *)path oldPrefix:(NSString *)prefix error:(NSError **)error;

@end


@implementation WCInstaller(Private)

+ (NSString *)_defaultsPath {
	return [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"Defaults"];
}



+ (BOOL)_createFolders:(NSError **)error {
	NSDictionary	*attributes;
	NSString		*path;
	
	attributes = [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions];
	
	for(path in [NSArray arrayWithObjects:WCDataPath(), WCExpandWiredPath(@"etc"), NULL]) {
		if(![[NSFileManager defaultManager] createDirectoryAtPath:path
									  withIntermediateDirectories:YES
													   attributes:attributes
															error:error])
			return NO;
		
		/* The folder may have existed */
		if(![[NSFileManager defaultManager] setAttributes:attributes ofItemAtPath:path error:error])
			return NO;
	}
	
	return YES;
}



+ (BOOL)_copyItem:(NSString *)name fromPath:(NSString *)path error:(NSError **)error {
	NSString	*destination;
	
	destination = WCExpandWiredPath(name);
	
	if([[NSFileManager defaultManager] fileExistsAtPath:destination])
		return YES;
	
	if([[NSFileManager defaultManager] copyItemAtPath:[path stringByAppendingPathComponent:name] toPath:destination error:error])
		return YES;
	
	/* A partial copy would be taken for a complete one the next time */
	[[NSFileManager defaultManager] removeItemAtPath:destination error:NULL];
	
	return NO;
}



+ (BOOL)_protectItem:(NSString *)name error:(NSError **)error {
	NSString	*path;
	
	path = WCExpandWiredPath(name);
	
	if(![[NSFileManager defaultManager] fileExistsAtPath:path])
		return YES;
	
	return [[NSFileManager defaultManager]
		setAttributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0600] forKey:NSFilePosixPermissions]
		 ofItemAtPath:path
				error:error];
}



+ (BOOL)_installConfigFromPath:(NSString *)path oldPrefix:(NSString *)prefix error:(NSError **)error {
	WCConfig		*config;
	NSString		*temp, *key, *value;
	struct group	*group;
	
	temp = WCExpandWiredPath(@"etc/wired.conf.new");
	[[NSFileManager defaultManager] removeItemAtPath:temp error:NULL];
	
	if(![[NSFileManager defaultManager] copyItemAtPath:path toPath:temp error:error])
		return NO;
	
	if(![self _protectItem:@"etc/wired.conf.new" error:error])
		return NO;
	
	config = [[[WCConfig alloc] initWithContentsOfFile:temp error:error] autorelease];
	
	if(!config)
		return NO;
	
	/* The server runs as the user who opened the application */
	group = getgrgid(getgid());
	[config setString:NSUserName() forKey:@"user"];
	[config setString:group ? [NSString stringWithUTF8String:group->gr_name] : [NSString stringWithFormat:@"%u", getgid()]
			   forKey:@"group"];
	
	for(key in [NSArray arrayWithObjects:
		@"banlist", @"banner", @"certificate", @"files", @"groups", @"index", @"news", @"pid", @"status", @"users", NULL]) {
		value = [config stringForKey:key];
		
		if(prefix && [value hasPrefix:[prefix stringByAppendingString:@"/"]])
			[config setString:[value substringFromIndex:[prefix length] + 1] forKey:key];
	}
	
	if(![config save:error])
		return NO;
	
	return [[NSFileManager defaultManager] moveItemAtPath:temp toPath:WCExpandWiredPath(@"etc/wired.conf") error:error];
}

@end


@implementation WCInstaller

+ (BOOL)isInstalled {
	return [[NSFileManager defaultManager] fileExistsAtPath:WCExpandWiredPath(@"etc/wired.conf")];
}



+ (BOOL)hasInstallationAtPath:(NSString *)path {
	return [[NSFileManager defaultManager] fileExistsAtPath:[path stringByAppendingPathComponent:@"etc/wired.conf"]];
}



#pragma mark -

+ (BOOL)installDefaults:(NSError **)error {
	NSString	*name;
	
	if(![self _createFolders:error])
		return NO;
	
	for(name in [NSArray arrayWithObjects:@"banlist", @"files", @"groups", @"news", @"users", NULL]) {
		if(![self _copyItem:name fromPath:[self _defaultsPath] error:error])
			return NO;
	}
	
	for(name in [NSArray arrayWithObjects:@"banlist", @"groups", @"news", @"users", NULL]) {
		if(![self _protectItem:name error:error])
			return NO;
	}
	
	return [self _installConfigFromPath:[[self _defaultsPath] stringByAppendingPathComponent:@"etc/wired.conf"]
							  oldPrefix:NULL
								  error:error];
}



+ (BOOL)importInstallationAtPath:(NSString *)path error:(NSError **)error {
	WCCertificate	*certificate;
	NSArray			*names, *ignoredNames;
	NSString		*name;
	
	names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:path error:error];
	
	if(!names || ![self _createFolders:error])
		return NO;
	
	/* The program itself and what belongs to its last run */
	ignoredNames = [NSArray arrayWithObjects:
		@"etc", @"wired", @"wiredctl", @"wired.log", @"wired.pid", @"wired.status", @".DS_Store", NULL];
	
	for(name in names) {
		if(![ignoredNames containsObject:name] && ![self _copyItem:name fromPath:path error:error])
			return NO;
	}
	
	for(name in [NSArray arrayWithObjects:@"banlist", @"groups", @"news", @"users", NULL]) {
		if(![self _copyItem:name fromPath:[self _defaultsPath] error:error] || ![self _protectItem:name error:error])
			return NO;
	}
	
	/* The server rejects weak keys and creates a new certificate if there is none */
	certificate = [[[WCCertificate alloc] initWithContentsOfFile:
		[path stringByAppendingPathComponent:@"etc/certificate.pem"]] autorelease];
	
	if([certificate keyBits] >= WCCertificateKeyBits) {
		if(![self _copyItem:@"etc/certificate.pem" fromPath:path error:error] ||
		   ![self _protectItem:@"etc/certificate.pem" error:error])
			return NO;
	}
	
	return [self _installConfigFromPath:[path stringByAppendingPathComponent:@"etc/wired.conf"]
							  oldPrefix:path
								  error:error];
}

@end
