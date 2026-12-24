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
#import "WCConfig.h"
#import "WCConfigController.h"
#import "WCDashboardController.h"
#import "WCInstaller.h"
#import "WCLogController.h"
#import "WCServer.h"
#import "WCSettings.h"
#import "WCStatusController.h"

static WCApplicationController		*sharedApplicationController;


@interface WCApplicationController(Private)

- (void)_install;
- (void)_load;
- (void)_checkLaunchAgent;

@end


@implementation WCApplicationController(Private)

- (void)_install {
	NSAlert		*alert;
	NSString	*message;
	BOOL		import = NO;
	
	if([WCInstaller isInstalled]) {
		[self _load];
		
		return;
	}
	
	if([WCInstaller hasInstallationAtPath:WCOldInstallationPath]) {
		alert = [[[NSAlert alloc] init] autorelease];
		[alert setMessageText:WCLS(@"Do you want to import your existing Wired server?", @"Import dialog title")];
		[alert setInformativeText:[NSSWF:
			WCLS(@"The settings, accounts, news and files in %@ are copied. The original is not changed.", @"Import dialog description (path)"),
			WCOldInstallationPath]];
		[alert addButtonWithTitle:WCLS(@"Import", @"Import dialog button title")];
		[alert addButtonWithTitle:WCLS(@"Start New", @"Import dialog button title")];
		
		import = ([alert runModal] == NSAlertFirstButtonReturn);
	}
	
	message = import
		? WCLS(@"Copying the existing server…", @"Progress message")
		: WCLS(@"Creating the server folder…", @"Progress message");
	
	[self runTask:^BOOL(NSError **error) {
		return import
			? [WCInstaller importInstallationAtPath:WCOldInstallationPath error:error]
			: [WCInstaller installDefaults:error];
	} message:message completion:^(BOOL success) {
		if(success)
			[self _load];
		else
			[NSApp terminate:self];
	}];
}



- (void)_load {
	[_statusController awakeFromController];
	[_logController awakeFromController];
	[_dashboardController awakeFromController];
	[_configController awakeFromController];
	[_accountsController awakeFromController];
	
	_loaded = YES;
	
	[self _checkLaunchAgent];
	[_accountsController ensureAdministratorPassword];
}



- (void)_checkLaunchAgent {
	NSAlert		*alert;
	NSError		*error = NULL;
	
	if(![[WCServer server] updateLaunchAgent:&error])
		[NSApp presentError:error];
	
	if([[WCServer server] needsRestartAfterUpdate]) {
		alert = [[[NSAlert alloc] init] autorelease];
		[alert setMessageText:WCLS(@"Do you want to restart the server?", @"Update dialog title")];
		[alert setInformativeText:
			WCLS(@"It still runs from the previous version of the application. A restart disconnects all users.", @"Update dialog description")];
		[alert addButtonWithTitle:WCLS(@"Restart", @"Restart button title")];
		[alert addButtonWithTitle:WCLS(@"Later", @"Restart dialog button title")];
		
		if([alert runModal] == NSAlertFirstButtonReturn)
			[_dashboardController restart:self];
	}
}

@end


@implementation WCApplicationController

+ (WCApplicationController *)applicationController {
	return sharedApplicationController;
}



- (id)init {
	self = [super init];
	
	sharedApplicationController = self;
	
	return self;
}



#pragma mark -

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
	[_tabView selectFirstTabViewItem:NULL];
	[_accountsTabView selectFirstTabViewItem:NULL];
	
	[_window center];
	[_window setFrameAutosaveName:@"Wired"];
	[_window makeKeyAndOrderFront:self];
	
	[self _install];
}



- (void)applicationDidBecomeActive:(NSNotification *)notification {
	if(_loaded && ![_window attachedSheet]) {
		[_configController reloadFromController];
		[_accountsController reloadFromController];
	}
}



- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)application {
	return YES;
}



- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)application {
	NSAlert		*alert;
	
	if([self save]) {
		/* Do not leave the server half way through a restart */
		_terminating = ([_window attachedSheet] == _progressPanel);
		
		return _terminating ? NSTerminateLater : NSTerminateNow;
	}
	
	alert = [[[NSAlert alloc] init] autorelease];
	[alert setMessageText:WCLS(@"Do you want to quit without saving?", @"Quit dialog title")];
	[alert setInformativeText:WCLS(@"Your last changes would be lost.", @"Quit dialog description")];
	[alert addButtonWithTitle:WCLS(@"Cancel", @"Dialog button title")];
	[alert addButtonWithTitle:WCLS(@"Quit", @"Quit dialog button title")];
	
	return ([alert runModal] == NSAlertFirstButtonReturn) ? NSTerminateCancel : NSTerminateNow;
}



- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)application {
	return YES;
}



- (BOOL)windowShouldClose:(NSWindow *)window {
	[NSApp terminate:self];
	
	return NO;
}



- (void)tabView:(NSTabView *)tabView didSelectTabViewItem:(NSTabViewItem *)tabViewItem {
	[self save];
}



#pragma mark -

- (BOOL)save {
	BOOL	success;
	
	if(!_loaded)
		return YES;
	
	success = [_configController saveFromController];
	
	return ([_accountsController saveFromController] && success);
}



- (BOOL)saveFiles:(NSArray *)files {
	NSMutableArray	*savedFiles;
	NSAlert			*alert;
	NSError			*error = NULL;
	WCTextFile		*file;
	
	savedFiles = [NSMutableArray array];
	
	for(file in files) {
		if([file isChangedOnDisk]) {
			alert = [[[NSAlert alloc] init] autorelease];
			[alert setMessageText:[NSSWF:
				WCLS(@"\"%@\" was changed by another program", @"External change dialog title (file)"),
				[[file path] lastPathComponent]]];
			[alert setInformativeText:
				WCLS(@"Your changes can be added to the current file. Where both changed the same setting, yours is used.", @"External change dialog description")];
			[alert addButtonWithTitle:WCLS(@"Add My Changes", @"External change dialog button title")];
			[alert addButtonWithTitle:WCLS(@"Discard My Changes", @"External change dialog button title")];
			
			if([alert runModal] != NSAlertFirstButtonReturn)
				continue;
		}
		
		[savedFiles addObject:file];
	}
	
	if([WCTextFile saveFiles:savedFiles error:&error])
		return YES;
	
	[NSApp presentError:error];
	
	return NO;
}



- (void)runTask:(BOOL (^)(NSError **error))task message:(NSString *)message completion:(void (^)(BOOL success))completion {
	[_progressTextField setStringValue:message];
	[_progressIndicator startAnimation:self];
	[_window beginSheet:_progressPanel completionHandler:NULL];
	
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSAutoreleasePool	*pool;
		NSError				*error = NULL;
		BOOL				success;
		
		pool = [[NSAutoreleasePool alloc] init];
		success = task(&error);
		[error retain];
		[pool release];
		
		dispatch_async(dispatch_get_main_queue(), ^{
			[_window endSheet:_progressPanel];
			[_progressPanel orderOut:self];
			[_progressIndicator stopAnimation:self];
			
			if(!success && error)
				[NSApp presentError:error];
			
			[error release];
			
			if(completion)
				completion(success);
			
			if(_terminating)
				[NSApp replyToApplicationShouldTerminate:YES];
		});
	});
}



#pragma mark -

- (IBAction)saveChanges:(id)sender {
	[self save];
}



- (IBAction)showDataFolder:(id)sender {
	[[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:WCDataPath()]];
}



- (IBAction)showFilesFolder:(id)sender {
	[[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:[[_configController config] pathForKey:@"files"]]];
}

@end
