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


#import <Foundation/Foundation.h>

/*
 * The launchd job that runs the server, so that it outlives the application. The application
 * writes the job itself instead of using SMAppService, because macOS ties the job of an ad hoc
 * signed application to the exact code that registered it and refuses to run an update.
 */

@interface WCLaunchAgent : NSObject

+ (WCLaunchAgent *)launchAgent NS_SWIFT_NAME(shared());

/* Tests put others in their place */
- (NSString *)launchctlPath;
- (NSTimeInterval)launchctlTimeout;

- (NSString *)label;
- (NSString *)loginPath;

- (BOOL)checkLocationOfApplication:(NSString *)path error:(NSError **)error;
- (BOOL)canStart:(NSError **)error;

- (BOOL)startsAtLogin;
- (BOOL)setStartsAtLogin:(BOOL)value error:(NSError **)error;
- (BOOL)isOutdated;
- (NSString *)oldApplicationName;
- (BOOL)update:(NSError **)error;

- (BOOL)isRunning;
- (BOOL)start:(NSError **)error;
- (BOOL)startProgram:(NSString *)program error:(NSError **)error;
- (BOOL)remove:(NSError **)error;
- (NSError *)programError;
- (NSError *)launchError;

@end
