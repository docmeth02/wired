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
#import "rightrules.h"
#import <WiredFoundation/WiredFoundation.h>

#define WCAccountFields				26

/* What comes after the folder has a name, see wired/wired/identities.c */
#define WCAccountNamedFields		27
#define WCAccountIdentityKey		@"id="
#define WCAccountRightsKey			@"rights="

/* The format of wired/wired/passwords.c */
#define WCPasswordPrefix			@"$pbkdf2-sha256$i="
#define WCPasswordIterations		600000
#define WCPasswordSaltSize			16
#define WCPasswordHashSize			32

@interface WCAccount(Private)

- (NSMutableArray *)_fieldsFromRecord:(NSString *)record;
- (NSString *)_recordFromFields:(NSArray *)fields;
- (NSString *)_field:(NSString *)key inFields:(NSArray *)fields;
- (NSString *)_identityInFields:(NSArray *)fields;
- (NSArray *)_fieldsWithoutIdentity;

- (NSString *)_rightsInFields:(NSArray *)fields;
- (void)_setRights:(NSString *)rights inFields:(NSMutableArray *)fields;
- (WCRightSetting)_settingOfRight:(NSString *)right inFields:(NSArray *)fields;
- (void)_setSetting:(WCRightSetting)setting ofRight:(NSString *)right inFields:(NSMutableArray *)fields;

- (void)_setString:(NSString *)string atIndex:(NSUInteger)index;
- (void)_setBool:(BOOL)value atIndex:(NSUInteger)index;
- (BOOL)_boolAtIndex:(NSUInteger)index;
- (void)_setInt:(int)value atIndex:(NSUInteger)index;
- (int)_intAtIndex:(NSUInteger)index;

- (NSString *)_hashOfPassword:(NSString *)password;

- (NSString *)_savedName;
- (NSString *)_savedIdentity;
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



- (NSString *)_field:(NSString *)key inFields:(NSArray *)fields {
	NSUInteger		i;
	
	for(i = WCAccountNamedFields; i < [fields count]; i++) {
		if([[fields objectAtIndex:i] hasPrefix:key])
			return [fields objectAtIndex:i];
	}
	
	return NULL;
}



/* The server gives one to each account. It tells apart those that had the same name one after another. */
- (NSString *)_identityInFields:(NSArray *)fields {
	return [self _field:WCAccountIdentityKey inFields:fields];
}



- (NSArray *)_fieldsWithoutIdentity {
	NSMutableArray		*fields;
	NSString			*identity;
	NSUInteger			i;
	
	fields = [NSMutableArray arrayWithArray:_fields];
	
	while((identity = [self _identityInFields:fields])) {
		i = [fields indexOfObject:identity inRange:NSMakeRange(WCAccountNamedFields, [fields count] - WCAccountNamedFields)];
		[fields removeObjectAtIndex:i];
	}
	
	return fields;
}



#pragma mark -

/* Those that are set, as "name=1" and "name=0" with spaces between */
- (NSString *)_rightsInFields:(NSArray *)fields {
	NSString	*field;
	
	field = [self _field:WCAccountRightsKey inFields:fields];
	
	return field ? [field substringFromIndex:[WCAccountRightsKey length]] : @"";
}



/* The field stays without a right, so that those behind it keep their place */
- (void)_setRights:(NSString *)rights inFields:(NSMutableArray *)fields {
	NSString		*field, *newField;
	NSUInteger		index;
	
	field		= [self _field:WCAccountRightsKey inFields:fields];
	newField	= [WCAccountRightsKey stringByAppendingString:rights];
	
	if(field) {
		index = [fields indexOfObject:field inRange:NSMakeRange(WCAccountNamedFields, [fields count] - WCAccountNamedFields)];
		[fields replaceObjectAtIndex:index withObject:newField];
	} else {
		while([fields count] < WCAccountNamedFields)
			[fields addObject:@""];
		
		[fields addObject:newField];
	}
}



- (WCRightSetting)_settingOfRight:(NSString *)right inFields:(NSArray *)fields {
	return (WCRightSetting) wd_right_setting([[self _rightsInFields:fields] UTF8String], [right UTF8String]);
}



- (void)_setSetting:(WCRightSetting)setting ofRight:(NSString *)right inFields:(NSMutableArray *)fields {
	char		*rights;
	
	if(setting == [self _settingOfRight:right inFields:fields])
		return;
	
	rights = wd_right_settings_by_setting([[self _rightsInFields:fields] UTF8String], [right UTF8String], (wd_right_setting_t) setting);
	[self _setRights:[NSString stringWithUTF8String:rights] inFields:fields];
	free(rights);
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



- (NSString *)_savedIdentity {
	return [self _identityInFields:_savedFields];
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
	_identityType = type;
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



/* A user that becomes a group, or the reverse, is another account, for which the server chooses the identity */
- (NSString *)record {
	return [self _recordFromFields:(_type == _identityType) ? _fields : [self _fieldsWithoutIdentity]];
}



- (NSString *)recordByApplyingChangesToRecord:(NSString *)record {
	NSMutableArray		*fields;
	NSString			*right;
	NSUInteger			i;
	WCRightSetting		setting;
	
	fields = [self _fieldsFromRecord:record];
	
	for(i = 0; i < WCAccountFields; i++) {
		if(![[_fields objectAtIndex:i] isEqualToString:[_savedFields objectAtIndex:i]])
			[fields replaceObjectAtIndex:i withObject:[_fields objectAtIndex:i]];
	}
	
	for(right in [[self class] rights]) {
		setting = [self settingOfRight:right];
		
		if(setting != [self _settingOfRight:right inFields:_savedFields])
			[self _setSetting:setting ofRight:right inFields:fields];
	}
	
	return [self _recordFromFields:fields];
}



/* For one that takes the place of another. What the server knows about the identity belongs to it then. */
- (NSString *)recordWithIdentityOfAccount:(WCAccount *)account {
	NSMutableArray		*fields;
	NSString			*identity;
	
	fields		= [NSMutableArray arrayWithArray:[self _fieldsWithoutIdentity]];
	identity	= [account _identityInFields:account->_fields];
	
	if(identity) {
		while([fields count] < WCAccountNamedFields)
			[fields addObject:@""];
		
		[fields insertObject:identity atIndex:WCAccountNamedFields];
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

/* All that the server knows, by their names in the file */
+ (NSArray *)rights {
	NSMutableArray	*rights;
	NSUInteger		i;
	
	rights = [NSMutableArray array];
	
	for(i = 0; i < WD_RIGHT_RULES_COUNT; i++)
		[rights addObject:[NSString stringWithUTF8String:wd_right_rules[i].name]];
	
	return rights;
}



/* The server tells members and guests apart like this */
+ (BOOL)isMemberWithName:(NSString *)name hasPassword:(BOOL)hasPassword {
	return (hasPassword && ![name isEqualToString:@"guest"]);
}



- (void)setSetting:(WCRightSetting)setting ofRight:(NSString *)right {
	[self _setSetting:setting ofRight:right inFields:_fields];
}



- (WCRightSetting)settingOfRight:(NSString *)right {
	return [self _settingOfRight:right inFields:_fields];
}



/* Whether the account has it as long as it is not set */
- (BOOL)derivesRight:(NSString *)right isMember:(BOOL)isMember {
	wd_right_privileges_t	privileges;
	NSUInteger				index;
	
	privileges.clear_news		= [self clearNews];
	privileges.create_accounts	= [self createAccounts];
	privileges.edit_accounts	= [self editAccounts];
	privileges.elevate_privileges = [self elevatePrivileges];
	privileges.kick_users		= [self kickUsers];
	privileges.ban_users		= [self banUsers];
	
	index = [[[self class] rights] indexOfObject:right];
	
	return (index != NSNotFound && wd_right_is_derived(&wd_right_rules[index], &privileges, isMember));
}



#pragma mark -

- (NSComparisonResult)compareName:(WCAccount *)other {
	return [[self name] compare:[other name] options:NSCaseInsensitiveSearch | NSNumericSearch];
}

@end



@interface WCAccounts(Private)

- (NSString *)_nameOfLine:(NSString *)line;
- (NSUInteger)_indexOfAccountWithName:(NSString *)name identity:(NSString *)identity inLines:(NSArray *)lines isReplaced:(BOOL *)isReplaced;
- (NSError *)_errorForReplacedName:(NSString *)name;
- (BOOL)_line:(NSString *)line hasOnlyGotIdentityInLine:(NSString *)newLine;
- (NSString *)_duplicateNameInLines:(NSArray *)lines;
- (void)_readAccounts;

@end


@implementation WCAccounts(Private)

- (NSString *)_nameOfLine:(NSString *)line {
	if([line length] == 0 || [line hasPrefix:@"#"])
		return NULL;
	
	return [[line componentsSeparatedByString:@":"] objectAtIndex:0];
}



/* An account that another program has renamed is still the same. If only others have its name now, the changes were not
   meant for them. Without an identity, as in the files of older servers, only the name counts. */
- (NSUInteger)_indexOfAccountWithName:(NSString *)name identity:(NSString *)identity inLines:(NSArray *)lines isReplaced:(BOOL *)isReplaced {
	WCAccount		*account;
	NSUInteger		i, renamedIndex = NSNotFound;
	BOOL			isSame;
	
	*isReplaced = NO;
	
	for(i = 0; i < [lines count]; i++) {
		if(![self _nameOfLine:[lines objectAtIndex:i]])
			continue;
		
		account = [[[WCAccount alloc] initWithRecord:[lines objectAtIndex:i] type:_type] autorelease];
		[account _setSaved:YES];
		isSame = (!identity || [[account _savedIdentity] isEqualToString:identity]);
		
		if([[account name] isEqualToString:name]) {
			if(isSame) {
				*isReplaced = NO;
				
				return i;
			}
			
			*isReplaced = YES;
		}
		else if(identity && isSame && renamedIndex == NSNotFound) {
			renamedIndex = i;
		}
	}
	
	return *isReplaced ? NSNotFound : renamedIndex;
}



- (NSError *)_errorForReplacedName:(NSString *)name {
	return WCErrorWithDescription([NSString stringWithFormat:
		NSLocalizedString(@"The name \"%@\" belongs to another account now", @"Account error (name)"), name],
		NSLocalizedString(@"Another program has replaced the account since it was read. Nothing was saved. To see the current accounts, save again and discard your changes.", @"Account error description"));
}



/* The server completes a short record then */
- (BOOL)_line:(NSString *)line hasOnlyGotIdentityInLine:(NSString *)newLine {
	NSMutableArray	*fields;
	NSArray			*newFields;
	NSUInteger		index;
	
	fields		= [NSMutableArray arrayWithArray:[line componentsSeparatedByString:@":"]];
	newFields	= [newLine componentsSeparatedByString:@":"];
	index		= (_type == WCAccountGroup) ? WCAccountNamedFields - 2 : WCAccountNamedFields;
	
	while([fields count] < index)
		[fields addObject:@""];
	
	if([newFields count] <= index || ![[newFields objectAtIndex:index] hasPrefix:WCAccountIdentityKey])
		return NO;
	
	[fields insertObject:[newFields objectAtIndex:index] atIndex:index];
	
	return [fields isEqualToArray:newFields];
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
		_accounts			= [[NSMutableArray alloc] init];
		_deletedAccounts	= [[NSMutableArray alloc] init];
		_type				= type;
		
		[self _readAccounts];
	}
	
	return self;
}



- (void)dealloc {
	[_accounts release];
	[_deletedAccounts release];
	
	[super dealloc];
}



#pragma mark -

- (void)addAccount:(WCAccount *)account {
	[_accounts addObject:account];
}



- (void)deleteAccount:(WCAccount *)account {
	if(![_accounts containsObject:account])
		return;
	
	if([account _savedName]) {
		[_deletedAccounts addObject:[NSArray arrayWithObjects:
			[account _savedName], [account _savedIdentity], NULL]];
	}
	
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

/* The server gives an identity to each new account, which is nothing that the user has to decide about */
- (BOOL)isChangedByOthers {
	WCAccounts		*current;
	NSArray			*lines, *newLines;
	NSUInteger		i;
	
	if(![self isChangedOnDisk])
		return NO;
	
	current		= [[[WCAccounts alloc] initWithContentsOfFile:_path type:_type error:NULL] autorelease];
	lines		= [self lines];
	newLines	= [current lines];
	
	if(!newLines || [newLines count] != [lines count])
		return YES;
	
	for(i = 0; i < [lines count]; i++) {
		if(![[lines objectAtIndex:i] isEqualToString:[newLines objectAtIndex:i]] &&
		   ![self _line:[lines objectAtIndex:i] hasOnlyGotIdentityInLine:[newLines objectAtIndex:i]])
			return YES;
	}
	
	return NO;
}



- (BOOL)isChanged {
	WCAccount		*account;
	
	for(account in _accounts) {
		if([account isChanged])
			return YES;
	}
	
	return ([_deletedAccounts count] > 0);
}



- (NSArray *)linesByApplyingChangesToLines:(NSArray *)lines error:(NSError **)error {
	NSMutableDictionary		*changes;
	NSMutableIndexSet		*deletedIndexes;
	NSMutableArray			*result, *newRecords;
	NSArray					*deletedAccount;
	NSString				*name, *identity;
	WCAccount				*account;
	NSUInteger				i, index;
	BOOL					isReplaced;
	
	changes			= [NSMutableDictionary dictionary];
	deletedIndexes	= [NSMutableIndexSet indexSet];
	newRecords		= [NSMutableArray array];
	result			= [NSMutableArray array];
	
	/* the name, and the identity if there is one */
	for(deletedAccount in _deletedAccounts) {
		name		= [deletedAccount objectAtIndex:0];
		identity	= ([deletedAccount count] > 1) ? [deletedAccount objectAtIndex:1] : NULL;
		index		= [self _indexOfAccountWithName:name identity:identity inLines:lines isReplaced:&isReplaced];
		
		if(isReplaced) {
			if(error)
				*error = [self _errorForReplacedName:name];
			
			return NULL;
		}
		
		if(index != NSNotFound)
			[deletedIndexes addIndex:index];
		
		/* Without an identity, others with the name can't be told apart, and would take its place */
		for(i = 0; !identity && i < [lines count]; i++) {
			if([[self _nameOfLine:[lines objectAtIndex:i]] isEqualToString:name])
				[deletedIndexes addIndex:i];
		}
	}
	
	for(account in _accounts) {
		if(![account _savedName]) {
			[newRecords addObject:[account record]];
			
			continue;
		}
		
		if(![account isChanged])
			continue;
		
		index = [self _indexOfAccountWithName:[account _savedName] identity:[account _savedIdentity] inLines:lines isReplaced:&isReplaced];
		
		if(isReplaced) {
			if(error)
				*error = [self _errorForReplacedName:[account _savedName]];
			
			return NULL;
		}
		
		/* What another program has deleted but was changed here is still wanted */
		if(index == NSNotFound)
			[newRecords addObject:[account record]];
		else
			[changes setObject:account forKey:[NSNumber numberWithUnsignedInteger:index]];
	}
	
	for(i = 0; i < [lines count]; i++) {
		if([deletedIndexes containsIndex:i])
			continue;
		
		account = [changes objectForKey:[NSNumber numberWithUnsignedInteger:i]];
		[result addObject:account ? [account recordByApplyingChangesToRecord:[lines objectAtIndex:i]] : [lines objectAtIndex:i]];
	}
	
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
	
	[_deletedAccounts removeAllObjects];
	
	for(account in _accounts)
		[account _setSaved:YES];
}

@end
