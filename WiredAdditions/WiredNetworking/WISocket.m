/* $Id$ */

/*
 *  Copyright (c) 2006-2009 Axel Andersson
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

#import <WiredNetworking/NSString-WINetworking.h>
#import <WiredNetworking/WIAddress.h>
#import <WiredNetworking/WIError.h>
#import <WiredNetworking/WISocket.h>

#define _WISocketBufferMaxSize				131072


static void _WISocketCallback(CFSocketRef, CFSocketCallBackType, CFDataRef, const void *, void *);

static void _WISocketCallback(CFSocketRef socketRef, CFSocketCallBackType callbackType, CFDataRef address, const void *data, void *info) {
	WISocket		*socket = info;
	
	[[socket delegate] socket:socket handleEvent:(WISocketEvent) callbackType];
}



@interface WISocketTLS(Private)

- (id)_initForClient;

@end


@implementation WISocketTLS(Private)

- (id)_initForClient {
#ifdef WI_SSL
	wi_pool_t	*pool;
	
	self = [super init];
	
	pool = wi_pool_init(wi_pool_alloc());
	_tls = wi_socket_tls_init_with_type(wi_socket_tls_alloc(), WI_SOCKET_TLS_CLIENT);
	wi_release(pool);

	return self;
#else
	[self release];
	
	return NULL;
#endif
}

@end



@implementation WISocketTLS

+ (WISocketTLS *)socketTLSForClient {
	return [[[self alloc] _initForClient] autorelease];
}



- (void)dealloc {
	wi_release(_tls);
	
	[super dealloc];
}



#pragma mark -

- (wi_socket_tls_t *)TLS {
	return _tls;
}



#pragma mark -

- (void)setSSLCiphers:(NSString *)ciphers {
#ifdef WI_SSL
	wi_pool_t	*pool;
	
	pool = wi_pool_init(wi_pool_alloc());
	wi_socket_tls_set_ciphers(_tls, [ciphers wiredString]);
	wi_release(pool);
#endif
}

@end



@interface WISocket(Private)

- (id)_initWithSocket:(wi_socket_t *)socket address:(WIAddress *)address;

- (WIError *)_errorWithCode:(NSInteger)code;
+ (WIError *)_errorWithCode:(NSInteger)code argument:(NSString *)argument;

@end


@implementation WISocket(Private)

- (id)_initWithSocket:(wi_socket_t *)socket address:(WIAddress *)address {
	self = [self init];
	
	_socket		= wi_retain(socket);
	_address	= [address retain];
	
	return self;
}



#pragma mark -

- (WIError *)_errorWithCode:(NSInteger)code {
	return [[self class] _errorWithCode:code argument:[_address string]];
}



+ (WIError *)_errorWithCode:(NSInteger)code argument:(NSString *)argument {
	return [WIError errorWithDomain:WIWiredNetworkingErrorDomain
							   code:code
						   userInfo:[NSDictionary dictionaryWithObjectsAndKeys:
									 [WIError errorWithDomain:WILibWiredErrorDomain],
										 WILibWiredErrorKey,
									 argument,
										 WIArgumentErrorKey,
									 NULL]];
}

@end



@implementation WISocket

+ (WISocket *)socketWithAddress:(WIAddress *)address type:(WISocketType)type {
	return [[[self alloc] initWithAddress:address type:type] autorelease];
}



// --- returns the first one that gets an answer, and closes the others
+ (WISocket *)connectSockets:(NSArray *)sockets timeout:(NSTimeInterval)timeout error:(WIError **)error {
	WISocket			*socket, *connectedSocket = NULL;
	wi_pool_t			*pool;
	wi_mutable_array_t	*array;
	wi_socket_t			*result;
	
	pool = wi_pool_init(wi_pool_alloc());
	array = wi_mutable_array();
	
	for(socket in sockets)
		wi_mutable_array_add_data(array, [socket socket]);
	
	result = wi_socket_connect_multiple(array, timeout);
	
	if(result) {
		for(socket in sockets) {
			if([socket socket] == result)
				connectedSocket = [[socket retain] autorelease];
		}
	}
	else if(error) {
		*error = [self _errorWithCode:WISocketConnectFailed
							 argument:[[sockets valueForKeyPath:@"address.string"] componentsJoinedByString:@", "]];
	}
	
	wi_release(pool);
	
	return connectedSocket;
}



- (id)initWithAddress:(WIAddress *)address type:(WISocketType)type {
	wi_pool_t		*pool;
	wi_socket_t		*socket;
	
	pool = wi_pool_init(wi_pool_alloc());
	socket = wi_socket_init_with_address(wi_socket_alloc(), [address address], (wi_socket_type_t) type);
	
	// --- there may be no free file descriptor
	if(socket) {
		self = [self _initWithSocket:socket address:address];
	} else {
		[self release];
		self = NULL;
	}
	
	wi_release(socket);
	wi_release(pool);
	
	return self;
}



- (id)init {
	self = [super init];
	
	_buffer = [[NSMutableData alloc] initWithCapacity:WISocketBufferSize];
	
	return self;
}



- (void)dealloc {
	wi_pool_t	*pool;
	
	if(_sourceRef)
		CFRelease(_sourceRef);
	
	// --- also removes the source from its run loops
	if(_socketRef) {
		CFSocketInvalidate(_socketRef);
		CFRelease(_socketRef);
	}
	
	pool = wi_pool_init(wi_pool_alloc());
	wi_release(_socket);
	wi_release(pool);
	
	[_address release];
	[_buffer release];

	[super dealloc];
}



#pragma mark -

- (WIAddress *)address {
	return _address;
}



- (int)fileDescriptor {
	return wi_socket_descriptor(_socket);
}



- (void *)SSL {
	return wi_socket_ssl(_socket);
}



- (wi_socket_t *)socket {
	return _socket;
}



- (NSString *)cipherVersion {
	NSString		*string;
	wi_pool_t		*pool;
	
	pool = wi_pool_init(wi_pool_alloc());
	string = [NSString stringWithWiredString:wi_socket_cipher_version(_socket)];
	wi_release(pool);
	
	return string;
}



- (NSString *)cipherName {
	NSString		*string;
	wi_pool_t		*pool;
	
	pool = wi_pool_init(wi_pool_alloc());
	string = [NSString stringWithWiredString:wi_socket_cipher_name(_socket)];
	wi_release(pool);
	
	return string;
}



- (NSUInteger)cipherBits {
	return wi_socket_cipher_bits(_socket);
}



- (NSString *)certificateName {
	NSString		*string = NULL;
	wi_pool_t		*pool;
	wi_string_t		*wstring;
	
	pool = wi_pool_init(wi_pool_alloc());
	wstring = wi_socket_certificate_name(_socket);
	
	if(wstring)
		string = [NSString stringWithWiredString:wstring];
	
	wi_release(pool);
	
	return string;
}



- (NSUInteger)certificateBits {
	NSUInteger		bits;
	wi_pool_t		*pool;
	
	pool = wi_pool_init(wi_pool_alloc());
	bits = wi_socket_certificate_bits(_socket);
	wi_release(pool);
	
	return bits;
}



- (NSString *)certificateHostname {
	NSString		*string = NULL;
	wi_pool_t		*pool;
	wi_string_t		*wstring;
	
	pool = wi_pool_init(wi_pool_alloc());
	wstring = wi_socket_certificate_hostname(_socket);
	
	if(wstring)
		string = [NSString stringWithWiredString:wstring];
	
	wi_release(pool);
	
	return string;
}



- (NSString *)certificateFingerprint {
	NSString		*string = NULL;
	wi_pool_t		*pool;
	wi_string_t		*wstring;
	
	pool = wi_pool_init(wi_pool_alloc());
	wstring = wi_socket_certificate_fingerprint(_socket);
	
	if(wstring)
		string = [NSString stringWithWiredString:wstring];
	
	wi_release(pool);
	
	return string;
}



#pragma mark -

- (void)setDelegate:(id <WISocketDelegate>)newDelegate {
	delegate = newDelegate;
}



- (id <WISocketDelegate>)delegate {
	return delegate;
}



- (void)setPort:(NSUInteger)port {
	wi_socket_set_port(_socket, port);
	
	[_address setPort:port];
}



- (NSUInteger)port {
	return wi_socket_port(_socket);
}



- (void)setDirection:(WISocketDirection)direction {
	wi_socket_set_direction(_socket, (wi_socket_direction_t) direction);
}



- (WISocketDirection)direction {
	return (WISocketDirection) wi_socket_direction(_socket);
}



- (void)setBlocking:(BOOL)blocking {
	wi_socket_set_blocking(_socket, blocking);
}



- (BOOL)blocking {
	return wi_socket_blocking(_socket);
}



- (void)setInteractive:(BOOL)interactive {
	wi_socket_set_interactive(_socket, interactive);
}



- (BOOL)interactive {
	return wi_socket_interactive(_socket);
}



#pragma mark -

- (BOOL)waitWithTimeout:(NSTimeInterval)timeout {
	wi_pool_t			*pool;
	wi_socket_state_t	state;
	
	pool = wi_pool_init(wi_pool_alloc());
	state = wi_socket_wait(_socket, timeout);
	wi_release(pool);
	
	return (state == WI_SOCKET_READY);
}



#pragma mark -

- (BOOL)connectWithTimeout:(NSTimeInterval)timeout error:(WIError **)error {
	wi_pool_t		*pool;
	BOOL			result = YES;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	if(!wi_socket_connect(_socket, timeout)) {
		if(error)
			*error = [self _errorWithCode:WISocketConnectFailed];
		
		result = NO;
	}
	
	wi_release(pool);
	
	return result;
}



- (BOOL)connectWithTLS:(WISocketTLS *)tls timeout:(NSTimeInterval)timeout error:(WIError **)error {
#ifdef WI_SSL
	wi_pool_t		*pool;
	BOOL			result = YES;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	if(!wi_socket_connect_tls(_socket, [tls TLS], timeout)) {
		if(error)
			*error = [self _errorWithCode:WISocketConnectFailed];
		
		result = NO;
	}
	
	wi_release(pool);
	
	return result;
#else
	return NO;
#endif
}



- (BOOL)listenWithError:(WIError **)error {
	wi_pool_t		*pool;
	BOOL			result = YES;
	
	pool = wi_pool_init(wi_pool_alloc());
	
	if(!wi_socket_listen(_socket)) {
		if(error)
			*error = [self _errorWithCode:WISocketListenFailed];
		
		result = NO;
	}
	
	if([_address port] == 0)
		[_address setPort:wi_socket_port(_socket)];
	
	wi_release(pool);
	
	return result;
}



- (WISocket *)acceptWithTimeout:(NSTimeInterval)timeout error:(WIError **)error {
	WISocket		*remoteSocket = NULL;
	wi_pool_t		*pool;
	wi_socket_t		*socket;
	wi_address_t	*address;
	
	pool = wi_pool_init(wi_pool_alloc());

	socket = wi_socket_accept(_socket, timeout, &address);
	
	if(socket)
		remoteSocket = [[[WISocket alloc] _initWithSocket:socket address:[[[WIAddress alloc] initWithAddress:address] autorelease]] autorelease];
	else if(error)
		*error = [self _errorWithCode:WISocketListenFailed];
	
	wi_release(pool);
	
	return remoteSocket;
}



- (void)close {
	wi_pool_t		*pool;

	pool = wi_pool_init(wi_pool_alloc());
	wi_socket_close(_socket);
	wi_release(pool);
}



#pragma mark -

- (BOOL)writeString:(NSString *)string encoding:(NSStringEncoding)encoding timeout:(NSTimeInterval)timeout error:(WIError **)error {
	NSData			*data;
	wi_pool_t		*pool;
	BOOL			result = YES;
	
	pool = wi_pool_init(wi_pool_alloc());
	data = [string dataUsingEncoding:encoding];
	
	if(wi_socket_write_buffer(_socket, timeout, [data bytes], [data length]) < 0) {
		if(error)
			*error = [self _errorWithCode:WISocketWriteFailed];
		
		result = NO;
	}
	
	wi_release(pool);
	
	return result;
}



#pragma mark -

- (NSString *)readStringUpToString:(NSString *)separator encoding:(NSStringEncoding)encoding timeout:(NSTimeInterval)timeout error:(WIError **)error {
	NSData			*data;
	NSString		*string;
	NSRange			range;
	wi_pool_t		*pool;
	char			buffer[WISocketBufferSize];
	wi_integer_t	bytes;
	BOOL			timedOut;
	
	data = [separator dataUsingEncoding:encoding];
	
	// Collect bytes and decode complete strings only, since a read can end within a character
	while((range = [_buffer rangeOfData:data options:0 range:NSMakeRange(0, [_buffer length])]).location == NSNotFound) {
		if([_buffer length] > _WISocketBufferMaxSize) {
			range = NSMakeRange(_WISocketBufferMaxSize, 0);
			
			break;
		}
		
		pool		= wi_pool_init(wi_pool_alloc());
		bytes		= wi_socket_read_buffer(_socket, timeout, buffer, sizeof(buffer));
		timedOut	= (bytes < 0 && wi_error_domain() == WI_ERROR_DOMAIN_ERRNO && wi_error_code() == ETIMEDOUT);
		
		if(bytes < 0 && error) {
			if(timedOut) {
				if(!_readTimeoutError)
					_readTimeoutError = [[self _errorWithCode:WISocketReadFailed] retain];
				
				*error = _readTimeoutError;
			} else {
				*error = [self _errorWithCode:WISocketReadFailed];
			}
		}
		
		wi_release(pool);
		
		if(bytes < 0)
			return NULL;
		
		if(bytes == 0)
			return @"";
		
		[_buffer appendBytes:buffer length:bytes];
	}
	
	range	= NSMakeRange(0, NSMaxRange(range));
	data	= [_buffer subdataWithRange:range];
	string	= [[NSString alloc] initWithData:data encoding:encoding];
	
	// Not valid in the encoding: keep the message readable instead of losing it
	if(!string)
		string = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
	
	[_buffer replaceBytesInRange:range withBytes:NULL length:0];
	
	return [string autorelease];
}



- (void)scheduleInRunLoop:(NSRunLoop *)runLoop forMode:(NSString *)mode {
	CFSocketContext			context;
	CFSocketCallBackType	type;
	
	if(!_sourceRef) {
		context.version				= 0;
		context.info				= self;
		context.retain				= NULL;
		context.release				= NULL;
		context.copyDescription		= NULL;
		
		type = kCFSocketNoCallBack;
		
		if([self direction] & WISocketRead)
			type |= kCFSocketReadCallBack;

		if([self direction] & WISocketWrite)
			type |= kCFSocketWriteCallBack;
		
		_socketRef = CFSocketCreateWithNative(NULL,
											  wi_socket_descriptor(_socket),
											  type,
											  _WISocketCallback,
											  &context);
		
		// --- the descriptor belongs to _socket
		CFSocketSetSocketFlags(_socketRef, CFSocketGetSocketFlags(_socketRef) & ~kCFSocketCloseOnInvalidate);
		
		_sourceRef = CFSocketCreateRunLoopSource(NULL, _socketRef, 0);
	}

	CFRunLoopAddSource([runLoop getCFRunLoop], _sourceRef, (CFStringRef) mode);
}



- (void)removeFromRunLoop:(NSRunLoop *)runLoop forMode:(NSString *)mode {
	if(_sourceRef) {
		CFRunLoopRemoveSource([runLoop getCFRunLoop], _sourceRef, (CFStringRef) mode);
		
		if(_sourceRef) {
			CFRelease(_sourceRef);
			_sourceRef = NULL;
		}
		
		if(_socketRef) {
			CFSocketInvalidate(_socketRef);
			CFRelease(_socketRef);
			_socketRef = NULL;
		}
	}
}

@end
