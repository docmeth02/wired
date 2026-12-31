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
#import <sys/file.h>
#import <sys/stat.h>

#define WCTextFileLockTimeout		5.0

@interface WCTextFile(Private)

+ (BOOL)_lockFoldersOfFiles:(NSArray *)files descriptors:(NSMutableArray *)descriptors error:(NSError **)error;

- (NSString *)_resolvedPath;
- (NSError *)_saveErrorWithReason:(NSString *)reason;
- (NSArray *)_linesFromData:(NSData *)data error:(NSError **)error;
- (NSData *)_dataByApplyingChanges:(NSError **)error;
- (NSString *)_writeTemporaryData:(NSData *)data error:(NSError **)error;
- (BOOL)_replaceWithFile:(NSString *)path error:(NSError **)error;

@end


@implementation WCTextFile(Private)

/* The server locks the same folders, so none of its changes gets lost between reading and replacing a file. A second
   lock on a folder would wait for the first one, so files in the same folder share it. */
+ (BOOL)_lockFoldersOfFiles:(NSArray *)files descriptors:(NSMutableArray *)descriptors error:(NSError **)error {
	WCTextFile		*file;
	NSMutableSet	*folders;
	NSString		*folder;
	NSDate			*timeout;
	struct stat		sb;
	int				fd, code;
	
	folders = [NSMutableSet set];
	timeout = [NSDate dateWithTimeIntervalSinceNow:WCTextFileLockTimeout];
	
	for(file in files) {
		fd = open([[[file _resolvedPath] stringByDeletingLastPathComponent] fileSystemRepresentation], O_RDONLY | O_CLOEXEC);
		
		if(fd < 0) {
			if(error)
				*error = [file _saveErrorWithReason:[NSString stringWithUTF8String:strerror(errno)]];
			
			return NO;
		}
		
		[descriptors addObject:[NSNumber numberWithInt:fd]];
		
		if(fstat(fd, &sb) == 0) {
			folder = [NSString stringWithFormat:@"%d/%llu", sb.st_dev, sb.st_ino];
			
			if([folders containsObject:folder])
				continue;
			
			[folders addObject:folder];
		}
		
		while(flock(fd, LOCK_EX | LOCK_NB) < 0) {
			code = errno;
			
			/* Some network volumes have no locks */
			if(code == ENOTSUP || code == EOPNOTSUPP || code == ENOSYS || code == ENOLCK || code == EINVAL)
				break;
			
			if((code != EWOULDBLOCK && code != EINTR) || [timeout timeIntervalSinceNow] <= 0.0) {
				if(error) {
					*error = [file _saveErrorWithReason:(code == EWOULDBLOCK)
						? NSLocalizedString(@"Another program is changing it. Your changes are kept, try again in a moment.", @"File error description")
						: [NSString stringWithUTF8String:strerror(code)]];
				}
				
				return NO;
			}
			
			usleep(10000);
		}
	}
	
	return YES;
}



- (NSString *)_resolvedPath {
	return [_path stringByResolvingSymlinksInPath];
}



- (NSError *)_saveErrorWithReason:(NSString *)reason {
	return WCErrorWithDescription([NSString stringWithFormat:
		NSLocalizedString(@"Could not save \"%@\"", @"File error (path)"), _path], reason);
}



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
	
	/* As a string, it would not be found before a character that is combined with it */
	lines = [NSMutableArray arrayWithArray:[string componentsSeparatedByCharactersInSet:
		[NSCharacterSet characterSetWithCharactersInString:@"\n"]]];
	
	/* The text after the last newline is not a line */
	if([[lines lastObject] length] == 0)
		[lines removeLastObject];
	
	return lines;
}



/* Other programs may have changed the file since it was read */
- (NSData *)_dataByApplyingChanges:(NSError **)error {
	NSData		*data;
	NSArray		*lines;
	NSString	*string;
	
	data = [NSData dataWithContentsOfFile:_path options:0 error:error];
	
	if(!data)
		return NULL;
	
	lines = [self _linesFromData:data error:error];
	
	if(!lines)
		return NULL;
	
	lines = [self linesByApplyingChangesToLines:lines error:error];
	
	if(!lines)
		return NULL;
	
	string = [lines count] > 0 ? [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"] : @"";
	
	return [string dataUsingEncoding:NSUTF8StringEncoding];
}



/* Returns the path of a complete file beside this one */
- (NSString *)_writeTemporaryData:(NSData *)data error:(NSError **)error {
	NSString		*path, *description;
	struct stat		sb;
	char			temp[PATH_MAX];
	mode_t			mode;
	int				fd;
	BOOL			success;
	
	path	= [self _resolvedPath];
	mode	= (stat([path fileSystemRepresentation], &sb) == 0) ? (sb.st_mode & 0777) : 0600;
	
	snprintf(temp, sizeof(temp), "%s.XXXXXX", [path fileSystemRepresentation]);
	
	fd = mkstemp(temp);
	success = NO;
	
	if(fd >= 0) {
		success = (write(fd, [data bytes], [data length]) == (ssize_t) [data length] &&
				   fchmod(fd, mode) == 0 &&
				   fsync(fd) == 0);
		success = (close(fd) == 0 && success);
	}
	
	if(!success) {
		description = [NSString stringWithUTF8String:strerror(errno)];
		
		if(fd >= 0)
			(void) unlink(temp);
		
		if(error)
			*error = [self _saveErrorWithReason:description];
		
		return NULL;
	}
	
	return [[NSFileManager defaultManager] stringWithFileSystemRepresentation:temp length:strlen(temp)];
}



- (BOOL)_replaceWithFile:(NSString *)path error:(NSError **)error {
	if(rename([path fileSystemRepresentation], [[self _resolvedPath] fileSystemRepresentation]) == 0)
		return YES;
	
	if(error)
		*error = [self _saveErrorWithReason:[NSString stringWithUTF8String:strerror(errno)]];
	
	return NO;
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



/* Whether the user should know about a change on disk before saving */
- (BOOL)isChangedByOthers {
	return [self isChangedOnDisk];
}



- (BOOL)isChanged {
	return NO;
}



- (NSArray *)linesByApplyingChangesToLines:(NSArray *)lines error:(NSError **)error {
	return lines;
}



- (void)didSave {
}



/* No file is changed unless all of the new ones are there, for which only the names have to be exchanged then */
+ (BOOL)saveFiles:(NSArray *)files error:(NSError **)error {
	NSMutableArray	*descriptors, *contents, *paths;
	NSString		*path;
	NSNumber		*descriptor;
	NSData			*data;
	WCTextFile		*file;
	NSUInteger		i;
	BOOL			success;
	
	descriptors	= [NSMutableArray array];
	contents	= [NSMutableArray array];
	paths		= [NSMutableArray array];
	success		= [self _lockFoldersOfFiles:files descriptors:descriptors error:error];
	
	for(i = 0; success && i < [files count]; i++) {
		data = [[files objectAtIndex:i] _dataByApplyingChanges:error];
		
		if(data)
			[contents addObject:data];
		else
			success = NO;
	}
	
	for(i = 0; success && i < [files count]; i++) {
		path = [[files objectAtIndex:i] _writeTemporaryData:[contents objectAtIndex:i] error:error];
		
		if(path)
			[paths addObject:path];
		else
			success = NO;
	}
	
	for(i = 0; success && i < [files count]; i++) {
		file	= [files objectAtIndex:i];
		data	= [contents objectAtIndex:i];
		success	= [file _replaceWithFile:[paths objectAtIndex:i] error:error];
		
		if(success) {
			[data retain];
			[file->_data release];
			file->_data = data;
			
			[file didSave];
		}
	}
	
	/* Those that got their name are no longer there */
	if(!success) {
		for(path in paths)
			(void) unlink([path fileSystemRepresentation]);
	}
	
	/* This unlocks the folders */
	for(descriptor in descriptors)
		close([descriptor intValue]);
	
	return success;
}



- (BOOL)save:(NSError **)error {
	return [WCTextFile saveFiles:[NSArray arrayWithObject:self] error:error];
}

@end
