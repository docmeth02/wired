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


#import <Foundation/Foundation.h>

/* Set to use another data folder, for tests */
#define WCDataPathEnvironmentKey	@"WIRED_SERVER_ROOT"

NSString * WCDataFolderName(NSString *);
NSString * WCDataPath(void);
NSString * WCExpandWiredPath(NSString *);


@interface WCSettings : NSObject {
	NSMutableDictionary		*_values;
}


+ (BOOL)hasCustomDataPath;
+ (NSString *)path;
+ (WCSettings *)settings NS_SWIFT_NAME(shared());

/* Reads the file again, for another data folder in the same process */
- (void)reload;

- (NSString *)logFile;
- (int)logFileLines;

- (NSArray *)launchArguments;

- (BOOL)setLogFile:(NSString *)path lines:(int)lines error:(NSError **)error;

@end
