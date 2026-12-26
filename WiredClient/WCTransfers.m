/* $Id$ */

/*
 *  Copyright (c) 2003-2009 Axel Andersson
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

#import "NSString-WCAdditions.h"
#import "NSAlert-WCAdditions.h"
#import "WCCache.h"
#import "WCFile.h"
#import "WCFileInfo.h"
#import "WCFiles.h"
#import "WCPreferences.h"
#import "WCPreview.h"
#import "WCServer.h"
#import "WCServerInfo.h"
#import "WCStats.h"
#import "WCTransfer.h"
#import "WCTransferCell.h"
#import "WCTransfers.h"

static inline NSTimeInterval _WCTransfersTimeInterval(void) {
	struct timeval		tv;

	gettimeofday(&tv, NULL);

	return tv.tv_sec + ((double) tv.tv_usec / 1000000.0);
}


@interface WCTransfers(Private)

- (id)_initTransfersWithConnection:(WCServerConnection *)connection;

- (void)_update;
- (void)_reload;
- (void)_validate;

- (void)_presentError:(WCError *)error;

- (WCTransfer *)_selectedTransfer;
- (WCTransfer *)_unfinishedTransferWithPath:(NSString *)path;
- (BOOL)_isDownloadingToPath:(NSString *)path exceptTransfer:(WCTransfer *)exceptTransfer;
- (WCTransfer *)_transferWithState:(WCTransferState)state;
- (WCTransfer *)_transferWithState:(WCTransferState)state type:(WCTransferType)type;
- (NSUInteger)_numberOfWorkingTransfersWithType:(WCTransferType)type;
- (NSString *)_checksumForPath:(NSString *)path;

- (void)_requestNextTransfer;
- (void)_requestTransfer:(WCTransfer *)transfer;
- (void)_requestDownload:(WCTransfer *)transfer first:(BOOL)first;
- (void)_requestUpload:(WCTransfer *)transfer first:(BOOL)first;
- (void)_queueTransfer:(WCTransfer *)transfer;
- (void)_stopTransfer:(WCTransfer *)transfer;
- (void)_resumeTransfer:(WCTransfer *)transfer;
- (void)_startTransfer:(WCTransfer *)transfer;
- (void)_finishTransfer:(WCTransfer *)transfer;
- (void)_quarantineFileAtPath:(NSString *)path;
- (void)_removeTransfer:(WCTransfer *)transfer;
- (void)_reloadFiles:(NSDictionary *)dictionary;

+ (NSString *)_localPathForRemotePath:(NSString *)path inFolder:(NSString *)folder destination:(NSString *)destination;
+ (BOOL)_isLinkAtPath:(NSString *)path;
- (BOOL)_downloadFile:(WCFile *)file toFolder:(NSString *)destination name:(NSString *)name preview:(BOOL)preview completionHandler:(void (^)(NSError *error))completionHandler;
- (BOOL)_uploadPath:(NSString *)path toFolder:(WCFile *)destination;

+ (void)_transferThread:(NSArray *)arguments;
- (void)_transferThreadDidEnd:(WCTransfer *)transfer;

- (void)_runDownload:(WCTransfer *)transfer remoteAddress:(NSString *)remoteAddress certificateFingerprint:(NSString *)certificateFingerprint;
- (void)_runUpload:(WCTransfer *)transfer remoteAddress:(NSString *)remoteAddress certificateFingerprint:(NSString *)certificateFingerprint;

@end


// --- the windows of all connections, because they download to the same folder
static NSHashTable				*_WCTransfersWindows;


@implementation WCTransfers(Private)

- (id)_initTransfersWithConnection:(WCServerConnection *)connection {
	self = [super initWithWindowNibName:@"Transfers"
								   name:NSLS(@"Transfers", @"Transfers window title")
							 connection:connection];

	_transfers		= [[NSMutableArray alloc] init];
	
	if(!_WCTransfersWindows)
		_WCTransfersWindows = [[NSHashTable weakObjectsHashTable] retain];
	
	[_WCTransfersWindows addObject:self];

	_lock			= [[NSLock alloc] init];

	_folderImage	= [[NSImage imageNamed:@"Folder"] retain];
	_lockedImage	= [[NSImage imageNamed:@"LockedTemplate"] retain];
	_unlockedImage	= [[NSImage imageNamed:@"UnlockedTemplate"] retain];

	[self window];

	[[NSNotificationCenter defaultCenter]
		addObserver:self
		   selector:@selector(preferencesDidChange:)
			   name:WCPreferencesDidChange];

	[[self connection] addObserver:self
						  selector:@selector(transfersReceivedTransferStart:)
							  name:WCTransfersReceivedTransferStart];

	[[self connection] addObserver:self
						  selector:@selector(transfersReceivedQueueUpdate:)
							  name:WCTransfersReceivedQueueUpdate];

	[[self connection] addObserver:self
						  selector:@selector(fileInfoReceivedFileInfo:)
							  name:WCFileInfoReceivedFileInfo];

	[[self connection] addObserver:self
						  selector:@selector(transfersReceivedFile:)
							  name:WCFilesReceivedFile];

	[[self connection] addObserver:self
						  selector:@selector(transfersCompletedFiles:)
							  name:WCFilesCompletedFiles];

	[[self connection] addObserver:self
						  selector:@selector(serverConnectionRequestFailed:)
							  name:WCServerConnectionRequestFailed];

	_timer = [NSTimer scheduledTimerWithTimeInterval:0.33
					  target:self
					  selector:@selector(updateTimer:)
					  userInfo:NULL
					  repeats:YES];
	[_timer retain];
	
	[self retain];

	return self;
}



#pragma mark -

- (void)_update {
	if([[WCSettings settings] boolForKey:WCTransfersShowProgressBar]) {
		[_transfersTableView setRowHeight:46.0];
		[[_infoTableColumn dataCell] setDrawsProgressIndicator:YES];
	} else {
		[_transfersTableView setRowHeight:34.0];
		[[_infoTableColumn dataCell] setDrawsProgressIndicator:NO];
	}
	
	[_transfersTableView setUsesAlternatingRowBackgroundColors:[[WCSettings settings] boolForKey:WCTransfersAlternateRows]];

	[_transfersTableView setNeedsDisplay:YES];
}



- (void)_reload {
	[_transfersTableView reloadData];
	[_transfersTableView setNeedsDisplay:YES];
}



- (void)_validate {
	WCTransfer		*transfer;
	NSInteger		row;
	BOOL			optionKey;

	row = [_transfersTableView selectedRow];

	if(row < 0) {
		optionKey = (([[NSApp currentEvent] modifierFlags] & NSEventModifierFlagOption) != 0);

		[_startButton setEnabled:NO];
		[_stopButton setEnabled:NO];
		[_removeButton setEnabled:optionKey];
		[_revealInFinderButton setEnabled:NO];
		[_revealInFilesButton setEnabled:NO];
	} else {
		transfer = [_transfers objectAtIndex:row];

		switch([transfer state]) {
			case WCTransferLocallyQueued:
			case WCTransferPaused:
			case WCTransferStopped:
			case WCTransferDisconnected:
				[_startButton setEnabled:[[self connection] isConnected]];
				[_stopButton setEnabled:NO];
				break;

			case WCTransferRunning:
				[_startButton setEnabled:YES];
				[_stopButton setEnabled:YES];
				break;

			case WCTransferWaiting:
			case WCTransferQueued:
			case WCTransferPausing:
			case WCTransferStopping:
			case WCTransferRemoving:
			case WCTransferFinished:
			case WCTransferListing:
				[_startButton setEnabled:NO];
				[_stopButton setEnabled:NO];
				break;
		}

		[_removeButton setEnabled:YES];
		[_revealInFinderButton setEnabled:![transfer isPreview]];
		[_revealInFilesButton setEnabled:YES];
	}
	
	if(row < 0 || [(WCTransfer *) [_transfers objectAtIndex:row] state] != WCTransferRunning) {
		[_startButton setTitle:NSLS(@"Start", @"Transfers start button title")];
		[_startButton setImage:[NSImage imageNamed:@"Start"]];
	} else {
		[_startButton setTitle:NSLS(@"Pause", @"Transfers pause button title")];
		[_startButton setImage:[NSImage imageNamed:@"Pause"]];
	}
}



#pragma mark -

- (void)_presentError:(WCError *)error {
	if(![[self window] isVisible])
		[self showWindow:self];
	
	[[self connection] triggerEvent:WCEventsError info1:error];

	[[error alert] beginSheetModalForWindow:[self window]];
}



#pragma mark -

- (WCTransfer *)_selectedTransfer {
	NSInteger		row;
	
	row = [_transfersTableView selectedRow];
	
	if(row < 0)
		return NULL;
	
	return [_transfers objectAtIndex:row];
}



- (WCTransfer *)_unfinishedTransferWithPath:(NSString *)path {
	NSEnumerator		*enumerator;
	WCTransfer			*transfer;

	enumerator = [_transfers objectEnumerator];

	while((transfer = [enumerator nextObject])) {
		if([transfer state] != WCTransferFinished) {
			if([transfer isFolder]) {
				if([[transfer virtualPath] isEqualToString:path] ||
				   [path hasPrefix:[[transfer virtualPath] stringByAppendingString:@"/"]])
					return transfer;
			} else {
				if([transfer containsFile:[WCFile fileWithPath:path]])
					return transfer;
			}
		}
	}

	return NULL;
}



// --- downloads of files with the same name would write to the same partial file
- (BOOL)_isDownloadingToPath:(NSString *)path exceptTransfer:(WCTransfer *)exceptTransfer {
	NSEnumerator		*enumerator, *transfersEnumerator;
	NSString			*partialPath, *folder;
	WCTransfers			*transfers;
	WCTransfer			*transfer;
	
	partialPath	= [path stringByAppendingPathExtension:WCTransfersFileExtension];
	enumerator	= [[_WCTransfersWindows allObjects] objectEnumerator];
	
	while((transfers = [enumerator nextObject])) {
		transfersEnumerator = [transfers->_transfers objectEnumerator];
		
		while((transfer = [transfersEnumerator nextObject])) {
			if(transfer == exceptTransfer || [transfer type] != WCTransferDownload || [transfer state] == WCTransferFinished)
				continue;
			
			if([[transfer destinationPath] isEqualToPath:path])
				return YES;
			
			// --- a folder can have many files, so they are only compared if it can contain the path
			folder = [[transfer destinationPath] stringByAppendingString:@"/"];
			
			if([transfer isFolder] &&
			   [path rangeOfString:folder options:NSAnchoredSearch | NSCaseInsensitiveSearch].location != NSNotFound &&
			   [transfer containsPath:partialPath])
				return YES;
		}
	}
	
	return NO;
}



- (WCTransfer *)_transferWithState:(WCTransferState)state {
	NSEnumerator		*enumerator;
	WCTransfer			*transfer;

	enumerator = [_transfers objectEnumerator];

	while((transfer = [enumerator nextObject])) {
		if([transfer state] == state)
			return transfer;
	}

	return NULL;
}



- (WCTransfer *)_transferWithState:(WCTransferState)state type:(WCTransferType)type {
	NSEnumerator		*enumerator;
	WCTransfer			*transfer;

	enumerator = [_transfers objectEnumerator];

	while((transfer = [enumerator nextObject])) {
		if([transfer state] == state && [transfer type] == type)
			return transfer;
	}

	return NULL;
}



- (NSUInteger)_numberOfWorkingTransfersWithType:(WCTransferType)type {
	NSEnumerator		*enumerator;
	WCTransfer			*transfer;
	NSUInteger			count = 0;

	enumerator = [_transfers objectEnumerator];

	while((transfer = [enumerator nextObject])) {
		if([transfer type] == type && [transfer isWorking])
			count++;
	}

	return count;
}



- (NSString *)_checksumForPath:(NSString *)path {
	NSFileHandle		*fileHandle;
	
	fileHandle = [NSFileHandle fileHandleForReadingAtPath:path];
	
	if(!fileHandle)
		return NULL;
	
	return [[fileHandle readDataOfLength:WCTransfersChecksumLength] SHA1];
}



#pragma mark -

- (void)_requestNextTransfer {
	WCTransfer		*transfer = NULL;
	NSUInteger		downloads, uploads;
	
	if(![[self connection] isLoggedIn])
		return;
	
	if(![[WCSettings settings] boolForKey:WCQueueTransfers]) {
		transfer	= [self _transferWithState:WCTransferLocallyQueued];
	} else {
		downloads	= [self _numberOfWorkingTransfersWithType:WCTransferDownload];
		uploads		= [self _numberOfWorkingTransfersWithType:WCTransferUpload];
		
		if(downloads == 0 && uploads == 0)
			transfer = [self _transferWithState:WCTransferLocallyQueued];
		else if(downloads == 0)
			transfer = [self _transferWithState:WCTransferLocallyQueued type:WCTransferDownload];
		else if(uploads == 0)
			transfer = [self _transferWithState:WCTransferLocallyQueued type:WCTransferUpload];
		
	}

	if(transfer)
		[self _requestTransfer:transfer];
}



- (void)_requestTransfer:(WCTransfer *)transfer {
	NSString		*path;
	
	// --- requested again when the server is back
	if(![[self connection] isLoggedIn]) {
		[transfer setState:WCTransferDisconnected];
		[self _validate];
		
		return;
	}
	
	if([transfer isFolder] && ![transfer isListed]) {
		if([transfer type] == WCTransferDownload) {
			// --- the last listing may have been interrupted
			[transfer removeAllFiles];
			[transfer setSize:0];
			[transfer setTotalFiles:0];
			[transfer setTransferred:0];
			[transfer setTransferredFiles:0];
			
			path = [transfer folderPath];
		} else {
			path = [[transfer destinationPath] stringByAppendingPathComponent:
				[[transfer folderPath] lastPathComponent]];
		}
		
		[transfer setState:WCTransferListing];
		
		[[self connection] sendCommand:WCListRecursiveCommand
						 withArguments:[NSArray arrayWithObject:path]
							forRequest:transfer];
	} else {
		[transfer setState:WCTransferWaiting];
		
		if([transfer type] == WCTransferDownload)
			[self _requestDownload:transfer first:YES];
		else
			[self _requestUpload:transfer first:YES];
	}
	
	[self _validate];
}



- (void)_requestDownload:(WCTransfer *)transfer first:(BOOL)first {
	if(first) {
		[transfer setOffsetAtStart:[transfer offset]];
		[transfer setTransferredFilesAtStart:[transfer transferredFiles]];
	}
	
	[transfer setRequestTime:[NSDate timeIntervalSinceReferenceDate]];

	[[self connection] sendCommand:WCStatCommand
					 withArguments:[NSArray arrayWithObject:[[transfer firstFile] path]]
						forRequest:transfer];
}



- (void)_requestUpload:(WCTransfer *)transfer first:(BOOL)first {
	[transfer setRequestTime:[NSDate timeIntervalSinceReferenceDate]];

	if(first) {
		[transfer setOffsetAtStart:[transfer offset]];
		[transfer setTransferredFilesAtStart:[transfer transferredFiles]];
	}

	[[self connection] sendCommand:WCPutCommand
					 withArguments:[NSArray arrayWithObjects:
						 [[transfer firstFile] path],
						 [NSSWF:@"%llu", [[transfer firstFile] size]],
						 [self _checksumForPath:[transfer firstPath]],
						 NULL]
						forRequest:transfer];
}



- (void)_queueTransfer:(WCTransfer *)transfer {
	[transfer setState:WCTransferQueued];
	 
	[_transfersTableView setNeedsDisplay:YES];
}



- (void)_stopTransfer:(WCTransfer *)transfer {
	WCTransferState		state;
	
	[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(_queueTransfer:) object:transfer];
	
	state = [transfer state];
	
	if(state == WCTransferPausing)
		[transfer setState:WCTransferPaused];
	else if(state == WCTransferRemoving)
		[self _removeTransfer:transfer];
	else if(state != WCTransferDisconnected)
		[transfer setState:WCTransferStopped];
	
	[transfer updateProgressIndicator];
	
	[_transfersTableView reloadData];
	
	[self _validate];
}



- (void)_resumeTransfer:(WCTransfer *)transfer {
	if([[WCSettings settings] boolForKey:WCQueueTransfers] && [self _numberOfWorkingTransfersWithType:[transfer type]] > 0)
		[transfer setState:WCTransferLocallyQueued];
	else
		[self _requestTransfer:transfer];
}



- (void)_startTransfer:(WCTransfer *)transfer {
	[transfer setReconnected:NO];
	[transfer setThreadRunning:YES];
	
	// --- the thread must not own these, because the last release has to be on the main thread
	[self retain];
	[transfer retain];
	
	[WIThread detachNewThreadSelector:@selector(_transferThread:)
							 toTarget:[self class]
						   withObject:[NSArray arrayWithObjects:
							   [NSValue valueWithNonretainedObject:self],
							   [NSValue valueWithNonretainedObject:transfer],
							   [[self connection] remoteAddress],
							   [[self connection] certificateFingerprint],
							   NULL]];

	[[self connection] triggerEvent:WCEventsTransferStarted info1:transfer];
}



- (void)_finishTransfer:(WCTransfer *)transfer {
	NSString			*path, *newPath;
	NSDictionary		*dictionary;
	NSTimeInterval		interval;
	WCFile				*file;
	WCPreview			*preview;
	WCError				*error;
	NSUInteger			files;
	BOOL				next = YES;
	
	file = [[transfer firstFile] retain];
	path = [[transfer firstPath] retain];
	
	interval = [NSDate timeIntervalSinceReferenceDate] - [transfer requestTime];
	
	if([transfer averageRequestTime] > 0.0) {
		files = [transfer transferredFiles] - [transfer transferredFilesAtStart];
		[transfer setAverageRequestTime:(([transfer averageRequestTime] * files) + interval) / (files + 1)];
	} else {
		[transfer setAverageRequestTime:interval];
	}
	
	// --- an empty file is complete even if the connection failed
	if([transfer state] != WCTransferRemoving && [file transferred] == [file size] && ([file size] > 0 || [transfer state] == WCTransferRunning)) {
		if([transfer type] == WCTransferDownload) {
			newPath = [path stringByDeletingPathExtension];
			
			[self _quarantineFileAtPath:path];
			
			if(![[NSFileManager defaultManager] moveItemAtPath:path toPath:newPath error:NULL]) {
				error = [WCError errorWithDomain:WCWiredClientErrorDomain
											code:[[NSFileManager defaultManager] fileExistsAtPath:newPath] ? WCWiredClientFileExists : WCWiredClientCreateFailed
										argument:newPath];
				[self _presentError:error];
				[self _stopTransfer:transfer];
				[self _requestNextTransfer];
				
				[file release];
				[path release];
				
				return;
			}
			
			[transfer setLocalPath:newPath];
		}
		
		[transfer setTransferredFiles:[transfer transferredFiles] + 1];

		[transfer removeFirstFile];
		[transfer removeFirstPath];
		
		if([transfer numberOfFiles] == 0) {
			// --- programs are folders
			if([transfer type] == WCTransferDownload && [transfer isFolder])
				[self _quarantineFileAtPath:[transfer destinationPath]];
			
			[transfer setState:WCTransferFinished];
			[[transfer progressIndicator] setDoubleValue:1.0];
			
			if([[WCSettings settings] boolForKey:WCRemoveTransfers])
				[self _removeTransfer:transfer];

			[_transfersTableView reloadData];

			[self _validate];

			[[self connection] triggerEvent:WCEventsTransferFinished info1:transfer];
			
			if([transfer type] == WCTransferDownload) {
				if([transfer isPreview]) {
					preview = [WCPreview previewWithConnection:[self connection] path:[path stringByDeletingPathExtension] error:&error];
					
					if(!preview)
						[self _presentError:error];
				}
			} else {
				dictionary = [NSDictionary dictionaryWithObjectsAndKeys:
					[transfer destinationPath],	WCFilePathKey,
					path,						WCFileSelectPathKey,
					NULL];
				
				[self performSelector:@selector(_reloadFiles:) withObject:dictionary afterDelay:1.0];
			}
		}
		else if(![[self connection] isLoggedIn]) {
			[transfer setState:WCTransferDisconnected];
			[self _stopTransfer:transfer];
		}
		else {
			if([transfer type] == WCTransferDownload)
				[self _requestDownload:transfer first:NO];
			else
				[self _requestUpload:transfer first:NO];

			next = NO;
		}
	} else {
		next = ([transfer state] != WCTransferPausing);
		
		[self _stopTransfer:transfer];
		
		if([transfer state] == WCTransferDisconnected && [transfer isReconnected] && [[self connection] isLoggedIn])
			[self _resumeTransfer:transfer];
	}

	if(next)
		[self _requestNextTransfer];
	
	[file release];
	[path release];
}



// --- the system asks before it opens programs from the server
- (void)_quarantineFileAtPath:(NSString *)path {
	NSDictionary	*properties;
	
	properties = [NSDictionary dictionaryWithObjectsAndKeys:
		[[NSProcessInfo processInfo] processName],	(id) kLSQuarantineAgentNameKey,
		(id) kLSQuarantineTypeOtherDownload,		(id) kLSQuarantineTypeKey,
		NULL];
	
	[[NSURL fileURLWithPath:path] setResourceValue:properties forKey:NSURLQuarantinePropertiesKey error:NULL];
}



- (void)_removeTransfer:(WCTransfer *)transfer {
	// --- otherwise the preview does this
	if([transfer isPreview] && [transfer state] != WCTransferFinished)
		[[NSFileManager defaultManager] removeItemAtPath:[[transfer destinationPath] stringByDeletingLastPathComponent] error:NULL];

	[[transfer progressIndicator] removeFromSuperview];

	[_transfers removeObject:transfer];
}



- (void)_reloadFiles:(NSDictionary *)dictionary {
	[[self connection] postNotificationName:WCFilesShouldReload
									 object:[self connection]
								   userInfo:dictionary];
}



#pragma mark -

// --- paths come from the server and must stay below the destination
+ (NSString *)_localPathForRemotePath:(NSString *)path inFolder:(NSString *)folder destination:(NSString *)destination {
	NSEnumerator	*enumerator;
	NSString		*component, *localPath;
	
	if(![folder hasSuffix:@"/"])
		folder = [folder stringByAppendingString:@"/"];
	
	if(![path hasPrefix:folder])
		return NULL;
	
	localPath	= destination;
	enumerator	= [[[path substringFromIndex:[folder length]] componentsSeparatedByString:@"/"] objectEnumerator];
	
	while((component = [enumerator nextObject])) {
		if([component length] == 0)
			continue;
		
		if([component isEqualToString:@"."] || [component isEqualToString:@".."])
			return NULL;
		
		localPath = [localPath stringByAppendingPathComponent:[component printableLine]];
		
		if([self _isLinkAtPath:localPath])
			return NULL;
	}
	
	if(localPath == destination || [self _isLinkAtPath:[localPath stringByAppendingPathExtension:WCTransfersFileExtension]])
		return NULL;
	
	return localPath;
}



+ (BOOL)_isLinkAtPath:(NSString *)path {
	return [[[[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL] fileType] isEqualToString:NSFileTypeSymbolicLink];
}



- (BOOL)_downloadFile:(WCFile *)file toFolder:(NSString *)destination name:(NSString *)name preview:(BOOL)preview completionHandler:(void (^)(NSError *error))completionHandler {
	NSAlert				*alert;
	NSString			*path;
	WIURL				*url;
	WCTransfer			*transfer;
	WCError				*error;
	BOOL				isDirectory;
	NSUInteger			count;

	if([self _unfinishedTransferWithPath:[file path]]) {
		error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientTransferExists argument:[file path]];
		[self _presentError:error];
		
		return NO;
	}

	// --- the same folder must not have two names, because the paths are compared
	destination = [destination stringByResolvingSymlinksInPath];
	path = [[self class] _localPathForRemotePath:[@"/" stringByAppendingString:name] inFolder:@"/" destination:destination];
	
	if(!path) {
		error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientCreateFailed argument:[file path]];
		[self _presentError:error];
		
		return NO;
	}

	if([self _isDownloadingToPath:path exceptTransfer:NULL]) {
		error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientTransferExists argument:path];
		[self _presentError:error];
		
		return NO;
	}

	if([[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDirectory]) {
		if(!(isDirectory && [file isFolder])) {
			alert = [[[NSAlert alloc] init] autorelease];
			[alert setMessageText:NSLS(@"File Exists", @"Transfers overwrite alert title")];
			[alert setInformativeText:[NSSWF:NSLS(@"The file \"%@\" already exists. Overwrite?", @"Transfers overwrite alert title"), path]];
			[alert addButtonWithTitle:NSLS(@"Cancel", @"Transfers overwrite alert button")];
			[alert addButtonWithTitle:NSLS(@"Overwrite", @"Transfers overwrite alert button")];
			
			if([alert runModal] != NSAlertSecondButtonReturn)
				return NO;
			
			[[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
		}
	}

	url = [[[[self connection] URL] copy] autorelease];
	[url setPort:([url port] > 0) ? [url port] + 1 : WCTransferPort];
	
	transfer = [WCTransfer downloadTransfer];
	[transfer setDestinationPath:path];
	[transfer setRemotePath:[file path]];
	[transfer setName:[file name]];
	[transfer setURL:url];
	[transfer setPreview:preview];
	[transfer setCompletionHandler:completionHandler];
	
	if([file type] == WCFileFile) {
		[transfer setSize:[file size]];
		[transfer addFile:[[file copy] autorelease]];

		if(![path hasSuffix:WCTransfersFileExtension])
			path = [path stringByAppendingPathExtension:WCTransfersFileExtension];

		[transfer addPath:path];
		[transfer setLocalPath:path];
	} else {
		[transfer setFolder:YES];
		[transfer setFolderPath:[file path]];
		[transfer setLocalPath:path];
		[transfer setVirtualPath:[file path]];
		
		[[NSFileManager defaultManager] createDirectoryAtPath:path];
	}
	
	[_transfers addObject:transfer];
	
	count = [self _numberOfWorkingTransfersWithType:WCTransferDownload];

	if(count == 1)
		[self showWindow:self];
	
	if(count > 1 && [[WCSettings settings] boolForKey:WCQueueTransfers])
		[transfer setState:WCTransferLocallyQueued];
	else
		[self _requestTransfer:transfer];
	
	[_transfersTableView reloadData];
	
	return YES;
}



- (BOOL)_uploadPath:(NSString *)path toFolder:(WCFile *)destination {
	NSDirectoryEnumerator	*enumerator;
	NSString				*eachPath, *remotePath, *localPath, *serverPath, *resourceForkPath = NULL;
	WIURL					*url;
	WCTransfer				*transfer;
	WCFile					*file;
	WCError					*error;
	NSUInteger				count;
	BOOL					isDirectory, hasResourceFork;
	
	remotePath = [[destination path] stringByAppendingPathComponent:[path lastPathComponent]];

	if([self _unfinishedTransferWithPath:remotePath]) {
		error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientTransferExists argument:remotePath];
		[self _presentError:error];
		
		return NO;
	}

	url = [[[[self connection] URL] copy] autorelease];;
	[url setPort:([url port] > 0) ? [url port] + 1 : WCTransferPort];
	
	transfer = [WCTransfer uploadTransfer];
	[transfer setDestinationPath:[destination path]];
	[transfer setLocalPath:path];
	[transfer setName:[path lastPathComponent]];
	[transfer setRemotePath:[[transfer destinationPath] stringByAppendingPathComponent:[transfer name]]];
	[transfer setURL:url];
	
	if([[NSFileManager defaultManager] directoryExistsAtPath:path]) {
		[[self connection] ignoreError:521];
		[[self connection] sendCommand:WCFolderCommand withArgument:remotePath];
		
		[transfer setFolder:YES];
		[transfer setFolderPath:path];
		[transfer setVirtualPath:remotePath];
		
		[transfer setState:WCTransferListing];
	}
	
	enumerator = [[NSFileManager defaultManager] enumeratorWithFileAtPath:path];
	count = 0;

	while((eachPath = [enumerator nextObject])) {
		if([[eachPath lastPathComponent] hasPrefix:@"."]) {
			if([[[enumerator fileAttributes] fileType] isEqualToString:NSFileTypeDirectory])
				[enumerator skipDescendents];

			continue;
		}

		if([transfer isFolder]) {
			localPath	= [[transfer folderPath] stringByAppendingPathComponent:eachPath];
			serverPath	= [remotePath stringByAppendingPathComponent:eachPath];
		} else {
			localPath	= path;
			serverPath	= remotePath;
		}

		if([[NSFileManager defaultManager] fileExistsAtPath:localPath isDirectory:&isDirectory hasResourceFork:&hasResourceFork]) {
			if(isDirectory) {
				[[self connection] sendCommand:WCFolderCommand withArgument:serverPath];
			} else {
				file = [WCFile fileWithPath:serverPath];
				[file setSize:[[NSFileManager defaultManager] fileSizeAtPath:localPath]];
				
				[transfer setSize:[transfer size] + [file size]];
				[transfer addFile:file];
				[transfer addPath:localPath];
				[transfer setTotalFiles:[transfer totalFiles] + 1];
			}
			
			if(hasResourceFork) {
				resourceForkPath = localPath;
				count++;
			}
		}
	}
	
	if(count > 0 && [[WCSettings settings] boolForKey:WCCheckForResourceForks]) {
		if(count == 1)
			error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientTransferWithResourceFork argument:resourceForkPath];
		else
			error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientTransferWithResourceFork argument:[NSNumber numberWithUnsignedInteger:count]];
		
		[self _presentError:error];
	}
	
	[_transfers addObject:transfer];
	
	count = [self _numberOfWorkingTransfersWithType:WCTransferUpload];
	
	if(count == 1)
		[self showWindow:self];
	
	if(count > 1 && [[WCSettings settings] boolForKey:WCQueueTransfers])
		[transfer setState:WCTransferLocallyQueued];
	else
		[self _requestTransfer:transfer];
	
	[_transfersTableView reloadData];
	
	return YES;
}



#pragma mark -

+ (void)_transferThread:(NSArray *)arguments {
	NSAutoreleasePool		*pool;
	WCTransfers				*transfers;
	WCTransfer				*transfer;
	NSString				*remoteAddress, *certificateFingerprint;
	
	pool = [[NSAutoreleasePool alloc] init];
	
	transfers	= [[arguments objectAtIndex:0] nonretainedObjectValue];
	transfer	= [[arguments objectAtIndex:1] nonretainedObjectValue];
	
	remoteAddress			= [arguments objectAtIndex:2];
	certificateFingerprint	= [arguments objectAtIndex:3];
	
	if([transfer type] == WCTransferDownload)
		[transfers _runDownload:transfer remoteAddress:remoteAddress certificateFingerprint:certificateFingerprint];
	else
		[transfers _runUpload:transfer remoteAddress:remoteAddress certificateFingerprint:certificateFingerprint];
	
	[pool release];
	
	[transfers performSelectorOnMainThread:@selector(_transferThreadDidEnd:) withObject:transfer waitUntilDone:NO];
}



- (void)_transferThreadDidEnd:(WCTransfer *)transfer {
	[transfer setThreadRunning:NO];
	
	[self _finishTransfer:transfer];
	
	[transfer release];
	[self autorelease];
}



- (void)_runDownload:(WCTransfer *)transfer remoteAddress:(NSString *)remoteAddress certificateFingerprint:(NSString *)certificateFingerprint {
	NSAutoreleasePool		*pool = NULL;
	NSFileHandle			*fileHandle;
	NSString				*path;
	WIAddress				*address;
	WISocketTLS				*tls;
	WISocket				*socket = NULL;
	WCFile					*file;
	WCError					*error = NULL;
	WCTransferState			state;
	wi_socket_t				*wsocket;
	NSTimeInterval			time, speedTime, statsTime;
	char					buffer[8192];
	double					speed, maxSpeed = 0;
	unsigned long long		speedBytes, statsBytes = 0;
	NSUInteger				i = 0;
	wi_integer_t			bytes;
	WIFileOffset			remaining;
	int						fd;
	
	file = [transfer firstFile];
	path = [transfer firstPath];

	if(![[NSFileManager defaultManager] fileExistsAtPath:path]) {
		if(![[NSFileManager defaultManager] createFileAtPath:path]) {
			error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientCreateFailed argument:path];
			
			[transfer setState:WCTransferStopping];

			goto end;
		}
	}
	
	fileHandle = [NSFileHandle fileHandleForUpdatingAtPath:path];
	
	if(!fileHandle) {
		error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientOpenFailed argument:path];
		
		[transfer setState:WCTransferStopping];

		goto end;
	}
	
	// --- the server may continue before the end of the local file; this also seeks
	if(![fileHandle truncateAtOffset:[file offset] error:NULL]) {
		error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientOpenFailed argument:path];
		
		[transfer setState:WCTransferStopping];

		goto end;
	}
	
	tls = [WISocketTLS socketTLSForClient];
	
	[tls setSSLCiphers:[[WCSettings settings] objectForKey:WCSSLTransferCiphers]];
	
	// --- the server only accepts a transfer from the same client address
	address = [WIAddress addressWithString:remoteAddress error:&error];
	
	if(!address) {
		[transfer setState:WCTransferStopping];
		
		goto end;
	}
	
	[address setPort:[[transfer URL] port]];

	socket = [[[WISocket alloc] initWithAddress:address type:WISocketTCP] autorelease];
	
	if(!socket) {
		error = (WCError *) [WIError errorWithDomain:WILibWiredErrorDomain];
		
		[transfer setState:WCTransferStopping];
		
		goto end;
	}
	
	[socket setInteractive:NO];
	
	if(![socket connectWithTimeout:30.0 error:&error]) {
		[transfer setState:WCTransferStopping];

		goto end;
	}
	
	if(![socket connectWithTLS:tls timeout:30.0 error:&error]) {
		[transfer setState:WCTransferStopping];
		
		goto end;
	}
	
	if(![[socket certificateFingerprint] isEqualToString:certificateFingerprint]) {
		error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientCertificateMismatch argument:[transfer name]];
		
		[transfer setState:WCTransferStopping];
		
		goto end;
	}
	
	if(![socket writeString:[NSSWF:@"%@ %@%@", WCTransferCommand, [transfer hash], WCMessageSeparator]
				   encoding:NSUTF8StringEncoding
					timeout:30.0
					  error:&error]) {
		[transfer setState:WCTransferStopping];
		
		goto end;
	}
	
	state = [transfer state];
	
	if(state != WCTransferRunning && state != WCTransferPausing &&
	   state != WCTransferStopping && state != WCTransferRemoving) {
		[transfer setState:WCTransferRunning];
		
		[self performSelectorOnMainThread:@selector(_validate)];
	}

	[transfer setSecure:([socket cipherBits] > 0)];
	
	speedTime = statsTime = _WCTransfersTimeInterval();
	speedBytes = statsBytes = maxSpeed = 0;
	
	fd = [fileHandle fileDescriptor];
	wsocket = [socket socket];
	
	while(YES) {
		if(!pool)
			pool = [[NSAutoreleasePool alloc] init];
		
		state = [transfer state];
		
		if(state == WCTransferPausing || state == WCTransferStopping || state == WCTransferRemoving)
			break;
		
		// --- never write more than the announced size
		if([file transferred] >= [file size])
			break;
		
		remaining = [file size] - [file transferred];
		bytes = wi_socket_read_buffer(wsocket, 30.0, buffer, MIN(sizeof(buffer), remaining));
		
		if(bytes <= 0) {
			[transfer setState:WCTransferDisconnected];
			
			if(bytes < 0)
				error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientTransferFailed argument:[transfer name]];
			
			break;
		}

		if(write(fd, buffer, bytes) != bytes) {
			[transfer setState:WCTransferStopping];

			error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientTransferFailed argument:[transfer name]];

			break;
		}
		
		transfer->_transferred += bytes;
		file->_transferred += bytes;
		speedBytes += bytes;
		statsBytes += bytes;
		
		time = _WCTransfersTimeInterval();

		speed = (time > speedTime) ? speedBytes / (time - speedTime) : 0.0;
		transfer->_speed = speed;

		if(time - speedTime > 30.0) {
			if(speed > maxSpeed)
				maxSpeed = speed;

			speedBytes = 0;
			speedTime = time;
		}

		if(time - statsTime > 10.0) {
			[[WCStats stats] addUnsignedLongLong:statsBytes forKey:WCStatsDownloaded];

			statsBytes = 0;
			statsTime = time;
		}
		
		if(++i % 100 == 0) {
			[pool release];
			pool = NULL;
		}
	}
	
end:
	if(error)
		[self performSelectorOnMainThread:@selector(_presentError:) withObject:error];
	
	[pool release];

	if(statsBytes > 0)
		[[WCStats stats] addUnsignedLongLong:statsBytes forKey:WCStatsDownloaded];

	if([[WCStats stats] unsignedIntForKey:WCStatsMaxDownloadSpeed] < maxSpeed)
		[[WCStats stats] setUnsignedInt:maxSpeed forKey:WCStatsMaxDownloadSpeed];
	
	[socket close];
}



- (void)_runUpload:(WCTransfer *)transfer remoteAddress:(NSString *)remoteAddress certificateFingerprint:(NSString *)certificateFingerprint {
	NSAutoreleasePool		*pool = NULL;
	NSFileHandle			*fileHandle;
	NSString				*path;
	WIAddress				*address;
	WISocketTLS				*tls;
	WISocket				*socket = NULL;
	WCFile					*file;
	WCError					*error = NULL;
	WCTransferState			state;
	wi_socket_t				*wsocket;
	NSTimeInterval			time, speedTime, statsTime;
	char					buffer[8192];
	double					speed, maxSpeed = 0;
	unsigned long long		speedBytes, statsBytes = 0;
	NSUInteger				i = 0;
	wi_integer_t			bytes;
	int						fd;
	
	file = [transfer firstFile];
	path = [transfer firstPath];

	fileHandle = [NSFileHandle fileHandleForReadingAtPath:path];
	
	if(!fileHandle) {
		error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientOpenFailed argument:path];
		
		[transfer setState:WCTransferStopping];

		goto end;
	}
	
	if(![fileHandle seekToOffset:[file offset] error:NULL]) {
		error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientOpenFailed argument:path];
		
		[transfer setState:WCTransferStopping];

		goto end;
	}
	
	tls = [WISocketTLS socketTLSForClient];
	
	[tls setSSLCiphers:[[WCSettings settings] objectForKey:WCSSLTransferCiphers]];
	
	// --- the server only accepts a transfer from the same client address
	address = [WIAddress addressWithString:remoteAddress error:&error];
	
	if(!address) {
		[transfer setState:WCTransferStopping];
		
		goto end;
	}
	
	[address setPort:[[transfer URL] port]];

	socket = [[[WISocket alloc] initWithAddress:address type:WISocketTCP] autorelease];
	
	if(!socket) {
		error = (WCError *) [WIError errorWithDomain:WILibWiredErrorDomain];
		
		[transfer setState:WCTransferStopping];
		
		goto end;
	}
	
	[socket setInteractive:NO];
	
	if(![socket connectWithTimeout:30.0 error:&error]) {
		[transfer setState:WCTransferStopping];

		goto end;
	}
	
	if(![socket connectWithTLS:tls timeout:30.0 error:&error]) {
		[transfer setState:WCTransferStopping];
		
		goto end;
	}
	
	if(![[socket certificateFingerprint] isEqualToString:certificateFingerprint]) {
		error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientCertificateMismatch argument:[transfer name]];
		
		[transfer setState:WCTransferStopping];
		
		goto end;
	}
	
	if(![socket writeString:[NSSWF:@"%@ %@%@", WCTransferCommand, [transfer hash], WCMessageSeparator]
				   encoding:NSUTF8StringEncoding
					timeout:30.0
					  error:&error]) {
		[transfer setState:WCTransferStopping];
		
		goto end;
	}
	
	state = [transfer state];
	
	if(state != WCTransferRunning && state != WCTransferPausing &&
	   state != WCTransferStopping && state != WCTransferRemoving) {
		[transfer setState:WCTransferRunning];
		
		[self performSelectorOnMainThread:@selector(_validate)];
	}

	[transfer setSecure:([socket cipherBits] > 0)];
	
	speedTime = statsTime = _WCTransfersTimeInterval();
	speedBytes = statsBytes = maxSpeed = 0;
	
	fd = [fileHandle fileDescriptor];
	wsocket = [socket socket];
	
	while(YES) {
		if(!pool)
			pool = [[NSAutoreleasePool alloc] init];

		state = [transfer state];
		
		if(state == WCTransferPausing || state == WCTransferStopping || state == WCTransferRemoving)
			break;

		bytes = read(fd, buffer, sizeof(buffer));

		if(bytes <= 0) {
			if(bytes < 0)
				error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientTransferFailed argument:[transfer name]];

			break;
		}

		bytes = wi_socket_write_buffer(wsocket, 30.0, buffer, bytes);
		
		if(bytes <= 0) {
			[transfer setState:WCTransferDisconnected];
			
			if(bytes < 0)
				error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientTransferFailed argument:[transfer name]];

			break;
		}
		
		transfer->_transferred += bytes;
		file->_transferred += bytes;
		speedBytes += bytes;
		statsBytes += bytes;
		
		time = _WCTransfersTimeInterval();

		speed = (time > speedTime) ? speedBytes / (time - speedTime) : 0.0;
		transfer->_speed = speed;

		if(time - speedTime > 30.0) {
			if(speed > maxSpeed)
				maxSpeed = speed;

			speedBytes = 0;
			speedTime = time;
		}

		if(time - statsTime > 10.0) {
			[[WCStats stats] addUnsignedLongLong:statsBytes forKey:WCStatsUploaded];

			statsBytes = 0;
			statsTime = time;
		}

		if(++i % 100 == 0) {
			[pool release];
			pool = NULL;
		}
	}

end:
	if(error)
		[self performSelectorOnMainThread:@selector(_presentError:) withObject:error];
	
	[pool release];

	if(statsBytes > 0)
		[[WCStats stats] addUnsignedLongLong:statsBytes forKey:WCStatsUploaded];

	if([[WCStats stats] unsignedIntForKey:WCStatsMaxUploadSpeed] < maxSpeed)
		[[WCStats stats] setUnsignedInt:maxSpeed forKey:WCStatsMaxUploadSpeed];
	
	[socket close];
}

@end


@implementation WCTransfers

+ (id)transfersWithConnection:(WCServerConnection *)connection {
	return [[[self alloc] _initTransfersWithConnection:connection] autorelease];
}



- (void)dealloc {
	[[NSNotificationCenter defaultCenter] removeObserver:self];
	
	[_lock release];
	[_timer release];

	[_folderImage release];
	[_lockedImage release];
	[_unlockedImage release];

	[_transfers release];

	[super dealloc];
}



#pragma mark -

- (void)windowDidLoad {
	NSImageCell		*imageCell;
	WCTransferCell	*transferCell;

	imageCell = [[NSImageCell alloc] init];
	[_iconTableColumn setDataCell:imageCell];
	[imageCell release];

	transferCell = [[WCTransferCell alloc] init];
	[_infoTableColumn setDataCell:transferCell];
	[transferCell release];

	[[_transfersTableView enclosingScrollView] setAutomaticallyAdjustsContentInsets:NO];
	[[_transfersTableView enclosingScrollView] setContentInsets:NSEdgeInsetsMake(5.0, 0.0, 0.0, 0.0)];
	[_transfersTableView setTarget:self];
	[_transfersTableView setDoubleAction:@selector(start:)];
	[_transfersTableView setEscapeAction:@selector(stop:)];
	[_transfersTableView setDeleteAction:@selector(remove:)];

	[_transfersTableView registerForDraggedTypes:
		[NSArray arrayWithObjects:NSPasteboardTypeString, WCTransferPboardType, NULL]];

	[self _update];
	[self _validate];
	
	[super windowDidLoad];
}



- (void)windowTemplateShouldLoad:(NSMutableDictionary *)windowTemplate {
	[[self window] setPropertiesFromDictionary:[windowTemplate objectForKey:@"WCTransfersWindow"] restoreSize:YES visibility:![self isHidden]];
}



- (void)windowTemplateShouldSave:(NSMutableDictionary *)windowTemplate {
	[windowTemplate setObject:[[self window] propertiesDictionary] forKey:@"WCTransfersWindow"];
}



- (void)connectionDidClose:(NSNotification *)notification {
	NSEnumerator		*enumerator;
	WCTransfer			*transfer;
	WCTransferState		state;
	
	enumerator = [[NSArray arrayWithArray:_transfers] objectEnumerator];
	
	while((transfer = [enumerator nextObject])) {
		state = [transfer state];
		
		// --- the others end with their threads
		if([transfer isThreadRunning] || !([transfer isWorking] || state == WCTransferQueued))
			continue;
		
		if(state != WCTransferPausing && state != WCTransferStopping && state != WCTransferRemoving)
			[transfer setState:WCTransferDisconnected];
		
		[self _stopTransfer:transfer];
	}
	
	[self _validate];
}



- (void)connectionWillTerminate:(NSNotification *)notification {
	NSEnumerator		*enumerator;
	WCTransfer			*transfer;
	
	enumerator = [_transfers objectEnumerator];

	while((transfer = [enumerator nextObject])) {
		if([transfer state] == WCTransferListing || [transfer state] == WCTransferRunning || [transfer isThreadRunning])
			[transfer setState:WCTransferStopping];
	}

	[_timer invalidate];

	[super connectionWillTerminate:notification];

	[self close];
	[self autorelease];
}



- (void)serverConnectionLoggedIn:(NSNotification *)notification {
	NSEnumerator		*enumerator;
	WCTransfer			*transfer;

	[self windowTemplate];

	enumerator = [_transfers objectEnumerator];
	
	while((transfer = [enumerator nextObject])) {
		// --- otherwise resumed when the thread has ended
		if([transfer isThreadRunning])
			[transfer setReconnected:YES];
		else if([transfer state] == WCTransferDisconnected)
			[self _resumeTransfer:transfer];
	}
	
	[self _requestNextTransfer];
	
	[_transfersTableView setNeedsDisplay:YES];
	[_transfersTableView reloadData];
		
	[self _validate];
}



- (void)serverConnectionServerInfoDidChange:(NSNotification *)notification {
	[[self window] setTitle:[[self connection] name] withSubtitle:[self name]];
}



- (void)preferencesDidChange:(NSNotification *)notification {
	[self _update];
}



- (void)serverConnectionRequestFailed:(NSNotification *)notification {
	WCTransfer		*transfer;
	BOOL			next;
	
	transfer = [[notification userInfo] objectForKey:WCRequestKey];
	
	if(![_transfers containsObject:transfer] || [transfer isThreadRunning] || ![transfer isWorking])
		return;
	
	next = ([transfer state] != WCTransferPausing);
	
	[self _presentError:[[notification userInfo] objectForKey:WCErrorKey]];
	[self _stopTransfer:transfer];
	
	if(next)
		[self _requestNextTransfer];
}



- (void)transfersReceivedTransferStart:(NSNotification *)notification {
	NSArray			*fields;
	NSString		*hash, *path;
	WCTransfer		*transfer;
	WCFile			*file;
	WCError			*error;
	WIFileOffset	offset;

	fields		= [[notification userInfo] objectForKey:WCArgumentsKey];
	path		= [fields stringAtIndex:0];
	offset		= [[fields stringAtIndex:1] unsignedLongLongValue];
	hash		= [fields stringAtIndex:2];
	
	transfer	= [self _unfinishedTransferWithPath:path];
	
	// --- the files of a transfer can not change once its thread runs
	if(!transfer || [transfer isThreadRunning] || [transfer state] == WCTransferListing || [transfer numberOfFiles] == 0)
		return;
	
	file = [transfer firstFile];
	
	// --- a download can only continue where the local file ends
	if(offset > [file size] || ([transfer type] == WCTransferDownload && offset > [file offset])) {
		error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientTransferFailed argument:[transfer name]];
		[self _presentError:error];
		[self _stopTransfer:transfer];
		[self _requestNextTransfer];
		
		return;
	}
	
	[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(_queueTransfer:) object:transfer];
	
	[file setOffset:offset];
	[transfer setOffset:[transfer offset] + offset];
	[transfer setHash:hash];
	
	[transfer setTransferred:[transfer transferred] - [file transferred] + offset];
	[file setTransferred:offset];

	[self _startTransfer:transfer];
}



- (void)transfersReceivedQueueUpdate:(NSNotification *)notification {
	NSArray			*fields;
	NSString		*queue, *path;
	WCTransfer		*transfer;

	fields		= [[notification userInfo] objectForKey:WCArgumentsKey];
	path		= [fields stringAtIndex:0];
	queue		= [fields stringAtIndex:1];

	transfer	= [self _unfinishedTransferWithPath:path];

	if(!transfer)
		return;
	
	[transfer setQueuePosition:[queue unsignedIntValue]];
	
	[NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(_queueTransfer:) object:transfer];

	if([transfer state] == WCTransferRunning)
		[self performSelector:@selector(_queueTransfer:) withObject:transfer afterDelay:0.5];
	else
		[self _queueTransfer:transfer];
}



- (void)fileInfoReceivedFileInfo:(NSNotification *)notification {
	NSString		*checksum = NULL;
	WCFile			*file;
	WCTransfer		*transfer;
	WCError			*error;
	WIFileOffset	size;
	
	file		= [WCFile fileWithInfoArguments:[[notification userInfo] objectForKey:WCArgumentsKey]];
	transfer	= [[self connection] receivingRequest];
	
	if(![_transfers containsObject:transfer] || [transfer type] != WCTransferDownload || [transfer isThreadRunning] ||
	   ![transfer isWorking] || [transfer state] == WCTransferListing || ![[[transfer firstFile] path] isEqualToString:[file path]])
		return;
	
	// --- smaller files can not be compared, so they start again
	size = [[NSFileManager defaultManager] fileSizeAtPath:[transfer firstPath]];
	
	if(size >= WCTransfersChecksumLength)
		checksum = [self _checksumForPath:[transfer firstPath]];
	else
		size = 0;
	
	if(checksum && ![checksum isEqualToString:[file checksum]]) {
		error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientChecksumMismatch argument:[transfer firstPath]];
		[self _presentError:error];

		[self _removeTransfer:transfer];
		[_transfersTableView reloadData];
		
		[self _requestNextTransfer];
	} else {
		[[transfer firstFile] setSize:[file size]];
		[[transfer firstFile] setOffset:size];

		[[self connection] sendCommand:WCGetCommand
						 withArguments:[NSArray arrayWithObjects:
							 [[transfer firstFile] path],
							 [NSSWF:@"%llu", [[transfer firstFile] offset]],
							 NULL]
							forRequest:transfer];
	}
}



- (void)transfersReceivedFile:(NSNotification *)notification {
	NSString		*localPath;
	WCTransfer		*transfer;
	WCFile			*file;
	WCError			*error;
	
	file		= [WCFile fileWithListArguments:[[notification userInfo] objectForKey:WCArgumentsKey]];
	transfer	= [[self connection] receivingRequest];
	
	if(![_transfers containsObject:transfer] || [transfer state] != WCTransferListing)
		return;
	
	if([transfer type] == WCTransferUpload) {
		if([file type] == WCFileFile && [transfer containsFile:file]) {
			[transfer setTransferred:[transfer transferred] + [file size]];
			[transfer setTransferredFiles:[transfer transferredFiles] + 1];
			[transfer removeFile:file];
		}
		
		return;
	}
	
	localPath = [[self class] _localPathForRemotePath:[file path]
											 inFolder:[transfer folderPath]
										  destination:[transfer destinationPath]];
	
	if(!localPath)
		return;

	if([file type] == WCFileFile) {
		if([self _isDownloadingToPath:localPath exceptTransfer:transfer]) {
			[transfer removeAllFiles];
			
			error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientTransferExists argument:localPath];
			[self _presentError:error];
			[self _stopTransfer:transfer];
			[self _requestNextTransfer];
			
			return;
		}
		
		[transfer setSize:[transfer size] + [file size]];
		[transfer setTotalFiles:[transfer totalFiles] + 1];
		
		if([[NSFileManager defaultManager] fileExistsAtPath:localPath]) {
			[transfer setTransferred:[transfer transferred] + [file size]];
			[transfer setTransferredFiles:[transfer transferredFiles] + 1];
		} else {
			[transfer addFile:file];
			
			if(![localPath hasSuffix:WCTransfersFileExtension])
				localPath = [localPath stringByAppendingPathExtension:WCTransfersFileExtension];

			[transfer addPath:localPath];
		}
	} else {
		[[NSFileManager defaultManager] createDirectoryAtPath:localPath];
	}
}



- (void)transfersCompletedFiles:(NSNotification *)notification {
	WCTransfer		*transfer;

	// --- windows can list the same folder
	transfer = [[self connection] receivingRequest];
	
	if(![_transfers containsObject:transfer] || [transfer state] != WCTransferListing)
		return;
	
	[transfer setListed:YES];
	
	if([transfer numberOfFiles] > 0) {
		[transfer setState:WCTransferWaiting];
		
		if([transfer type] == WCTransferDownload)
			[self _requestDownload:transfer first:YES];
		else
			[self _requestUpload:transfer first:YES];
	} else {
		[transfer setState:WCTransferFinished];
		[[transfer progressIndicator] setDoubleValue:1.0];
		
		if([[WCSettings settings] boolForKey:WCRemoveTransfers])
			[self _removeTransfer:transfer];

		[_transfersTableView reloadData];

		[self _requestNextTransfer];
	}
}



#pragma mark -

- (void)updateTimer:(NSTimer *)timer {
	NSRect				rect;
	WCTransferState		state;
	NSUInteger			i, count;
	
	if([[self window] isVisible]) {
		count = [_transfers count];
		
		for(i = 0; i < count; i++) {
			state = [(WCTransfer *) [_transfers objectAtIndex:i] state];

			if(state == WCTransferListing || state == WCTransferRunning) {
				[[_transfers objectAtIndex:i] updateProgressIndicator];
				
				rect = [_transfersTableView frameOfCellAtColumn:1 row:i];

				[_transfersTableView setNeedsDisplayInRect:rect];
			}
		}
	}
}



#pragma mark -

- (BOOL)downloadFile:(WCFile *)file {
	return [self _downloadFile:file
					  toFolder:[[[WCSettings settings] objectForKey:WCDownloadFolder] stringByStandardizingPath]
						  name:[[file path] lastPathComponent]
					   preview:NO
			 completionHandler:NULL];
}



- (BOOL)downloadFile:(WCFile *)file toPath:(NSString *)path completionHandler:(void (^)(NSError *error))completionHandler {
	return [self _downloadFile:file
					  toFolder:[path stringByDeletingLastPathComponent]
						  name:[path lastPathComponent]
					   preview:NO
			 completionHandler:completionHandler];
}



- (BOOL)previewFile:(WCFile *)file {
	NSString	*folder;
	WCError		*error;
	
	// --- a folder of its own, because other files can have the same name; the preview removes it
	folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"WiredPreview-" stringByAppendingString:[NSString UUIDString]]];
	
	if(![[NSFileManager defaultManager] createDirectoryAtPath:folder
								  withIntermediateDirectories:NO
												   attributes:[NSDictionary dictionaryWithObject:[NSNumber numberWithInt:0700] forKey:NSFilePosixPermissions]
														error:NULL]) {
		error = [WCError errorWithDomain:WCWiredClientErrorDomain code:WCWiredClientCreateFailed argument:folder];
		[self _presentError:error];
		
		return NO;
	}
	
	if(![self _downloadFile:file toFolder:folder name:[[file path] lastPathComponent] preview:YES completionHandler:NULL]) {
		[[NSFileManager defaultManager] removeItemAtPath:folder error:NULL];
		
		return NO;
	}
	
	return YES;
}



- (BOOL)uploadPath:(NSString *)path toFolder:(WCFile *)destination {
	return [self _uploadPath:path toFolder:destination];
}



#pragma mark -

- (IBAction)start:(id)sender {
	WCTransfer		*transfer;
	
	if(![_startButton isEnabled])
		return;

	transfer = [self _selectedTransfer];
	
	if([transfer state] == WCTransferRunning)
		[transfer setState:WCTransferPausing];
	else if(![transfer isWorking])
		[self _requestTransfer:[self _selectedTransfer]];
		
	[_transfersTableView setNeedsDisplay:YES];

	[self _validate];
}



- (IBAction)stop:(id)sender {
	if(![_stopButton isEnabled])
		return;

	[[self _selectedTransfer] setState:WCTransferStopping];

	[_transfersTableView setNeedsDisplay:YES];

	[self _validate];
}



- (IBAction)remove:(id)sender {
	WCTransfer		*transfer;
	BOOL			next;

	if(![_removeButton isEnabled])
		return;

	if([[NSApp currentEvent] modifierFlags] & NSEventModifierFlagOption) {
		while((transfer = [self _transferWithState:WCTransferFinished]))
			[self _removeTransfer:transfer];
	} else {
		transfer = [self _selectedTransfer];
		
		if([transfer state] == WCTransferRunning || [transfer isThreadRunning]) {
			[transfer setState:WCTransferRemoving];
		} else {
			next = [transfer isWorking];
			
			[self _removeTransfer:transfer];
			
			if(next)
				[self _requestNextTransfer];
		}
	}

	[_transfersTableView setNeedsDisplay:YES];
	[_transfersTableView reloadData];
	
	[self _validate];
}



- (IBAction)revealInFinder:(id)sender {
    [[NSWorkspace sharedWorkspace] selectFile:[[self _selectedTransfer] localPath] inFileViewerRootedAtPath:NULL];
}



- (IBAction)revealInFiles:(id)sender {
	NSString		*path;
	
	path = [[self _selectedTransfer] remotePath];
	
	[WCFiles filesWithConnection:[self connection]
							path:[WCFile fileWithDirectory:[path stringByDeletingLastPathComponent]]
					  selectPath:path];
}



#pragma mark -

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
	return [_transfers count];
}



- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row {
	NSImage			*icon;
	WCTransfer		*transfer;

	transfer = [_transfers objectAtIndex:row];

	if(tableColumn == _iconTableColumn) {
		return [transfer icon];
	}
	else if(tableColumn == _infoTableColumn) {
		icon = [transfer isSecure] ? _lockedImage : _unlockedImage;
	
		return [NSDictionary dictionaryWithObjectsAndKeys:
			[transfer name],				WCTransferCellNameKey,
			[transfer status],				WCTransferCellStatusKey,
			icon,							WCTransferCellIconKey,
			[transfer progressIndicator],	WCTransferCellProgressKey,
			NULL];
	}

	return NULL;
}



- (void)tableViewSelectionDidChange:(NSNotification *)notification {
	[self _validate];
}



- (void)tableViewFlagsDidChange:(NSTableView *)tableView {
	[self _validate];
}



- (void)tableViewShouldCopyInfo:(NSTableView *)tableView {
	NSPasteboard	*pasteboard;
	NSString		*string;
	WCTransfer		*transfer;

	transfer = [self _selectedTransfer];
	
	if(!transfer)
		return;

	string = [NSSWF:@"%@ - %@", [transfer name], [transfer status]];

	pasteboard = [NSPasteboard generalPasteboard];
	[pasteboard declareTypes:[NSArray arrayWithObjects:NSPasteboardTypeString, NULL] owner:NULL];
	[pasteboard setString:string forType:NSPasteboardTypeString];
}



- (NSDragOperation)tableView:(NSTableView *)tableView validateDrop:(id<NSDraggingInfo>)info proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)operation {
	if(operation != NSTableViewDropAbove)
		return NSDragOperationNone;

	return NSDragOperationGeneric;
}



- (BOOL)tableView:(NSTableView *)tableView writeRowsWithIndexes:(NSIndexSet *)indexes toPasteboard:(NSPasteboard *)pasteboard {
	WCTransfer		*transfer;
	NSString		*string;
	NSInteger		row;

	row = [indexes firstIndex];
	transfer = [_transfers objectAtIndex:row];

	string = [NSSWF:@"%@ - %@", [transfer name], [transfer status]];

	[pasteboard declareTypes:[NSArray arrayWithObjects:NSPasteboardTypeString, WCTransferPboardType, NULL]
					   owner:NULL];
	[pasteboard setString:[NSSWF:@"%ld", row] forType:WCTransferPboardType];
	[pasteboard setString:string forType:NSPasteboardTypeString];

	return YES;
}



- (BOOL)tableView:(NSTableView *)tableView acceptDrop:(id <NSDraggingInfo>)info row:(NSInteger)row dropOperation:(NSTableViewDropOperation)operation {
	NSPasteboard	*pasteboard;
	NSArray			*types;
	NSInteger		fromRow;

	pasteboard	= [info draggingPasteboard];
	types		= [pasteboard types];

	if([types containsObject:WCTransferPboardType]) {
		fromRow = [[pasteboard stringForType:WCTransferPboardType] integerValue];
		[_transfers moveObjectAtIndex:fromRow toIndex:row];
		[_transfersTableView reloadData];

		return YES;
	}

	return NO;
}

@end
