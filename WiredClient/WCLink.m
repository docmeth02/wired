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

#import "WCConnection.h"
#import "WCLink.h"

@interface WCLink(Private)

- (void)_schedulePingTimer;
- (void)_invalidatePingTimer;

+ (BOOL)_parseMessage:(NSString *)string message:(WCProtocolMessage *)message arguments:(NSArray **)arguments;

- (void)_setSocket:(WISocket *)socket;
- (BOOL)_setConnectingSockets:(NSArray *)sockets;
- (void)_giveUpConnecting;
- (NSArray *)_lookUpAddressesWithError:(WIError **)error;
- (WISocket *)_connectToAddresses:(NSArray *)addresses port:(NSUInteger)port error:(WIError **)error;

@end


@implementation WCLink(Private)

+ (BOOL)_parseMessage:(NSString *)string message:(WCProtocolMessage *)message arguments:(NSArray **)arguments {
	NSRange			range;
	NSUInteger		i;
	unichar			ch;
	
	// --- "NNN arguments" followed by the separator
	if(![string hasSuffix:WCMessageSeparator] || [string length] < WCMessageLength + 1 + [WCMessageSeparator length])
		return NO;
	
	*message = 0;
	
	for(i = 0; i < WCMessageLength; i++) {
		ch = [string characterAtIndex:i];
		
		if(ch < '0' || ch > '9')
			return NO;
		
		*message = (*message * 10) + (ch - '0');
	}
	
	if([string characterAtIndex:WCMessageLength] != ' ')
		return NO;
	
	range.location	= WCMessageLength + 1;
	range.length	= [string length] - [WCMessageSeparator length] - range.location;
	
	*arguments = [[string substringWithRange:range] componentsSeparatedByString:WCFieldSeparator];
	
	return YES;
}



#pragma mark -

- (void)_setSocket:(WISocket *)socket {
	@synchronized(self) {
		[socket retain];
		[_socket release];
		
		_socket = socket;
	}
}



// --- these are closed when the user gives up; returns NO if that has happened already
- (BOOL)_setConnectingSockets:(NSArray *)sockets {
	@synchronized(self) {
		[sockets retain];
		[_connectingSockets release];
		
		_connectingSockets = sockets;
	}
	
	return (!_closing && !_terminating);
}



- (void)_giveUpConnecting {
	NSArray		*sockets;
	
	@synchronized(self) {
		sockets = [_connectingSockets retain];
	}
	
	[sockets makeObjectsPerformSelector:@selector(close)];
	[sockets release];
	
	[_lookupCondition lock];
	[_lookupCondition signal];
	[_lookupCondition unlock];
}



// --- a lookup cannot be ended, so it has its own thread, which nobody waits for after the user has given up
- (NSArray *)_lookUpAddressesWithError:(WIError **)error {
	NSArray		*addresses;
	
	[WIThread detachNewThreadSelector:@selector(lookupThread:) toTarget:self withObject:NULL];
	
	[_lookupCondition lock];
	
	while(!_addresses && !_lookupError && !_closing && !_terminating)
		[_lookupCondition wait];
	
	addresses = [[_addresses retain] autorelease];
	*error = [[_lookupError retain] autorelease];
	
	[_lookupCondition unlock];
	
	return addresses;
}



- (WISocket *)_connectToAddresses:(NSArray *)addresses port:(NSUInteger)port error:(WIError **)error {
	NSMutableArray		*sockets;
	WIAddress			*address;
	WISocket			*socket;
	
	sockets = [NSMutableArray array];
	
	for(address in addresses) {
		[address setPort:port];
		
		// --- fails if the system lacks this kind of address
		socket = [WISocket socketWithAddress:address type:WISocketTCP];
		
		if(socket) {
			[socket setInteractive:YES];
			[sockets addObject:socket];
		}
	}
	
	if([sockets count] == 0) {
		*error = [WIError errorWithDomain:WILibWiredErrorDomain];
		
		return NULL;
	}
	
	if(![self _setConnectingSockets:sockets])
		return NULL;
	
	return [WISocket connectSockets:sockets timeout:30.0 error:error];
}



#pragma mark -

- (void)_schedulePingTimer {
	_pingTimer = [[NSTimer scheduledTimerWithTimeInterval:60.0
												   target:self
												 selector:@selector(pingTimer:)
												 userInfo:NULL
												  repeats:YES] retain];
}



- (void)_invalidatePingTimer {
	[_pingTimer invalidate];
}

@end


@implementation WCLink

- (id)initLinkWithURL:(WIURL *)url {
	self = [super init];
	
	_url				= [url retain];
	_writeQueue			= dispatch_queue_create("com.zanka.WiredClient.WCLink", DISPATCH_QUEUE_SERIAL);
	_lookupCondition	= [[NSCondition alloc] init];
	
	return self;
}



- (void)dealloc {
	[_socket release];
	[_connectingSockets release];
	[_lookupCondition release];
	[_addresses release];
	[_lookupError release];
	[_url release];
	[_pingTimer release];
	
	dispatch_release(_writeQueue);
	
	[super dealloc];
}



#pragma mark -

- (void)setDelegate:(id)delegate {
	_delegate = delegate;
	
	_delegateLinkConnected = [_delegate respondsToSelector:@selector(linkConnected:)];
	_delegateLinkClosed = [_delegate respondsToSelector:@selector(linkClosed:error:)];
	_delegateLinkTerminated = [_delegate respondsToSelector:@selector(linkTerminated:)];
	_delegateLinkSentCommand = [_delegate respondsToSelector:@selector(link:sentCommand:)];
	_delegateLinkReceivedMessage = [_delegate respondsToSelector:@selector(link:receivedMessage:arguments:)];
}



- (id)delegate {
	return _delegate;
}



#pragma mark -

- (WIURL *)URL {
	return _url;
}



- (WISocket *)socket {
	WISocket	*socket;
	
	// --- set and cleared by the link thread
	@synchronized(self) {
		socket = [_socket retain];
	}
	
	return [socket autorelease];
}



- (BOOL)isReading {
	return _reading;
}



#pragma mark -

// --- until the certificate has been checked, nothing is sent and nothing received is processed
- (void)setTrusted:(BOOL)trusted {
	_trusted = trusted;
}



- (BOOL)isTrusted {
	return _trusted;
}



#pragma mark -

- (void)connect {
	_reading = YES;
	_terminating = NO;
	
	[WIThread detachNewThreadSelector:@selector(linkThread:) toTarget:self withObject:NULL];
}



- (void)disconnect {
	_closing = YES;
	_reading = NO;
	
	[self _giveUpConnecting];
}



- (void)terminate {
	_terminating = YES;
	_reading = NO;
	
	[self _giveUpConnecting];
}



- (void)sendCommand:(NSString *)command {
	[self sendCommand:command withArguments:NULL];
}



- (void)sendCommand:(NSString *)command withArgument:(NSString *)argument1 {
	[self sendCommand:command withArguments:[NSArray arrayWithObject:argument1]];
}



- (void)sendCommand:(NSString *)command withArgument:(NSString *)argument1 withArgument:(NSString *)argument2 {
	[self sendCommand:command withArguments:[NSArray arrayWithObjects:argument1, argument2, NULL]];
}


- (void)sendCommand:(NSString *)command withArgument:(NSString *)argument1 withArgument:(NSString *)argument2 withArgument:(NSString *)argument3 {
	[self sendCommand:command withArguments:[NSArray arrayWithObjects:argument1, argument2, argument3, NULL]];
}



- (void)sendCommand:(NSString *)command withArguments:(NSArray *)arguments {
	NSString			*string;
	__block WISocket	*socket;
	
	if(!_trusted)
		return;

	if([arguments count] > 0)
		string = [NSSWF:@"%@ %@", command, [arguments componentsJoinedByString:WCFieldSeparator]];
	else
		string = command;

	// --- the block has to release this itself, because libwired is needed to close the socket
	socket = [[self socket] retain];
	
	// --- a slow server must not block the main thread; the link thread notices a failed write, because it closes the connection
	dispatch_async(_writeQueue, ^{
		NSAutoreleasePool	*pool;
		
		pool = [[NSAutoreleasePool alloc] init];
		wi_thread_enter_thread();
		
		[socket writeString:[string stringByAppendingString:WCMessageSeparator]
				   encoding:NSUTF8StringEncoding
					timeout:5.0
					  error:NULL];
		
		[socket release];
		[pool release];
		wi_thread_exit_thread();
	});
	
	if(_delegateLinkSentCommand)
		[_delegate link:self sentCommand:string];
}



#pragma mark -

- (void)lookupThread:(id)arg {
	NSAutoreleasePool	*pool;
	NSArray				*addresses;
	WIError				*error = NULL;
	
	pool = [[NSAutoreleasePool alloc] init];
	
	addresses = [WIAddress connectAddressesWithString:[_url host] error:&error];
	
	[_lookupCondition lock];
	
	_addresses = [addresses retain];
	_lookupError = [error retain];
	
	[_lookupCondition signal];
	[_lookupCondition unlock];
	
	[pool release];
}



- (void)linkThread:(id)arg {
	NSAutoreleasePool	*pool, *loopPool = NULL;
	NSArray				*arguments;
	NSString			*string;
	WIError				*error = NULL, *otherError;
	WISocket			*socket;
	WISocketTLS			*tls;
	NSArray				*addresses;
	WCProtocolMessage	message;
	NSUInteger			i = 0, messages = 0;
	BOOL				partial = NO;

	pool = [[NSAutoreleasePool alloc] init];
	
	[_delegate retain];
	
	tls = [WISocketTLS socketTLSForClient];
	[tls setSSLCiphers:[[WCSettings settings] objectForKey:WCSSLControlCiphers]];
	
	addresses = [self _lookUpAddressesWithError:&error];
	
	if(!addresses)
		goto close;
	
	socket = [self _connectToAddresses:addresses port:[_url port] error:&error];
	
	if(!socket) {
		if([self _connectToAddresses:addresses port:4871 error:&otherError])
			error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClient2_0Server];
		
		goto close;
	}
	
	if(![socket connectWithTLS:tls timeout:30.0 error:&error]) {
		if([_url port] == 4871)
			error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClient2_0Server];

		goto close;
	}
	
	if(![self _setConnectingSockets:NULL])
		goto close;
	
	[self _setSocket:socket];
	
	if(_delegateLinkConnected)
		[_delegate linkConnected:self];
	
	[self performSelectorOnMainThread:@selector(_schedulePingTimer)];
	
	while(!_closing && !_terminating) {
		if(!loopPool)
			loopPool = [[NSAutoreleasePool alloc] init];
		
		error = NULL;
		string = [socket readStringUpToString:WCMessageSeparator encoding:NSUTF8StringEncoding timeout:1.0 error:&error];
		
		if(_closing || _terminating || (string && [string length] == 0)) {
			goto close;
		}
		else if(!string) {
			if([[[error userInfo] objectForKey:WILibWiredErrorKey] code] == ETIMEDOUT) {
				continue;
			} else {
				goto close;
			}
		}
		
		// --- oversized messages arrive in parts, the last one of which has the separator
		if(![string hasSuffix:WCMessageSeparator]) {
			partial = YES;
		}
		else if(partial) {
			partial = NO;
		}
		else if([[self class] _parseMessage:string message:&message arguments:&arguments]) {
			if(_trusted && _delegateLinkReceivedMessage)
				[_delegate link:self receivedMessage:message arguments:arguments];
			
			// --- a server that sends faster than the main thread can keep up has to wait
			if(++messages % 100 == 0 && !_closing && !_terminating)
				[self performSelectorOnMainThread:@selector(self) waitUntilDone:YES];
		}
		
		if(++i % 100 == 0) {
			[loopPool release];
			loopPool = NULL;
		}
	}
	
close:
	[self performSelectorOnMainThread:@selector(_invalidatePingTimer)];
	
	// --- what fails because the user gave up is no error
	if(![self _setConnectingSockets:NULL])
		error = NULL;
	
	if(_terminating) {
		if(_delegateLinkTerminated)
			[_delegate linkTerminated:self];
	} else {
		if(_delegateLinkClosed)
			[_delegate linkClosed:self error:error];
	}
	
	_reading = NO;

	// --- closes the socket, unless the main thread is still using it
	[self _setSocket:NULL];
	
	[loopPool release];
	[pool release];
	
	// --- the delegate may be a window controller, so the last release has to be on the main thread
	[_delegate performSelectorOnMainThread:@selector(release) withObject:NULL waitUntilDone:NO];
}



- (void)pingTimer:(NSTimer *)timer {
	[self sendCommand:WCPingCommand];
}

@end
