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
#import "WCConfigController.h"
#import "WCDashboardController.h"
#import "WCServer.h"
#import "WCStatusController.h"

static WCDashboardController		*sharedDashboardController;


@interface WCDashboardController(Private)

- (void)_update;
- (void)_runServerTask:(BOOL (^)(NSError **error))task message:(NSString *)message;
- (void)_presentErrorIfFailed:(BOOL)success error:(NSError *)error;

@end


@implementation WCDashboardController(Private)

- (void)_update {
	BOOL	available, running;
	
	available	= [_statusController isAvailable];
	running		= [_statusController isRunning];

	if(running)
		[_startButton setTitle:WCLS(@"Stop", @"Stop button title")];
	else
		[_startButton setTitle:WCLS(@"Start", @"Start button title")];
	
	[_startButton setEnabled:available];
	[_restartButton setEnabled:(available && running)];
	[_reloadButton setEnabled:(available && running)];
	[_registerButton setEnabled:(available && running)];
	[_indexButton setEnabled:(available && running)];
}



- (void)_runServerTask:(BOOL (^)(NSError **error))task message:(NSString *)message {
	[[WCApplicationController applicationController] runTask:task message:message completion:^(BOOL success) {
		[_statusController updateFromController];
	}];
}



- (void)_presentErrorIfFailed:(BOOL)success error:(NSError *)error {
	if(!success)
		[NSApp presentError:error];
}

@end


@implementation WCDashboardController

+ (WCDashboardController *)dashboardController {
	return sharedDashboardController;
}



- (id)init {
	self = [super init];
	
	sharedDashboardController = self;
	
	return self;
}



- (void)awakeFromNib {
	[[NSNotificationCenter defaultCenter]
		addObserver:self
		   selector:@selector(wiredStatusDidChange:)
			   name:WCWiredStatusDidChange
			 object:NULL];

	[[NSNotificationCenter defaultCenter]
		addObserver:self
		   selector:@selector(configDidChange:)
			   name:WCConfigDidChange
			 object:NULL];

	[[NSNotificationCenter defaultCenter]
		addObserver:self
		   selector:@selector(accountsDidChange:)
			   name:WCAccountsDidChange
			 object:NULL];
	
	[self _update];
}



- (void)awakeFromController {
	[self _update];
}



- (void)dealloc {
	[[NSNotificationCenter defaultCenter] removeObserver:self];
	
	[super dealloc];
}



#pragma mark -

- (void)wiredStatusDidChange:(NSNotification *)notification {
	[self _update];
}



- (void)configDidChange:(NSNotification *)notification {
	if([[WCServer server] isRunning])
		[self reload:self];
}



- (void)accountsDidChange:(NSNotification *)notification {
	if([[WCServer server] isRunning])
		[self reload:self];
}



- (BOOL)validateMenuItem:(NSMenuItem *)menuItem {
	if([[_startButton window] attachedSheet])
		return NO;
	
	if([menuItem action] == @selector(start:)) {
		[menuItem setTitle:[_startButton title]];
		
		return [_startButton isEnabled];
	}
	
	return [_restartButton isEnabled];
}



#pragma mark -

- (void)restartAfterChange {
	NSAlert		*alert;
	
	if(_restarting)
		return;
	
	alert = [[[NSAlert alloc] init] autorelease];
	[alert setMessageText:WCLS(@"Do you want to restart the server?", @"Restart dialog title")];
	[alert setInformativeText:
		WCLS(@"Some of your changes take effect only after a restart, which disconnects all users.", @"Restart dialog description")];
	[alert addButtonWithTitle:WCLS(@"Restart", @"Restart button title")];
	[alert addButtonWithTitle:WCLS(@"Later", @"Restart dialog button title")];
	
	if([alert runModal] == NSAlertFirstButtonReturn)
		[self restart:self];
}



#pragma mark -

- (IBAction)start:(id)sender {
	if([[WCServer server] isRunning]) {
		[self _runServerTask:^BOOL(NSError **error) {
			return [[WCServer server] stop:error];
		} message:WCLS(@"Stopping the server…", @"Progress message")];
		
		return;
	}
	
	if(![[WCApplicationController applicationController] save] || ![_accountsController ensureAdministratorPassword])
		return;
	
	[self _runServerTask:^BOOL(NSError **error) {
		return [[WCServer server] start:error];
	} message:WCLS(@"Starting the server…", @"Progress message")];
}



- (IBAction)restart:(id)sender {
	BOOL	saved;
	
	/* Saving changes need not ask for the restart that follows anyway */
	_restarting = YES;
	saved = [[WCApplicationController applicationController] save];
	_restarting = NO;
	
	if(!saved)
		return;
	
	[self _runServerTask:^BOOL(NSError **error) {
		return [[WCServer server] restart:error];
	} message:WCLS(@"Restarting the server…", @"Progress message")];
}



- (IBAction)reload:(id)sender {
	NSError		*error = NULL;
	
	[self _presentErrorIfFailed:[[WCServer server] reload:&error] error:error];
}



- (IBAction)registerWithTracker:(id)sender {
	NSError		*error = NULL;
	
	[self _presentErrorIfFailed:[[WCServer server] registerWithTrackers:&error] error:error];
}



- (IBAction)indexFiles:(id)sender {
	NSError		*error = NULL;
	
	[self _presentErrorIfFailed:[[WCServer server] indexFiles:&error] error:error];
}

@end
