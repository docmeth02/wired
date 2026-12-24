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

#import "WCServer.h"
#import "WCStatusController.h"


@interface WCStatusController(Private)

- (void)_updateVersion;
- (void)_updateRunning;
- (void)_updateStatusText:(NSArray *)status;
- (void)_updateInterface:(NSArray *)status;

@end


@implementation WCStatusController(Private)

- (void)_updateVersion {
	NSString	*path, *version;
	
	path = [[WCServer server] executablePath];
	version = [[WCServer server] version];
	_available = ([version length] > 0);
	
	if(_available)
		[_versionTextField setStringValue:version];
	else if(![[NSFileManager defaultManager] fileExistsAtPath:path])
		[_versionTextField setStringValue:[NSSWF:WCLS(@"Wired server at %@ not found", @"Version text field error (path)"), path]];
	else
		[_versionTextField setStringValue:[NSSWF:WCLS(@"Wired server at %@ is not executable", @"Version text field error (path)"), path]];
	
	[[NSNotificationCenter defaultCenter] postNotificationName:WCWiredStatusDidChange object:self];
}



- (void)_updateRunning {
	BOOL	running;
	
	running = [[WCServer server] isRunning];
	
	if(running != _running) {
		_running = running;
		
		[[NSNotificationCenter defaultCenter] postNotificationName:WCWiredStatusDidChange object:self];
	}
}



- (void)_updateStatusText:(NSArray *)status {
	NSString	*string;
	
	if(!_available) {
		string = WCLS(@"Wired is not available", @"Status");
	}
	else if(!_running) {
		string = [[WCServer server] administratorNameWithoutPassword]
			? WCLS(@"Wired needs an administrator password before it can start", @"Status")
			: WCLS(@"Wired is not running", @"Status");
	}
	else if(!status) {
		string = WCLS(@"Wired is running", @"Status");
	}
	else {
		string = [NSSWF:WCLS(@"Wired is running since %@ on port %d", @"Status (date, port)"),
			[_dateFormatter stringFromDate:[NSDate dateWithTimeIntervalSince1970:[[status objectAtIndex:0] doubleValue]]],
			[[WCServer server] port]];
	}
	
	if(![string isEqualToString:[_statusTextField stringValue]])
		[_statusTextField setStringValue:string];
}



- (void)_updateInterface:(NSArray *)status {
	NSString			*inSpeedString, *outSpeedString;
	unsigned long long	inBytes, outBytes;
	unsigned int		inSpeed = 0, outSpeed = 0;
	
	inBytes = [[status objectAtIndex:8] unsignedLongLongValue];
	outBytes = [[status objectAtIndex:7] unsignedLongLongValue];
	
	if(_inBytes > 0 && inBytes > _inBytes)
		inSpeed = (inBytes - _inBytes) / WCStatusUpdateInterval;
	
	if(_outBytes > 0 && outBytes > _outBytes)
		outSpeed = (outBytes - _outBytes) / WCStatusUpdateInterval;

	_inBytes = inBytes;
	_outBytes = outBytes;

	inSpeedString = [NSSWF:@"%@/s", [NSString humanReadableStringForSizeInBytes:inSpeed]];
	outSpeedString = [NSSWF:@"%@/s", [NSString humanReadableStringForSizeInBytes:outSpeed]];
	
	[_inData removeObjectAtIndex:0];
	[_inData addObject:[NSNumber numberWithUnsignedInt:inSpeed]];
	[_outData removeObjectAtIndex:0];
	[_outData addObject:[NSNumber numberWithUnsignedInt:outSpeed]];
	[_bandwidthGraphView setInData:_inData];
	[_bandwidthGraphView setOutData:_outData];
	[_bandwidthGraphView setNeedsDisplay:YES];
	[_bandwidthGraphView setInLabel:[NSSWF:@"%@ %@",
		inSpeedString,
		WCLS(@"in", @"Speed in")]];
	[_bandwidthGraphView setOutLabel:[NSSWF:@"%@ %@",
		outSpeedString,
		WCLS(@"out", @"Speed out")]];

	[_currentUsersTextField setIntValue:[[status objectAtIndex:1] intValue]];
	[_currentDownloadsTextField setIntValue:[[status objectAtIndex:3] intValue]];
	[_currentUploadsTextField setIntValue:[[status objectAtIndex:5] intValue]];
	[_dataInTextField setStringValue:[NSString humanReadableStringForSizeInBytes:inBytes]];
	[_dataOutTextField setStringValue:[NSString humanReadableStringForSizeInBytes:outBytes]];
	[_dataInPerSecTextField setStringValue:inSpeedString];
	[_dataOutPerSecTextField setStringValue:outSpeedString];
}

@end


@implementation WCStatusController

- (id)init {
	self = [super init];
	
	_dateFormatter = [[WIDateFormatter alloc] init];
	[_dateFormatter setTimeStyle:NSDateFormatterShortStyle];
	[_dateFormatter setDateStyle:NSDateFormatterMediumStyle];
	[_dateFormatter setNaturalLanguageStyle:WIDateFormatterNormalNaturalLanguageStyle];
	
	return self;
}



- (void)awakeFromNib {
	NSNumber	*value;
	int			i;
	
	_inData = [[NSMutableArray alloc] initWithCapacity:WCStatusDataPoints];
	_outData = [[NSMutableArray alloc] initWithCapacity:WCStatusDataPoints];
	
	for(i = 0, value = [NSNumber numberWithInt:0]; i < WCStatusDataPoints; i++) {
		[_inData addObject:value];
		[_outData addObject:value];
	}
}



- (void)awakeFromController {
	[self _updateVersion];
	
	_timer = [[NSTimer scheduledTimerWithTimeInterval:WCStatusUpdateInterval
											   target:self
											 selector:@selector(statusTimer:)
											 userInfo:NULL
											  repeats:YES] retain];
	[_timer fire];
}



- (void)updateFromController {
	[_timer fire];
}



- (void)dealloc {
	[_dateFormatter release];
	
	[_timer release];

	[_inData release];
	[_outData release];

	[super dealloc];
}



#pragma mark -

- (void)statusTimer:(NSTimer *)timer {
	NSArray		*status;
	
	[self _updateRunning];
	
	status = _running ? [[WCServer server] status] : NULL;
	
	[self _updateStatusText:status];
	[self _updateInterface:status];
}



#pragma mark -

- (BOOL)isRunning {
	return _running;
}



- (BOOL)isAvailable {
	return _available;
}

@end
