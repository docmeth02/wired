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


#import "WCSettings.h"

#define WCSettingsFile				@"settings.plist"

#define WCLogFile					@"LogFile"
#define WCLogFileLines				@"LogFileLines"


/* A copy of the application with an identifier of its own has a server of its own. Its name says nothing: the application
   and the test builds had other names when they made these folders. */
NSString * WCDataFolderName(NSString *identifier) {
	if(!identifier || [identifier isEqualToString:@"com.zanka.WiredServer"])
		return @"Wired Server";
	
	if([identifier isEqualToString:@"com.zanka.test.WiredServer"])
		return @"Wired Server Test";
	
	return identifier;
}



NSString * WCDataPath(void) {
	NSString	*path;
	
	path = [[[NSProcessInfo processInfo] environment] objectForKey:WCDataPathEnvironmentKey];
	
	if([path length] > 0)
		return [path stringByStandardizingPath];
	
	path = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) objectAtIndex:0];
	
	return [path stringByAppendingPathComponent:WCDataFolderName([[NSBundle mainBundle] bundleIdentifier])];
}



NSString * WCExpandWiredPath(NSString *path) {
	path = [path stringByExpandingTildeInPath];
	
	if([path hasPrefix:@"/"])
		return path;
	
	return [WCDataPath() stringByAppendingPathComponent:path];
}



@implementation WCSettings

+ (BOOL)hasCustomDataPath {
	return ([[[[NSProcessInfo processInfo] environment] objectForKey:WCDataPathEnvironmentKey] length] > 0);
}



+ (NSString *)path {
	return WCExpandWiredPath(WCSettingsFile);
}



+ (WCSettings *)settings {
	static WCSettings	*settings;
	
	@synchronized(self) {
		if(!settings)
			settings = [[self alloc] init];
	}
	
	return settings;
}



- (id)init {
	self = [super init];
	
	_values = [[NSMutableDictionary alloc] init];
	[self reload];
	
	return self;
}



- (void)dealloc {
	[_values release];
	
	[super dealloc];
}



#pragma mark -

- (void)reload {
	NSDictionary	*values;
	
	values = [NSDictionary dictionaryWithContentsOfFile:[WCSettings path]];
	
	[_values setDictionary:values ? values : [NSDictionary dictionary]];
}



- (NSString *)logFile {
	NSString	*path;
	
	path = [_values objectForKey:WCLogFile];
	
	return WCExpandWiredPath([path length] > 0 ? path : @"wired.log");
}



- (int)logFileLines {
	return [[_values objectForKey:WCLogFileLines] intValue];
}



#pragma mark -

- (NSArray *)launchArguments {
	NSMutableArray	*arguments;
	
	arguments = [NSMutableArray arrayWithObjects:
		@"-D",
		@"-d", WCDataPath(),
		@"-f", WCExpandWiredPath(@"etc/wired.conf"),
		@"-L", [self logFile],
		NULL];
	
	if([self logFileLines] > 0) {
		[arguments addObject:@"-i"];
		[arguments addObject:[NSString stringWithFormat:@"%d", [self logFileLines]]];
	}
	
	return arguments;
}



#pragma mark -

/* The values only change if they could be saved, so that saving can be tried again */
- (BOOL)setLogFile:(NSString *)path lines:(int)lines error:(NSError **)error {
	NSMutableDictionary		*values;
	NSData					*data;
	
	values = [[_values mutableCopy] autorelease];
	[values setObject:path forKey:WCLogFile];
	[values setObject:[NSNumber numberWithInt:lines] forKey:WCLogFileLines];
	
	data = [NSPropertyListSerialization dataWithPropertyList:values
													  format:NSPropertyListXMLFormat_v1_0
													 options:0
													   error:error];
	
	if(![data writeToFile:[WCSettings path] options:NSDataWritingAtomic error:error])
		return NO;
	
	[_values setDictionary:values];
	
	return YES;
}

@end
