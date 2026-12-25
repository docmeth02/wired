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


#import "WCAccountsController.h"
#import "WCApplicationController.h"
#import "WCCertificate.h"
#import "WCConfig.h"
#import "WCConfigController.h"
#import "WCDashboardController.h"
#import "WCServer.h"
#import "WCSettings.h"
#import "WCStatusController.h"

#define WCBannerPrefix				@"banner-"
#define WCIndexFile					@"files.index"

enum WCIndexItem {
	WCIndexDisabled			= 0,
	WCIndexManually,
	WCIndexHourly,
	WCIndexDaily
};
typedef enum WCIndexItem	WCIndexItem;


@interface WCConfigController(Private)

- (void)_update;
- (void)_updateTransferPort;
- (void)_updateCertificate;

- (void)_readFile;
- (void)_showValues;
- (NSDictionary *)_values;
- (NSString *)_stringForSpeedKey:(NSString *)key;
- (WCIndexItem)_indexItem;
- (void)_setIndexItem:(WCIndexItem)item;
- (void)_applyValues;
- (BOOL)_saveLogSettings;

- (void)_setBanner:(NSImage *)banner;
- (void)_deleteOldBanners;

@end


@implementation WCConfigController(Private)

- (void)_update {
	[_deleteTrackerButton setEnabled:([_trackersTableView selectedRow] >= 0)];
	[_limitNewsTextField setEnabled:([_limitNewsButton state] == NSControlStateValueOn)];
	[_limitLogFileTextField setEnabled:([_limitLogFileButton state] == NSControlStateValueOn)];
}



- (void)_updateTransferPort {
	[_transferPortTextField setStringValue:[NSSWF:@"%d", [_controlPortTextField intValue] + 1]];
}



- (void)_updateCertificate {
	WCCertificate	*certificate;
	
	certificate = [[[WCCertificate alloc] initWithContentsOfFile:[_config pathForKey:@"certificate"]] autorelease];
	
	if(certificate) {
		[_certificateImageView setImage:[NSImage imageNamed:@"OK"]];
		[_certificateTextField setStringValue:[NSSWF:
			WCLS(@"%@, %u bits, %@", @"Certificate (type, bits, host name)"),
			[certificate keyType],
			(unsigned int) [certificate keyBits],
			[certificate name]]];
		
		/* 32 bytes, half of them in each line */
		[_fingerprintTextField setStringValue:[NSSWF:@"SHA-256: %@\n%@",
			[[certificate fingerprint] substringToIndex:48],
			[[certificate fingerprint] substringFromIndex:48]]];
	}
	else if([[NSFileManager defaultManager] fileExistsAtPath:[_config pathForKey:@"certificate"]]) {
		[_certificateImageView setImage:[NSImage imageNamed:@"Error"]];
		[_certificateTextField setStringValue:WCLS(@"The certificate cannot be read", @"Certificate error")];
		[_fingerprintTextField setStringValue:@""];
	}
	else {
		[_certificateImageView setImage:[NSImage imageWithSystemSymbolName:@"info.circle" accessibilityDescription:NULL]];
		[_certificateTextField setStringValue:WCLS(@"The server creates it when it starts", @"Certificate error")];
		[_fingerprintTextField setStringValue:@""];
	}
}



#pragma mark -

- (void)_readFile {
	WCConfig	*config;
	NSError		*error = NULL;
	
	config = [[WCConfig alloc] initWithContentsOfFile:WCExpandWiredPath(@"etc/wired.conf") error:&error];
	
	if(!config) {
		[NSApp presentError:error];
		
		return;
	}
	
	[_config release];
	_config = config;
	
	[self _showValues];
}



- (void)_showValues {
	WCSettings	*settings;
	
	settings = [WCSettings settings];
	
	// --- settings
	[_nameTextField setStringValue:[_config stringForKey:@"name"]];
	[_controlPortTextField setStringValue:[_config stringForKey:@"port"]];
	[self _updateTransferPort];
	[_descriptionTextField setStringValue:[_config stringForKey:@"description"]];
	[_useZeroconfButton setState:[_config boolForKey:@"zeroconf"]];
	
	if([[_config stringForKey:@"banner"] length] > 0)
		[_bannerImageView setImage:[[[NSImage alloc] initWithContentsOfFile:[_config pathForKey:@"banner"]] autorelease]];
	else
		[_bannerImageView setImage:NULL];
	
	[_totalDownloadsTextField setStringValue:[_config stringForKey:@"total downloads"]];
	[_clientDownloadsTextField setStringValue:[_config stringForKey:@"client downloads"]];
	[_downloadSpeedTextField setStringValue:[self _stringForSpeedKey:@"total download speed"]];
	[_totalUploadsTextField setStringValue:[_config stringForKey:@"total uploads"]];
	[_clientUploadsTextField setStringValue:[_config stringForKey:@"client uploads"]];
	[_uploadSpeedTextField setStringValue:[self _stringForSpeedKey:@"total upload speed"]];
	
	[_filesTextField setStringValue:[_config pathForKey:@"files"]];
	
	// --- advanced
	[_registerWithTrackersButton setState:[_config boolForKey:@"register"]];
	[_urlTextField setStringValue:[_config stringForKey:@"url"]];
	
	if(![_bandwidthPopUpButton selectItemWithTag:[_config intForKey:@"bandwidth"]])
		[_bandwidthPopUpButton selectItem:NULL];
	
	[_trackers setArray:[_config arrayForKey:@"tracker"]];
	[_trackersTableView reloadData];
	
	[_searchMethodMatrix selectCellWithTag:[[_config stringForKey:@"search method"] isEqualToString:@"index"] ? 1 : 0];
	[_indexPopUpButton selectItemAtIndex:[self _indexItem]];
	
	[_showInvisibleButton setState:[_config boolForKey:@"show invisible files"]];
	[_showDotFilesButton setState:[_config boolForKey:@"show dot files"]];
	
	[_limitNewsButton setState:([_config intForKey:@"news limit"] > 0)];
	[_limitNewsTextField setStringValue:[_config stringForKey:@"news limit"]];
	
	// --- system
	[_startAtLoginButton setState:[[WCServer server] startsAtLogin]];
	[_dataFolderTextField setStringValue:[WCDataPath() stringByAbbreviatingWithTildeInPath]];
	[_logFileTextField setStringValue:[settings logFile]];
	[_limitLogFileButton setState:([settings logFileLines] > 0)];
	
	if([settings logFileLines] > 0)
		[_limitLogFileTextField setStringValue:[NSSWF:@"%d", [settings logFileLines]]];
	
	[_legacyTLSButton setState:[_config boolForKey:@"legacy tls"]];
	
	[_shownValues release];
	_shownValues = [[self _values] retain];
	
	[self _update];
	[self _updateCertificate];
}



/* What the interface shows for each setting that is a single value */
- (NSDictionary *)_values {
	NSMenuItem		*item;
	
	item = [_bandwidthPopUpButton selectedItem];
	
	return [NSDictionary dictionaryWithObjectsAndKeys:
		[_nameTextField stringValue],
			@"name",
		[_controlPortTextField stringValue],
			@"port",
		[_descriptionTextField stringValue],
			@"description",
		[_useZeroconfButton state] ? @"yes" : @"no",
			@"zeroconf",
		[_totalDownloadsTextField stringValue],
			@"total downloads",
		[_clientDownloadsTextField stringValue],
			@"client downloads",
		[_downloadSpeedTextField intValue] > 0 ? [NSSWF:@"%d", [_downloadSpeedTextField intValue] * 1024] : @"",
			@"total download speed",
		[_totalUploadsTextField stringValue],
			@"total uploads",
		[_clientUploadsTextField stringValue],
			@"client uploads",
		[_uploadSpeedTextField intValue] > 0 ? [NSSWF:@"%d", [_uploadSpeedTextField intValue] * 1024] : @"",
			@"total upload speed",
		[_filesTextField stringValue],
			@"files",
		[_registerWithTrackersButton state] ? @"yes" : @"no",
			@"register",
		[_urlTextField stringValue],
			@"url",
		item ? [NSSWF:@"%d", (int) [item tag]] : @"",
			@"bandwidth",
		[[_searchMethodMatrix selectedCell] tag] == 1 ? @"index" : @"live",
			@"search method",
		[_showInvisibleButton state] ? @"yes" : @"no",
			@"show invisible files",
		[_showDotFilesButton state] ? @"yes" : @"no",
			@"show dot files",
		[_limitNewsButton state] ? [_limitNewsTextField stringValue] : @"",
			@"news limit",
		[_legacyTLSButton state] ? @"yes" : @"no",
			@"legacy tls",
		NULL];
}



- (NSString *)_stringForSpeedKey:(NSString *)key {
	int		speed;
	
	speed = [_config intForKey:key];
	
	return (speed > 0) ? [NSSWF:@"%d", MAX(speed / 1024, 1)] : @"";
}



- (WCIndexItem)_indexItem {
	if([[_config stringForKey:@"index"] length] == 0)
		return WCIndexDisabled;
	
	switch([_config intForKey:@"index time"]) {
		case 3600:
			return WCIndexHourly;
			break;
			
		case 86400:
			return WCIndexDaily;
			break;
			
		default:
			return WCIndexManually;
			break;
	}
}



- (void)_setIndexItem:(WCIndexItem)item {
	if(item == WCIndexDisabled)
		[_config setString:@"" forKey:@"index"];
	else if([[_config stringForKey:@"index"] length] == 0)
		[_config setString:WCIndexFile forKey:@"index"];
	
	if(item == WCIndexHourly)
		[_config setString:@"3600" forKey:@"index time"];
	else if(item == WCIndexDaily)
		[_config setString:@"86400" forKey:@"index time"];
	else
		[_config setString:@"" forKey:@"index time"];
}



/* Only what the user changed: the interface cannot show every valid setting exactly */
- (void)_applyValues {
	NSDictionary	*values;
	NSString		*key, *value;
	WCIndexItem		item;
	
	values = [self _values];
	
	for(key in values) {
		value = [values objectForKey:key];
		
		if(![value isEqualToString:[_shownValues objectForKey:key]])
			[_config setString:value forKey:key];
	}
	
	item = (WCIndexItem) [_indexPopUpButton indexOfSelectedItem];
	
	if(item != [self _indexItem])
		[self _setIndexItem:item];
	
	[_config setArray:_trackers forKey:@"tracker"];
}



- (BOOL)_saveLogSettings {
	WCSettings	*settings;
	NSString	*path;
	NSError		*error = NULL;
	int			lines;
	
	settings	= [WCSettings settings];
	path		= WCExpandWiredPath([_logFileTextField stringValue]);
	lines		= [_limitLogFileButton state] ? MAX([_limitLogFileTextField intValue], 0) : 0;
	
	if([path isEqualToString:[settings logFile]] && lines == [settings logFileLines])
		return NO;
	
	if(![settings setLogFile:path lines:lines error:&error]) {
		[NSApp presentError:error];
		
		return NO;
	}
	
	if(![[WCServer server] updateLaunchAgent:&error])
		[NSApp presentError:error];
	
	[[NSNotificationCenter defaultCenter] postNotificationName:WCLogConfigDidChange object:self];
	
	return YES;
}



#pragma mark -

- (void)_setBanner:(NSImage *)banner {
	NSData		*data;
	NSString	*name;
	NSError		*error = NULL;

	banner		= [banner scaledImageWithSize:NSMakeSize(200.0, 32.0)];
	data		= [[NSBitmapImageRep imageRepWithData:[banner TIFFRepresentation]]
		representationUsingType:NSBitmapImageFileTypePNG properties:[NSDictionary dictionary]];
	
	/* The server loads the banner again only when its name changes */
	name		= [NSSWF:@"%@%.0f.png", WCBannerPrefix, [NSDate timeIntervalSinceReferenceDate] * 1000.0];
	
	if(![data writeToFile:WCExpandWiredPath(name) options:NSDataWritingAtomic error:&error]) {
		if(error)
			[NSApp presentError:error];
		
		return;
	}
	
	[_config setString:name forKey:@"banner"];
	[_bannerImageView setImage:banner];
	
	[self saveFromController];
}



/* Only after the configuration with the new name was saved */
- (void)_deleteOldBanners {
	NSString	*name;
	
	for(name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:WCDataPath() error:NULL]) {
		if([name hasPrefix:WCBannerPrefix] && ![name isEqualToString:[[_config stringForKey:@"banner"] lastPathComponent]])
			[[NSFileManager defaultManager] removeItemAtPath:WCExpandWiredPath(name) error:NULL];
	}
}

@end


@implementation WCConfigController

- (id)init {
	self = [super init];
	
	_trackers = [[NSMutableArray alloc] init];
	
	return self;
}



- (void)awakeFromNib {
	NSComboBoxCell		*comboCell;
	
	comboCell = [[NSComboBoxCell alloc] init];
	[comboCell setControlSize:NSControlSizeSmall];
	[comboCell addItemsWithObjectValues:[NSArray arrayWithObjects:
		@"Chat",
		@"Movies",
		@"Music",
		@"Regional/Asia",
		@"Regional/Europe",
		@"Regional/Oceania",
		@"Regional/North America",
		@"Regional/South America",
		@"Software",
		NULL]];
	[comboCell setNumberOfVisibleItems:[comboCell numberOfItems]];
	[comboCell setEditable:YES];
	[_categoryTableColumn setDataCell:comboCell];
	[comboCell release];
	
	[[NSNotificationCenter defaultCenter]
		addObserver:self
		   selector:@selector(wiredStatusDidChange:)
			   name:WCWiredStatusDidChange
			 object:NULL];
}



- (void)awakeFromController {
	[self _readFile];
}



- (void)reloadFromController {
	[self _updateCertificate];
	
	if(![_config isChangedOnDisk])
		return;
	
	[self _applyValues];
	
	/* Changes of the user are kept and merged when they are saved */
	if(![_config isChanged])
		[self _readFile];
}



- (BOOL)saveFromController {
	NSString	*port, *zeroconf;
	BOOL		restart;
	
	if(!_config)
		return YES;
	
	/* The server reads these only when it starts */
	port		= [[[_shownValues objectForKey:@"port"] retain] autorelease];
	zeroconf	= [[[_shownValues objectForKey:@"zeroconf"] retain] autorelease];
	
	restart = [self _saveLogSettings];
	
	[self _applyValues];
	
	if([_config isChanged]) {
		if(![[WCApplicationController applicationController] saveFiles:[NSArray arrayWithObject:_config]])
			return NO;
		
		[self _readFile];
		
		if(![_config isChanged] && ![_config isChangedOnDisk])
			[self _deleteOldBanners];
		
		if(![port isEqualToString:[_shownValues objectForKey:@"port"]] ||
		   ![zeroconf isEqualToString:[_shownValues objectForKey:@"zeroconf"]])
			restart = YES;
		
		[[NSNotificationCenter defaultCenter] postNotificationName:WCConfigDidChange object:self];
	}
	
	if(restart && [[WCServer server] isRunning])
		[[WCDashboardController dashboardController] restartAfterChange];
	
	return YES;
}



- (void)dealloc {
	[[NSNotificationCenter defaultCenter] removeObserver:self];
	
	[_config release];
	[_shownValues release];
	[_trackers release];
	
	[super dealloc];
}



#pragma mark -

- (void)wiredStatusDidChange:(NSNotification *)notification {
	[self _updateCertificate];
}



- (void)controlTextDidChange:(NSNotification *)notification {
	if([notification object] == _controlPortTextField)
		[self _updateTransferPort];
}



#pragma mark -

- (WCConfig *)config {
	return _config;
}



#pragma mark -

- (IBAction)touch:(id)sender {
	[self _update];
}



- (IBAction)banner:(id)sender {
	if([_bannerImageView image])
		[self _setBanner:[_bannerImageView image]];
	else
		[self clearBanner:sender];
}



- (IBAction)setBanner:(id)sender {
	NSOpenPanel		*openPanel;
	
	openPanel = [NSOpenPanel openPanel];
	[openPanel setAllowedContentTypes:[NSArray arrayWithObject:[UTType typeWithIdentifier:@"public.image"]]];
	[openPanel beginSheetModalForWindow:[_bannerImageView window] completionHandler:^(NSModalResponse response) {
		NSImage		*image;
		
		if(response != NSModalResponseOK)
			return;
		
		image = [[[NSImage alloc] initWithContentsOfURL:[openPanel URL]] autorelease];
		
		if(image)
			[self _setBanner:image];
	}];
}



- (IBAction)clearBanner:(id)sender {
	[_config setString:@"" forKey:@"banner"];
	[_bannerImageView setImage:NULL];
	
	[self saveFromController];
}



- (IBAction)selectFiles:(id)sender {
	NSOpenPanel		*openPanel;
	
	openPanel = [NSOpenPanel openPanel];
	[openPanel setCanChooseDirectories:YES];
	[openPanel setCanChooseFiles:NO];
	[openPanel setCanCreateDirectories:YES];
	[openPanel setDirectoryURL:[NSURL fileURLWithPath:[_filesTextField stringValue]]];
	[openPanel beginSheetModalForWindow:[_filesTextField window] completionHandler:^(NSModalResponse response) {
		if(response == NSModalResponseOK)
			[_filesTextField setStringValue:[[openPanel URL] path]];
	}];
}



- (IBAction)createCertificate:(id)sender {
	NSAlert		*alert;
	NSString	*path, *oldPath;
	NSError		*error = NULL;
	
	path = [_config pathForKey:@"certificate"];
	
	alert = [[[NSAlert alloc] init] autorelease];
	[alert setMessageText:WCLS(@"Do you want to replace the certificate?", @"Certificate dialog title")];
	[alert setInformativeText:
		WCLS(@"The server creates a new one with another fingerprint when it starts. Users who know the old one will be warned. A running server is restarted.", @"Certificate dialog description")];
	[alert addButtonWithTitle:WCLS(@"Replace", @"Certificate dialog button title")];
	[alert addButtonWithTitle:WCLS(@"Cancel", @"Dialog button title")];
	
	if([alert runModal] != NSAlertFirstButtonReturn)
		return;
	
	if([[NSFileManager defaultManager] fileExistsAtPath:path]) {
		oldPath = [path stringByAppendingPathExtension:@"old"];
		[[NSFileManager defaultManager] removeItemAtPath:oldPath error:NULL];
		
		if(![[NSFileManager defaultManager] moveItemAtPath:path toPath:oldPath error:&error]) {
			[NSApp presentError:error];
			
			return;
		}
	}
	
	[self _updateCertificate];
	
	if([[WCServer server] isRunning])
		[[WCDashboardController dashboardController] restart:self];
}



- (IBAction)addTracker:(id)sender {
	NSInteger		row;
	
	[_trackers addObject:@"wiredtracker:///"];
	[_trackersTableView reloadData];
	
	row = [_trackers count] - 1;
	[_trackersTableView selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
	[_trackersTableView editColumn:0 row:row withEvent:NULL select:YES];
}



- (IBAction)deleteTracker:(id)sender {
	NSInteger		row;
	
	row = [_trackersTableView selectedRow];
	
	if(row < 0)
		return;
	
	[_trackersTableView abortEditing];
	[_trackers removeObjectAtIndex:row];
	[_trackersTableView reloadData];
	
	[self _update];
}



- (IBAction)startAtLogin:(id)sender {
	NSError		*error = NULL;
	BOOL		value;
	
	value = [_startAtLoginButton state];
	
	if(!value || [[WCAccountsController accountsController] ensureAdministratorPassword]) {
		if(![[WCServer server] setStartsAtLogin:value error:&error])
			[NSApp presentError:error];
	}
	
	[_startAtLoginButton setState:[[WCServer server] startsAtLogin]];
}



- (IBAction)selectLogFile:(id)sender {
	NSSavePanel		*savePanel;
	NSString		*path;
	
	path = WCExpandWiredPath([_logFileTextField stringValue]);
	savePanel = [NSSavePanel savePanel];
	[savePanel setDirectoryURL:[NSURL fileURLWithPath:[path stringByDeletingLastPathComponent]]];
	[savePanel setNameFieldStringValue:[path lastPathComponent]];
	[savePanel beginSheetModalForWindow:[_logFileTextField window] completionHandler:^(NSModalResponse response) {
		if(response == NSModalResponseOK)
			[_logFileTextField setStringValue:[[savePanel URL] path]];
	}];
}



#pragma mark -

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
	return [_trackers count];
}



- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
	NSString	*tracker, *host, *category;
	WIURL		*url;
	
	tracker = [_trackers objectAtIndex:row];
	url = [WIURL URLWithString:tracker];
	
	if(url) {
		host = [url hostpair];
		category = ([[url path] length] > 0) ? [[url path] substringFromIndex:1] : NULL;
	} else {
		host = tracker;
		category = NULL;
	}
	
	if(tableColumn == _trackerTableColumn)
		return host;
	else if(tableColumn == _categoryTableColumn)
		return category;

	return NULL;
}



- (void)tableView:(NSTableView *)tableView setObjectValue:(id)object forTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
	NSString	*tracker, *value = NULL;
	WIURL		*url;
	
	if(row >= (NSInteger) [_trackers count])
		return;

	tracker = [_trackers objectAtIndex:row];
	url = [WIURL URLWithString:tracker];

	if(tableColumn == _trackerTableColumn) {
		if(url)
			value = [NSSWF:@"wiredtracker://%@%@", object, [url path]];
		else
			value = [NSSWF:@"wiredtracker://%@/", object];
	}
	else if(tableColumn == _categoryTableColumn) {
		if(url)
			value = [NSSWF:@"wiredtracker://%@/%@", [url hostpair], object];
		else
			value = [NSSWF:@"wiredtracker://%@/%@", tracker, object];
	}
	
	if(value) {
		[_trackers replaceObjectAtIndex:row withObject:value];
		[_trackersTableView reloadData];
	}
}



- (void)tableViewSelectionDidChange:(NSNotification *)notification {
	[self _update];
}

@end
