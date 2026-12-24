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

#import "WCAccounts.h"
#import "WCAccountsController.h"
#import "WCApplicationController.h"
#import "WCServer.h"

/* Stands for a password in the text field; only its hash is known. Cannot be typed. */
#define WCHiddenPassword			@"\uF8F0\uF8F0\uF8F0\uF8F0\uF8F0\uF8F0\uF8F0\uF8F0"

static WCAccountsController			*sharedAccountsController;


@interface WCAccountsController(Private)

- (WCAccount *)_selectedAccount;

- (void)_showAccount:(WCAccount *)account;
- (void)_applyShownAccount;
- (void)_applyName;
- (void)_refuseName:(NSString *)name;
- (void)_applyPassword;
- (NSString *)_stringForSpeed:(int)speed;
- (void)_validateAccount:(WCAccount *)account;
- (void)_setPrivilegesEnabled:(BOOL)enabled;

- (WCAccounts *)_accountsFromFile:(NSString *)name type:(WCAccountType)type;
- (void)_readFiles;
- (void)_reloadAccounts;
- (void)_selectAccount:(WCAccount *)account;
- (BOOL)_save;
- (BOOL)_askForPasswords;

- (NSString *)_passwordFromDialogForAccount:(NSString *)name;

@end


@implementation WCAccountsController(Private)

- (WCAccount *)_selectedAccount {
	NSInteger		row;
	
	row = [_tableView selectedRow];
	
	if(row < 0 || row >= (NSInteger) [_accounts count])
		return NULL;
	
	return [_accounts objectAtIndex:row];
}



#pragma mark -

- (void)_showAccount:(WCAccount *)account {
	WCAccount		*group;
	
	[_shownAccount autorelease];
	_shownAccount = [account retain];
	
	[_groupPopUpButton removeAllItems];
	[_groupPopUpButton addItemWithTitle:WCLS(@"none", @"Group menu item")];
	
	for(group in [_groups accounts])
		[_groupPopUpButton addItemWithTitle:[group name]];
	
	[self _validateAccount:account];
	
	if(account) {
		[_typePopUpButton selectItemAtIndex:
			[_typePopUpButton indexOfItemWithTag:[account type]]];
		[_nameTextField setStringValue:[account name]];
		[_passwordTextField setStringValue:([[account password] length] > 0) ? WCHiddenPassword : @""];
		
		if([[account group] length] == 0) {
			[_groupPopUpButton selectItemAtIndex:0];
		} else {
			[_groupPopUpButton selectItemWithTitle:[account group]];
			
			/* The server ignores a group that does not exist */
			if([_groups accountWithName:[account group]])
				account = [_groups accountWithName:[account group]];
		}
		
		[_getUserInfoButton setState:[account getUserInfo]];
		[_broadcastButton setState:[account broadcast]];
		[_postNewsButton setState:[account postNews]];
		[_clearNewsButton setState:[account clearNews]];
		[_downloadButton setState:[account download]];
		[_uploadButton setState:[account upload]];
		[_uploadAnywhereButton setState:[account uploadAnywhere]];
		[_createFoldersButton setState:[account createFolders]];
		[_moveFilesButton setState:[account moveFiles]];
		[_deleteFilesButton setState:[account deleteFiles]];
		[_viewDropBoxesButton setState:[account viewDropBoxes]];
		[_createAccountsButton setState:[account createAccounts]];
		[_editAccountsButton setState:[account editAccounts]];
		[_deleteAccountsButton setState:[account deleteAccounts]];
		[_elevatePrivilegesButton setState:[account elevatePrivileges]];
		[_kickUsersButton setState:[account kickUsers]];
		[_banUsersButton setState:[account banUsers]];
		[_cannotBeKickedButton setState:[account cannotBeKicked]];
		[_setTopicButton setState:[account setTopic]];
		
		[_downloadSpeedTextField setStringValue:[self _stringForSpeed:[account downloadSpeed]]];
		[_uploadSpeedTextField setStringValue:[self _stringForSpeed:[account uploadSpeed]]];
	} else {
		[_nameTextField setStringValue:@""];
		[_passwordTextField setStringValue:@""];
	}
}



- (void)_applyShownAccount {
	WCAccount	*account;
	
	account = _shownAccount;
	
	if(!account)
		return;
	
	[self _applyName];
	[self _applyPassword];
	
	/* The interface shows the privileges of the group */
	if([[account group] length] > 0)
		return;
	
	[account setGetUserInfo:[_getUserInfoButton state]];
	[account setBroadcast:[_broadcastButton state]];
	[account setPostNews:[_postNewsButton state]];
	[account setClearNews:[_clearNewsButton state]];
	[account setDownload:[_downloadButton state]];
	[account setUpload:[_uploadButton state]];
	[account setUploadAnywhere:[_uploadAnywhereButton state]];
	[account setCreateFolders:[_createFoldersButton state]];
	[account setMoveFiles:[_moveFilesButton state]];
	[account setDeleteFiles:[_deleteFilesButton state]];
	[account setViewDropBoxes:[_viewDropBoxesButton state]];
	[account setCreateAccounts:[_createAccountsButton state]];
	[account setEditAccounts:[_editAccountsButton state]];
	[account setDeleteAccounts:[_deleteAccountsButton state]];
	[account setElevatePrivileges:[_elevatePrivilegesButton state]];
	[account setKickUsers:[_kickUsersButton state]];
	[account setBanUsers:[_banUsersButton state]];
	[account setCannotBeKicked:[_cannotBeKickedButton state]];
	[account setSetTopic:[_setTopicButton state]];
	
	/* The interface shows rounded values */
	if(![[_downloadSpeedTextField stringValue] isEqualToString:[self _stringForSpeed:[account downloadSpeed]]])
		[account setDownloadSpeed:[_downloadSpeedTextField intValue] * 1024];
	
	if(![[_uploadSpeedTextField stringValue] isEqualToString:[self _stringForSpeed:[account uploadSpeed]]])
		[account setUploadSpeed:[_uploadSpeedTextField intValue] * 1024];
}



- (void)_applyName {
	NSString	*name;
	
	name = [[[_shownAccount name] retain] autorelease];
	
	if(!_shownAccount || [[_nameTextField stringValue] isEqualToString:name])
		return;
	
	if([(([_shownAccount type] == WCAccountGroup) ? _groups : _users) renameAccount:_shownAccount toName:[_nameTextField stringValue]]) {
		if([_shownAccount type] == WCAccountGroup)
			[_users replaceGroup:name withGroup:[_shownAccount name]];
		
		[_nameTextField setStringValue:[_shownAccount name]];
		[_tableView reloadData];
	} else {
		name = [[[_nameTextField stringValue] retain] autorelease];
		[_nameTextField setStringValue:[_shownAccount name]];
		
		if([name length] > 0)
			[self _refuseName:name];
	}
}



- (void)_refuseName:(NSString *)name {
	NSAlert		*alert;
	
	alert = [[[NSAlert alloc] init] autorelease];
	[alert setMessageText:[NSSWF:WCLS(@"The name \"%@\" cannot be used", @"Account name dialog title (name)"), name]];
	[alert setInformativeText:WCLS(@"There is already an account with this name.", @"Account name dialog description")];
	[alert runModal];
}



- (void)_applyPassword {
	NSString	*string, *password;
	
	if([_shownAccount type] != WCAccountUser)
		return;
	
	string		= [_passwordTextField stringValue];
	password	= [[string componentsSeparatedByCharactersInSet:
		[NSCharacterSet characterSetWithCharactersInString:WCHiddenPassword]] componentsJoinedByString:@""];
	
	/* An empty field removes the password, an untouched one keeps it */
	if([password length] > 0) {
		[_shownAccount setPassword:password];
		[_passwordTextField setStringValue:WCHiddenPassword];
	}
	else if([string length] == 0) {
		[_shownAccount setPassword:@""];
	}
}



- (NSString *)_stringForSpeed:(int)speed {
	return (speed > 0) ? [NSSWF:@"%d", MAX(speed / 1024, 1)] : @"";
}



- (void)_validateAccount:(WCAccount *)account {
	BOOL	isUser;
	
	isUser = (account && [account type] == WCAccountUser);
	
	[_deleteButton setEnabled:(account != NULL)];
	[_typePopUpButton setEnabled:(account != NULL)];
	[_nameTextField setEnabled:(account != NULL)];
	[_passwordTextField setEnabled:isUser];
	[_groupPopUpButton setEnabled:isUser];
	
	[self _setPrivilegesEnabled:(account && (!isUser || [[account group] length] == 0))];
}



- (void)_setPrivilegesEnabled:(BOOL)enabled {
	[_getUserInfoButton setEnabled:enabled];
	[_broadcastButton setEnabled:enabled];
	[_postNewsButton setEnabled:enabled];
	[_clearNewsButton setEnabled:enabled];
	[_downloadButton setEnabled:enabled];
	[_uploadButton setEnabled:enabled];
	[_uploadAnywhereButton setEnabled:enabled];
	[_createFoldersButton setEnabled:enabled];
	[_moveFilesButton setEnabled:enabled];
	[_deleteFilesButton setEnabled:enabled];
	[_viewDropBoxesButton setEnabled:enabled];
	[_createAccountsButton setEnabled:enabled];
	[_editAccountsButton setEnabled:enabled];
	[_deleteAccountsButton setEnabled:enabled];
	[_elevatePrivilegesButton setEnabled:enabled];
	[_kickUsersButton setEnabled:enabled];
	[_banUsersButton setEnabled:enabled];
	[_cannotBeKickedButton setEnabled:enabled];
	[_setTopicButton setEnabled:enabled];
	[_downloadSpeedTextField setEnabled:enabled];
	[_uploadSpeedTextField setEnabled:enabled];
}



#pragma mark -

- (WCAccounts *)_accountsFromFile:(NSString *)name type:(WCAccountType)type {
	WCAccounts	*accounts;
	NSError		*error = NULL;
	
	accounts = [[WCAccounts alloc] initWithContentsOfFile:[[WCServer server] pathForSetting:name defaultPath:name]
													 type:type
													error:&error];
	
	if(!accounts)
		[NSApp presentError:error];
	
	return accounts;
}



- (void)_readFiles {
	NSString		*name;
	WCAccountType	type;
	
	name = [[[_shownAccount name] retain] autorelease];
	type = [_shownAccount type];
	
	/* Forget the shown account first, or its fields would be applied to the next one */
	[self _showAccount:NULL];
	
	[_users release];
	_users = [self _accountsFromFile:@"users" type:WCAccountUser];
	
	[_groups release];
	_groups = [self _accountsFromFile:@"groups" type:WCAccountGroup];
	
	[self _reloadAccounts];
	[self _selectAccount:[(type == WCAccountGroup) ? _groups : _users accountWithName:name]];
}



- (void)_reloadAccounts {
	[_accounts setArray:[_users accounts]];
	[_accounts addObjectsFromArray:[_groups accounts]];
	[_accounts sortUsingSelector:@selector(compareName:)];
	
	[_tableView reloadData];
}



- (void)_selectAccount:(WCAccount *)account {
	NSUInteger		index;
	
	index = account ? [_accounts indexOfObjectIdenticalTo:account] : NSNotFound;
	
	if(index == NSNotFound) {
		[_tableView deselectAll:self];
	} else {
		[_tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
		[_tableView scrollRowToVisible:index];
	}
	
	[self _showAccount:account];
}



- (BOOL)_save {
	BOOL	success;
	
	[self _applyShownAccount];
	
	if(![_users isChanged] && ![_groups isChanged])
		return YES;
	
	success = (![_users isChanged] || [[WCApplicationController applicationController] saveFile:_users]);
	success = (![_groups isChanged] || [[WCApplicationController applicationController] saveFile:_groups]) && success;
	
	if(success) {
		[self _readFiles];
		[[NSNotificationCenter defaultCenter] postNotificationName:WCAccountsDidChange object:self];
	}
	
	return success;
}



#pragma mark -

- (BOOL)_askForPasswords {
	WCAccount	*account;
	NSString	*password;
	
	while((account = [_users administratorWithoutPasswordInGroups:_groups])) {
		password = [self _passwordFromDialogForAccount:[account name]];
		
		if(!password)
			return NO;
		
		[account setPassword:password];
		
		if(account == _shownAccount)
			[_passwordTextField setStringValue:WCHiddenPassword];
	}
	
	return YES;
}



- (NSString *)_passwordFromDialogForAccount:(NSString *)name {
	NSAlert				*alert;
	NSView				*view;
	NSSecureTextField	*passwordTextField, *repeatTextField;
	
	passwordTextField = [[[NSSecureTextField alloc] initWithFrame:NSMakeRect(0.0, 32.0, 240.0, 24.0)] autorelease];
	[passwordTextField setPlaceholderString:WCLS(@"Password", @"Administrator password dialog")];
	
	repeatTextField = [[[NSSecureTextField alloc] initWithFrame:NSMakeRect(0.0, 0.0, 240.0, 24.0)] autorelease];
	[repeatTextField setPlaceholderString:WCLS(@"Repeat password", @"Administrator password dialog")];
	[passwordTextField setNextKeyView:repeatTextField];
	
	view = [[[NSView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 240.0, 56.0)] autorelease];
	[view addSubview:passwordTextField];
	[view addSubview:repeatTextField];
	
	alert = [[[NSAlert alloc] init] autorelease];
	[alert setMessageText:WCLS(@"Choose an administrator password", @"Administrator password dialog title")];
	[alert setInformativeText:[NSSWF:
		WCLS(@"The account \"%@\" can administer the server and has no password. The server does not start until you set one.", @"Administrator password dialog description (account)"),
		name]];
	[alert addButtonWithTitle:WCLS(@"Set Password", @"Administrator password dialog button title")];
	[alert addButtonWithTitle:WCLS(@"Cancel", @"Dialog button title")];
	[alert setAccessoryView:view];
	[[alert window] setInitialFirstResponder:passwordTextField];
	
	while([alert runModal] == NSAlertFirstButtonReturn) {
		if([[passwordTextField stringValue] length] == 0)
			[alert setInformativeText:WCLS(@"The password must not be empty.", @"Administrator password dialog error")];
		else if(![[passwordTextField stringValue] isEqualToString:[repeatTextField stringValue]])
			[alert setInformativeText:WCLS(@"The two passwords are not the same.", @"Administrator password dialog error")];
		else
			return [passwordTextField stringValue];
	}
	
	return NULL;
}

@end


@implementation WCAccountsController

+ (WCAccountsController *)accountsController {
	return sharedAccountsController;
}



- (id)init {
	self = [super init];
	
	sharedAccountsController = self;
	
	return self;
}



- (void)awakeFromNib {
	WIIconCell		*cell;
	
	_accounts = [[NSMutableArray alloc] init];

	cell = [[WIIconCell alloc] init];
	[[_tableView tableColumnWithIdentifier:@"Name"] setDataCell:cell];
	[cell release];
}



- (void)awakeFromController {
	[self _readFiles];
	
	if(!_shownAccount && [_accounts count] > 0)
		[self _selectAccount:[_accounts objectAtIndex:0]];
}



- (void)reloadFromController {
	if(![_users isChangedOnDisk] && ![_groups isChangedOnDisk])
		return;
	
	[self _applyShownAccount];
	
	/* Changes of the user are kept and merged when they are saved */
	if(![_users isChanged] && ![_groups isChanged])
		[self _readFiles];
}



- (BOOL)saveFromController {
	WCAccount	*account;
	
	[self _applyShownAccount];
	
	if(![_users isChanged] && ![_groups isChanged])
		return YES;
	
	/* A running server uses the file at once, so the password has to be there before it is saved */
	account = [_users administratorWithoutPasswordInGroups:_groups];
	
	if(account && ![[WCServer server] administratorNameWithoutPassword] && ![self _askForPasswords])
		return NO;
	
	return [self _save];
}



- (void)dealloc {
	[_accounts release];
	[_users release];
	[_groups release];
	[_shownAccount release];
	
	[super dealloc];
}



#pragma mark -

- (BOOL)ensureAdministratorPassword {
	[self reloadFromController];
	[self _applyShownAccount];
	
	return ([self _askForPasswords] && [self _save] && ![[WCServer server] administratorNameWithoutPassword]);
}



#pragma mark -

- (void)controlTextDidEndEditing:(NSNotification *)notification {
	if([notification object] == _nameTextField)
		[self _applyName];
}



#pragma mark -

- (IBAction)add:(id)sender {
	WCAccount   *account;
	NSString	*untitled, *name;
	int			i = 2;
	
	[self _applyShownAccount];
	
	untitled = WCLS(@"Untitled", @"New user name");
	name = untitled;
	
	while([_users accountWithName:name])
		name = [NSSWF:@"%@ %d", untitled, i++];
	
	account = [[[WCAccount alloc] initWithName:name type:WCAccountUser] autorelease];
	[_users addAccount:account];
	
	[self _reloadAccounts];
	[self _selectAccount:account];
	
	[[_nameTextField window] makeFirstResponder:_nameTextField];
}



- (IBAction)delete:(id)sender {
	NSAlert		*alert;
	WCAccount	*account;
	
	account = _shownAccount;
	
	if(!account)
		return;
	
	alert = [[[NSAlert alloc] init] autorelease];
	[alert setMessageText:[NSSWF:
		WCLS(@"Are you sure you want to delete \"%@\"?", @"Delete account dialog title (account)"), [account name]]];
	[alert setInformativeText:WCLS(@"This cannot be undone.", @"Delete account dialog description")];
	[alert addButtonWithTitle:WCLS(@"Delete", @"Delete account dialog button title")];
	[alert addButtonWithTitle:WCLS(@"Cancel", @"Dialog button title")];
	[alert beginSheetModalForWindow:[_deleteButton window] completionHandler:^(NSModalResponse response) {
		NSInteger	row;
		
		if(response != NSAlertFirstButtonReturn)
			return;
		
		if([account type] == WCAccountGroup)
			[_users replaceGroup:[account name] withGroup:@""];
		
		row = MAX([_tableView selectedRow] - 1, 0);
		
		[_users deleteAccount:account];
		[_groups deleteAccount:account];
		
		[self _showAccount:NULL];
		[self _reloadAccounts];
		[self _selectAccount:(row < (NSInteger) [_accounts count]) ? [_accounts objectAtIndex:row] : NULL];
	}];
}



- (IBAction)selectType:(id)sender {
	WCAccount		*account;
	WCAccountType	type;
	
	account	= [[_shownAccount retain] autorelease];
	type	= (WCAccountType) [[_typePopUpButton selectedItem] tag];
	
	if(!account || type == [account type])
		return;
	
	[self _applyShownAccount];
	
	if([((type == WCAccountGroup) ? _groups : _users) accountWithName:[account name]]) {
		[_typePopUpButton selectItemAtIndex:[_typePopUpButton indexOfItemWithTag:[account type]]];
		[self _refuseName:[account name]];
		
		return;
	}
	
	if([account type] == WCAccountGroup)
		[_users replaceGroup:[account name] withGroup:@""];
	
	[_users deleteAccount:account];
	[_groups deleteAccount:account];
	[account setType:type];
	
	if(type == WCAccountGroup) {
		[account setPassword:@""];
		[account setGroup:@""];
		[_groups addAccount:account];
	} else {
		[_users addAccount:account];
	}
	
	[self _reloadAccounts];
	[self _selectAccount:account];
}



- (IBAction)selectGroup:(id)sender {
	[self _applyShownAccount];
	
	if([_groupPopUpButton indexOfSelectedItem] == 0)
		[_shownAccount setGroup:@""];
	else
		[_shownAccount setGroup:[_groupPopUpButton titleOfSelectedItem]];
	
	[self _showAccount:_shownAccount];
}



#pragma mark -

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
	return [_accounts count];
}



- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
	return [[_accounts objectAtIndex:row] name];
}



- (void)tableView:(NSTableView *)tableView willDisplayCell:(id)cell forTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
	WCAccount	*account;
	
	account = [_accounts objectAtIndex:row];
	[cell setImage:[NSImage imageNamed:([account type] == WCAccountUser) ? @"User" : @"Group"]];
}



- (void)tableViewSelectionDidChange:(NSNotification *)notification {
	if([self _selectedAccount] == _shownAccount)
		return;
	
	[self _applyShownAccount];
	[self _showAccount:[self _selectedAccount]];
}

@end
