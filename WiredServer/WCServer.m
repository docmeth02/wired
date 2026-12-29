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
#import "WCAccounts.h"
#import "WCConfig.h"
#import "WCError.h"
#import "WCLaunchAgent.h"
#import "WCSettings.h"
#import <arpa/inet.h>
#import <libproc.h>
#import <netinet/in.h>
#import <signal.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/sysctl.h>

#define WCServerStartTimeout		30.0
#define WCServerStopTimeout			15.0
#define WCServerLaunchTimeout		3.0

@interface WCServer(Private)

- (NSString *)_outputWithArguments:(NSArray *)arguments status:(int *)status;
- (NSString *)_problemsInLog:(NSString *)log;
- (NSString *)_logFromOffset:(unsigned long long)offset;
- (unsigned long long)_logSize;

- (NSArray *)_argumentsOfProcess:(pid_t)pid;
- (BOOL)_isServerForDataPath:(NSArray *)arguments;

- (NSIndexSet *)_portsOfProcess:(pid_t)pid;
- (pid_t)_findProcess;

- (BOOL)_checkPasswords:(NSError **)error;
- (BOOL)_isPortInUse:(int)port;
- (BOOL)_checkConfig:(NSError **)error;
- (BOOL)_canStart:(NSError **)error;
- (BOOL)_launch:(NSError **)error;
- (BOOL)_sendSignal:(int)signal error:(NSError **)error;

@end


@implementation WCServer(Private)

- (NSString *)_outputWithArguments:(NSArray *)arguments status:(int *)status {
	NSTask		*task;
	NSPipe		*pipe;
	NSData		*data;
	
	pipe = [NSPipe pipe];
	task = [[[NSTask alloc] init] autorelease];
	[task setExecutableURL:[NSURL fileURLWithPath:[self executablePath]]];
	[task setArguments:arguments];
	[task setStandardInput:[NSFileHandle fileHandleWithNullDevice]];
	[task setStandardOutput:pipe];
	[task setStandardError:pipe];
	
	if(![task launchAndReturnError:NULL])
		return NULL;
	
	data = [[pipe fileHandleForReading] readDataToEndOfFile];
	[task waitUntilExit];
	
	if(status)
		*status = [task terminationStatus];
	
	return [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
}



/* "Dec 24 12:00:00 wired[123]: Error: Text" */
- (NSString *)_problemsInLog:(NSString *)log {
	NSMutableArray	*problems;
	NSString		*line, *level;
	NSRange			range;
	
	problems = [NSMutableArray array];
	
	for(line in [log componentsSeparatedByString:@"\n"]) {
		for(level in [NSArray arrayWithObjects:@"]: Fatal: ", @"]: Error: ", @"]: Warning: ", NULL]) {
			range = [line rangeOfString:level];
			
			if(range.location != NSNotFound)
				[problems addObject:[line substringFromIndex:NSMaxRange(range)]];
		}
	}
	
	return [problems componentsJoinedByString:@"\n"];
}



- (unsigned long long)_logSize {
	return [[[NSFileManager defaultManager] attributesOfItemAtPath:[[WCSettings settings] logFile] error:NULL] fileSize];
}



- (NSString *)_logFromOffset:(unsigned long long)offset {
	NSFileHandle	*fileHandle;
	NSData			*data;
	
	/* The server may have shortened the file */
	if([self _logSize] < offset)
		offset = 0;
	
	fileHandle = [NSFileHandle fileHandleForReadingAtPath:[[WCSettings settings] logFile]];
	[fileHandle seekToFileOffset:offset];
	data = [fileHandle readDataToEndOfFile];
	
	return [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
}



#pragma mark -

/* The number of arguments, the path of the program, padding and the arguments, separated by null characters */
- (NSArray *)_argumentsOfProcess:(pid_t)pid {
	NSMutableArray	*arguments;
	NSMutableData	*data;
	NSString		*string;
	const char		*p, *end;
	size_t			size;
	int				mib[] = { CTL_KERN, KERN_PROCARGS2, pid };
	int				count;
	
	if(sysctl(mib, 3, NULL, &size, NULL, 0) < 0 || size <= sizeof(count))
		return NULL;
	
	data = [NSMutableData dataWithLength:size];
	
	if(sysctl(mib, 3, [data mutableBytes], &size, NULL, 0) < 0 || size <= sizeof(count))
		return NULL;
	
	memcpy(&count, [data bytes], sizeof(count));
	p			= (const char *) [data bytes] + sizeof(count);
	end			= (const char *) [data bytes] + size;
	p			+= strnlen(p, end - p);
	arguments	= [NSMutableArray array];
	
	while(p < end && *p == '\0')
		p++;
	
	while(p < end && (int) [arguments count] < count) {
		string = [[[NSString alloc] initWithBytes:p length:strnlen(p, end - p) encoding:NSUTF8StringEncoding] autorelease];
		[arguments addObject:string ? string : @""];
		p += strnlen(p, end - p) + 1;
	}
	
	return arguments;
}



/* The path of the program is no help: an update may have moved or deleted it */
- (BOOL)_isServerForDataPath:(NSArray *)arguments {
	NSUInteger		index;
	
	if(![[[arguments firstObject] lastPathComponent] isEqualToString:@"wired"])
		return NO;
	
	index = [arguments indexOfObject:@"-d"];
	
	return (index != NSNotFound && index + 1 < [arguments count] &&
			[[[arguments objectAtIndex:index + 1] stringByResolvingSymlinksInPath]
				isEqualToString:[WCDataPath() stringByResolvingSymlinksInPath]]);
}



- (NSIndexSet *)_portsOfProcess:(pid_t)pid {
	NSMutableIndexSet		*ports;
	struct proc_fdinfo		*fds;
	struct socket_fdinfo	info;
	int						i, size, count;
	
	ports	= [NSMutableIndexSet indexSet];
	size	= (pid > 0) ? proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0) : 0;
	
	if(size <= 0)
		return ports;
	
	fds		= malloc(size);
	count	= proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, size) / (int) sizeof(*fds);
	
	for(i = 0; i < count; i++) {
		if(fds[i].proc_fdtype == PROX_FDTYPE_SOCKET &&
		   proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO, &info, sizeof(info)) == (int) sizeof(info) &&
		   info.psi.soi_kind == SOCKINFO_TCP &&
		   info.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN)
			[ports addIndex:ntohs((uint16_t) info.psi.soi_proto.pri_tcp.tcpsi_ini.insi_lport)];
	}
	
	free(fds);
	
	return ports;
}



- (pid_t)_findProcess {
	NSMutableData		*data;
	struct kinfo_proc	*processes;
	size_t				i, size;
	pid_t				pid;
	int					mib[] = { CTL_KERN, KERN_PROC, KERN_PROC_UID, (int) getuid() };
	
	if(sysctl(mib, 4, NULL, &size, NULL, 0) < 0)
		return 0;
	
	data		= [NSMutableData dataWithLength:size];
	processes	= [data mutableBytes];
	
	if(sysctl(mib, 4, processes, &size, NULL, 0) < 0)
		return 0;
	
	for(i = 0; i < size / sizeof(*processes); i++) {
		pid = processes[i].kp_proc.p_pid;
		
		/* It has started once it listens for connections and transfers; one that checks the configuration never does */
		if(strcmp(processes[i].kp_proc.p_comm, "wired") == 0 &&
		   [self _isServerForDataPath:[self _argumentsOfProcess:pid]] &&
		   [[self _portsOfProcess:pid] count] >= 2)
			return pid;
	}
	
	return 0;
}



#pragma mark -

- (BOOL)_checkPasswords:(NSError **)error {
	NSString	*name;
	
	name = [self administratorNameWithoutPassword];
	
	if(!name)
		return YES;
	
	if(error) {
		*error = WCErrorWithDescription(
			[NSString stringWithFormat:NSLocalizedString(@"The account \"%@\" needs a password", @"Start error (account)"), name],
			NSLocalizedString(@"It can administer the server, so anybody could take over the server without one. Set the password in the accounts.", @"Start error description"));
	}
	
	return NO;
}



/* The server shares its port with any other process that allows it, so it would not notice by itself */
- (BOOL)_isPortInUse:(int)port {
	struct sockaddr_in		sin;
	struct sockaddr_in6		sin6;
	int						fd, on = 1;
	BOOL					inUse;
	
	memset(&sin, 0, sizeof(sin));
	sin.sin_len			= sizeof(sin);
	sin.sin_family		= AF_INET;
	sin.sin_port		= htons(port);
	sin.sin_addr.s_addr	= htonl(INADDR_LOOPBACK);
	
	fd		= socket(AF_INET, SOCK_STREAM, 0);
	inUse	= (connect(fd, (struct sockaddr *) &sin, sizeof(sin)) == 0);
	close(fd);
	
	if(inUse)
		return YES;
	
	memset(&sin6, 0, sizeof(sin6));
	sin6.sin6_len		= sizeof(sin6);
	sin6.sin6_family	= AF_INET6;
	sin6.sin6_port		= htons(port);
	sin6.sin6_addr		= in6addr_any;
	
	fd = socket(AF_INET6, SOCK_STREAM, 0);
	setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, sizeof(on));
	inUse = (bind(fd, (struct sockaddr *) &sin6, sizeof(sin6)) < 0 && errno == EADDRINUSE);
	close(fd);
	
	return inUse;
}



- (BOOL)_checkConfig:(NSError **)error {
	WCConfig	*config;
	NSString	*output, *problems;
	int			port, status = 0;
	
	config = [[[WCConfig alloc] initWithContentsOfFile:WCExpandWiredPath(@"etc/wired.conf") error:error] autorelease];
	
	if(!config)
		return NO;
	
	port = [config intForKey:@"port"];
	
	if(![self checkPort:port error:error] || ![self checkUseOfPort:port error:error])
		return NO;
	
	output = [self _outputWithArguments:
		[[NSArray arrayWithObject:@"-t"] arrayByAddingObjectsFromArray:
			[NSArray arrayWithObjects:@"-D", @"-d", WCDataPath(), @"-f", [config path], NULL]] status:&status];
	
	if(!output || status != 0) {
		if(error) {
			problems = output ? [self _problemsInLog:output] : @"";
			
			if([problems length] == 0)
				problems = [output stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
			
			if([problems length] > 0)
				*error = WCErrorWithDescription(NSLocalizedString(@"The server cannot use its configuration", @"Start error"), problems);
			else
				*error = [[WCLaunchAgent launchAgent] programError];
		}
		
		return NO;
	}
	
	return YES;
}



/* All that can be known before, also while the server still runs */
- (BOOL)_canStart:(NSError **)error {
	return ([[WCLaunchAgent launchAgent] canStart:error] && [self _checkPasswords:error] && [self _checkConfig:error]);
}



- (BOOL)_launch:(NSError **)error {
	NSDate					*date;
	NSString				*problems;
	unsigned long long		offset;
	
	offset = [self _logSize];
	
	if(![[WCLaunchAgent launchAgent] start:error])
		return NO;
	
	date = [NSDate dateWithTimeIntervalSinceNow:WCServerStartTimeout];
	
	while([date timeIntervalSinceNow] > 0.0) {
		if([self isRunning])
			return YES;
		
		problems = [self _logFromOffset:offset];
		
		if([problems containsString:@"]: Fatal: "])
			break;
		
		if([date timeIntervalSinceNow] < WCServerStartTimeout - WCServerLaunchTimeout && ![[WCLaunchAgent launchAgent] isRunning])
			break;
		
		usleep(200000);
	}
	
	if(error) {
		problems = [self _problemsInLog:[self _logFromOffset:offset]];
		
		if([problems length] > 0)
			*error = WCErrorWithDescription(NSLocalizedString(@"The server could not be started", @"Start error"), problems);
		else
			*error = [[WCLaunchAgent launchAgent] launchError];
	}
	
	/* launchd may still try it later, when nobody expects that any more */
	if(![[WCLaunchAgent launchAgent] isRunning])
		[[WCLaunchAgent launchAgent] remove:NULL];
	
	return NO;
}



- (BOOL)_sendSignal:(int)signal error:(NSError **)error {
	pid_t		pid;
	
	pid = [self processIdentifier];
	
	if(pid > 0 && kill(pid, signal) == 0)
		return YES;
	
	if(error) {
		*error = WCErrorWithDescription(
			NSLocalizedString(@"The server does not respond", @"Signal error"),
			(pid > 0) ? [NSString stringWithUTF8String:strerror(errno)] : NSLocalizedString(@"Wired Classic is not running", @"Status"));
	}
	
	return NO;
}

@end


@implementation WCServer

+ (WCServer *)server {
	static WCServer		*server;
	
	@synchronized(self) {
		if(!server)
			server = [[self alloc] init];
	}
	
	return server;
}



#pragma mark -

- (NSString *)executablePath {
	return [[[[NSBundle mainBundle] executablePath] stringByDeletingLastPathComponent]
		stringByAppendingPathComponent:@"wired"];
}



- (NSString *)pathForSetting:(NSString *)key defaultPath:(NSString *)path {
	WCConfig	*config;
	
	config = [[[WCConfig alloc] initWithContentsOfFile:WCExpandWiredPath(@"etc/wired.conf") error:NULL] autorelease];
	
	return config ? [config pathForKey:key] : WCExpandWiredPath(path);
}



- (NSString *)version {
	return [[self _outputWithArguments:[NSArray arrayWithObject:@"-v"] status:NULL]
		stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}



#pragma mark -

- (pid_t)processIdentifier {
	NSString	*string;
	pid_t		pid;
	
	string	= [NSString stringWithContentsOfFile:[self pathForSetting:@"pid" defaultPath:@"wired.pid"]
										encoding:NSUTF8StringEncoding
										   error:NULL];
	pid		= [string intValue];
	
	/* The file stays behind after a crash and the number may belong to another process now, even another server */
	if(pid > 0 && [self _isServerForDataPath:[self _argumentsOfProcess:pid]])
		return pid;
	
	/* The server could not write it, or its place in the configuration has changed */
	return [self _findProcess];
}



- (BOOL)isRunning {
	return ([self processIdentifier] > 0);
}



/* The port the process listens on, which the configuration may not say any more */
- (int)port {
	NSIndexSet		*ports;
	
	ports = [self _portsOfProcess:[self processIdentifier]];
	
	/* The next one is for transfers */
	return ([ports count] > 0) ? (int) [ports firstIndex] : 0;
}



- (NSArray *)status {
	NSString	*string;
	NSArray		*status;
	
	string = [NSString stringWithContentsOfFile:[self pathForSetting:@"status" defaultPath:@"wired.status"]
									   encoding:NSUTF8StringEncoding
										  error:NULL];
	status = [[string stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
		componentsSeparatedByString:@" "];
	
	return ([status count] >= 9) ? status : NULL;
}



#pragma mark -

- (NSString *)administratorNameWithoutPassword {
	WCAccounts	*users, *groups;
	
	users	= [[[WCAccounts alloc] initWithContentsOfFile:[self pathForSetting:@"users" defaultPath:@"users"]
												  type:WCAccountUser
												 error:NULL] autorelease];
	groups	= [[[WCAccounts alloc] initWithContentsOfFile:[self pathForSetting:@"groups" defaultPath:@"groups"]
												  type:WCAccountGroup
												 error:NULL] autorelease];
	
	return [[users administratorWithoutPasswordInGroups:groups] name];
}



- (BOOL)checkPort:(int)port error:(NSError **)error {
	if(port >= 1 && port <= 65534)
		return YES;
	
	if(error) {
		*error = WCErrorWithDescription(
			NSLocalizedString(@"The port number is not valid", @"Start error"),
			NSLocalizedString(@"Enter a port between 1 and 65534 in the settings.", @"Start error description"));
	}
	
	return NO;
}



/* The server itself makes room when it is restarted */
- (BOOL)checkUseOfPort:(int)port error:(NSError **)error {
	NSIndexSet	*ports;
	
	ports = [self _portsOfProcess:[self processIdentifier]];
	
	if(([ports containsIndex:port] || ![self _isPortInUse:port]) && ([ports containsIndex:port + 1] || ![self _isPortInUse:port + 1]))
		return YES;
	
	if(error) {
		*error = WCErrorWithDescription(
			[NSString stringWithFormat:NSLocalizedString(@"Port %d or %d is already in use", @"Start error (port, port)"), port, port + 1],
			NSLocalizedString(@"Another program, perhaps another Wired Classic server, uses it. Quit that program or choose another port in the settings.", @"Start error description"));
	}
	
	return NO;
}



- (BOOL)start:(NSError **)error {
	return ([self isRunning] || ([self _canStart:error] && [self _launch:error]));
}



- (BOOL)stop:(NSError **)error {
	NSDate		*date;
	pid_t		pid;
	
	pid = [self processIdentifier];
	
	if(![self _sendSignal:SIGTERM error:error])
		return NO;
	
	date = [NSDate dateWithTimeIntervalSinceNow:WCServerStopTimeout];
	
	while(kill(pid, 0) == 0) {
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
	
	return [[WCLaunchAgent launchAgent] remove:error];
}



/* A server that runs is only stopped if another one can take its place */
- (BOOL)restart:(NSError **)error {
	NSString	*program;
	
	if(![self isRunning])
		return [self start:error];
	
	program = [[self _argumentsOfProcess:[self processIdentifier]] firstObject];
	
	if(![self _canStart:error] || ![self stop:error])
		return NO;
	
	if([self _launch:error])
		return YES;
	
	/* After an update, the previous version may still be there, which is better than none */
	if(![program isEqualToString:[self executablePath]] && [[NSFileManager defaultManager] isExecutableFileAtPath:program])
		[[WCLaunchAgent launchAgent] startProgram:program error:NULL];
	
	return NO;
}



- (BOOL)reload:(NSError **)error {
	return [self _sendSignal:SIGHUP error:error];
}



- (BOOL)registerWithTrackers:(NSError **)error {
	return [self _sendSignal:SIGUSR1 error:error];
}



- (BOOL)indexFiles:(NSError **)error {
	return [self _sendSignal:SIGUSR2 error:error];
}



#pragma mark -

- (BOOL)startsAtLogin {
	return [[WCLaunchAgent launchAgent] startsAtLogin];
}



- (BOOL)setStartsAtLogin:(BOOL)value error:(NSError **)error {
	/* Nobody could enter a password when the server starts by itself */
	if(value && ![self _checkPasswords:error])
		return NO;
	
	return [[WCLaunchAgent launchAgent] setStartsAtLogin:value error:error];
}



- (BOOL)updateLaunchAgent:(NSError **)error {
	return [[WCLaunchAgent launchAgent] update:error];
}



/* An update replaces the file while the process still runs the previous one */
- (BOOL)needsRestartAfterUpdate {
	struct proc_regionwithpathinfo	info;
	struct stat						sb;
	pid_t							pid;
	
	pid = [self processIdentifier];
	
	if(pid <= 0 || stat([[self executablePath] fileSystemRepresentation], &sb) < 0 ||
	   proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, 0, &info, sizeof(info)) < (int) sizeof(info))
		return NO;
	
	return (info.prp_vip.vip_vi.vi_stat.vst_dev != (uint32_t) sb.st_dev || info.prp_vip.vip_vi.vi_stat.vst_ino != sb.st_ino);
}

@end
