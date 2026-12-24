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


#import "WCTextFile.h"
#import "WCError.h"
#import <sys/stat.h>

@interface WCTextFile(Private)

- (NSArray *)_linesFromData:(NSData *)data error:(NSError **)error;
- (BOOL)_writeData:(NSData *)data error:(NSError **)error;

@end


@implementation WCTextFile(Private)

- (NSArray *)_linesFromData:(NSData *)data error:(NSError **)error {
	NSMutableArray	*lines;
	NSString		*string;
	
	string = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
	
	if(!string) {
		if(error) {
			*error = WCErrorWithDescription([NSString stringWithFormat:
				NSLocalizedString(@"Could not read \"%@\"", @"File error (path)"), _path],
				NSLocalizedString(@"The file is not UTF-8 text.", @"File error description"));
		}
		
		return NULL;
	}
	
	lines = [NSMutableArray arrayWithArray:[string componentsSeparatedByString:@"\n"]];
	
	/* The text after the last newline is not a line */
	if([[lines lastObject] length] == 0)
		[lines removeLastObject];
	
	return lines;
}



- (BOOL)_writeData:(NSData *)data error:(NSError **)error {
	NSString		*path, *description;
	struct stat		sb;
	char			temp[PATH_MAX];
	mode_t			mode;
	int				fd;
	BOOL			success;
	
	path	= [_path stringByResolvingSymlinksInPath];
	mode	= (stat([path fileSystemRepresentation], &sb) == 0) ? (sb.st_mode & 0777) : 0600;
	
	snprintf(temp, sizeof(temp), "%s.XXXXXX", [path fileSystemRepresentation]);
	
	fd = mkstemp(temp);
	success = NO;
	
	if(fd >= 0) {
		success = (write(fd, [data bytes], [data length]) == (ssize_t) [data length] &&
				   fchmod(fd, mode) == 0 &&
				   fsync(fd) == 0);
		success = (close(fd) == 0 && success);
		success = (success && rename(temp, [path fileSystemRepresentation]) == 0);
	}
	
	if(!success) {
		description = [NSString stringWithUTF8String:strerror(errno)];
		
		if(fd >= 0)
			(void) unlink(temp);
		
		if(error) {
			*error = WCErrorWithDescription([NSString stringWithFormat:
				NSLocalizedString(@"Could not save \"%@\"", @"File error (path)"), _path], description);
		}
	}
	
	return success;
}

@end


@implementation WCTextFile

- (id)initWithContentsOfFile:(NSString *)path error:(NSError **)error {
	self = [super init];
	
	_path = [path copy];
	_data = [[NSData alloc] initWithContentsOfFile:path options:0 error:error];
	
	if(!_data || ![self _linesFromData:_data error:error]) {
		[self release];
		
		return NULL;
	}
	
	return self;
}



- (void)dealloc {
	[_path release];
	[_data release];
	
	[super dealloc];
}



#pragma mark -

- (NSString *)path {
	return _path;
}



- (NSArray *)lines {
	return [self _linesFromData:_data error:NULL];
}



#pragma mark -

- (BOOL)isChangedOnDisk {
	return ![[NSData dataWithContentsOfFile:_path] isEqualToData:_data];
}



- (BOOL)isChanged {
	return NO;
}



- (NSArray *)linesByApplyingChangesToLines:(NSArray *)lines {
	return lines;
}



- (BOOL)save:(NSError **)error {
	NSData		*data;
	NSArray		*lines;
	NSString	*string;
	
	/* Other programs may have changed the file since it was read */
	data = [NSData dataWithContentsOfFile:_path options:0 error:error];
	
	if(!data)
		return NO;
	
	lines = [self _linesFromData:data error:error];
	
	if(!lines)
		return NO;
	
	lines	= [self linesByApplyingChangesToLines:lines];
	string	= [lines count] > 0 ? [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"] : @"";
	data	= [string dataUsingEncoding:NSUTF8StringEncoding];
	
	if(![self _writeData:data error:error])
		return NO;
	
	[data retain];
	[_data release];
	_data = data;
	
	return YES;
}

@end
