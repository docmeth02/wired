/* $Id$ */

/*
 *  Copyright (c) 2003-2006 Axel Andersson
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

#import "WCAccounts.h"
#import "WCError.h"
#import <CommonCrypto/CommonKeyDerivation.h>
#import <WiredFoundation/WiredFoundation.h>

#define WCAccountFields				26

/* The format of wired/wired/passwords.c */
#define WCPasswordPrefix			@"$pbkdf2-sha256$i="
#define WCPasswordIterations		600000
#define WCPasswordSaltSize			16
#define WCPasswordHashSize			32

@interface WCAccount(Private)

- (NSMutableArray *)_fieldsFromRecord:(NSString *)record;
- (NSString *)_recordFromFields:(NSArray *)fields;

- (void)_setString:(NSString *)string atIndex:(NSUInteger)index;
- (void)_setBool:(BOOL)value atIndex:(NSUInteger)index;
- (BOOL)_boolAtIndex:(NSUInteger)index;
- (void)_setInt:(int)value atIndex:(NSUInteger)index;
- (int)_intAtIndex:(NSUInteger)index;

- (NSString *)_hashOfPassword:(NSString *)password;

- (NSString *)_savedName;
- (void)_setSaved:(BOOL)saved;

@end


@implementation WCAccount(Private)

- (NSMutableArray *)_fieldsFromRecord:(NSString *)record {
	NSMutableArray		*fields;
	
	fields = [NSMutableArray arrayWithArray:[record componentsSeparatedByString:@":"]];
	
	/* Groups have no password and group */
	if(_type == WCAccountGroup) {
		[fields insertObject:@"" atIndex:1];
		[fields insertObject:@"" atIndex:1];
	}
	
	/* Old records can be shorter; additional fields are kept */
	while([fields count] < WCAccountFields)
		[fields addObject:([fields count] < 3) ? @"" : @"0"];
	
	return fields;
}



- (NSString *)_recordFromFields:(NSArray *)fields {
	NSMutableArray		*array;
	
	array = [NSMutableArray arrayWithArray:fields];
	
	if(_type == WCAccountGroup)
		[array removeObjectsInRange:NSMakeRange(1, 2)];
	
	return [array componentsJoinedByString:@":"];
}



#pragma mark -

- (void)_setString:(NSString *)string atIndex:(NSUInteger)index {
	NSMutableCharacterSet	*set;
	
	/* Characters that separate fields and records */
	set = [[[NSCharacterSet newlineCharacterSet] mutableCopy] autorelease];
	[set addCharactersInString:@":"];
	
	[_fields replaceObjectAtIndex:index withObject:
		[[string componentsSeparatedByCharactersInSet:set] componentsJoinedByString:@""]];
}



- (void)_setBool:(BOOL)value atIndex:(NSUInteger)index {
	if(value != [self _boolAtIndex:index])
		[_fields replaceObjectAtIndex:index withObject:value ? @"1" : @"0"];
}



- (BOOL)_boolAtIndex:(NSUInteger)index {
	NSString	*string;
	
	string = [_fields objectAtIndex:index];
	
	return ([string caseInsensitiveCompare:@"yes"] == NSOrderedSame || [string intValue] > 0);
}



- (void)_setInt:(int)value atIndex:(NSUInteger)index {
	if(value != [self _intAtIndex:index])
		[_fields replaceObjectAtIndex:index withObject:[NSString stringWithFormat:@"%d", value]];
}



- (int)_intAtIndex:(NSUInteger)index {
	return [[_fields objectAtIndex:index] intValue];
}



#pragma mark -

/* Clients send the SHA-1 digest, which is as good as the password, so the file holds a slow, salted hash of it */
- (NSString *)_hashOfPassword:(NSString *)password {
	NSMutableData	*salt, *hash;
	const char		*token;
	
	token	= [[password SHA1] UTF8String];
	salt	= [NSMutableData dataWithLength:WCPasswordSaltSize];
	hash	= [NSMutableData dataWithLength:WCPasswordHashSize];
	
	arc4random_buf([salt mutableBytes], [salt length]);
	CCKeyDerivationPBKDF(kCCPBKDF2, token, strlen(token), [salt bytes], [salt length],
						 kCCPRFHmacAlgSHA256, WCPasswordIterations, [hash mutableBytes], [hash length]);
	
	return [NSString stringWithFormat:@"%@%d$%@$%@",
		WCPasswordPrefix,
		WCPasswordIterations,
		[salt base64EncodedStringWithOptions:0],
		[hash base64EncodedStringWithOptions:0]];
}



#pragma mark -

- (NSString *)_savedName {
	return [_savedFields objectAtIndex:0];
}



- (void)_setSaved:(BOOL)saved {
	[_savedFields release];
	_savedFields = saved ? [_fields copy] : NULL;
}

@end


@implementation WCAccount

- (id)initWithRecord:(NSString *)record type:(WCAccountType)type {
	self = [super init];
	
	_type = type;
	_fields = [[self _fieldsFromRecord:record] retain];
	
	return self;
}



- (id)initWithName:(NSString *)name type:(WCAccountType)type {
	self = [self initWithRecord:@"" type:type];
	
	[self setName:name];
	[self setGetUserInfo:YES];
	[self setPostNews:YES];
	[self setDownload:YES];
	[self setUpload:YES];
	
	return self;
}



- (void)dealloc {
	[_fields release];
	[_savedFields release];

	[super dealloc];
}



#pragma mark -

- (NSString *)description {
	return [NSString stringWithFormat:@"<%@ %p>{name = %@}", [self className], self, [self name]];
}



#pragma mark -

- (BOOL)isChanged {
	return ![_fields isEqualToArray:_savedFields];
}



- (NSString *)record {
	return [self _recordFromFields:_fields];
}



- (NSString *)recordByApplyingChangesToRecord:(NSString *)record {
	NSMutableArray		*fields;
	NSUInteger			i;
	
	fields = [self _fieldsFromRecord:record];
	
	for(i = 0; i < [_savedFields count]; i++) {
		if(![[_fields objectAtIndex:i] isEqualToString:[_savedFields objectAtIndex:i]])
			[fields replaceObjectAtIndex:i withObject:[_fields objectAtIndex:i]];
	}
	
	return [self _recordFromFields:fields];
}



#pragma mark -

- (void)setType:(WCAccountType)type {
	_type = type;
}



- (WCAccountType)type {
	return _type;
}



- (void)setName:(NSString *)name {
	/* Would turn the record into a comment */
	while([name hasPrefix:@"#"])
		name = [name substringFromIndex:1];
	
	[self _setString:name atIndex:0];
}



- (NSString *)name {
	return [_fields objectAtIndex:0];
}



- (void)setPassword:(NSString *)password {
	[self _setString:([password length] > 0) ? [self _hashOfPassword:password] : @"" atIndex:1];
}



- (NSString *)password {
	return [_fields objectAtIndex:1];
}



- (BOOL)hasPassword {
	return ([[self password] length] > 0 && [[self password] caseInsensitiveCompare:[@"" SHA1]] != NSOrderedSame);
}



- (void)setGroup:(NSString *)group {
	[self _setString:group atIndex:2];
}



- (NSString *)group {
	return [_fields objectAtIndex:2];
}



- (void)setGetUserInfo:(BOOL)value {
	[self _setBool:value atIndex:3];
}



- (BOOL)getUserInfo {
	return [self _boolAtIndex:3];
}



- (void)setBroadcast:(BOOL)value {
	[self _setBool:value atIndex:4];
}



- (BOOL)broadcast {
	return [self _boolAtIndex:4];
}



- (void)setPostNews:(BOOL)value {
	[self _setBool:value atIndex:5];
}



- (BOOL)postNews {
	return [self _boolAtIndex:5];
}



- (void)setClearNews:(BOOL)value {
	[self _setBool:value atIndex:6];
}



- (BOOL)clearNews {
	return [self _boolAtIndex:6];
}



- (void)setDownload:(BOOL)value {
	[self _setBool:value atIndex:7];
}



- (BOOL)download {
	return [self _boolAtIndex:7];
}



- (void)setUpload:(BOOL)value {
	[self _setBool:value atIndex:8];
}



- (BOOL)upload {
	return [self _boolAtIndex:8];
}



- (void)setUploadAnywhere:(BOOL)value {
	[self _setBool:value atIndex:9];
}



- (BOOL)uploadAnywhere {
	return [self _boolAtIndex:9];
}



- (void)setCreateFolders:(BOOL)value {
	[self _setBool:value atIndex:10];
}



- (BOOL)createFolders {
	return [self _boolAtIndex:10];
}



- (void)setMoveFiles:(BOOL)value {
	[self _setBool:value atIndex:11];
}



- (BOOL)moveFiles {
	return [self _boolAtIndex:11];
}



- (void)setDeleteFiles:(BOOL)value {
	[self _setBool:value atIndex:12];
}



- (BOOL)deleteFiles {
	return [self _boolAtIndex:12];
}



- (void)setViewDropBoxes:(BOOL)value {
	[self _setBool:value atIndex:13];
}



- (BOOL)viewDropBoxes {
	return [self _boolAtIndex:13];
}



- (void)setCreateAccounts:(BOOL)value {
	[self _setBool:value atIndex:14];
}



- (BOOL)createAccounts {
	return [self _boolAtIndex:14];
}



- (void)setEditAccounts:(BOOL)value {
	[self _setBool:value atIndex:15];
}



- (BOOL)editAccounts {
	return [self _boolAtIndex:15];
}



- (void)setDeleteAccounts:(BOOL)value {
	[self _setBool:value atIndex:16];
}



- (BOOL)deleteAccounts {
	return [self _boolAtIndex:16];
}



- (void)setElevatePrivileges:(BOOL)value {
	[self _setBool:value atIndex:17];
}



- (BOOL)elevatePrivileges {
	return [self _boolAtIndex:17];
}



- (void)setKickUsers:(BOOL)value {
	[self _setBool:value atIndex:18];
}



- (BOOL)kickUsers {
	return [self _boolAtIndex:18];
}



- (void)setBanUsers:(BOOL)value {
	[self _setBool:value atIndex:19];
}



- (BOOL)banUsers {
	return [self _boolAtIndex:19];
}



- (void)setCannotBeKicked:(BOOL)value {
	[self _setBool:value atIndex:20];
}



- (BOOL)cannotBeKicked {
	return [self _boolAtIndex:20];
}



- (void)setDownloadSpeed:(int)value {
	[self _setInt:value atIndex:21];
}



- (int)downloadSpeed {
	return [self _intAtIndex:21];
}



- (void)setUploadSpeed:(int)value {
	[self _setInt:value atIndex:22];
}



- (int)uploadSpeed {
	return [self _intAtIndex:22];
}



- (void)setDownloads:(int)value {
	[self _setInt:value atIndex:23];
}



- (int)downloads {
	return [self _intAtIndex:23];
}



- (void)setUploads:(int)value {
	[self _setInt:value atIndex:24];
}



- (int)uploads {
	return [self _intAtIndex:24];
}



- (void)setSetTopic:(BOOL)value {
	[self _setBool:value atIndex:25];
}



- (BOOL)setTopic {
	return [self _boolAtIndex:25];
}



/* The server uses the same rule to refuse such accounts without a password */
- (BOOL)canAdministerServer {
	return ([self createAccounts] || [self editAccounts] || [self deleteAccounts] ||
			[self elevatePrivileges] || [self kickUsers] || [self banUsers]);
}



#pragma mark -

- (NSComparisonResult)compareName:(WCAccount *)other {
	return [[self name] compare:[other name] options:NSCaseInsensitiveSearch | NSNumericSearch];
}

@end



@interface WCAccounts(Private)

- (NSString *)_nameOfLine:(NSString *)line;
- (NSString *)_duplicateNameInLines:(NSArray *)lines;
- (void)_readAccounts;

@end


@implementation WCAccounts(Private)

- (NSString *)_nameOfLine:(NSString *)line {
	if([line length] == 0 || [line hasPrefix:@"#"])
		return NULL;
	
	return [[line componentsSeparatedByString:@":"] objectAtIndex:0];
}



/* The server only uses the first of two accounts with the same name, so none may be added next to one that another
   program has written. Duplicates that were in the file before are none of our business. */
- (NSString *)_duplicateNameInLines:(NSArray *)lines {
	NSCountedSet	*names;
	NSString		*line, *name;
	WCAccount		*account;
	
	names = [NSCountedSet set];
	
	for(line in lines) {
		name = [self _nameOfLine:line];
		
		if(name)
			[names addObject:name];
	}
	
	for(account in _accounts) {
		if(![[account name] isEqualToString:[account _savedName]] && [names countForObject:[account name]] > 1)
			return [account name];
	}
	
	return NULL;
}



- (void)_readAccounts {
	NSString		*line;
	WCAccount		*account;
	
	for(line in [self lines]) {
		if(![self _nameOfLine:line])
			continue;
		
		account = [[WCAccount alloc] initWithRecord:line type:_type];
		[account _setSaved:YES];
		[_accounts addObject:account];
		[account release];
	}
}

@end


@implementation WCAccounts

- (id)initWithContentsOfFile:(NSString *)path type:(WCAccountType)type error:(NSError **)error {
	self = [super initWithContentsOfFile:path error:error];
	
	if(self) {
		_accounts		= [[NSMutableArray alloc] init];
		_deletedNames	= [[NSMutableSet alloc] init];
		_type			= type;
		
		[self _readAccounts];
	}
	
	return self;
}



- (void)dealloc {
	[_accounts release];
	[_deletedNames release];
	
	[super dealloc];
}



#pragma mark -

- (void)addAccount:(WCAccount *)account {
	[_accounts addObject:account];
}



- (void)deleteAccount:(WCAccount *)account {
	if(![_accounts containsObject:account])
		return;
	
	if([account _savedName])
		[_deletedNames addObject:[account _savedName]];
	
	[account _setSaved:NO];
	[_accounts removeObject:account];
}



#pragma mark -

- (NSArray *)accounts {
	return _accounts;
}



- (WCAccount *)accountWithName:(NSString *)name {
	WCAccount		*account;
	
	for(account in _accounts) {
		if([[account name] isEqualToString:name])
			return account;
	}
	
	return NULL;
}



- (WCAccount *)administratorWithoutPasswordInGroups:(WCAccounts *)groups {
	WCAccount		*account, *group;
	
	for(account in _accounts) {
		group = ([[account group] length] > 0) ? [groups accountWithName:[account group]] : NULL;
		
		if(![account hasPassword] && [(group ? group : account) canAdministerServer])
			return account;
	}
	
	return NULL;
}



#pragma mark -

/* Two accounts with one name could not be told apart in the file */
- (BOOL)renameAccount:(WCAccount *)account toName:(NSString *)name {
	NSString		*oldName;
	WCAccount		*other;
	
	oldName = [[[account name] retain] autorelease];
	[account setName:name];
	
	for(other in _accounts) {
		if(other != account && [[other name] isEqualToString:[account name]])
			break;
	}
	
	if(!other && [[account name] length] > 0)
		return YES;
	
	[account setName:oldName];
	
	return NO;
}



- (void)replaceGroup:(NSString *)group withGroup:(NSString *)newGroup {
	WCAccount		*account;
	
	for(account in _accounts) {
		if([[account group] isEqualToString:group])
			[account setGroup:newGroup];
	}
}



#pragma mark -

- (BOOL)isChanged {
	WCAccount		*account;
	
	for(account in _accounts) {
		if([account isChanged])
			return YES;
	}
	
	return ([_deletedNames count] > 0);
}



- (NSArray *)linesByApplyingChangesToLines:(NSArray *)lines error:(NSError **)error {
	NSMutableDictionary		*changes;
	NSMutableArray			*result, *newRecords;
	NSString				*line, *name;
	WCAccount				*account;
	
	changes		= [NSMutableDictionary dictionary];
	newRecords	= [NSMutableArray array];
	result		= [NSMutableArray array];
	
	for(account in _accounts) {
		if(![account _savedName])
			[newRecords addObject:[account record]];
		else if([account isChanged])
			[changes setObject:account forKey:[account _savedName]];
	}
	
	for(line in lines) {
		name = [self _nameOfLine:line];
		
		if(name && [_deletedNames containsObject:name])
			continue;
		
		account = name ? [changes objectForKey:name] : NULL;
		
		if(account) {
			line = [account recordByApplyingChangesToRecord:line];
			[changes removeObjectForKey:name];
		}
		
		[result addObject:line];
	}
	
	/* What another program has deleted but was changed here is still wanted */
	for(name in [[changes allKeys] sortedArrayUsingSelector:@selector(compare:)])
		[result addObject:[[changes objectForKey:name] record]];
	
	[result addObjectsFromArray:newRecords];
	
	name = [self _duplicateNameInLines:result];
	
	if(name) {
		if(error) {
			*error = WCErrorWithDescription([NSString stringWithFormat:
				NSLocalizedString(@"The name \"%@\" is already in use", @"Account error (name)"), name],
				(_type == WCAccountGroup)
					? NSLocalizedString(@"Another program has added a group with this name. Nothing was saved. Choose another name for yours and save again.", @"Account error description")
					: NSLocalizedString(@"Another program has added a user with this name. Nothing was saved. Choose another name for yours and save again.", @"Account error description"));
		}
		
		return NULL;
	}
	
	return result;
}



- (void)didSave {
	WCAccount		*account;
	
	[_deletedNames removeAllObjects];
	
	for(account in _accounts)
		[account _setSaved:YES];
}

@end
