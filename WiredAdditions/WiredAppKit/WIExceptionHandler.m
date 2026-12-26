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

#import <WiredAppKit/WIExceptionHandler.h>

@implementation WIExceptionHandler

+ (id)sharedExceptionHandler {
	static WIExceptionHandler	*sharedExceptionHandler;
	
	if(!sharedExceptionHandler)
		sharedExceptionHandler = [[self alloc] init];
	
	return sharedExceptionHandler;
}



#pragma mark -

- (BOOL)exceptionHandler:(NSExceptionHandler *)exceptionHandler shouldLogException:(NSException *)exception mask:(NSUInteger)mask {
	NSArray			*symbols;
	NSString		*backtrace;
	
	if(!_loggingException) {
		_loggingException = YES;
		
		// --- not set yet if we are called while the exception is being raised
		symbols = [exception callStackSymbols];
		
		if(!symbols)
			symbols = [NSThread callStackSymbols];
		
		backtrace = [symbols componentsJoinedByString:@"\n"];
		
		NSLog(@"%@: %@\n%@", [exception name], [exception reason], backtrace);
		
		if([delegate respondsToSelector:@selector(exceptionHandler:receivedException:withBacktrace:)])
			[delegate exceptionHandler:self receivedException:exception withBacktrace:backtrace];
		
		_loggingException = NO;
	}
	
	return NO;
}



#pragma mark

- (void)setDelegate:(id)newDelegate {
	delegate = newDelegate;
}



- (id)delegate {
	return delegate;
}



#pragma mark -

- (void)enable {
	[self enableWithMask:(NSLogUncaughtExceptionMask |
						  NSLogUncaughtSystemExceptionMask |
						  NSLogUncaughtRuntimeErrorMask |
						  NSLogTopLevelExceptionMask |
						  NSLogOtherExceptionMask)];
}



- (void)enableWithMask:(NSUInteger)mask {
	[[NSExceptionHandler defaultExceptionHandler] setDelegate:self];
	[[NSExceptionHandler defaultExceptionHandler] setExceptionHandlingMask:mask];
}



#pragma mark -

- (void)crash {
	*((volatile char *) NULL) = 0;
}

@end
