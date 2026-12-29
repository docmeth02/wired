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


#import "WCLaunchAgent.h"
#import "WCError.h"
#import "WCSettings.h"
#import <sys/mount.h>
#import <poll.h>
#import <signal.h>

#define WCLaunchAgentIdentifier		@"com.zanka.WiredServer"
#define WCLaunchAgentRemoveTimeout	10.0

/* More than macOS needs to run a program for the first time */
#define WCLaunchctlTimeout			15.0
#define WCLaunchctlTimedOut			-2

@interface WCLaunchAgent(Private)

- (NSString *)_domain;
- (NSString *)_serviceTarget;
- (NSString *)_programPath;
- (NSDictionary *)_jobForProgram:(NSString *)program runAtLoad:(BOOL)runAtLoad;
- (int)_runLaunchctl:(NSArray *)arguments output:(NSString **)output;
- (BOOL)_isLoaded;
- (BOOL)_isDisabled;
- (NSError *)_errorWithReason:(NSString *)reason;

@end


@implementation WCLaunchAgent(Private)

- (NSString *)_domain {
	return [NSString stringWithFormat:@"gui/%u", getuid()];
}



- (NSString *)_serviceTarget {
	return [[self _domain] stringByAppendingPathComponent:[self label]];
}



- (NSString *)_programPath {
	return [[[[NSBundle mainBundle] executablePath] stringByDeletingLastPathComponent]
		stringByAppendingPathComponent:@"wired"];
}



- (NSDictionary *)_jobForProgram:(NSString *)program runAtLoad:(BOOL)runAtLoad {
	NSMutableDictionary		*job;
	NSString				*identifier;
	
	job = [NSMutableDictionary dictionary];
	[job setObject:[self label] forKey:@"Label"];
	[job setObject:[[NSArray arrayWithObject:program] arrayByAddingObjectsFromArray:[[WCSettings settings] launchArguments]]
			forKey:@"ProgramArguments"];
	[job setObject:[NSNumber numberWithBool:runAtLoad] forKey:@"RunAtLoad"];
	[job setObject:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:4096] forKey:@"NumberOfFiles"]
			forKey:@"SoftResourceLimits"];
	
	/* System Settings then shows the name of the application */
	identifier = [[NSBundle mainBundle] bundleIdentifier];
	
	if(identifier)
		[job setObject:identifier forKey:@"AssociatedBundleIdentifiers"];
	
	return job;
}



/* launchctl can wait forever for launchd, for example for a job whose program is missing. The limit is also one for its
   output, which another process can keep open. */
- (int)_runLaunchctl:(NSArray *)arguments output:(NSString **)output {
	NSTask			*task;
	NSPipe			*pipe;
	NSMutableData	*data;
	NSDate			*date;
	NSError			*error = NULL;
	struct pollfd	pfd;
	char			buffer[4096];
	ssize_t			bytes = 1;
	
	pipe = [NSPipe pipe];
	task = [[[NSTask alloc] init] autorelease];
	[task setExecutableURL:[NSURL fileURLWithPath:[self launchctlPath]]];
	[task setArguments:arguments];
	[task setStandardOutput:pipe];
	[task setStandardError:pipe];
	
	if(![task launchAndReturnError:&error]) {
		if(output)
			*output = [error localizedDescription];
		
		return -1;
	}
	
	data		= [NSMutableData data];
	date		= [NSDate dateWithTimeIntervalSinceNow:[self launchctlTimeout]];
	pfd.fd		= [[pipe fileHandleForReading] fileDescriptor];
	pfd.events	= POLLIN;
	
	while(bytes > 0 && [date timeIntervalSinceNow] > 0.0) {
		if(poll(&pfd, 1, 100) > 0) {
			bytes = read(pfd.fd, buffer, sizeof(buffer));
			
			if(bytes > 0)
				[data appendBytes:buffer length:bytes];
		}
	}
	
	while([task isRunning] && [date timeIntervalSinceNow] > 0.0)
		usleep(5000);
	
	if(output)
		*output = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
	
	if([task isRunning]) {
		kill([task processIdentifier], SIGKILL);
		
		return WCLaunchctlTimedOut;
	}
	
	return [task terminationStatus];
}



/* Without an answer, it may still be there */
- (BOOL)_isLoaded {
	int		status;
	
	status = [self _runLaunchctl:[NSArray arrayWithObjects:@"print", [self _serviceTarget], NULL] output:NULL];
	
	return (status == 0 || status == WCLaunchctlTimedOut);
}



/* The user can switch off background items in the System Settings */
- (BOOL)_isDisabled {
	NSString	*output = NULL;
	
	[self _runLaunchctl:[NSArray arrayWithObjects:@"print-disabled", [self _domain], NULL] output:&output];
	
	return [output containsString:[NSString stringWithFormat:@"\"%@\" => disabled", [self label]]];
}



- (NSError *)_errorWithReason:(NSString *)reason {
	if([self _isDisabled]) {
		return WCErrorWithDescription(
			NSLocalizedString(@"Wired Classic Server may not run in the background", @"Launch agent error"),
			NSLocalizedString(@"Allow it in System Settings, General, Login Items & Extensions, then try again.", @"Launch agent error description"));
	}
	
	if([reason containsString:@"CODESIGNING"]) {
		return WCErrorWithDescription(
			NSLocalizedString(@"macOS refused to run the server because of its signature", @"Launch agent error"),
			[NSString stringWithFormat:
				NSLocalizedString(@"The application is damaged or was changed. Quit it, replace it with a fresh copy from the download and open it again. (%@)", @"Launch agent error description (reason)"),
				reason]);
	}
	
	return WCErrorWithDescription(
		NSLocalizedString(@"macOS could not run the server", @"Launch agent error"),
		[NSString stringWithFormat:
			NSLocalizedString(@"The reason given is \"%@\". Quit the application, replace it with a fresh copy from the download and try again. If that does not help, restart the computer.", @"Launch agent error description (reason)"),
			reason]);
}

@end


@implementation WCLaunchAgent

+ (WCLaunchAgent *)launchAgent {
	static WCLaunchAgent	*launchAgent;
	
	@synchronized(self) {
		if(!launchAgent)
			launchAgent = [[self alloc] init];
	}
	
	return launchAgent;
}



#pragma mark -

- (NSString *)launchctlPath {
	return @"/bin/launchctl";
}



- (NSTimeInterval)launchctlTimeout {
	return WCLaunchctlTimeout;
}



#pragma mark -

/* Only an application that stays where it is can have a server */
- (BOOL)checkLocationOfApplication:(NSString *)path error:(NSError **)error {
	struct statfs	sfs;
	NSString		*reason;
	
	if([path containsString:@"/AppTranslocation/"])
		reason = NSLocalizedString(@"macOS runs the application from a temporary location as long as it stays where it was downloaded. Move it with the Finder and open it again.", @"Launch agent error description");
	else if(statfs([path fileSystemRepresentation], &sfs) == 0 && (sfs.f_flags & MNT_RDONLY) != 0)
		reason = NSLocalizedString(@"It is on a disk image, which is not always there. Copy it with the Finder and open the copy.", @"Launch agent error description");
	else
		return YES;
	
	if(error)
		*error = WCErrorWithDescription(NSLocalizedString(@"Move Wired Classic Server to the Applications folder", @"Launch agent error"), reason);
	
	return NO;
}



/* Whether macOS would run a server for this application */
- (BOOL)canStart:(NSError **)error {
	if(![self checkLocationOfApplication:[[NSBundle mainBundle] bundlePath] error:error])
		return NO;
	
	if(![[NSFileManager defaultManager] isExecutableFileAtPath:[self _programPath]]) {
		if(error)
			*error = [self programError];
		
		return NO;
	}
	
	if([self _isDisabled]) {
		if(error)
			*error = [self _errorWithReason:NULL];
		
		return NO;
	}
	
	return YES;
}



#pragma mark -

/* Another data folder is another server, which must not replace the job of the real one. The same applies to a copy of the
   application with an identifier of its own. */
- (NSString *)label {
	NSString	*identifier;
	
	if([WCSettings hasCustomDataPath])
		return [NSString stringWithFormat:@"%@.agent.test.%@", WCLaunchAgentIdentifier, [WCDataPath() lastPathComponent]];
	
	identifier = [[NSBundle mainBundle] bundleIdentifier];
	
	return [(identifier ? identifier : WCLaunchAgentIdentifier) stringByAppendingString:@".agent"];
}



- (NSString *)loginPath {
	NSString	*path;
	
	if([WCSettings hasCustomDataPath])
		path = WCDataPath();
	else
		path = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES) objectAtIndex:0];
	
	return [[[path stringByAppendingPathComponent:@"LaunchAgents"]
		stringByAppendingPathComponent:[self label]] stringByAppendingPathExtension:@"plist"];
}



#pragma mark -

- (BOOL)startsAtLogin {
	return [[NSFileManager defaultManager] fileExistsAtPath:[self loginPath]];
}



/* launchd reads the file at the next login; a server that already runs is not affected */
- (BOOL)setStartsAtLogin:(BOOL)value error:(NSError **)error {
	NSFileManager	*manager;
	NSData			*data;
	
	manager = [NSFileManager defaultManager];
	
	if(!value)
		return (![self startsAtLogin] || [manager removeItemAtPath:[self loginPath] error:error]);
	
	if(![self canStart:error])
		return NO;
	
	if(![manager createDirectoryAtPath:[[self loginPath] stringByDeletingLastPathComponent]
		   withIntermediateDirectories:YES
							attributes:NULL
								 error:error])
		return NO;
	
	data = [NSPropertyListSerialization dataWithPropertyList:[self _jobForProgram:[self _programPath] runAtLoad:YES]
													  format:NSPropertyListXMLFormat_v1_0
													 options:0
													   error:error];
	
	return [data writeToFile:[self loginPath] options:NSDataWritingAtomic error:error];
}



/* The application was moved, or a setting that is passed to the server has changed */
- (BOOL)isOutdated {
	return ([self startsAtLogin] &&
			![[NSDictionary dictionaryWithContentsOfFile:[self loginPath]] isEqualToDictionary:[self _jobForProgram:[self _programPath] runAtLoad:YES]]);
}



/* The name of the application whose server starts at login, if it is one from before this application was renamed */
- (NSString *)oldApplicationName {
	NSString	*path, *name;
	
	path = [[[NSDictionary dictionaryWithContentsOfFile:[self loginPath]] objectForKey:@"ProgramArguments"] firstObject];
	path = [[[path stringByDeletingLastPathComponent] stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
	name = [path lastPathComponent];
	
	if(![name hasPrefix:@"Wired Server"] || ![[name pathExtension] isEqualToString:@"app"])
		return NULL;
	
	/* The user may have given this one the old name */
	if([name isEqualToString:[[[NSBundle mainBundle] bundlePath] lastPathComponent]])
		return NULL;
	
	return [name stringByDeletingPathExtension];
}



- (BOOL)update:(NSError **)error {
	return (![self isOutdated] || [self setStartsAtLogin:YES error:error]);
}



#pragma mark -

/* Without an answer, it may still run */
- (BOOL)isRunning {
	NSString	*output = NULL;
	int			status;
	
	status = [self _runLaunchctl:[NSArray arrayWithObjects:@"list", [self label], NULL] output:&output];
	
	return (status == WCLaunchctlTimedOut || [output containsString:@"\"PID\" ="]);
}



- (BOOL)start:(NSError **)error {
	return ([self canStart:error] && [self startProgram:[self _programPath] error:error]);
}



/* The program can also be that of another copy of the application */
- (BOOL)startProgram:(NSString *)program error:(NSError **)error {
	NSString	*path, *output = NULL;
	NSData		*data;
	BOOL		isLoaded;
	int			status;
	
	if(![self remove:error])
		return NO;
	
	path = WCExpandWiredPath(@"wired.launchd.plist");
	data = [NSPropertyListSerialization dataWithPropertyList:[self _jobForProgram:program runAtLoad:NO]
													  format:NSPropertyListXMLFormat_v1_0
													 options:0
													   error:error];
	
	if(![data writeToFile:path options:NSDataWritingAtomic error:error])
		return NO;
	
	/* launchd may delay a job that runs at load, so load it first and then ask for it */
	status = [self _runLaunchctl:[NSArray arrayWithObjects:@"bootstrap", [self _domain], path, NULL] output:&output];
	
	isLoaded = (status == 0);
	
	if(isLoaded)
		status = [self _runLaunchctl:[NSArray arrayWithObjects:@"kickstart", [self _serviceTarget], NULL] output:&output];
	
	[[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
	
	/* A program that is only slow must not be taken for one that can't be run */
	if(status == 0 || (status == WCLaunchctlTimedOut && [self isRunning]))
		return YES;
	
	if(error) {
		if(status != WCLaunchctlTimedOut)
			*error = [self _errorWithReason:[[output componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] objectAtIndex:0]];
		else if(isLoaded)
			*error = [self programError];
		else
			*error = [self _errorWithReason:NSLocalizedString(@"unknown", @"Launch agent error reason")];
	}
	
	/* launchd would go on trying */
	[self remove:NULL];
	
	return NO;
}



/* Also ends the server if it still runs */
- (BOOL)remove:(NSError **)error {
	NSDate		*date;
	
	[self _runLaunchctl:[NSArray arrayWithObjects:@"bootout", [self _serviceTarget], NULL] output:NULL];
	
	date = [NSDate dateWithTimeIntervalSinceNow:WCLaunchAgentRemoveTimeout];
	
	while([self _isLoaded]) {
		if([date timeIntervalSinceNow] < 0.0) {
			if(error) {
				*error = WCErrorWithDescription(
					NSLocalizedString(@"The server could not be stopped", @"Stop error"),
					NSLocalizedString(@"It is still running. Try again in a moment.", @"Stop error description"));
			}
			
			return NO;
		}
		
		usleep(100000);
	}
	
	return YES;
}



/* What launchd says about a job that is not running */
- (NSError *)programError {
	return WCErrorWithDescription(
		NSLocalizedString(@"The server program could not be started", @"Launch agent error"),
		NSLocalizedString(@"Is Wired Classic Server still in the Applications folder? If you have moved it, quit it and open it again. Otherwise, replace it with a fresh copy from the download.", @"Launch agent error description"));
}



- (NSError *)launchError {
	NSString	*output = NULL, *line, *name;
	NSRange		range;
	
	if(![[NSFileManager defaultManager] isExecutableFileAtPath:[self _programPath]])
		return [self programError];
	
	[self _runLaunchctl:[NSArray arrayWithObjects:@"print", [self _serviceTarget], NULL] output:&output];
	
	for(name in [NSArray arrayWithObjects:@"last exit reason = ", @"last terminating signal = ", @"last exit code = ", NULL]) {
		for(line in [output componentsSeparatedByString:@"\n"]) {
			range = [line rangeOfString:name];
			
			if(range.location != NSNotFound)
				return [self _errorWithReason:[line substringFromIndex:NSMaxRange(range)]];
		}
	}
	
	return [self _errorWithReason:NSLocalizedString(@"unknown", @"Launch agent error reason")];
}

@end
