/* $Id$ */

/*
 *  Copyright (c) 2005-2009 Axel Andersson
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
	
	_url		= [url retain];
	_writeQueue	= dispatch_queue_create("com.zanka.WiredClient.WCLink", DISPATCH_QUEUE_SERIAL);
	
	return self;
}



- (void)dealloc {
	[_socket release];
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
}



- (void)terminate {
	_terminating = YES;
	_reading = NO;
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

- (void)linkThread:(id)arg {
	NSAutoreleasePool	*pool, *loopPool = NULL;
	NSArray				*arguments;
	NSString			*string;
	WIError				*error = NULL, *otherError;
	WISocket			*socket, *otherSocket;
	WISocketTLS			*tls;
	WIAddress			*address;
	WCProtocolMessage	message;
	NSUInteger			i = 0, messages = 0;
	BOOL				partial = NO;

	pool = [[NSAutoreleasePool alloc] init];
	
	[_delegate retain];
	
	tls = [WISocketTLS socketTLSForClient];
	[tls setSSLCiphers:[[WCSettings settings] objectForKey:WCSSLControlCiphers]];
	
	address = [WIAddress addressWithString:[_url host] error:&error];
	
	if(!address)
		goto close;
	
	[address setPort:[_url port]];

	socket = [[[WISocket alloc] initWithAddress:address type:WISocketTCP] autorelease];
	
	if(!socket) {
		error = [WIError errorWithDomain:WILibWiredErrorDomain];
		
		goto close;
	}
	
	[socket setInteractive:YES];
	
	if(![socket connectWithTimeout:30.0 error:&error]) {
		[address setPort:4871];
		
		otherSocket = [[[WISocket alloc] initWithAddress:address type:WISocketTCP] autorelease];
		[otherSocket setInteractive:YES];
		
		if([otherSocket connectWithTimeout:30.0 error:&otherError])
			error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClient2_0Server];
		
		goto close;
	}
	
	if(![socket connectWithTLS:tls timeout:30.0 error:&error]) {
		if([_url port] == 4871)
			error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClient2_0Server];

		goto close;
	}
	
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
