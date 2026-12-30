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
#import "WCAccounts.h"
#import "WCCertificate.h"
#import "WCConfig.h"
#import "WCError.h"
#import "WCSettings.h"
#import <sys/param.h>
#import <grp.h>

#define WCCertificateKeyBits		2048

@interface WCInstaller(Private)

+ (NSString *)_newPath;
+ (BOOL)_createFolders:(NSError **)error;
+ (BOOL)_copyItemAtPath:(NSString *)path toName:(NSString *)name error:(NSError **)error;
+ (BOOL)_protectItem:(NSString *)name error:(NSError **)error;
+ (BOOL)_copyDefaults:(NSError **)error;
+ (BOOL)_createEmptyGroups:(NSError **)error;
+ (WCConfig *)_configFromPath:(NSString *)path error:(NSError **)error;
+ (BOOL)_importFilesOfConfig:(WCConfig *)config fromPath:(NSString *)path error:(NSError **)error;
+ (BOOL)_importFromPath:(NSString *)path error:(NSError **)error;
+ (BOOL)_finish:(NSError **)error;

@end


@implementation WCInstaller(Private)

/* Everything is prepared here and then renamed, so that an incomplete data folder never exists */
+ (NSString *)_newPath {
	return [WCDataPath() stringByAppendingPathExtension:@"new"];
}



+ (BOOL)_createFolders:(NSError **)error {
	NSFileManager	*manager;
	
	manager = [NSFileManager defaultManager];
	
	/* From an attempt that was interrupted */
	if([manager fileExistsAtPath:[self _newPath]] && ![manager removeItemAtPath:[self _newPath] error:error])
		return NO;
	
	if(![manager createDirectoryAtPath:[WCDataPath() stringByDeletingLastPathComponent]
		   withIntermediateDirectories:YES
							attributes:NULL
								 error:error])
		return NO;
	
	return [manager createDirectoryAtPath:[[self _newPath] stringByAppendingPathComponent:@"etc"]
			  withIntermediateDirectories:YES
							   attributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions]
									error:error] &&
		   [manager setAttributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions]
					 ofItemAtPath:[self _newPath]
							error:error];
}



+ (BOOL)_copyItemAtPath:(NSString *)path toName:(NSString *)name error:(NSError **)error {
	NSString	*destination;
	
	destination = [[self _newPath] stringByAppendingPathComponent:name];
	
	if([[NSFileManager defaultManager] fileExistsAtPath:destination])
		return YES;
	
	return [[NSFileManager defaultManager] copyItemAtPath:path toPath:destination error:error];
}



+ (BOOL)_protectItem:(NSString *)name error:(NSError **)error {
	return [[NSFileManager defaultManager]
		setAttributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0600] forKey:NSFilePosixPermissions]
		 ofItemAtPath:[[self _newPath] stringByAppendingPathComponent:name]
				error:error];
}



+ (BOOL)_copyDefaults:(NSError **)error {
	NSString	*name;
	
	for(name in [NSArray arrayWithObjects:@"files", @"banlist", @"groups", @"news", @"users", NULL]) {
		if(![self _copyItemAtPath:[self pathOfDefault:name] toName:name error:error])
			return NO;
		
		if(![name isEqualToString:@"files"] && ![self _protectItem:name error:error])
			return NO;
	}
	
	return YES;
}



/* An existing server only gets the groups that it has */
+ (BOOL)_createEmptyGroups:(NSError **)error {
	WCAccounts	*groups;
	WCAccount	*group;
	NSString	*path;
	
	path = [[self _newPath] stringByAppendingPathComponent:@"groups"];
	
	if([[NSFileManager defaultManager] fileExistsAtPath:path])
		return YES;
	
	if(![self _copyItemAtPath:[self pathOfDefault:@"groups"] toName:@"groups" error:error])
		return NO;
	
	groups = [[[WCAccounts alloc] initWithContentsOfFile:path type:WCAccountGroup error:error] autorelease];
	
	for(group in [NSArray arrayWithArray:[groups accounts]])
		[groups deleteAccount:group];
	
	return [groups save:error];
}



+ (WCConfig *)_configFromPath:(NSString *)path error:(NSError **)error {
	WCConfig	*config;
	
	if(![self _copyItemAtPath:[path stringByAppendingPathComponent:@"etc/wired.conf"] toName:@"etc/wired.conf" error:error] ||
	   ![self _protectItem:@"etc/wired.conf" error:error])
		return NULL;
	
	config = [[[WCConfig alloc] initWithContentsOfFile:[[self _newPath] stringByAppendingPathComponent:@"etc/wired.conf"]
												 error:error] autorelease];
	
	[self setUserOfConfig:config];
	
	return config;
}



/* The old configuration may name files anywhere; the new one must not use, let alone change, the originals */
+ (BOOL)_importFilesOfConfig:(WCConfig *)config fromPath:(NSString *)path error:(NSError **)error {
	NSDictionary	*names;
	NSString		*key, *name, *value, *source, *folder;
	WCCertificate	*certificate;
	
	names = [NSDictionary dictionaryWithObjectsAndKeys:
		@"banlist",				@"banlist",
		@"etc/certificate.pem",	@"certificate",
		@"groups",				@"groups",
		@"news",				@"news",
		@"users",				@"users",
		NULL];
	
	for(key in [NSArray arrayWithObjects:@"banlist", @"certificate", @"groups", @"news", @"users", @"banner", NULL]) {
		value	= [config stringForKey:key];
		name	= [names objectForKey:key];
		
		if(!name)
			name = [value lastPathComponent];
		
		if([value length] == 0)
			continue;
		
		source = [value hasPrefix:@"/"] ? value : [path stringByAppendingPathComponent:value];
		[config setString:name forKey:key];
		
		if(![[NSFileManager defaultManager] fileExistsAtPath:source]) {
			folder = [self missingFolderOfPath:source outsideFolder:path];
			
			if(!folder)
				continue;
			
			if(error) {
				*error = WCErrorWithDescription(
					[NSString stringWithFormat:NSLocalizedString(@"The folder \"%@\" is missing or empty", @"Import error (path)"), folder],
					NSLocalizedString(@"The existing server has files there, so nothing was imported. If the folder is on a volume that is not connected, connect it and open the application again.", @"Import error description"));
			}
			
			return NO;
		}
		
		/* The server rejects weak keys and creates a new certificate if there is none */
		if([key isEqualToString:@"certificate"]) {
			certificate = [[[WCCertificate alloc] initWithContentsOfFile:source] autorelease];
			
			if([certificate keyBits] < WCCertificateKeyBits)
				continue;
		}
		
		if(![self _copyItemAtPath:[source stringByResolvingSymlinksInPath] toName:name error:error] || ![self _protectItem:name error:error])
			return NO;
	}
	
	/* The server creates these itself */
	for(key in [NSArray arrayWithObjects:@"database", @"index", @"pid", @"status", NULL])
		[config setString:[[config stringForKey:key] lastPathComponent] forKey:key];
	
	value = [config stringForKey:@"files"];
	
	if([value hasPrefix:[path stringByAppendingString:@"/"]])
		[config setString:[value substringFromIndex:[path length] + 1] forKey:@"files"];
	
	return YES;
}



+ (BOOL)_importFromPath:(NSString *)path error:(NSError **)error {
	WCConfig	*config;
	NSArray		*names, *ignoredNames;
	NSString	*name;
	
	names	= [[NSFileManager defaultManager] contentsOfDirectoryAtPath:path error:error];
	config	= names ? [self _configFromPath:path error:error] : NULL;
	
	if(!config || ![self _importFilesOfConfig:config fromPath:path error:error] || ![config save:error])
		return NO;
	
	/* The program itself and what belongs to its last run */
	ignoredNames = [NSArray arrayWithObjects:
		@"etc", @"wired", @"wiredctl", @"wired.log", @"wired.pid", @"wired.status", @".DS_Store", NULL];
	
	for(name in names) {
		if(![ignoredNames containsObject:name] &&
		   ![self _copyItemAtPath:[path stringByAppendingPathComponent:name] toName:name error:error])
			return NO;
	}
	
	return YES;
}



+ (BOOL)_finish:(NSError **)error {
	NSFileManager	*manager;
	NSString		*path;
	NSUInteger		i;
	
	manager = [NSFileManager defaultManager];
	
	/* Without a configuration it is not a usable data folder, but it may hold something of the user */
	if([manager fileExistsAtPath:WCDataPath()]) {
		path = [WCDataPath() stringByAppendingPathExtension:@"old"];
		
		for(i = 2; [manager fileExistsAtPath:path]; i++)
			path = [WCDataPath() stringByAppendingFormat:@".old %lu", (unsigned long) i];
		
		if(![manager moveItemAtPath:WCDataPath() toPath:path error:error])
			return NO;
	}
	
	return [manager moveItemAtPath:[self _newPath] toPath:WCDataPath() error:error];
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

/* The folder without which nobody knows whether this file exists, or NULL. A volume may not be connected, and can leave an empty
   folder where it is mounted. */
+ (NSString *)missingFolderOfPath:(NSString *)path outsideFolder:(NSString *)folder {
	NSFileManager	*manager;
	NSArray			*names;
	NSString		*name, *parent, *target;
	int				i;
	
	manager = [NSFileManager defaultManager];
	
	/* One that leads nowhere is not resolved otherwise */
	for(i = 0; i < MAXSYMLINKS && (target = [manager destinationOfSymbolicLinkAtPath:path error:NULL]); i++)
		path = [target hasPrefix:@"/"] ? target : [[path stringByDeletingLastPathComponent] stringByAppendingPathComponent:target];
	
	parent = [[path stringByDeletingLastPathComponent] stringByResolvingSymlinksInPath];
	
	if(![manager fileExistsAtPath:parent])
		return parent;
	
	folder	= [folder stringByResolvingSymlinksInPath];
	names	= [manager contentsOfDirectoryAtPath:parent error:NULL];
	
	if(!names || [manager fileExistsAtPath:path] || [parent isEqualToString:folder] || [parent hasPrefix:[folder stringByAppendingString:@"/"]])
		return NULL;
	
	for(name in names) {
		if(![name hasPrefix:@"."])
			return NULL;
	}
	
	return parent;
}



/* A file of a new server */
+ (NSString *)pathOfDefault:(NSString *)name {
	return [[[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"Defaults"] stringByAppendingPathComponent:name];
}



/* The server runs as the user who opened the application */
+ (void)setUserOfConfig:(WCConfig *)config {
	struct group	*group;
	
	group = getgrgid(getgid());
	[config setString:NSUserName() forKey:@"user"];
	[config setString:group ? [NSString stringWithUTF8String:group->gr_name] : [NSString stringWithFormat:@"%u", getgid()]
			   forKey:@"group"];
}



+ (WCAccounts *)defaultGroups:(NSError **)error {
	return [[[WCAccounts alloc] initWithContentsOfFile:[self pathOfDefault:@"groups"]
												  type:WCAccountGroup
												 error:error] autorelease];
}



+ (BOOL)installDefaults:(NSError **)error {
	WCConfig	*config;
	
	if(![self _createFolders:error])
		return NO;
	
	config = [self _configFromPath:[self pathOfDefault:@""] error:error];
	
	if(config && [config save:error] && [self _copyDefaults:error] && [self _finish:error])
		return YES;
	
	[[NSFileManager defaultManager] removeItemAtPath:[self _newPath] error:NULL];
	
	return NO;
}



+ (BOOL)importInstallationAtPath:(NSString *)path error:(NSError **)error {
	if(![self _createFolders:error])
		return NO;
	
	if([self _importFromPath:path error:error] && [self _createEmptyGroups:error] && [self _copyDefaults:error] && [self _finish:error])
		return YES;
	
	[[NSFileManager defaultManager] removeItemAtPath:[self _newPath] error:NULL];
	
	return NO;
}

@end
