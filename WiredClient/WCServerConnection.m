/* $Id$ */

/*
 *  Copyright (c) 2005-2009 Axel Andersson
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

#import "NSString-WCAdditions.h"
#import "NSAlert-WCAdditions.h"
#import "WCAccount.h"
#import "WCAccounts.h"
#import "WCApplicationController.h"
#import "WCCache.h"
#import "WCConsole.h"
#import "WCDock.h"
#import "WCLink.h"
#import "WCMessages.h"
#import "WCNews.h"
#import "WCPreferences.h"
#import "WCPublicChat.h"
#import "WCSearch.h"
#import "WCServer.h"
#import "WCServerConnection.h"
#import "WCServerInfo.h"
#import "WCTransfers.h"

@interface WCServerConnection(Private)

+ (NSUInteger)_connectionID;

- (id)_initServerConnectionWithURL:(WIURL *)url bookmark:(NSDictionary *)bookmark;

- (void)_connect;
- (void)_verifyCertificate;
- (void)_refuseCertificateWithErrorCode:(NSInteger)code;
- (void)_rememberCertificateFingerprint:(NSString *)fingerprint;
- (void)_showAlertForCertificateFingerprint:(NSString *)fingerprint knownFingerprint:(NSString *)knownFingerprint;
- (void)_dismissCertificateAlert;
- (void)_trustCertificateFingerprint:(NSString *)fingerprint;
- (void)_login;
- (void)_sendPingForRequest:(id)request;
- (void)_setReceivingRequest:(id)request;

@end


@implementation WCServerConnection(Private)

+ (NSUInteger)_connectionID {
	static NSUInteger	connectionID;
	
	return ++connectionID;
}



#pragma mark -

- (id)_initServerConnectionWithURL:(WIURL *)url bookmark:(NSDictionary *)bookmark {
	self = [super initWithWindowNibName:@"Connection"];
	
	[self retain];

	_bookmark = [bookmark retain];
	
	_server = [[WCServer alloc] init];
	[_server setURL:url];
	
	_notificationCenter = [[NSNotificationCenter alloc] init];
	_pingRequests = [[NSMutableArray alloc] init];
	
	[self window];

	[[NSNotificationCenter defaultCenter]
		addObserver:self
		   selector:@selector(nickDidChange:)
			   name:WCNickDidChange];

	[[NSNotificationCenter defaultCenter]
		addObserver:self
		   selector:@selector(statusDidChange:)
			   name:WCStatusDidChange];

	[[NSNotificationCenter defaultCenter]
		addObserver:self
		   selector:@selector(iconDidChange:)
			   name:WCIconDidChange];

	[[NSNotificationCenter defaultCenter]
		addObserver:self
		   selector:@selector(bookmarksDidChange:)
			   name:WCBookmarksDidChange];

	[self addObserver:self
			 selector:@selector(connectionDidConnect:)
				 name:WCConnectionDidConnect];

	[self addObserver:self
			 selector:@selector(connectionWillTerminate:)
				 name:WCConnectionWillTerminate];

	[self addObserver:self
			 selector:@selector(connectionShouldTerminate:)
				 name:WCConnectionShouldTerminate];

	[self addObserver:self
			 selector:@selector(connectionDidTerminate:)
				 name:WCConnectionDidTerminate];
	
	[self addObserver:self
			 selector:@selector(connectionDidClose:)
				 name:WCConnectionDidClose];

	[self addObserver:self
			 selector:@selector(connectionReceivedError:)
				 name:WCConnectionReceivedError];

	[self addObserver:self
			 selector:@selector(serverConnectionReceivedServerInfo:)
				 name:WCServerConnectionReceivedServerInfo];

	[self addObserver:self
			 selector:@selector(serverConnectionReceivedSelf:)
				 name:WCServerConnectionReceivedSelf];
	
	[self addObserver:self
			 selector:@selector(serverConnectionReceivedPing:)
				 name:WCServerConnectionReceivedPing];

	[self addObserver:self
			 selector:@selector(serverConnectionReceivedBanner:)
				 name:WCServerConnectionReceivedBanner];

	[self addObserver:self
			 selector:@selector(serverConnectionReceivedPrivileges:)
				 name:WCServerConnectionReceivedPrivileges];

	[self addObserver:self
			 selector:@selector(serverConnectionShouldHide:)
				 name:WCServerConnectionShouldHide];

	[self addObserver:self
			 selector:@selector(serverConnectionShouldUnhide:)
				 name:WCServerConnectionShouldUnhide];

	[self addObserver:self
			 selector:@selector(chatSelfWasKicked:)
				 name:WCChatSelfWasKicked];

	[self addObserver:self
			 selector:@selector(chatSelfWasKicked:)
				 name:WCChatSelfWasBanned];

	return self;
}



- (void)_connect {
	if(!_cache) {
		_cache			= [[WCCache alloc] initWithCapacity:100];

#if defined(DEBUG) || defined(TEST)
		_console		= [[WCConsole consoleWithConnection:self] retain];
#endif
		
		_accounts		= [[WCAccounts accountsWithConnection:self] retain];
		_news			= [[WCNews newsWithConnection:self] retain];
		_messages		= [[WCMessages messagesWithConnection:self] retain];
		_search			= [[WCSearch searchWithConnection:self] retain];
		_serverInfo		= [[WCServerInfo serverInfoWithConnection:self] retain];
		_transfers		= [[WCTransfers transfersWithConnection:self] retain];

		_chat			= [[WCPublicChat publicChatWithConnection:self] retain];
	}

	[self _setReceivingRequest:NULL];
	[_pingRequests removeAllObjects];

	_link = [[WCLink alloc] initLinkWithURL:[_server URL]];
	[_link setDelegate:self];
	[_link connect];
}



- (void)_verifyCertificate {
	NSString	*fingerprint, *knownFingerprint;
	
	fingerprint = [[self socket] certificateFingerprint];
	
	if(!fingerprint)
		[self _refuseCertificateWithErrorCode:WCWiredClientCertificateMissing];
	else if(![[WCSettings settings] getCertificateFingerprint:&knownFingerprint forURL:[_server URL]])
		[self _refuseCertificateWithErrorCode:WCWiredClientCertificatesNotAccessible];
	else if(!knownFingerprint)
		[self _rememberCertificateFingerprint:fingerprint];
	else if([fingerprint isEqualToString:knownFingerprint])
		[self _trustCertificateFingerprint:fingerprint];
	else
		[self _showAlertForCertificateFingerprint:fingerprint knownFingerprint:knownFingerprint];
}



- (void)_refuseCertificateWithErrorCode:(NSInteger)code {
	WCError		*error;
	
	_loginFailed = YES;
	
	[_link disconnect];
	
	error = [WCError errorWithDomain:WCWiredClientErrorDomain code:code];
	
	[self postNotificationName:WCConnectionReceivedError
						object:self
					  userInfo:[NSDictionary dictionaryWithObject:error forKey:WCErrorKey]];
}



- (void)_rememberCertificateFingerprint:(NSString *)fingerprint {
	if(![[WCSettings settings] setCertificateFingerprint:fingerprint forURL:[_server URL]]) {
		[self _refuseCertificateWithErrorCode:WCWiredClientCertificatesNotAccessible];
		
		return;
	}
	
	[[self chat] printEvent:[NSSWF:NSLS(@"The certificate of %@ is trusted from now on, SHA-256 fingerprint: %@", @"New certificate chat message (server, fingerprint)"),
		[[_server URL] hostpair], fingerprint]];
	
	[self _trustCertificateFingerprint:fingerprint];
}



- (void)_showAlertForCertificateFingerprint:(NSString *)fingerprint knownFingerprint:(NSString *)knownFingerprint {
	NSAlert		*alert;
	NSWindow	*window;
	
	alert = [NSAlert alertWithTitle:[NSSWF:NSLS(@"The certificate of %@ has changed", @"Changed certificate dialog title (server)"), [[_server URL] hostpair]]
						description:[NSSWF:NSLS(@"Someone may be intercepting the connection, or the server has a new certificate. Your password has not been sent. Only accept the new certificate if the server's administrator confirms its fingerprint.\n\nRemembered SHA-256 fingerprint:\n%@\n\nNew SHA-256 fingerprint:\n%@", @"Changed certificate dialog description (old fingerprint, new fingerprint)"),
										[knownFingerprint wrappedFingerprint], [fingerprint wrappedFingerprint]]
					  defaultButton:NSLS(@"Disconnect", @"Changed certificate dialog button title")
					   cancelButton:NSLS(@"Accept New Certificate", @"Changed certificate dialog button title")];
	[alert setAlertStyle:NSAlertStyleCritical];
	[[[alert buttons] objectAtIndex:0] setKeyEquivalent:@"\e"];
	[[[alert buttons] objectAtIndex:1] setKeyEquivalent:@""];
	[[[alert buttons] objectAtIndex:1] setHasDestructiveAction:YES];
	
	window = [[_chat window] isVisible] ? [_chat window] : [self window];
	
	if(![window isVisible])
		[self showWindow:self];
	
	_certificateAlert = [alert retain];
	
	[alert beginSheetModalForWindow:window completionHandler:^(NSModalResponse returnCode) {
		[_certificateAlert release];
		_certificateAlert = NULL;
		
		if(returnCode == NSAlertSecondButtonReturn) {
			[self _rememberCertificateFingerprint:fingerprint];
		}
		else if(_link) {
			_loginFailed	= YES;
			_disconnecting	= YES;
			
			[_link disconnect];
		}
	}];
}



- (void)_dismissCertificateAlert {
	NSWindow	*sheet;
	
	sheet = [_certificateAlert window];
	
	[[sheet sheetParent] endSheet:sheet];
}



- (void)_trustCertificateFingerprint:(NSString *)fingerprint {
	// --- read by the transfer threads
	@synchronized(self) {
		[_certificateFingerprint release];
		_certificateFingerprint = [fingerprint copy];
	}
	
	[_remoteAddress release];
	_remoteAddress = [[[[self socket] address] string] copy];
	
	[_link setTrusted:YES];
	[_link sendCommand:WCHelloCommand];
}



- (void)_login {
	NSString	*user, *password, *nick, *status;
	WIURL		*url;
	
	nick = [_bookmark objectForKey:WCBookmarksNick];
	
	if([nick length] == 0)
		nick = [[WCSettings settings] objectForKey:WCNick];

	[_link sendCommand:WCNickCommand withArgument:nick];

	if([_server protocol] >= 1.1) {
		[_link sendCommand:WCIconCommand
			 withArgument:@"0"
			 withArgument:[[WCSettings settings] objectForKey:WCCustomIcon]];
		
		status = [_bookmark objectForKey:WCBookmarksStatus];
		
		if([status length] == 0)
			status = [[WCSettings settings] objectForKey:WCStatus];
		
		[_link sendCommand:WCStatusCommand withArgument:status];
	}

	url = [_server URL];
	user = [[url user] length] > 0 ? [url user] : WCDefaultLogin;
	password = [[url password] length] > 0 ? [[url password] SHA1] : @"";

	[_link sendCommand:WCClientCommand withArgument:[[WCApplicationController sharedController] clientVersion]];
	[_link sendCommand:WCUserCommand withArgument:user];
	[_link sendCommand:WCPassCommand withArgument:password];
}



- (void)_sendPingForRequest:(id)request {
	_sendingRequest = request;
	
	[_link sendCommand:WCPingCommand];
	
	_sendingRequest = NULL;
}



- (void)_setReceivingRequest:(id)request {
	[request retain];
	[_receivingRequest release];
	
	_receivingRequest = request;
}

@end


@implementation WCServerConnection

+ (id)serverConnection {
	return [[[self alloc] _initServerConnectionWithURL:NULL bookmark:NULL] autorelease];
}



+ (id)serverConnectionWithURL:(WIURL *)url {
	return [[[self alloc] _initServerConnectionWithURL:url bookmark:NULL] autorelease];
}



+ (id)serverConnectionWithURL:(WIURL *)url bookmark:(NSDictionary *)bookmark {
	return [[[self alloc] _initServerConnectionWithURL:url bookmark:bookmark] autorelease];
}



- (void)dealloc {
	[self removeObserver:self];
	
	[_bookmark release];
	
	[_pingRequests release];
	[_receivingRequest release];
	
	[_server release];
	[_certificateFingerprint release];
	[_remoteAddress release];
	[_cache release];
	
	[_notificationCenter release];

	[_console release];
	[_accounts release];
	[_news release];
	[_messages release];
	[_search release];
	[_serverInfo release];
	[_transfers release];
	[_chat release];
	
	[super dealloc];
}



#pragma mark -

- (void)windowDidLoad {
	[[self window] center];
	[self setShouldCascadeWindows:YES];
	[self setWindowFrameAutosaveName:@"Connection"];

	if([[_server URL] hostpair])
		[_addressTextField setStringValue:[[_server URL] hostpair]];
	
	if([[_server URL] user])
		[_loginTextField setStringValue:[[_server URL] user]];

	if([[_server URL] password])
		[_passwordTextField setStringValue:[[_server URL] password]];
}



- (void)windowWillClose:(NSNotification *)notification {
	if(!_dismissingWindow && [[notification object] isOnScreen]) {
		_closingWindow = YES;
		
		[self postNotificationName:WCConnectionShouldTerminate object:self];
	}
}



- (void)nickDidChange:(NSNotification *)notification {
	NSString	*nick;
	
	nick = [_bookmark objectForKey:WCBookmarksNick];
	
	if([nick length] == 0)
		nick = [[WCSettings settings] objectForKey:WCNick];

	[_link sendCommand:WCNickCommand withArgument:nick];
}



- (void)statusDidChange:(NSNotification *)notification {
	NSString	*status;
	
	if([_server protocol] >= 1.1) {
		status = [_bookmark objectForKey:WCBookmarksStatus];
		
		if([status length] == 0)
			status = [[WCSettings settings] objectForKey:WCStatus];
		
		[_link sendCommand:WCStatusCommand withArgument:status];
	}
}



- (void)iconDidChange:(NSNotification *)notification {
	if([_server protocol] >= 1.1) {
		[_link sendCommand:WCIconCommand
			 withArgument:@"0"
			 withArgument:[[WCSettings settings] objectForKey:WCCustomIcon]];
	}
}



- (void)bookmarksDidChange:(NSNotification *)notification {
	NSDictionary	*bookmark;
	NSString		*nick, *status;
	
	bookmark = [notification userInfo];
	
	if([[bookmark objectForKey:WCBookmarksIdentifier] isEqualToString:[_bookmark objectForKey:WCBookmarksIdentifier]]) {
		nick = [bookmark objectForKey:WCBookmarksNick];
		
		if([nick length] == 0)
			nick = [[WCSettings settings] objectForKey:WCNick];
		
		[_link sendCommand:WCNickCommand withArgument:nick];

		status = [bookmark objectForKey:WCBookmarksStatus];
		
		if([status length] == 0)
			status = [[WCSettings settings] objectForKey:WCStatus];

		[_link sendCommand:WCStatusCommand withArgument:status];
	}
}



- (void)connectionDidConnect:(NSNotification *)notification {
	// --- the user may have given up in the meantime
	if([_link isReading])
		[self _verifyCertificate];
}



- (void)connectionWillTerminate:(NSNotification *)notification {
	[self _dismissCertificateAlert];
	
	if(!_closingWindow)
		[self close];
}



- (void)connectionShouldTerminate:(NSNotification *)notification {
	// --- closing the window of the connection leads here again
	if(_terminating)
		return;
	
	_terminating = YES;
	
	[self postNotificationName:WCConnectionWillTerminate object:self];
	
	if(_link && [_link isReading])
		[_link terminate];
	else
		[self postNotificationName:WCConnectionDidTerminate object:self];
}



- (void)connectionDidTerminate:(NSNotification *)notification {
	[[self class] cancelPreviousPerformRequestsWithTarget:self selector:@selector(autoReconnect) object:NULL];
	
	[_progressIndicator stopAnimation:self];

	[_link release];
	_link = NULL;
	
	[self autorelease];
}



- (void)connectionDidClose:(NSNotification *)notification {
	NSString	*reason;
	WCError		*error;
	float		time;
	BOOL		cancelled;
	
	cancelled = (_disconnecting && !_loggedIn);
	
	[_progressIndicator stopAnimation:self];
	
	[_link release];
	_link = NULL;
	
	_loggedIn = NO;
	
	[self _dismissCertificateAlert];

	if(!_loginFailed && !cancelled) {
		error = [[notification userInfo] objectForKey:WCErrorKey];
		
		if(!error)
			error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientServerDisconnected];
		
		if(_manuallyReconnecting || _autoReconnecting) {
			reason = [error localizedFailureReason];
			
			if([reason length] > 0)
				[[self chat] printEvent:[reason substringWithRange:NSMakeRange(0, [reason length] - 1)]];
		} else {
			if([[self window] isMiniaturized])
				[self showWindow:self];
			
			if([[self window] isVisible]) {
				[self triggerEvent:WCEventsError info1:error];
				[[error alert] beginSheetModalForWindow:[self window]];
			}
			
			if(![[self window] isVisible]) {
				[self triggerEvent:WCEventsServerDisconnected];
			
				[[self chat] printEvent:[NSSWF:NSLS(@"Lost connection to %@", @"Disconnected chat message"),
					[self name]]];
			}
		}
		
		if(_shouldAutoReconnect && ([[WCSettings settings] boolForKey:WCAutoReconnect] || [_bookmark boolForKey:WCBookmarksAutoReconnect])) {
			time = (100.0 + (random() % 200)) / 10.0;

			[[self chat] printEvent:[NSSWF:NSLS(@"Reconnecting to %@ in %.1f seconds...", @"Auto-reconnecting chat message"),
				[self name], time]];
	
			[self performSelector:@selector(autoReconnect) afterDelay:time];
		}
	}
	
	_manuallyReconnecting = NO;
	_autoReconnecting = NO;
	
	[_connectButton setEnabled:YES];
}



- (void)connectionReceivedError:(NSNotification *)notification {
	WCError		*error;
	
	error = [[notification userInfo] objectForKey:WCErrorKey];
	
	if(_receivingRequest && [[error domain] isEqualToString:WCWiredErrorDomain]) {
		[self postNotificationName:WCServerConnectionRequestFailed
							object:self
						  userInfo:[NSDictionary dictionaryWithObjectsAndKeys:
							  error,				WCErrorKey,
							  _receivingRequest,	WCRequestKey,
							  NULL]];
		
		return;
	}
	
	// --- one alert at a time, a server can send any number of errors
	if(_showingErrorAlert || ([[self window] isVisible] && [[self window] attachedSheet])) {
		[[self chat] printEvent:[error localizedFailureReason]];
	} else {
		if([[self window] isMiniaturized])
			[self showWindow:self];
		
		[self triggerEvent:WCEventsError info1:error];
		
		if([[self window] isVisible]) {
			[[error alert] beginSheetModalForWindow:[self window]];
		} else {
			_showingErrorAlert = YES;
			
			[[error alert] runModal];
			
			_showingErrorAlert = NO;
		}
	}
	
	if([error code] == 510 || [error code] == 511) {
		_loginFailed = YES;
		
		[_link disconnect];
	}
}



- (void)serverConnectionReceivedServerInfo:(NSNotification *)notification {
	NSArray		*fields;
	NSString	*version, *protocol, *name, *description, *started, *files, *size;

	fields		= [[notification userInfo] objectForKey:WCArgumentsKey];
	version		= [[fields stringAtIndex:0] printableLine];
	protocol	= [fields stringAtIndex:1];
	name		= [[fields stringAtIndex:2] printableLine];
	description = [[fields stringAtIndex:3] printableLine];
	started		= [fields stringAtIndex:4];
	files		= [fields stringAtIndex:5];
	size		= [fields stringAtIndex:6];

	[_server setName:name];
	[_server setServerDescription:description];
	[_server setServerVersion:version];
	[_server setProtocol:[protocol doubleValue]];
	[_server setStartupDate:[[WIDateFormatter dateFormatterForRFC3339] dateFromString:started]];
	[_server setFiles:[files unsignedIntValue]];
	[_server setSize:[size unsignedLongLongValue]];

	if(!_sentLogin) {
		[self _login];

		_sentLogin = YES;
	}
	
	[[self window] setTitle:[self name] withSubtitle:NSLS(@"Connect", @"Connect window title")];
	
	if([self isReconnecting]) {
		[[self chat] printEvent:[NSSWF:NSLS(@"Reconnected to %@", @"Reconnected chat message"),
			[self name]]];
	}

	[self postNotificationName:WCServerConnectionServerInfoDidChange object:self];
}



- (void)serverConnectionReceivedSelf:(NSNotification *)notification {
	NSArray		*fields;
	
	fields = [[notification userInfo] objectForKey:WCArgumentsKey];
	_userID = [[fields stringAtIndex:0] unsignedIntValue];

	[_link sendCommand:WCPrivilegesCommand];

	_dismissingWindow		= YES;
	[[self window] close];
	_dismissingWindow		= NO;
	
	_loggedIn				= YES;
	_manuallyReconnecting	= NO;
	_autoReconnecting		= NO;
	_shouldAutoReconnect	= YES;
	
	[self triggerEvent:WCEventsServerConnected];
	
	[self postNotificationName:WCServerConnectionLoggedIn object:self];
}



- (void)serverConnectionReceivedPing:(NSNotification *)notification {
	id		request = WCPingCommand;
	
	if([_pingRequests count] > 0) {
		request = [[[_pingRequests objectAtIndex:0] retain] autorelease];
		
		[_pingRequests removeObjectAtIndex:0];
	}
	
	if([request isEqual:WCPingCommand]) {
		[self _setReceivingRequest:NULL];
		[self postNotificationName:WCServerConnectionReceivedPingReply object:self];
	} else {
		[self _setReceivingRequest:(request == [NSNull null]) ? NULL : request];
	}
}



- (void)serverConnectionReceivedBanner:(NSNotification *)notification {
	NSString		*banner;
	NSArray			*fields;
	NSImage			*image;

	fields = [[notification userInfo] objectForKey:WCArgumentsKey];
	banner = [fields stringAtIndex:0];

	image = [NSImage imageWithData:[NSData dataWithBase64EncodedString:banner]
						 maxPixels:WCServerBannerMaxPixels
					scaledToPixels:WCServerBannerMaxPixels];
	
	if(image)
		[_server setBanner:image];

	[self postNotificationName:WCServerConnectionBannerDidChange object:self];
}



- (void)serverConnectionReceivedPrivileges:(NSNotification *)notification {
	NSArray		*arguments;
	
	arguments = [[notification userInfo] objectForKey:WCArgumentsKey];
	
	[_server setAccount:[WCAccount userAccountWithPrivilegesArguments:arguments]];

	[self postNotificationName:WCServerConnectionPrivilegesDidChange object:self];
}



- (void)serverConnectionShouldHide:(NSNotification *)notification {
	_hidden = YES;
}



- (void)serverConnectionShouldUnhide:(NSNotification *)notification {
	_hidden = NO;
}



- (void)chatSelfWasKicked:(NSNotification *)notification {
	_shouldAutoReconnect = NO;
}



#pragma mark -

- (void)addObserver:(id)target selector:(SEL)action name:(NSString *)name {
	[_notificationCenter addObserver:target selector:action name:name object:NULL];
}



- (void)removeObserver:(id)target {
	[_notificationCenter removeObserver:target];
}



- (void)removeObserver:(id)target name:(NSString *)name {
	[_notificationCenter removeObserver:target name:name object:NULL];
}



- (void)postNotificationName:(NSString *)name {
	[_notificationCenter mainThreadPostNotificationName:name];
	
	[[NSNotificationCenter defaultCenter] mainThreadPostNotificationName:name];
}



- (void)postNotificationName:(NSString *)name object:(id)object {
	[_notificationCenter mainThreadPostNotificationName:name object:object];
	
	[[NSNotificationCenter defaultCenter] mainThreadPostNotificationName:name object:object];
}



- (void)postNotificationName:(NSString *)name object:(id)object userInfo:(NSDictionary *)userInfo {
	[_notificationCenter mainThreadPostNotificationName:name object:object userInfo:userInfo];
	
	[[NSNotificationCenter defaultCenter] mainThreadPostNotificationName:name object:object userInfo:userInfo];
}



#pragma mark -

- (void)sendCommand:(NSString *)command {
	[_link sendCommand:command];
}



- (void)sendCommand:(NSString *)command withArgument:(NSString *)argument1 {
	[_link sendCommand:command withArgument:argument1];
}



- (void)sendCommand:(NSString *)command withArgument:(NSString *)argument1 withArgument:(NSString *)argument2 {
	[_link sendCommand:command withArgument:argument1 withArgument:argument2];
}



- (void)sendCommand:(NSString *)command withArgument:(NSString *)argument1 withArgument:(NSString *)argument2 withArgument:(NSString *)argument3 {
	[_link sendCommand:command withArgument:argument1 withArgument:argument2 withArgument:argument3];
}



- (void)sendCommand:(NSString *)command withArguments:(NSArray *)arguments {
	[_link sendCommand:command withArguments:arguments];
}



- (id)receivingRequest {
	return _receivingRequest;
}



// --- the server replies in order, so the replies between these pings belong to the request
- (void)sendCommand:(NSString *)command withArguments:(NSArray *)arguments forRequest:(id)request {
	[self _sendPingForRequest:request];
	[_link sendCommand:command withArguments:arguments];
	[self _sendPingForRequest:[NSNull null]];
}



- (void)ignoreError:(WCProtocolMessage)error {
	_ignoreErrorMessage	= error;
	_ignoreErrorTime	= [NSDate timeIntervalSinceReferenceDate];
}



#pragma mark -

- (void)linkConnected:(WCLink *)link {
	[self postNotificationName:WCConnectionDidConnect object:self];
}



- (void)linkClosed:(WCLink *)link error:(WIError *)error {
	if(error)
		[self postNotificationName:WCConnectionDidClose object:self userInfo:[NSDictionary dictionaryWithObject:error forKey:WCErrorKey]];
	else
		[self postNotificationName:WCConnectionDidClose object:self];
}



- (void)linkTerminated:(WCLink *)link {
	[self postNotificationName:WCConnectionDidTerminate object:self];
}



- (void)link:(WCLink *)link sentCommand:(NSString *)command {
	if([command isEqualToString:WCPingCommand])
		[_pingRequests addObject:_sendingRequest ? _sendingRequest : WCPingCommand];
	
	[self postNotificationName:WCConnectionSentCommand object:command];
}



- (void)link:(WCLink *)link receivedMessage:(WCProtocolMessage)message arguments:(NSArray *)arguments {
	NSString				*name = NULL;
	NSMutableDictionary		*userInfo;
	WCError					*error;
	
	userInfo = [NSMutableDictionary dictionaryWithObjectsAndKeys:
		arguments,							WCArgumentsKey,
		[NSNumber numberWithUnsignedInt:message],	WCMessageKey,
		NULL];

	switch(message) {
		case 200:
			name = WCServerConnectionReceivedServerInfo;
			break;
		
		case 201:
			name = WCServerConnectionReceivedSelf;
			break;
			
		case 202:
			name = WCServerConnectionReceivedPing;
			break;
			
		case 203:
			name = WCServerConnectionReceivedBanner;
			break;
		
		case 300:
			name = WCChatReceivedChat;
			break;

		case 301:
			name = WCChatReceivedActionChat;
			break;

		case 302:
			name = WCChatReceivedUserJoin;
			break;

		case 303:
			name = WCChatReceivedUserLeave;
			break;

		case 304:
			name = WCChatReceivedUserChange;
			break;

		case 305:
			name = WCMessagesReceivedMessage;
			break;

		case 306:
			name = WCChatReceivedUserKick;
			break;

		case 307:
			name = WCChatReceivedUserBan;
			break;

		case 308:
			name = WCUserInfoReceivedUserInfo;
			break;

		case 309:
			name = WCMessagesReceivedBroadcast;
			break;

		case 310:
			name = WCChatReceivedUser;
			break;

		case 311:
			name = WCChatCompletedUsers;
			break;

		case 320:
			name = WCNewsShouldAddNews;
			break;

		case 321:
			name = WCNewsShouldCompleteNews;
			break;

		case 322:
			name = WCNewsShouldAddNewNews;
			break;

		case 330:
			name = WCPrivateChatReceivedCreate;
			break;

		case 331:
			name = WCPrivateChatReceivedInvite;
			break;

		case 332:
			name = WCPrivateChatReceivedDecline;
			break;

		case 340:
			name = WCChatReceivedUserIconChange;
			break;

		case 341:
			name = WCChatReceivedTopic;
			break;

		case 400:
			name = WCTransfersReceivedTransferStart;
			break;

		case 401:
			name = WCTransfersReceivedQueueUpdate;
			break;

		case 402:
			name = WCFileInfoReceivedFileInfo;
			break;

		case 410:
			name = WCFilesReceivedFile;
			break;

		case 411:
			name = WCFilesCompletedFiles;
			break;

		case 420:
			name = WCSearchReceivedFile;
			break;

		case 421:
			name = WCSearchCompletedFiles;
			break;

		case 600:
			name = WCAccountEditorReceivedUser;
			break;

		case 601:
			name = WCAccountEditorReceivedGroup;
			break;

		case 602:
			name = WCServerConnectionReceivedPrivileges;
			break;

		case 610:
			name = WCAccountsReceivedUser;
			break;

		case 611:
			name = WCAccountsCompletedUsers;
			break;

		case 620:
			name = WCAccountsReceivedGroup;
			break;

		case 621:
			name = WCAccountsCompletedGroups;
			break;

		default:
			if(message >= 500 && message <= 599) {
				if(_ignoreErrorMessage != message || _ignoreErrorTime < [NSDate timeIntervalSinceReferenceDate] - 5.0) {
					name = WCConnectionReceivedError;
					error = [WCError errorWithDomain:WCWiredErrorDomain
												code:message
											userInfo:[NSDictionary dictionaryWithObjectsAndKeys:
												[arguments stringAtIndex:0],	WIArgumentErrorKey,
												NULL]];
					
					[userInfo setObject:error forKey:WCErrorKey];
				}
			}
			break;
	}


#if defined(DEBUG) || defined(TEST)
	[self postNotificationName:WCConnectionReceivedMessage
						object:[NSSWF:@"%u %@", message, [arguments componentsJoinedByString:@"\t"]]];
#endif

	if(name)
		[self postNotificationName:name object:self userInfo:userInfo];
}



#pragma mark -

- (IBAction)connect:(id)sender {
	WIURL		*url;
	
	url = [WIURL URLWithScheme:@"wired" hostpair:[_addressTextField stringValue]];
	[url setUser:[_loginTextField stringValue]];
	[url setPassword:[_passwordTextField stringValue]];
	
	[_server setURL:url];

	[self connect];
}



#pragma mark -

- (void)connect {
	[_connectButton setEnabled:NO];
	[_progressIndicator startAnimation:self];
	
	_connectionID			= [[self class] _connectionID];
	
	_sentLogin				= NO;
	_loginFailed			= NO;
	_disconnecting			= NO;
	
	[self _connect];
}



- (void)disconnect {
	_disconnecting			= YES;
	_shouldAutoReconnect	= NO;
	
	[_link disconnect];
}



- (void)terminate {
	[self postNotificationName:WCConnectionShouldTerminate object:self];
}



- (void)reconnect {
	if(![self isConnected] && !_manuallyReconnecting) {
		_autoReconnecting		= NO;
		_manuallyReconnecting	= YES;
		_shouldAutoReconnect	= YES;
		
		[[self class] cancelPreviousPerformRequestsWithTarget:self selector:@selector(autoReconnect) object:NULL];
		
		[self postNotificationName:WCServerConnectionWillReconnect object:self];

		[[self chat] printEvent:[NSSWF:NSLS(@"Reconnecting to %@...", @"Reconnecting chat message"),
			[self name]]];

		[self connect];
	}
}



- (void)autoReconnect {
	if(![self isConnected] && !_autoReconnecting) {
		_autoReconnecting		= YES;
		_manuallyReconnecting	= NO;
		
		[self postNotificationName:WCServerConnectionWillReconnect object:self];

		[self connect];
	}
}



- (void)hide {
	[self postNotificationName:WCServerConnectionShouldHide object:self];
}



- (void)unhide {
	[self postNotificationName:WCServerConnectionShouldUnhide object:self];
}



#pragma mark -

- (void)triggerEvent:(int)tag {
	[self triggerEvent:tag info1:NULL info2:NULL];
}



- (void)triggerEvent:(int)tag info1:(id)info1 {
	[self triggerEvent:tag info1:info1 info2:NULL];
}



- (void)triggerEvent:(int)tag info1:(id)info1 info2:(id)info2 {
	NSMutableDictionary	*userInfo;
	NSDictionary		*event;
	
	event = [[WCSettings settings] eventForTag:tag];
	userInfo = [NSMutableDictionary dictionaryWithObject:self forKey:WCServerConnectionEventConnectionKey];
	
	if(info1)
		[userInfo setObject:info1 forKey:WCServerConnectionEventInfo1Key];
	
	if(info2)
		[userInfo setObject:info2 forKey:WCServerConnectionEventInfo2Key];
	
	[self postNotificationName:WCServerConnectionTriggeredEvent object:event userInfo:userInfo];
}



#pragma mark -

- (WIURL *)URL {
	return [_server URL];
}



- (WISocket *)socket {
	return [_link socket];
}



- (BOOL)isConnected {
	return (_link != NULL);
}



- (double)protocol {
	return [_server protocol];
}



#pragma mark -

- (BOOL)isDisconnecting {
	return _disconnecting;
}



- (BOOL)isLoggedIn {
	return _loggedIn;
}



- (BOOL)isReconnecting {
	return (_manuallyReconnecting || _autoReconnecting);
}



- (BOOL)isManuallyReconnecting {
	return _manuallyReconnecting;
}



- (BOOL)isAutoReconnecting {
	return _autoReconnecting;
}



- (BOOL)isHidden {
	return _hidden;
}



- (NSUInteger)connectionID {
	return _connectionID;
}



- (WCUserID)userID {
	return _userID;
}



- (void)setBookmark:(NSDictionary *)bookmark {
	[bookmark retain];
	[_bookmark release];
	
	_bookmark = bookmark;
}



- (NSDictionary *)bookmark {
	return _bookmark;
}



- (NSString *)name {
	return [_server name];
}



- (NSString *)identifier {
	if(_bookmark)
		return [_bookmark objectForKey:WCBookmarksIdentifier];

	return [[_server URL] hostpair];
}



- (WCAccount *)account {
	return [_server account];
}



- (WCServer *)server {
	return _server;
}



- (NSString *)certificateFingerprint {
	NSString	*fingerprint;
	
	@synchronized(self) {
		fingerprint = [_certificateFingerprint retain];
	}
	
	return [fingerprint autorelease];
}



// --- the one of all addresses of the server that was the first to answer
- (NSString *)remoteAddress {
	return _remoteAddress;
}



- (WCCache *)cache {
	return _cache;
}



#pragma mark -

- (WCAccounts *)accounts {
	return _accounts;
}



- (WCPublicChat *)chat {
	return _chat;
}



- (WCConsole *)console {
	return _console;
}



- (WCMessages *)messages {
	return _messages;
}



- (WCNews *)news {
	return _news;
}



- (WCSearch *)search {
	return _search;
}



- (WCServerInfo *)serverInfo {
	return _serverInfo;
}



- (WCTransfers *)transfers {
	return _transfers;
}

@end
