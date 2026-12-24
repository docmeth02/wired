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


#import "WCConfigController.h"
#import "WCLogController.h"
#import "WCSettings.h"
#import <sys/stat.h>

#define WCLogUpdateInterval			0.5
#define WCLogInitialBytes			(64 * 1024)
#define WCLogMaximumLength			(1024 * 1024)


@interface WCLogController(Private)

- (void)_openLog;
- (void)_openFile;
- (void)_readFile;
- (void)_appendString:(NSString *)string;

@end


@implementation WCLogController(Private)

- (void)_openLog {
	[_path release];
	_path = [[[WCSettings settings] logFile] copy];
	
	[_textView setString:@""];
	[self _appendString:[NSSWF:WCLS(@"===== Displaying %@ =====", @"Log header (log)"), _path]];
	[self _appendString:@"\n"];
	
	[self _openFile];
	[self _readFile];
}



- (void)_openFile {
	NSData				*data;
	struct stat			sb;
	unsigned long long	size;
	NSRange				range;
	
	[_fileHandle release];
	_fileHandle = [[NSFileHandle fileHandleForReadingAtPath:_path] retain];
	[_buffer setLength:0];
	
	if(!_fileHandle || fstat([_fileHandle fileDescriptor], &sb) < 0)
		return;
	
	_inode = sb.st_ino;
	size = [_fileHandle seekToEndOfFile];
	
	if(size <= WCLogInitialBytes) {
		[_fileHandle seekToFileOffset:0];
		
		return;
	}
	
	/* Begin with a whole line */
	[_fileHandle seekToFileOffset:size - WCLogInitialBytes];
	data = [_fileHandle readDataToEndOfFile];
	range = [data rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, [data length])];
	
	if(range.location != NSNotFound)
		[_fileHandle seekToFileOffset:size - WCLogInitialBytes + NSMaxRange(range)];
}



- (void)_readFile {
	NSString	*string;
	struct stat	sb;
	NSRange		range;
	
	/* The server creates the file, and rewrites it when its length is limited */
	if(stat([_path fileSystemRepresentation], &sb) < 0)
		return;
	
	if(!_fileHandle || sb.st_ino != _inode || sb.st_size < (off_t) [_fileHandle offsetInFile])
		[self _openFile];
	
	[_buffer appendData:[_fileHandle readDataToEndOfFile]];
	
	range = [_buffer rangeOfData:[NSData dataWithBytes:"\n" length:1]
						 options:NSDataSearchBackwards
						   range:NSMakeRange(0, [_buffer length])];
	
	if(range.location == NSNotFound)
		return;
	
	range	= NSMakeRange(0, NSMaxRange(range));
	string	= [[[NSString alloc] initWithData:[_buffer subdataWithRange:range] encoding:NSUTF8StringEncoding] autorelease];
	[_buffer replaceBytesInRange:range withBytes:NULL length:0];
	
	if(string)
		[self _appendString:string];
}



- (void)_appendString:(NSString *)string {
	NSAttributedString	*attributedString;
	NSTextStorage		*textStorage;
	
	attributedString = [[[NSAttributedString alloc] initWithString:string attributes:
		[NSDictionary dictionaryWithObjectsAndKeys:
			[NSFont monospacedSystemFontOfSize:10.0 weight:NSFontWeightRegular],
				NSFontAttributeName,
			[NSColor textColor],
				NSForegroundColorAttributeName,
			NULL]] autorelease];
	
	textStorage = [_textView textStorage];
	[textStorage appendAttributedString:attributedString];
	
	if([textStorage length] > WCLogMaximumLength)
		[textStorage deleteCharactersInRange:NSMakeRange(0, [textStorage length] - WCLogMaximumLength)];
	
	[_textView scrollRangeToVisible:NSMakeRange([textStorage length], 0)];
}

@end


@implementation WCLogController

- (id)init {
	self = [super init];
	
	_buffer = [[NSMutableData alloc] init];
	
	return self;
}



- (void)awakeFromController {
	[[NSNotificationCenter defaultCenter]
		addObserver:self
		   selector:@selector(logConfigDidChange:)
			   name:WCLogConfigDidChange
			 object:NULL];
	
	[self _openLog];
	
	_timer = [[NSTimer scheduledTimerWithTimeInterval:WCLogUpdateInterval
											   target:self
											 selector:@selector(logTimer:)
											 userInfo:NULL
											  repeats:YES] retain];
}



- (void)dealloc {
	[[NSNotificationCenter defaultCenter] removeObserver:self];
	
	[_timer release];
	[_path release];
	[_fileHandle release];
	[_buffer release];
	
	[super dealloc];
}



#pragma mark -

- (void)logConfigDidChange:(NSNotification *)notification {
	[self _openLog];
}



- (void)logTimer:(NSTimer *)timer {
	[self _readFile];
}

@end
