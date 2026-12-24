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
#import "WCCertificate.h"
#import "WCConfig.h"
#import "WCInstaller.h"
#import "WCLaunchAgent.h"
#import "WCServer.h"
#import "WCSettings.h"
#import <WiredFoundation/WiredFoundation.h>
#import <arpa/inet.h>
#import <netinet/in.h>
#import <sys/socket.h>
#import <sys/stat.h>

#define WTAssert(condition) \
	WTCheck((condition), #condition, __LINE__)

static NSUInteger		failures;


static void WTCheck(BOOL success, const char *condition, int line) {
	if(!success) {
		fprintf(stderr, "Line %d failed: %s\n", line, condition);
		failures++;
	}
}



static NSString * WTRead(NSString *path) {
	return [NSString stringWithContentsOfFile:WCExpandWiredPath(path) encoding:NSUTF8StringEncoding error:NULL];
}



static void WTWrite(NSString *string, NSString *path) {
	[string writeToFile:WCExpandWiredPath(path) atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}



static mode_t WTMode(NSString *path) {
	struct stat		sb;
	
	return (stat([WCExpandWiredPath(path) fileSystemRepresentation], &sb) == 0) ? (sb.st_mode & 0777) : 0;
}



/* Listens on the port; pass 0 to get a free one */
static int WTListen(int *port) {
	struct sockaddr_in	sin;
	socklen_t			length = sizeof(sin);
	int					fd;
	
	memset(&sin, 0, sizeof(sin));
	sin.sin_len			= sizeof(sin);
	sin.sin_family		= AF_INET;
	sin.sin_port		= htons(*port);
	sin.sin_addr.s_addr	= htonl(INADDR_LOOPBACK);
	
	fd = socket(AF_INET, SOCK_STREAM, 0);
	
	if(bind(fd, (struct sockaddr *) &sin, sizeof(sin)) < 0 || listen(fd, 1) < 0) {
		close(fd);
		
		return -1;
	}
	
	getsockname(fd, (struct sockaddr *) &sin, &length);
	*port = ntohs(sin.sin_port);
	
	return fd;
}



static int WTFreePort(void) {
	int		fd, transferfd, port, transferPort;
	
	while(YES) {
		port			= 0;
		fd				= WTListen(&port);
		transferPort	= port + 1;
		transferfd		= WTListen(&transferPort);
		
		close(fd);
		
		if(transferfd >= 0) {
			close(transferfd);
			
			return port;
		}
	}
}



static BOOL WTWaitForLog(NSString *string) {
	NSUInteger		i;
	
	for(i = 0; i < 50; i++) {
		if([WTRead(@"wired.log") containsString:string])
			return YES;
		
		usleep(100000);
	}
	
	return NO;
}



/* Logs in like a client and returns the code of the last reply, 201 for success */
static int WTLogin(int port, NSString *user, NSString *password) {
	NSInputStream		*inputStream;
	NSOutputStream		*outputStream;
	NSDictionary		*settings;
	NSData				*data;
	NSString			*command;
	uint8_t				buffer[1024];
	NSInteger			i, bytes;
	int					code = 0, digits = 0;
	BOOL				inCode = YES;
	
	[NSStream getStreamsToHostWithName:@"127.0.0.1" port:port inputStream:&inputStream outputStream:&outputStream];
	settings = [NSDictionary dictionaryWithObject:[NSNumber numberWithBool:NO] forKey:(id) kCFStreamSSLValidatesCertificateChain];
	[inputStream setProperty:NSStreamSocketSecurityLevelNegotiatedSSL forKey:NSStreamSocketSecurityLevelKey];
	[inputStream setProperty:settings forKey:(id) kCFStreamPropertySSLSettings];
	[inputStream open];
	[outputStream open];
	
	command = [NSString stringWithFormat:@"HELLO\4NICK test\4USER %@\4PASS %@\4", user, [password length] > 0 ? [password SHA1] : @""];
	data = [command dataUsingEncoding:NSUTF8StringEncoding];
	[outputStream write:[data bytes] maxLength:[data length]];
	
	while(code != 201 && code < 500 && (bytes = [inputStream read:buffer maxLength:sizeof(buffer)]) > 0) {
		for(i = 0; i < bytes && code != 201 && !(code >= 500 && digits == 3); i++) {
			if(buffer[i] == 4) {
				inCode = YES;
				code = digits = 0;
			}
			else if(inCode && buffer[i] >= '0' && buffer[i] <= '9' && digits < 3) {
				code = code * 10 + buffer[i] - '0';
				digits++;
			}
			else {
				inCode = NO;
			}
		}
	}
	
	[inputStream close];
	[outputStream close];
	
	return code;
}



static BOOL WTSetPassword(NSString *password) {
	WCAccounts		*users;
	BOOL			success;
	
	users = [[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"users") type:WCAccountUser error:NULL];
	[[users accountWithName:@"admin"] setPassword:password];
	success = [users save:NULL];
	[users release];
	
	return success;
}



static int WTRun(NSString *path, NSArray *arguments) {
	NSTask		*task;
	
	task = [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:path] arguments:arguments error:NULL terminationHandler:NULL];
	[task waitUntilExit];
	
	return [task terminationStatus];
}



static BOOL WTWaitUntilRunning(void) {
	NSUInteger		i;
	
	for(i = 0; i < 150 && ![[WCServer server] isRunning]; i++)
		usleep(100000);
	
	return [[WCServer server] isRunning];
}



#pragma mark -

static void WTTestConfig(void) {
	NSString	*text;
	WCConfig	*config;
	NSError		*error = NULL;
	
	text = @"# comment ä\nname = Müllers Server\nunknown key = keep me\nport=2000\n\n"
		@"tracker = wiredtracker://a/\n# between\ntracker = wiredtracker://b/Chat\n"
		@"#url = wired://example/\nindex = files.index\nzeroconf = YES\ndescription = a = b\n";
	WTWrite(text, @"test.conf");
	
	config = [[WCConfig alloc] initWithContentsOfFile:WCExpandWiredPath(@"test.conf") error:&error];
	WTAssert([[config stringForKey:@"name"] isEqualToString:@"Müllers Server"]);
	WTAssert([[config stringForKey:@"description"] isEqualToString:@"a = b"]);
	WTAssert([config intForKey:@"port"] == 2000);
	WTAssert([config boolForKey:@"zeroconf"]);
	WTAssert([[config arrayForKey:@"tracker"] count] == 2);
	
	/* Setting the same values changes nothing */
	[config setString:@"2000" forKey:@"port"];
	[config setString:@"" forKey:@"missing"];
	WTAssert(![config isChanged]);
	WTAssert([config save:&error]);
	WTAssert([WTRead(@"test.conf") isEqualToString:text]);
	
	/* Another program changes the file in between */
	text = [text stringByReplacingOccurrencesOfString:@"keep me" withString:@"changed outside"];
	WTWrite(text, @"test.conf");
	WTAssert([config isChangedOnDisk]);
	
	[config setString:@"日本語\nサーバ" forKey:@"name"];
	[config setString:@"wired://me/" forKey:@"url"];
	[config setString:@"" forKey:@"index"];
	[config setString:@"5" forKey:@"total downloads"];
	[config setArray:[NSArray arrayWithObject:@"wiredtracker://c/"] forKey:@"tracker"];
	WTAssert([config isChanged]);
	WTAssert([config save:&error]);
	WTAssert(![config isChanged] && ![config isChangedOnDisk]);
	WTAssert([WTRead(@"test.conf") isEqualToString:
		@"# comment ä\nname = 日本語 サーバ\nunknown key = changed outside\nport=2000\n\n"
		@"tracker = wiredtracker://c/\n# between\n"
		@"#url = wired://example/\nurl = wired://me/\nzeroconf = YES\ndescription = a = b\ntotal downloads = 5\n"]);
	
	[config release];
	
	[[NSData dataWithBytes:"name = \xe4\n" length:9] writeToFile:WCExpandWiredPath(@"latin1.conf") atomically:YES];
	error = NULL;
	config = [[WCConfig alloc] initWithContentsOfFile:WCExpandWiredPath(@"latin1.conf") error:&error];
	WTAssert(!config && error);
}



static void WTTestAccounts(void) {
	NSString	*text;
	WCAccounts	*users, *groups;
	WCAccount	*account;
	NSError		*error = NULL;
	
	text = @"# users\n\nadmin:$pbkdf2-sha256$600000$c2FsdA$aGFzaA::1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:0:0:0:0:1:files/ä:future\n"
		@"jörg:da39a3ee5e6b4b0d3255bfef95601890afd80709:staff:1\n"
		@"guest:::1:0:1:0:1:1:0:0:0:0:0:0:0:0:0:0:0:0:100000:0:0:0:0\n";
	WTWrite(text, @"test.users");
	chmod([WCExpandWiredPath(@"test.users") fileSystemRepresentation], 0600);
	
	users = [[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"test.users") type:WCAccountUser error:&error];
	WTAssert([[users accounts] count] == 3);
	WTAssert(![users isChanged]);
	WTAssert([users save:&error]);
	WTAssert([WTRead(@"test.users") isEqualToString:text]);
	
	account = [users accountWithName:@"admin"];
	WTAssert([[account password] isEqualToString:@"$pbkdf2-sha256$600000$c2FsdA$aGFzaA"]);
	WTAssert([account banUsers] && [account setTopic]);
	[account setBanUsers:NO];
	
	/* Short records are read, and written completely */
	account = [users accountWithName:@"jörg"];
	WTAssert([account getUserInfo] && ![account download]);
	[account setDownload:YES];
	
	account = [users accountWithName:@"guest"];
	WTAssert([account downloadSpeed] == 100000);
	[account setPassword:@"wired"];
	
	/* The server upgrades a password while the application has the old one */
	WTWrite([text stringByReplacingOccurrencesOfString:@"da39a3ee5e6b4b0d3255bfef95601890afd80709" withString:@"$new$hash"], @"test.users");
	chmod([WCExpandWiredPath(@"test.users") fileSystemRepresentation], 0600);
	WTAssert([users isChangedOnDisk]);
	
	account = [[[WCAccount alloc] initWithName:@"#new:\nuser" type:WCAccountUser] autorelease];
	WTAssert([[account name] isEqualToString:@"newuser"]);
	[users addAccount:account];
	
	WTAssert([users save:&error]);
	text = [NSString stringWithFormat:
		@"# users\n\nadmin:$pbkdf2-sha256$600000$c2FsdA$aGFzaA::1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:0:1:0:0:0:0:1:files/ä:future\n"
		@"jörg:$new$hash:staff:1:0:0:0:1:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0\n"
		@"guest:%@::1:0:1:0:1:1:0:0:0:0:0:0:0:0:0:0:0:0:100000:0:0:0:0\n"
		@"newuser:::1:0:1:0:1:1:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0\n",
		[@"wired" SHA1]];
	WTAssert([WTRead(@"test.users") isEqualToString:text]);
	WTAssert(WTMode(@"test.users") == 0600);
	
	[users deleteAccount:[users accountWithName:@"guest"]];
	WTAssert([users isChanged] && [users save:&error]);
	WTAssert(![WTRead(@"test.users") containsString:@"guest"]);
	[users release];
	
	/* Groups have neither password nor group */
	text = @"staff:1:0:1:0:1:1:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:1\n";
	WTWrite(text, @"test.groups");
	groups = [[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"test.groups") type:WCAccountGroup error:&error];
	account = [groups accountWithName:@"staff"];
	WTAssert([account getUserInfo] && ![account broadcast] && [account postNews] && [account setTopic]);
	[account setBroadcast:YES];
	WTAssert([groups save:&error]);
	WTAssert([WTRead(@"test.groups") isEqualToString:@"staff:1:1:1:0:1:1:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:1\n"]);
	[groups release];
}



static void WTTestInstaller(void) {
	NSFileManager	*manager;
	NSString		*root, *oldPath;
	WCConfig		*config;
	NSError			*error = NULL;
	NSArray			*before;
	
	manager = [NSFileManager defaultManager];
	
	WTAssert(![WCInstaller isInstalled]);
	WTAssert([WCInstaller installDefaults:&error]);
	WTAssert([WCInstaller isInstalled]);
	WTAssert(WTMode(@"") == 0700 && WTMode(@"etc") == 0700);
	WTAssert(WTMode(@"users") == 0600 && WTMode(@"groups") == 0600 && WTMode(@"etc/wired.conf") == 0600);
	WTAssert([manager fileExistsAtPath:WCExpandWiredPath(@"files/Drop Box/.wired/type")]);
	WTAssert([WTRead(@"etc/wired.conf") containsString:@"# Port number to listen on."]);
	
	config = [[[WCConfig alloc] initWithContentsOfFile:WCExpandWiredPath(@"etc/wired.conf") error:&error] autorelease];
	WTAssert([[config stringForKey:@"user"] isEqualToString:NSUserName()]);
	
	/* Import what was just created as if it were an old installation */
	root	= [[WCDataPath() copy] autorelease];
	oldPath	= [root stringByAppendingPathExtension:@"old"];
	WTAssert([manager moveItemAtPath:root toPath:oldPath error:&error]);
	
	config = [[[WCConfig alloc] initWithContentsOfFile:[oldPath stringByAppendingPathComponent:@"etc/wired.conf"] error:&error] autorelease];
	[config setString:@"nobody" forKey:@"user"];
	[config setString:@"Old" forKey:@"name"];
	[config setString:[oldPath stringByAppendingPathComponent:@"files"] forKey:@"files"];
	WTAssert([config save:&error]);
	[@"not a server" writeToFile:[oldPath stringByAppendingPathComponent:@"wired"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	[@"photo" writeToFile:[oldPath stringByAppendingPathComponent:@"files/photo"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	before = [manager subpathsOfDirectoryAtPath:oldPath error:NULL];
	
	WTAssert([WCInstaller hasInstallationAtPath:oldPath]);
	WTAssert([WCInstaller importInstallationAtPath:oldPath error:&error]);
	WTAssert([[manager subpathsOfDirectoryAtPath:oldPath error:NULL] isEqualToArray:before]);
	WTAssert([WTRead(@"files/photo") isEqualToString:@"photo"]);
	WTAssert(![manager fileExistsAtPath:WCExpandWiredPath(@"wired")]);
	
	config = [[[WCConfig alloc] initWithContentsOfFile:WCExpandWiredPath(@"etc/wired.conf") error:&error] autorelease];
	WTAssert([[config stringForKey:@"name"] isEqualToString:@"Old"]);
	WTAssert([[config stringForKey:@"files"] isEqualToString:@"files"]);
	WTAssert([[config stringForKey:@"user"] isEqualToString:NSUserName()]);
	WTAssert(WTMode(@"etc/wired.conf") == 0600);
	
	[manager removeItemAtPath:oldPath error:NULL];
}



static void WTTestServer(void) {
	WCServer		*server;
	WCConfig		*config;
	WCCertificate	*certificate;
	NSError			*error = NULL;
	pid_t			pid;
	int				fd, port;
	
	server	= [WCServer server];
	port	= WTFreePort();
	config	= [[[WCConfig alloc] initWithContentsOfFile:WCExpandWiredPath(@"etc/wired.conf") error:&error] autorelease];
	
	[config setString:@"127.0.0.1" forKey:@"address"];
	[config setString:@"no" forKey:@"zeroconf"];
	[config setArray:NULL forKey:@"tracker"];
	[config setString:[NSString stringWithFormat:@"%d", port] forKey:@"port"];
	WTAssert([config save:&error]);
	
	WTAssert([[server version] hasPrefix:@"Wired "]);
	WTAssert(![server isRunning]);
	WTAssert(![server reload:&error] && error);
	
	/* The administrator that ships with the server has no password */
	WTAssert([[server administratorNameWithoutPassword] isEqualToString:@"admin"]);
	WTAssert(![server start:&error] && [[error localizedDescription] containsString:@"admin"]);
	WTAssert(![server setStartsAtLogin:YES error:&error] && ![server startsAtLogin]);
	WTAssert(![server isRunning]);
	WTAssert(WTSetPassword(@"stopped"));
	WTAssert(![server administratorNameWithoutPassword]);
	
	/* Port in use */
	fd = WTListen(&port);
	error = NULL;
	WTAssert(![server start:&error] && [[error localizedDescription] containsString:@"in use"]);
	close(fd);
	
	/* Invalid configuration */
	[config setString:@"0" forKey:@"port"];
	[config save:&error];
	error = NULL;
	WTAssert(![server start:&error] && error);
	[config setString:[NSString stringWithFormat:@"%d", port] forKey:@"port"];
	[config save:&error];
	
	/* An address that does not exist here makes the server itself fail */
	[config setString:@"192.0.2.1" forKey:@"address"];
	[config save:&error];
	error = NULL;
	WTAssert(![server start:&error] && [[error localizedRecoverySuggestion] containsString:@"192.0.2.1"]);
	[config setString:@"127.0.0.1" forKey:@"address"];
	[config save:&error];
	
	error = NULL;
	WTAssert([server start:&error]);
	
	if(error)
		fprintf(stderr, "%s\n", [[error description] UTF8String]);
	
	pid = [server processIdentifier];
	WTAssert(pid > 0 && [server isRunning]);
	WTAssert([server port] == port);
	WTAssert([[server status] count] == 9);
	WTAssert(WTLogin(port, @"admin", @"stopped") == 201);
	WTAssert(WTLogin(port, @"admin", @"") >= 500);
	
	WTAssert(WTSetPassword(@"running"));
	WTAssert(WTLogin(port, @"admin", @"running") == 201);
	WTAssert(WTLogin(port, @"admin", @"stopped") >= 500);
	
	/* The server stores the certificate that it creates */
	certificate = [[[WCCertificate alloc] initWithContentsOfFile:WCExpandWiredPath(@"etc/certificate.pem")] autorelease];
	WTAssert([certificate keyBits] >= 2048 && [[certificate fingerprint] length] == 95);
	
	WTAssert([server reload:&error] && WTWaitForLog(@"Signal HUP received"));
	WTAssert([server indexFiles:&error] && WTWaitForLog(@"Signal USR2 received"));
	WTAssert([server registerWithTrackers:&error] && WTWaitForLog(@"Signal USR1 ignored"));
	WTAssert([server processIdentifier] == pid);
	
	WTAssert([server restart:&error]);
	WTAssert([server isRunning] && [server processIdentifier] != pid);
	
	WTAssert([server stop:&error]);
	WTAssert(![server isRunning] && ![server status]);
	
	/* The password changes while the server starts */
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
		WTAssert([server start:NULL]);
	});
	usleep(100000);
	WTAssert(WTSetPassword(@"starting"));
	WTAssert(WTWaitUntilRunning());
	WTAssert(WTLogin(port, @"admin", @"starting") == 201);
	WTAssert(WTLogin(port, @"admin", @"running") >= 500);
}



/* Replaces the server like an update of the application, with other code and another ad hoc signature */
static void WTTestUpdate(void) {
	NSFileManager	*manager;
	WCServer		*server;
	WCLaunchAgent	*agent;
	NSString		*path, *oldPath, *domain;
	NSError			*error = NULL;
	pid_t			pid;
	
	manager	= [NSFileManager defaultManager];
	server	= [WCServer server];
	agent	= [WCLaunchAgent launchAgent];
	path	= [server executablePath];
	oldPath	= [path stringByAppendingString:@".old"];
	domain	= [NSString stringWithFormat:@"gui/%u", getuid()];
	pid		= [server processIdentifier];
	
	WTAssert([server setStartsAtLogin:YES error:&error] && [server startsAtLogin]);
	WTAssert(![server needsRestartAfterUpdate] && ![agent isOutdated]);
	
	[manager removeItemAtPath:oldPath error:NULL];
	WTAssert([manager moveItemAtPath:path toPath:oldPath error:&error]);
	WTAssert([manager copyItemAtPath:oldPath toPath:path error:&error]);
	WTAssert(WTRun(@"/usr/bin/codesign", [NSArray arrayWithObjects:@"--force", @"--sign", @"-", @"--identifier", @"updated", path, NULL]) == 0);
	
	/* The previous version still runs and is found, although its file is gone */
	WTAssert([server isRunning] && [server processIdentifier] == pid);
	WTAssert([server needsRestartAfterUpdate]);
	WTAssert([server restart:&error]);
	WTAssert([server isRunning] && [server processIdentifier] != pid);
	WTAssert(![server needsRestartAfterUpdate]);
	
	/* Log out and in: the job is gone, then launchd loads the file */
	WTAssert([agent remove:&error] && ![server isRunning]);
	WTAssert(WTRun(@"/bin/launchctl", [NSArray arrayWithObjects:@"bootstrap", domain, [agent loginPath], NULL]) == 0);
	WTAssert(WTRun(@"/bin/launchctl", [NSArray arrayWithObjects:@"kickstart", [domain stringByAppendingPathComponent:[agent label]], NULL]) == 0);
	WTAssert(WTWaitUntilRunning());
	
	/* A changed setting reaches the file for the next login */
	[[WCSettings settings] setLogFileLines:500];
	WTAssert([agent isOutdated] && [server updateLaunchAgent:&error] && ![agent isOutdated]);
	
	/* The application was moved: the file still names the old place */
	WTAssert([[NSString stringWithContentsOfFile:[agent loginPath] encoding:NSUTF8StringEncoding error:NULL] containsString:path]);
	WTAssert([[[NSString stringWithContentsOfFile:[agent loginPath] encoding:NSUTF8StringEncoding error:NULL]
		stringByReplacingOccurrencesOfString:path withString:@"/moved/wired"]
		writeToFile:[agent loginPath] atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	WTAssert([agent isOutdated] && [server restart:&error] && ![agent isOutdated]);
	
	/* A server that ends without a word */
	WTAssert([server stop:&error]);
	WTWrite(@"#!/bin/sh\n[ \"$1\" = -t ] && exit 0\nexit 78\n", @"fake");
	[manager removeItemAtPath:path error:NULL];
	[manager moveItemAtPath:WCExpandWiredPath(@"fake") toPath:path error:NULL];
	chmod([path fileSystemRepresentation], 0755);
	error = NULL;
	WTAssert(![server start:&error] && [[error localizedRecoverySuggestion] containsString:@"78"]);
	
	[manager removeItemAtPath:path error:NULL];
	[manager moveItemAtPath:oldPath toPath:path error:NULL];
	
	WTAssert([server setStartsAtLogin:NO error:&error] && ![server startsAtLogin]);
	WTAssert([agent remove:&error] && ![agent isRunning]);
}



int main(int argc, const char *argv[]) {
	@autoreleasepool {
		NSString	*path;
		
		path = [NSTemporaryDirectory() stringByAppendingPathComponent:
			[NSString stringWithFormat:@"WiredServerTest-%@", [[NSUUID UUID] UUIDString]]];
		setenv([WCDataPathEnvironmentKey UTF8String], [path fileSystemRepresentation], 1);
		
		WTTestInstaller();
		WTTestConfig();
		WTTestAccounts();
		WTTestServer();
		WTTestUpdate();
		
		/* Also after a failure nothing may stay behind */
		[[WCLaunchAgent launchAgent] remove:NULL];
		
		[[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
	}
	
	if(failures > 0)
		fprintf(stderr, "%lu checks failed\n", (unsigned long) failures);
	
	return (failures > 0) ? 1 : 0;
}
