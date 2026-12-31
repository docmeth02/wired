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
#import <sys/file.h>
#import <sys/socket.h>
#import <sys/stat.h>

#define WTAssert(condition) \
	WTCheck((condition) ? YES : NO, #condition, __LINE__)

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



/* Listens on the port, or returns -1 if it is in use */
static int WTListen(int port) {
	struct sockaddr_in	sin;
	int					fd;
	
	memset(&sin, 0, sizeof(sin));
	sin.sin_len			= sizeof(sin);
	sin.sin_family		= AF_INET;
	sin.sin_port		= htons(port);
	sin.sin_addr.s_addr	= htonl(INADDR_LOOPBACK);
	
	fd = socket(AF_INET, SOCK_STREAM, 0);
	
	if(bind(fd, (struct sockaddr *) &sin, sizeof(sin)) < 0 || listen(fd, 1) < 0) {
		close(fd);
		
		return -1;
	}
	
	return fd;
}



static int WTFreePort(void) {
	int		fd, transferfd, port;
	
	while(YES) {
		/* Between the ports of the integration tests and those that the system hands out by itself */
		port		= 32000 + arc4random_uniform(13000);
		fd			= WTListen(port);
		transferfd	= WTListen(port + 1);
		
		if(fd >= 0)
			close(fd);
		
		if(transferfd >= 0)
			close(transferfd);
		
		if(fd >= 0 && transferfd >= 0)
			return port;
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



/* The server writes its status right after the process number, which "start:" waits for */
static BOOL WTWaitForStatus(WCServer *server) {
	NSUInteger		i;
	
	for(i = 0; i < 50; i++) {
		if([[server status] count] == 9)
			return YES;
		
		usleep(100000);
	}
	
	return NO;
}



/* Waits for a scheduled stream, which may never open or answer */
static BOOL WTWaitForStream(BOOL (^condition)(void)) {
	NSDate		*date;
	
	date = [NSDate dateWithTimeIntervalSinceNow:10.0];
	
	while(!condition()) {
		if([date timeIntervalSinceNow] < 0.0)
			return NO;
		
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
	}
	
	return YES;
}



/* Logs in like a client and returns the code of the last reply, 201 for success, or 0 without a connection */
static int WTTryLogin(int port, NSString *user, NSString *password) {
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
	[inputStream scheduleInRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
	[outputStream scheduleInRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
	[inputStream open];
	[outputStream open];
	
	command = [NSString stringWithFormat:@"HELLO\4NICK test\4USER %@\4PASS %@\4", user, [password length] > 0 ? [password SHA1] : @""];
	data = [command dataUsingEncoding:NSUTF8StringEncoding];
	
	if(WTWaitForStream(^{ return (BOOL) ([outputStream hasSpaceAvailable] || [outputStream streamStatus] >= NSStreamStatusAtEnd); }))
		[outputStream write:[data bytes] maxLength:[data length]];
	
	while(code != 201 && code < 500 &&
		  WTWaitForStream(^{ return (BOOL) ([inputStream hasBytesAvailable] || [inputStream streamStatus] >= NSStreamStatusAtEnd); }) &&
		  (bytes = [inputStream read:buffer maxLength:sizeof(buffer)]) > 0) {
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



static int WTLogin(int port, NSString *user, NSString *password) {
	NSUInteger		i;
	int				code = 0;
	
	for(i = 0; i < 3 && code == 0; i++)
		code = WTTryLogin(port, user, password);
	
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
		@"#url = wired://example/\nindex = files.index\nzeroconf = YES\nregister = True\ndescription = a = b\n";
	WTWrite(text, @"test.conf");
	
	config = [[WCConfig alloc] initWithContentsOfFile:WCExpandWiredPath(@"test.conf") error:&error];
	WTAssert([[config stringForKey:@"name"] isEqualToString:@"Müllers Server"]);
	WTAssert([[config stringForKey:@"description"] isEqualToString:@"a = b"]);
	WTAssert([config intForKey:@"port"] == 2000);
	WTAssert([config boolForKey:@"zeroconf"]);
	WTAssert([config boolForKey:@"register"]);
	WTAssert(![config boolForKey:@"legacy tls"]);
	WTAssert([[config arrayForKey:@"tracker"] count] == 2);
	
	/* The server uses its defaults for what is missing */
	WTAssert([[config stringForKey:@"client downloads"] isEqualToString:@"1"]);
	WTAssert([[config pathForKey:@"files"] isEqualToString:WCExpandWiredPath(@"files")]);
	WTAssert([[config stringForKey:@"total download speed"] isEqualToString:@""]);
	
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
	[config setString:@"yes" forKey:@"legacy tls"];
	[config setArray:[NSArray arrayWithObject:@"wiredtracker://c/"] forKey:@"tracker"];
	WTAssert([config isChanged]);
	WTAssert([config save:&error]);
	WTAssert(![config isChanged] && ![config isChangedOnDisk]);
	WTAssert([WTRead(@"test.conf") isEqualToString:
		@"# comment ä\nname = 日本語 サーバ\nunknown key = changed outside\nport=2000\n\n"
		@"tracker = wiredtracker://c/\n# between\n"
		@"#url = wired://example/\nurl = wired://me/\nzeroconf = YES\nregister = True\ndescription = a = b\nlegacy tls = yes\ntotal downloads = 5\n"]);
	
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
	NSString	*password;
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
	password = [[[account password] retain] autorelease];
	WTAssert([password hasPrefix:@"$pbkdf2-sha256$i=600000$"] && [password length] == 24 + 24 + 1 + 44);
	WTAssert(![password containsString:[@"wired" SHA1]]);
	[account setPassword:@"wired"];
	WTAssert(![[account password] isEqualToString:password]);
	password = [account password];
	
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
		password];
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
	
	/* Names are unique, and a renamed group keeps its members */
	WTWrite(@"anna::staff:0\nbert::other:0\n", @"test.users");
	users = [[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"test.users") type:WCAccountUser error:&error];
	WTAssert(![users renameAccount:[users accountWithName:@"anna"] toName:@"bert"]);
	WTAssert(![users renameAccount:[users accountWithName:@"anna"] toName:@"#be:rt"]);
	WTAssert(![users renameAccount:[users accountWithName:@"anna"] toName:@":"]);
	WTAssert([users accountWithName:@"anna"] && ![users isChanged]);
	WTAssert([users renameAccount:[users accountWithName:@"anna"] toName:@"anne"]);
	WTAssert([groups renameAccount:account toName:@"crew"]);
	[users replaceGroup:@"staff" withGroup:@"crew"];
	WTAssert([users save:&error] && [groups save:&error]);
	WTAssert([WTRead(@"test.users") hasPrefix:@"anne::crew:0"] && [WTRead(@"test.users") containsString:@"\nbert::other:0"]);
	WTAssert([WTRead(@"test.groups") hasPrefix:@"crew:1:1:"]);
	
	/* Rights can come from the group */
	WTAssert(![users administratorWithoutPasswordInGroups:groups]);
	[account setKickUsers:YES];
	WTAssert([users administratorWithoutPasswordInGroups:groups] == [users accountWithName:@"anne"]);
	[[users accountWithName:@"anne"] setPassword:@"wired"];
	WTAssert(![users administratorWithoutPasswordInGroups:groups]);
	[[users accountWithName:@"bert"] setBanUsers:YES];
	WTAssert([users administratorWithoutPasswordInGroups:groups] == [users accountWithName:@"bert"]);
	[users release];
	[groups release];
}



/* The server gives an identity to each account, which tells apart those with the same name */
static void WTTestIdentities(void) {
	NSString	*anna, *bert, *text, *fields, *other, *renamed;
	WCAccounts	*users, *groups;
	WCAccount	*account;
	NSError		*error;
	NSUInteger	i;
	
	fields	= @":::1:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:/a";
	anna	= [NSString stringWithFormat:@"anna%@:id=11111111111111111111111111111111:rights=invite=1:marker=x:\n", fields];
	bert	= [NSString stringWithFormat:@"bert%@:id=22222222222222222222222222222222\n", fields];
	text	= [anna stringByAppendingString:bert];
	other	= [anna stringByReplacingOccurrencesOfString:@"id=1" withString:@"id=3"];
	renamed	= [anna stringByReplacingOccurrencesOfString:@"anna" withString:@"carl"];
	
	/* Both changes and deletions */
	for(i = 0; i < 2; i++) {
		WTWrite(text, @"test.users");
		users = [[[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"test.users") type:WCAccountUser error:&error] autorelease];
		account = [users accountWithName:@"anna"];
		
		if(i == 0)
			[account setBroadcast:YES];
		else
			[users deleteAccount:account];
		
		/* Another account has the name now, also one to which the server has not given an identity yet */
		for(NSString *line in [NSArray arrayWithObjects:
				other,
				[renamed stringByAppendingString:other],
				[anna stringByReplacingOccurrencesOfString:@":id=11111111111111111111111111111111" withString:@""],
				NULL]) {
			WTWrite([line stringByAppendingString:bert], @"test.users");
			error = NULL;
			WTAssert([users isChangedByOthers]);
			WTAssert(![users save:&error] && [[error localizedDescription] containsString:@"anna"]);
			WTAssert([WTRead(@"test.users") isEqualToString:[line stringByAppendingString:bert]]);
			WTAssert([users isChanged]);
		}
		
		/* Renamed, it is still the same */
		WTWrite([bert stringByAppendingString:renamed], @"test.users");
		WTAssert([users save:&error]);
		WTAssert([WTRead(@"test.users") isEqualToString:(i == 0)
			? [bert stringByAppendingString:[renamed stringByReplacingOccurrencesOfString:@":::1:0" withString:@":::1:1"]]
			: bert]);
	}
	
	/* Other accounts are nobody's business, and a copy that the server has not seen yet changes nothing */
	WTWrite(text, @"test.users");
	users = [[[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"test.users") type:WCAccountUser error:&error] autorelease];
	[[users accountWithName:@"bert"] setBroadcast:YES];
	WTWrite([renamed stringByAppendingString:text], @"test.users");
	WTAssert([users save:&error]);
	WTAssert([WTRead(@"test.users") hasPrefix:[renamed stringByAppendingString:anna]]);
	WTAssert([WTRead(@"test.users") containsString:@"\nbert:::1:1:"]);
	
	/* Another program adds an account with the name of one that is deleted here, and one of two with the same name is */
	other = [bert stringByReplacingOccurrencesOfString:@"id=2" withString:@"id=4"];
	
	for(i = 0; i < 2; i++) {
		WTWrite((i == 0) ? text : [text stringByAppendingString:other], @"test.users");
		users = [[[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"test.users") type:WCAccountUser error:&error] autorelease];
		[users deleteAccount:(i == 0) ? [users accountWithName:@"bert"] : [[users accounts] lastObject]];
		WTWrite([text stringByAppendingString:other], @"test.users");
		WTAssert([users save:&error]);
		WTAssert([WTRead(@"test.users") isEqualToString:(i == 0) ? [anna stringByAppendingString:other] : text]);
	}
	
	/* The server gives an identity to an account while the application has it without one */
	WTWrite(@"dora:::1\n", @"test.users");
	users = [[[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"test.users") type:WCAccountUser error:&error] autorelease];
	[[users accountWithName:@"dora"] setBroadcast:YES];
	WTWrite([NSString stringWithFormat:@"dora:::1%@:id=11111111111111111111111111111111\n",
		[@"" stringByPaddingToLength:23 withString:@":" startingAtIndex:0]], @"test.users");
	WTAssert([users isChangedOnDisk] && ![users isChangedByOthers]);
	WTWrite([[anna stringByReplacingOccurrencesOfString:@"anna" withString:@"dora"] stringByReplacingOccurrencesOfString:@":::1:" withString:@":::0:"],
		@"test.users");
	WTAssert([users isChangedByOthers]);
	WTWrite([anna stringByReplacingOccurrencesOfString:@"anna" withString:@"dora"], @"test.users");
	WTAssert([users save:&error]);
	WTAssert([WTRead(@"test.users") hasPrefix:@"dora:::1:1:"] && [WTRead(@"test.users") containsString:@"/a:id=1111"]);
	
	/* A user that becomes a group is another account, unless it was only a try */
	WTWrite(text, @"test.users");
	WTWrite(@"", @"test.groups");
	users	= [[[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"test.users") type:WCAccountUser error:&error] autorelease];
	groups	= [[[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"test.groups") type:WCAccountGroup error:&error] autorelease];
	account	= [[[users accountWithName:@"anna"] retain] autorelease];
	[users deleteAccount:account];
	[account setType:WCAccountGroup];
	WTAssert([[account record] hasSuffix:@":/a:rights=invite=1:marker=x:"]);
	WTAssert([account settingOfRight:@"invite"] == WCRightGiven && [account settingOfRight:@"moderate"] == WCRightDerived);
	[groups addAccount:account];
	WTAssert([users save:&error] && [groups save:&error]);
	WTAssert(![WTRead(@"test.users") containsString:@"anna"] && [WTRead(@"test.groups") hasPrefix:@"anna:1:0:"]);
	WTAssert(![WTRead(@"test.groups") containsString:@"id="]);
	[account setType:WCAccountUser];
	WTAssert([[account record] isEqualToString:[anna substringToIndex:[anna length] - 1]]);
}



/* Like the server, which locks the folder of the file that it changes */
static int WTLockFolder(NSString *path) {
	int		fd;
	
	fd = open([path fileSystemRepresentation], O_RDONLY | O_CLOEXEC);
	WTAssert(fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0);
	
	return fd;
}



static void WTTestLock(void) {
	WCAccounts	*users, *groups;
	WCAccount	*account;
	NSDate		*date;
	NSArray		*files, *names;
	NSString	*path;
	NSError		*error = NULL;
	int			fd;
	
	WTWrite(@"anna:::0\n", @"test.users");
	WTWrite(@"staff:0\n", @"test.groups");
	users	= [[[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"test.users") type:WCAccountUser error:&error] autorelease];
	groups	= [[[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"test.groups") type:WCAccountGroup error:&error] autorelease];
	
	/* A change that is made under the lock is not lost */
	[[users accountWithName:@"anna"] setBroadcast:YES];
	fd = WTLockFolder(WCDataPath());
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
		WTWrite(@"anna:::0\nbert:::0\n", @"test.users");
		close(fd);
	});
	date = [NSDate date];
	WTAssert([users save:&error] && [date timeIntervalSinceNow] < -0.9);
	WTAssert([WTRead(@"test.users") hasPrefix:@"anna:::0:1:"] && [WTRead(@"test.users") hasSuffix:@"\nbert:::0\n"]);
	
	files = [NSArray arrayWithObjects:users, groups, NULL];
	
	/* Who waits too long gets an error and keeps the changes; the two files share a folder and thus the lock */
	[[users accountWithName:@"anna"] setBroadcast:NO];
	[[groups accountWithName:@"staff"] setBroadcast:YES];
	path	= WTRead(@"test.users");
	fd		= WTLockFolder(WCDataPath());
	date	= [NSDate date];
	error	= NULL;
	WTAssert(![WCTextFile saveFiles:files error:&error] && error);
	WTAssert([date timeIntervalSinceNow] < -4.5 && [date timeIntervalSinceNow] > -8.0);
	WTAssert([users isChanged] && [groups isChanged]);
	WTAssert([WTRead(@"test.users") isEqualToString:path] && [WTRead(@"test.groups") isEqualToString:@"staff:0\n"]);
	close(fd);
	
	date = [NSDate date];
	WTAssert([WCTextFile saveFiles:files error:&error]);
	WTAssert([date timeIntervalSinceNow] > -3.0 && ![users isChanged] && ![groups isChanged]);
	WTAssert([WTRead(@"test.groups") hasPrefix:@"staff:0:1:"]);
	
	/* Afterwards the folder is free again, also after an error */
	close(WTLockFolder(WCDataPath()));
	
	/* The file behind a link is replaced, so its folder counts */
	path = WCExpandWiredPath(@"linked");
	WTAssert(mkdir([path fileSystemRepresentation], 0700) == 0);
	WTWrite(@"anna:::0\n", @"linked/users");
	WTAssert(symlink("linked/users", [WCExpandWiredPath(@"link.users") fileSystemRepresentation]) == 0);
	users = [[[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"link.users") type:WCAccountUser error:&error] autorelease];
	[[users accountWithName:@"anna"] setBroadcast:YES];
	[[groups accountWithName:@"staff"] setBroadcast:NO];
	files = [NSArray arrayWithObjects:users, groups, NULL];
	fd = WTLockFolder(path);
	WTAssert(![users save:&error] && [WTRead(@"linked/users") isEqualToString:@"anna:::0\n"]);
	close(fd);
	WTAssert([WCTextFile saveFiles:files error:&error]);
	WTAssert([[NSFileManager defaultManager] destinationOfSymbolicLinkAtPath:WCExpandWiredPath(@"link.users") error:NULL]);
	WTAssert([WTRead(@"linked/users") hasPrefix:@"anna:::0:1:"] && [WTRead(@"test.groups") hasPrefix:@"staff:0:0:"]);
	
	/* An account that somebody else has added in the meantime is neither shadowed nor doubled */
	WTWrite(@"anna::staff:0\ndora:::0\ndora:::1\n", @"test.users");
	WTWrite(@"staff:0\n", @"test.groups");
	users	= [[[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"test.users") type:WCAccountUser error:&error] autorelease];
	groups	= [[[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"test.groups") type:WCAccountGroup error:&error] autorelease];
	account	= [[[WCAccount alloc] initWithName:@"bert" type:WCAccountUser] autorelease];
	[users addAccount:account];
	WTWrite(@"anna::staff:0\nbert:::1\ndora:::0\ndora:::1\n", @"test.users");
	error = NULL;
	WTAssert(![users save:&error] && [[error localizedDescription] containsString:@"bert"]);
	WTAssert([users isChanged] && [WTRead(@"test.users") isEqualToString:@"anna::staff:0\nbert:::1\ndora:::0\ndora:::1\n"]);
	
	/* Another name works, and duplicates of others do not matter */
	WTAssert([users renameAccount:account toName:@"carl"] && [users save:&error]);
	WTAssert([WTRead(@"test.users") hasPrefix:@"anna::staff:0\nbert:::1\ndora:::0\ndora:::1\ncarl:"]);
	
	/* So does the name of an account that is deleted at the same time */
	[users deleteAccount:account];
	account = [[[WCAccount alloc] initWithName:@"carl" type:WCAccountUser] autorelease];
	[users addAccount:account];
	WTAssert([users save:&error] && [[WTRead(@"test.users") componentsSeparatedByString:@"\ncarl:"] count] == 2);
	
	/* A renamed group: nothing is written, or its members would end up in the other one */
	WTAssert([groups renameAccount:[groups accountWithName:@"staff"] toName:@"crew"]);
	[users replaceGroup:@"staff" withGroup:@"crew"];
	files = [NSArray arrayWithObjects:users, groups, NULL];
	path = WTRead(@"test.users");
	WTWrite(@"staff:0\ncrew:1\n", @"test.groups");
	error = NULL;
	WTAssert(![WCTextFile saveFiles:files error:&error]);
	WTAssert([[error localizedDescription] containsString:@"crew"]);
	WTAssert([WTRead(@"test.users") isEqualToString:path] && [WTRead(@"test.groups") isEqualToString:@"staff:0\ncrew:1\n"]);
	
	/* The same if one of the files can't be written, and no temporary file is left */
	WTWrite(@"staff:0\n", @"linked/groups");
	groups = [[[WCAccounts alloc] initWithContentsOfFile:WCExpandWiredPath(@"linked/groups") type:WCAccountGroup error:&error] autorelease];
	WTAssert([groups renameAccount:[groups accountWithName:@"staff"] toName:@"crew"]);
	files = [NSArray arrayWithObjects:users, groups, NULL];
	names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:WCDataPath() error:NULL];
	chmod([WCExpandWiredPath(@"linked") fileSystemRepresentation], 0500);
	WTAssert(![WCTextFile saveFiles:files error:&error]);
	WTAssert([users isChanged] && [groups isChanged] && [WTRead(@"test.users") isEqualToString:path]);
	WTAssert([[[NSFileManager defaultManager] contentsOfDirectoryAtPath:WCDataPath() error:NULL] isEqualToArray:names]);
	chmod([WCExpandWiredPath(@"linked") fileSystemRepresentation], 0700);
	WTAssert([WCTextFile saveFiles:files error:&error]);
	WTAssert([WTRead(@"test.users") hasPrefix:@"anna::crew:0"] && [WTRead(@"linked/groups") hasPrefix:@"crew:0"]);
}



static void WTTestInstaller(void) {
	NSFileManager	*manager;
	NSString		*root, *oldPath, *outside, *volume, *name, *path = NULL;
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
	WTAssert([[config stringForKey:@"new accounts group"] isEqualToString:@"Members"] && [WTRead(@"groups") containsString:@"\nMembers:"]);
	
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
	
	/* Files in other places, one of them outside of the old folder */
	outside = [root stringByAppendingPathExtension:@"outside"];
	[@"old::staff:1\n" writeToFile:[oldPath stringByAppendingPathComponent:@"etc/accounts"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	[@"old news" writeToFile:outside atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	[config setString:@"etc/accounts" forKey:@"users"];
	[config setString:outside forKey:@"news"];
	[config setString:@"/var/run/wired.pid" forKey:@"pid"];
	[config setString:[oldPath stringByAppendingPathComponent:@"database"] forKey:@"database"];
	[config setString:NULL forKey:@"new accounts group"];
	WTAssert([config save:&error]);
	WTAssert([manager removeItemAtPath:[oldPath stringByAppendingPathComponent:@"groups"] error:&error]);
	before = [manager subpathsOfDirectoryAtPath:oldPath error:NULL];
	
	/* A failed import leaves nothing that a new start could adopt */
	chmod([[oldPath stringByAppendingPathComponent:@"files/photo"] fileSystemRepresentation], 0);
	WTAssert(![WCInstaller importInstallationAtPath:oldPath error:&error] && ![manager fileExistsAtPath:root]);
	WTAssert(![manager fileExistsAtPath:[root stringByAppendingPathExtension:@"new"]]);
	chmod([[oldPath stringByAppendingPathComponent:@"files/photo"] fileSystemRepresentation], 0644);
	
	/* Nor does one whose files are on a volume that is not connected, whether its folder is gone, empty, or behind a link */
	volume = [root stringByAppendingPathExtension:@"volume"];
	
	for(name in [NSArray arrayWithObjects:@"gone", @"empty", @"link", NULL]) {
		path = [volume stringByAppendingPathComponent:@"news"];
		
		if([name isEqualToString:@"empty"])
			[manager createDirectoryAtPath:volume withIntermediateDirectories:YES attributes:NULL error:NULL];
		
		if([name isEqualToString:@"link"]) {
			[manager removeItemAtPath:volume error:NULL];
			path = [oldPath stringByAppendingPathComponent:@"linked"];
			WTAssert([manager createSymbolicLinkAtPath:path withDestinationPath:[volume stringByAppendingPathComponent:@"news"] error:NULL]);
		}
		
		[config setString:path forKey:@"news"];
		WTAssert([config save:&error]);
		error = NULL;
		WTAssert(![WCInstaller importInstallationAtPath:oldPath error:&error] && [[error localizedDescription] containsString:[volume lastPathComponent]]);
		WTAssert(![manager fileExistsAtPath:root] && ![manager fileExistsAtPath:[root stringByAppendingPathExtension:@"new"]]);
	}
	
	WTAssert([manager removeItemAtPath:path error:&error]);
	[config setString:outside forKey:@"news"];
	WTAssert([config save:&error]);
	
	/* What an interrupted one left is not used, and unknown data is set aside */
	[manager createDirectoryAtPath:[root stringByAppendingPathExtension:@"new"] withIntermediateDirectories:YES attributes:NULL error:NULL];
	[@"partial" writeToFile:[root stringByAppendingString:@".new/users"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	[manager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:NULL error:NULL];
	WTWrite(@"mine", @"users");
	
	WTAssert([WCInstaller hasInstallationAtPath:oldPath]);
	WTAssert([WCInstaller importInstallationAtPath:oldPath error:&error]);
	WTAssert([[manager subpathsOfDirectoryAtPath:oldPath error:NULL] isEqualToArray:before]);
	WTAssert([WTRead(@"files/photo") isEqualToString:@"photo"]);
	WTAssert([WTRead(@"users") isEqualToString:@"old::staff:1\n"] && WTMode(@"users") == 0600);
	WTAssert([WTRead(@"news") isEqualToString:@"old news"]);
	
	/* It has no groups, and gets none */
	WTAssert([WTRead(@"groups") hasPrefix:@"# groups\n"] && [WTRead(@"groups") rangeOfString:@"\n[^#\n]" options:NSRegularExpressionSearch].location == NSNotFound);
	WTAssert(WTMode(@"groups") == 0600);
	WTAssert([[NSString stringWithContentsOfFile:outside encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"old news"]);
	WTAssert([[NSString stringWithContentsOfFile:[oldPath stringByAppendingString:@" 2/users"] encoding:NSUTF8StringEncoding error:NULL]
		isEqualToString:@"mine"]);
	WTAssert(![manager fileExistsAtPath:WCExpandWiredPath(@"wired")]);
	
	config = [[[WCConfig alloc] initWithContentsOfFile:WCExpandWiredPath(@"etc/wired.conf") error:&error] autorelease];
	WTAssert([[config stringForKey:@"name"] isEqualToString:@"Old"]);
	WTAssert([[config stringForKey:@"files"] isEqualToString:@"files"]);
	WTAssert([[config stringForKey:@"users"] isEqualToString:@"users"] && [[config stringForKey:@"news"] isEqualToString:@"news"]);
	WTAssert([[config stringForKey:@"pid"] isEqualToString:@"wired.pid"]);
	WTAssert([[config stringForKey:@"database"] isEqualToString:@"database"]);
	WTAssert([[config stringForKey:@"user"] isEqualToString:NSUserName()]);
	WTAssert(WTMode(@"etc/wired.conf") == 0600);
	
	[manager removeItemAtPath:oldPath error:NULL];
	[manager removeItemAtPath:[oldPath stringByAppendingString:@" 2"] error:NULL];
	[manager removeItemAtPath:outside error:NULL];
	[manager removeItemAtPath:root error:NULL];
	WTAssert([WCInstaller installDefaults:&error]);
}



static void WTTestServer(void) {
	WCServer		*server;
	WCConfig		*config;
	WCCertificate	*certificate;
	NSString		*path, *other;
	NSDate			*date;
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
	fd = WTListen(port);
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
	WTAssert(WTWaitForStatus(server));
	
	/* The process of another data folder is not ours, although it is a Wired server */
	path = [[WCDataPath() retain] autorelease];
	other = [path stringByAppendingPathComponent:@"other"];
	[[NSFileManager defaultManager] createDirectoryAtPath:other withIntermediateDirectories:YES attributes:NULL error:NULL];
	setenv([WCDataPathEnvironmentKey UTF8String], [other fileSystemRepresentation], 1);
	WTWrite([NSString stringWithFormat:@"%d\n", pid], @"wired.pid");
	WTAssert(![server isRunning] && ![server stop:NULL]);
	setenv([WCDataPathEnvironmentKey UTF8String], [path fileSystemRepresentation], 1);
	WTAssert([server processIdentifier] == pid);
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
	
	/* An imported configuration may not name the files, name a place without access or change it while the server runs */
	for(path in [NSArray arrayWithObjects:@"", @"missing/wired.pid", NULL]) {
		[config setString:path forKey:@"pid"];
		[config setString:[path stringByReplacingOccurrencesOfString:@"pid" withString:@"status"] forKey:@"status"];
		WTAssert([config save:&error]);
		
		date	= [NSDate date];
		error	= NULL;
		WTAssert([server start:&error] && !error && [date timeIntervalSinceNow] > -15.0);
		WTAssert([server isRunning] && [server port] == port);
		WTAssert(([path length] == 0) ? WTWaitForStatus(server) : ![server status]);
		pid = [server processIdentifier];
		WTAssert([server reload:&error] && [server restart:&error] && [server processIdentifier] != pid);
		
		[config setString:@"other.pid" forKey:@"pid"];
		WTAssert([config save:&error] && [server reload:&error] && [server isRunning]);
		WTAssert([server stop:&error] && ![server isRunning]);
	}
	
	[config setString:@"wired.pid" forKey:@"pid"];
	[config setString:@"wired.status" forKey:@"status"];
	WTAssert([config save:&error]);
	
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



/* The next login: the job is gone, then launchd loads the file */
static void WTLogInAgain(void) {
	WCLaunchAgent	*agent;
	NSString		*domain;
	NSTask			*task;
	NSDate			*date;
	
	agent	= [WCLaunchAgent launchAgent];
	domain	= [NSString stringWithFormat:@"gui/%u", getuid()];
	
	WTAssert([agent remove:NULL] && ![[WCServer server] isRunning]);
	WTAssert(WTRun(@"/bin/launchctl", [NSArray arrayWithObjects:@"bootstrap", domain, [agent loginPath], NULL]) == 0);
	
	/* Without its program, macOS 14 keeps launchctl waiting until the job is removed */
	task = [NSTask launchedTaskWithExecutableURL:[NSURL fileURLWithPath:@"/bin/launchctl"]
									   arguments:[NSArray arrayWithObjects:@"kickstart", [domain stringByAppendingPathComponent:[agent label]], NULL]
										   error:NULL
							  terminationHandler:NULL];
	date = [NSDate dateWithTimeIntervalSinceNow:10.0];
	
	while([task isRunning] && [date timeIntervalSinceNow] > 0.0)
		usleep(100000);
	
	if([task isRunning])
		[task terminate];
}



static void WTReplaceProgram(NSString *script) {
	NSString	*path;
	
	path = [[WCServer server] executablePath];
	
	WTWrite(script, @"fake");
	[[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
	WTAssert([[NSFileManager defaultManager] moveItemAtPath:WCExpandWiredPath(@"fake") toPath:path error:NULL]);
	chmod([path fileSystemRepresentation], 0755);
}



/* Replaces the server like an update of the application, with other code and another ad hoc signature */
static void WTTestUpdate(void) {
	NSFileManager	*manager;
	WCServer		*server;
	WCLaunchAgent	*agent;
	NSString		*path, *oldPath;
	NSError			*error = NULL;
	pid_t			pid;
	
	manager	= [NSFileManager defaultManager];
	server	= [WCServer server];
	agent	= [WCLaunchAgent launchAgent];
	path	= [server executablePath];
	oldPath	= [path stringByAppendingString:@".old"];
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
	
	/* A program that can't take the place of the server doesn't stop it */
	pid = [server processIdentifier];
	WTReplaceProgram(@"#!/bin/sh\nexit 1\n");
	error = NULL;
	WTAssert(![server restart:&error] && error && [server processIdentifier] == pid);
	[manager removeItemAtPath:path error:NULL];
	WTAssert([manager copyItemAtPath:oldPath toPath:path error:&error] && [server restart:&error] && [server processIdentifier] != pid);
	
	WTLogInAgain();
	WTAssert(WTWaitUntilRunning());
	
	/* A changed setting reaches the file for the next login */
	chmod([WCDataPath() fileSystemRepresentation], 0500);
	WTAssert(![[WCSettings settings] setLogFile:@"wired.log" lines:500 error:&error] && [[WCSettings settings] logFileLines] == 0);
	chmod([WCDataPath() fileSystemRepresentation], 0700);
	WTAssert([[WCSettings settings] setLogFile:@"wired.log" lines:500 error:&error] && [[WCSettings settings] logFileLines] == 500);
	WTAssert([agent isOutdated] && [server updateLaunchAgent:&error] && ![agent isOutdated]);
	
	/* The application was moved: the file still names the old place */
	WTAssert([[NSString stringWithContentsOfFile:[agent loginPath] encoding:NSUTF8StringEncoding error:NULL] containsString:path]);
	WTAssert([[[NSString stringWithContentsOfFile:[agent loginPath] encoding:NSUTF8StringEncoding error:NULL]
		stringByReplacingOccurrencesOfString:path withString:@"/moved/wired"]
		writeToFile:[agent loginPath] atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
	WTAssert([agent isOutdated] && [server updateLaunchAgent:&error] && ![agent isOutdated]);
	
	/* A server that ends without a word */
	WTAssert([server stop:&error]);
	WTReplaceProgram(@"#!/bin/sh\n[ \"$1\" = -t ] && exit 0\nexit 78\n");
	error = NULL;
	WTAssert(![server start:&error] && [[error localizedRecoverySuggestion] containsString:@"78"]);
	
	[manager removeItemAtPath:path error:NULL];
	[manager moveItemAtPath:oldPath toPath:path error:NULL];
	
	WTAssert([server setStartsAtLogin:NO error:&error] && ![server startsAtLogin]);
	WTAssert([agent remove:&error] && ![agent isRunning]);
}



/* Where an application with this name and identifier has its data and its job for the next login. It only says so. */
static NSArray * WTSavedPaths(NSString *name, NSString *identifier) {
	NSFileManager		*manager;
	NSMutableDictionary	*environment;
	NSDictionary		*info;
	NSString			*path, *folder, *output;
	NSTask				*task;
	NSPipe				*pipe;
	
	manager	= [NSFileManager defaultManager];
	path	= [[WCDataPath() stringByDeletingLastPathComponent] stringByAppendingPathComponent:
		[name stringByAppendingPathExtension:@"app"]];
	folder	= [path stringByAppendingPathComponent:@"Contents/MacOS"];
	
	[manager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:NULL error:NULL];
	WTAssert([manager copyItemAtPath:[[NSBundle mainBundle] executablePath] toPath:[folder stringByAppendingPathComponent:name] error:NULL]);
	info = [NSDictionary dictionaryWithObjectsAndKeys:
		name,			@"CFBundleName",
		name,			@"CFBundleExecutable",
		identifier,		@"CFBundleIdentifier",
		@"APPL",		@"CFBundlePackageType",
		NULL];
	WTAssert([info writeToFile:[path stringByAppendingPathComponent:@"Contents/Info.plist"] atomically:YES]);
	
	environment = [[[[NSProcessInfo processInfo] environment] mutableCopy] autorelease];
	[environment removeObjectForKey:WCDataPathEnvironmentKey];
	
	pipe = [NSPipe pipe];
	task = [[[NSTask alloc] init] autorelease];
	[task setExecutableURL:[NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]]];
	[task setArguments:[NSArray arrayWithObject:@"--paths"]];
	[task setEnvironment:environment];
	[task setStandardOutput:pipe];
	WTAssert([task launchAndReturnError:NULL]);
	
	output = [[[NSString alloc] initWithData:[[pipe fileHandleForReading] readDataToEndOfFile] encoding:NSUTF8StringEncoding] autorelease];
	[task waitUntilExit];
	[manager removeItemAtPath:path error:NULL];
	
	return [output componentsSeparatedByString:@"\n"];
}



/* The application used to be called "Wired Server". An update must find what it has saved, whatever its name is. */
static void WTTestSavedPaths(void) {
	NSArray		*paths;
	NSString	*name;
	
	WTAssert([WCDataFolderName(NULL) isEqualToString:@"Wired Server"]);
	WTAssert([WCDataFolderName(@"com.zanka.WiredServer") isEqualToString:@"Wired Server"]);
	WTAssert([WCDataFolderName(@"com.zanka.test.WiredServer") isEqualToString:@"Wired Server Test"]);
	
	/* Another copy must not get the server of the application, not even with its name */
	for(name in [NSArray arrayWithObjects:@"Wired Server", @"Wired Classic Server", @"Another Name", NULL]) {
		paths = WTSavedPaths(name, @"org.example.server");
		WTAssert([[paths objectAtIndex:0] hasSuffix:@"/Library/Application Support/org.example.server"]);
		WTAssert([paths count] > 1 && [[paths objectAtIndex:1] hasSuffix:@"/Library/LaunchAgents/org.example.server.agent.plist"]);
	}
}



/* Runs in the application with the new name while the one with the old name is there or was deleted */
static void WTTestTakeover(void) {
	WCServer		*server;
	WCLaunchAgent	*agent;
	NSError			*error = NULL;
	pid_t			pid;
	
	server	= [WCServer server];
	agent	= [WCLaunchAgent launchAgent];
	pid		= [server processIdentifier];
	
	/* The job for the next login names the other application */
	WTAssert([server startsAtLogin] && [agent isOutdated]);
	WTAssert([server updateLaunchAgent:&error] && ![agent isOutdated]);
	WTAssert([[NSString stringWithContentsOfFile:[agent loginPath] encoding:NSUTF8StringEncoding error:NULL]
		containsString:[server executablePath]]);
	
	/* A server that runs is the same one until it is restarted */
	if(pid > 0) {
		WTAssert([server needsRestartAfterUpdate]);
		WTAssert([server start:&error] && [server processIdentifier] == pid);
		WTAssert([server restart:&error] && kill(pid, 0) < 0);
	} else {
		WTAssert([server start:&error]);
	}
	
	WTAssert([server isRunning] && ![server needsRestartAfterUpdate]);
	
	WTLogInAgain();
	WTAssert(WTWaitUntilRunning() && ![server needsRestartAfterUpdate]);
}



/* Runs in a copy that can't have a server: macOS moves it away, or its server ends at once */
static void WTTestRefusal(BOOL isMoved) {
	WCServer		*server;
	WCLaunchAgent	*agent;
	NSString		*job;
	NSError			*error = NULL;
	pid_t			pid;
	
	server	= [WCServer server];
	agent	= [WCLaunchAgent launchAgent];
	pid		= [server processIdentifier];
	job		= [NSString stringWithContentsOfFile:[agent loginPath] encoding:NSUTF8StringEncoding error:NULL];
	
	WTAssert(pid > 0 && [agent isOutdated] && [server needsRestartAfterUpdate]);
	
	if(isMoved) {
		WTAssert(![server restart:&error] && [[error localizedDescription] containsString:@"Applications folder"]);
		WTAssert([server processIdentifier] == pid);
		WTAssert(![server updateLaunchAgent:&error]);
		WTAssert([[NSString stringWithContentsOfFile:[agent loginPath] encoding:NSUTF8StringEncoding error:NULL] isEqualToString:job]);
	} else {
		WTReplaceProgram(@"#!/bin/sh\n[ \"$1\" = -t ] && exit 0\nexit 78\n");
		WTAssert(![server restart:&error] && [[error localizedRecoverySuggestion] containsString:@"78"]);
		/* The previous one runs again */
		WTAssert(WTWaitUntilRunning() && [server processIdentifier] != pid && [server needsRestartAfterUpdate]);
	}
}



/* An agent whose launchctl waits like that of macOS 14 for a program that is missing */
@interface WTSlowLaunchAgent : WCLaunchAgent

@end


@implementation WTSlowLaunchAgent

- (NSString *)launchctlPath {
	return WCExpandWiredPath(@"launchctl");
}



- (NSTimeInterval)launchctlTimeout {
	return 3.0;
}

@end



static void WTReplaceLaunchctl(NSString *kickstart) {
	WTWrite([NSString stringWithFormat:@"#!/bin/sh\nif [ \"$1\" = kickstart ]; then\n%@\nfi\nexec /bin/launchctl \"$@\"\n", kickstart], @"launchctl");
	chmod([WCExpandWiredPath(@"launchctl") fileSystemRepresentation], 0755);
}



static void WTTestMissingProgram(void) {
	NSFileManager	*manager;
	WCServer		*server;
	WCLaunchAgent	*agent, *slowAgent;
	NSString		*path, *oldPath, *missing;
	NSDate			*date;
	NSError			*error = NULL;
	pid_t			pid;
	
	manager		= [NSFileManager defaultManager];
	server		= [WCServer server];
	agent		= [WCLaunchAgent launchAgent];
	slowAgent	= [[[WTSlowLaunchAgent alloc] init] autorelease];
	path		= [server executablePath];
	oldPath		= [path stringByAppendingString:@".old"];
	missing		= WCExpandWiredPath(@"missing");
	
	/* The real launchctl, whatever this version of macOS makes of it */
	date = [NSDate date];
	WTAssert(![agent startProgram:missing error:&error] || ![server isRunning]);
	WTAssert(-[date timeIntervalSinceNow] < 25.0);
	WTAssert([agent remove:&error]);
	
	/* It waits, or something else keeps its output open: the job doesn't stay */
	for(NSString *kickstart in [NSArray arrayWithObjects:@"exec sleep 20", @"trap '' TERM; while :; do sleep 0.1; done", @"sleep 20 & exit 3", NULL]) {
		WTReplaceLaunchctl(kickstart);
		date	= [NSDate date];
		error	= NULL;
		WTAssert(![slowAgent startProgram:missing error:&error] && error);
		WTAssert(-[date timeIntervalSinceNow] < 10.0);
		WTAssert(WTRun(@"/bin/launchctl", [NSArray arrayWithObjects:@"print",
			[NSString stringWithFormat:@"gui/%u/%@", getuid(), [agent label]], NULL]) != 0);
		
		if(![kickstart hasSuffix:@"exit 3"])
			WTAssert([[error localizedDescription] isEqualToString:@"The server program could not be started"]);
	}
	
	/* A server that runs although launchctl still waits is left alone, and there is only one */
	WTReplaceLaunchctl(@"/bin/launchctl \"$@\"\nexec sleep 20");
	WTAssert([slowAgent startProgram:path error:&error] && WTWaitUntilRunning());
	pid = [server processIdentifier];
	WTAssert([server start:&error] && [server processIdentifier] == pid);
	
	/* Without its program, it goes on when it should be restarted, and says why it can't start */
	WTAssert([manager moveItemAtPath:path toPath:oldPath error:&error]);
	error = NULL;
	WTAssert(![server restart:&error] && [[error localizedDescription] isEqualToString:@"The server program could not be started"]);
	WTAssert([server isRunning] && [server processIdentifier] == pid);
	WTAssert([server stop:&error]);
	error = NULL;
	WTAssert(![server start:&error] && [[error localizedDescription] isEqualToString:@"The server program could not be started"]);
	WTAssert(![server isRunning] && [manager moveItemAtPath:oldPath toPath:path error:&error]);
}



static void WTTestRenamedApplication(void) {
	NSFileManager	*manager;
	WCServer		*server;
	WCLaunchAgent	*agent;
	NSString		*path, *folder, *program, *copy;
	NSArray			*arguments;
	NSError			*error = NULL;
	pid_t			pid;
	
	manager		= [NSFileManager defaultManager];
	server		= [WCServer server];
	agent		= [WCLaunchAgent launchAgent];
	path		= [server executablePath];
	folder		= [[[path stringByDeletingLastPathComponent] stringByDeletingLastPathComponent]
		stringByAppendingPathComponent:@"Wired Classic Server"];
	program		= [folder stringByAppendingPathComponent:[[[NSBundle mainBundle] executablePath] lastPathComponent]];
	arguments	= [NSArray arrayWithObject:@"--takeover"];
	
	WTAssert([manager copyItemAtPath:[path stringByDeletingLastPathComponent] toPath:folder error:&error]);
	
	/* Both are there, and the server runs from the old one */
	WTAssert([server start:&error] && [server setStartsAtLogin:YES error:&error] && ![agent isOutdated]);
	WTAssert(WTRun(program, arguments) == 0);
	
	/* The new one is opened where it was downloaded, or doesn't work: the server goes on */
	WTAssert([server restart:&error] && [server updateLaunchAgent:&error]);
	
	for(NSString *refusal in [NSArray arrayWithObjects:@"--moved", @"--broken", NULL]) {
		copy = [[folder stringByDeletingLastPathComponent] stringByAppendingPathComponent:
			[refusal isEqualToString:@"--moved"] ? @"AppTranslocation/New" : @"Broken"];
		[manager createDirectoryAtPath:[copy stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:NULL error:NULL];
		WTAssert([manager copyItemAtPath:folder toPath:copy error:&error]);
		WTAssert(WTRun([copy stringByAppendingPathComponent:[program lastPathComponent]], [NSArray arrayWithObject:refusal]) == 0);
		WTAssert([server isRunning] && ![server needsRestartAfterUpdate] && ![agent isOutdated]);
	}
	
	WTAssert(WTRun(program, arguments) == 0);
	
	/* The old one finds the server of the new one and starts no other */
	pid = [server processIdentifier];
	WTAssert(pid > 0 && [server start:&error] && [server processIdentifier] == pid);
	WTAssert([agent isOutdated] && [server needsRestartAfterUpdate]);
	
	/* The old one is deleted while the server runs from it */
	WTAssert([server restart:&error] && [server updateLaunchAgent:&error] && ![server needsRestartAfterUpdate]);
	WTAssert([manager removeItemAtPath:path error:&error] && [server isRunning]);
	WTAssert(WTRun(program, arguments) == 0);
	
	/* The old one is deleted, and the next login comes before the new one is opened */
	WTAssert([manager copyItemAtPath:[folder stringByAppendingPathComponent:@"wired"] toPath:path error:&error]);
	WTAssert([server updateLaunchAgent:&error] && ![agent isOutdated]);
	WTAssert([server stop:&error] && [manager removeItemAtPath:path error:&error]);
	WTLogInAgain();
	WTAssert(![server isRunning]);
	WTAssert(WTRun(program, arguments) == 0);
	
	WTAssert([server setStartsAtLogin:NO error:&error] && [server stop:&error] && ![agent isRunning]);
}



/*
 * The checks run in a copy of this program, because they replace the server next to it: several tests
 * can then run at once, and nothing stays behind if one of them crashes.
 */
static int WTRunCopy(void) {
	NSFileManager	*manager;
	NSString		*path, *programPath;
	int				status = 1;
	
	manager		= [NSFileManager defaultManager];
	path		= [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"WiredServerTest-%@", [[NSUUID UUID] UUIDString]]];
	programPath	= [path stringByAppendingPathComponent:@"program"];
	
	[manager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:NULL error:NULL];
	setenv([WCDataPathEnvironmentKey UTF8String],
		[[path stringByAppendingPathComponent:[path lastPathComponent]] fileSystemRepresentation], 1);
	
	if([manager copyItemAtPath:[[[NSBundle mainBundle] executablePath] stringByDeletingLastPathComponent] toPath:programPath error:NULL])
		status = WTRun([programPath stringByAppendingPathComponent:@"wired-server-test"], [NSArray arrayWithObject:@"--run"]);
	
	[[WCLaunchAgent launchAgent] remove:NULL];
	[manager removeItemAtPath:path error:NULL];
	
	return status;
}



int main(int argc, const char *argv[]) {
	@autoreleasepool {
		if(argc > 1 && strcmp(argv[1], "--paths") == 0) {
			printf("%s\n%s\n", [WCDataPath() UTF8String], [[[WCLaunchAgent launchAgent] loginPath] UTF8String]);
			
			return 0;
		}
		
		if(argc < 2 || ![WCSettings hasCustomDataPath])
			return WTRunCopy();
		
		if(strcmp(argv[1], "--moved") == 0 || strcmp(argv[1], "--broken") == 0) {
			WTTestRefusal(strcmp(argv[1], "--moved") == 0);
			
			return (failures > 0) ? 1 : 0;
		}
		
		if(strcmp(argv[1], "--takeover") == 0) {
			WTTestTakeover();
			
			return (failures > 0) ? 1 : 0;
		}
		
		WTTestSavedPaths();
		WTTestInstaller();
		WTTestConfig();
		WTTestAccounts();
	WTTestIdentities();
		WTTestLock();
		WTTestServer();
		WTTestUpdate();
		WTTestMissingProgram();
		WTTestRenamedApplication();
	}
	
	if(failures > 0)
		fprintf(stderr, "%lu checks failed\n", (unsigned long) failures);
	
	return (failures > 0) ? 1 : 0;
}
