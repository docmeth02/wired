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


@class WCConfig;

@interface WCConfigController : NSObject <NSTableViewDataSource, NSTableViewDelegate> {
	IBOutlet NSTextField			*_nameTextField;
	IBOutlet NSTextField			*_controlPortTextField;
	IBOutlet NSTextField			*_transferPortTextField;
	IBOutlet NSTextField			*_descriptionTextField;
	IBOutlet NSImageView			*_bannerImageView;
	IBOutlet NSButton				*_useZeroconfButton;

	IBOutlet NSTextField			*_totalDownloadsTextField;
	IBOutlet NSTextField			*_clientDownloadsTextField;
	IBOutlet NSTextField			*_downloadSpeedTextField;
	IBOutlet NSTextField			*_totalUploadsTextField;
	IBOutlet NSTextField			*_clientUploadsTextField;
	IBOutlet NSTextField			*_uploadSpeedTextField;
	
	IBOutlet NSTextField			*_filesTextField;

	IBOutlet NSImageView			*_certificateImageView;
	IBOutlet NSTextField			*_certificateTextField;
	IBOutlet NSTextField			*_fingerprintTextField;
	
	IBOutlet NSButton				*_registerWithTrackersButton;
	IBOutlet NSTextField			*_urlTextField;
	IBOutlet NSPopUpButton			*_bandwidthPopUpButton;
	IBOutlet NSTableView			*_trackersTableView;
	IBOutlet NSTableColumn			*_trackerTableColumn;
	IBOutlet NSTableColumn			*_categoryTableColumn;
	IBOutlet NSButton				*_deleteTrackerButton;
	
	IBOutlet NSMatrix				*_searchMethodMatrix;
	IBOutlet NSPopUpButton			*_indexPopUpButton;
	IBOutlet NSButton				*_showInvisibleButton;
	IBOutlet NSButton				*_showDotFilesButton;
	IBOutlet NSButton				*_limitNewsButton;
	IBOutlet NSTextField			*_limitNewsTextField;
	
	IBOutlet NSButton				*_startAtLoginButton;
	IBOutlet NSTextField			*_dataFolderTextField;
	IBOutlet NSTextField			*_logFileTextField;
	IBOutlet NSButton				*_limitLogFileButton;
	IBOutlet NSTextField			*_limitLogFileTextField;
	IBOutlet NSButton				*_legacyTLSButton;
	
	WCConfig						*_config;
	NSDictionary					*_shownValues;
	NSMutableArray					*_trackers;
}


#define WCConfigDidChange			@"WCConfigDidChange"
#define WCLogConfigDidChange		@"WCLogConfigDidChange"


- (void)awakeFromController;
- (void)reloadFromController;
- (BOOL)saveFromController;

- (WCConfig *)config;

- (IBAction)touch:(id)sender;
- (IBAction)banner:(id)sender;
- (IBAction)setBanner:(id)sender;
- (IBAction)clearBanner:(id)sender;
- (IBAction)selectFiles:(id)sender;
- (IBAction)createCertificate:(id)sender;
- (IBAction)addTracker:(id)sender;
- (IBAction)deleteTracker:(id)sender;
- (IBAction)startAtLogin:(id)sender;
- (IBAction)selectLogFile:(id)sender;

@end
