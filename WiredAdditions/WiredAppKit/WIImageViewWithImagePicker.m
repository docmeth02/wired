/* $Id$ */

/*
 *  Copyright (c) 2007-2009 Axel Andersson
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

#import <WiredAppKit/NSEvent-WIAppKit.h>
#import <WiredAppKit/NSImage-WIAppKit.h>
#import <WiredAppKit/WIImageViewWithImagePicker.h>
#import <Quartz/Quartz.h>

@interface WIImageViewWithImagePicker(Private)

- (void)_showImagePicker;

@end



@implementation WIImageViewWithImagePicker(Private)

- (void)_showImagePicker {
	if(!_picker)
		_picker = [[IKPictureTaker pictureTaker] retain];
	
	[_picker setValue:[NSValue valueWithSize:_maxImageSize] forKey:IKPictureTakerOutputImageMaxSizeKey];
	[_picker setInputImage:[self image]];
	[_picker beginPictureTakerWithDelegate:self
							didEndSelector:@selector(pictureTakerDidEnd:returnCode:contextInfo:)
							   contextInfo:NULL];
}

@end


@implementation WIImageViewWithImagePicker

- (void)dealloc {
	[_defaultImage release];
	
	[_picker release];
	
	[super dealloc];
}



#pragma mark -

- (void)setDefaultImage:(NSImage *)image {
	[image retain];
	[_defaultImage release];
	
	_defaultImage = image;
	
	if(![self image])
		[self setImage:_defaultImage];
}



- (NSImage *)defaultImage {
	return _defaultImage;
}



- (void)setMaxImageSize:(NSSize)maxImageSize {
	_maxImageSize = maxImageSize;
}



- (NSSize)maxImageSize {
	return _maxImageSize;
}



#pragma mark -

- (void)setImage:(NSImage *)image {
	if(image)
		[super setImage:image];
	else
		[super setImage:_defaultImage];
}



- (NSImage *)image {
	NSImage		*image;
	NSSize		size;
	
	image = [super image];
	
	if(image == _defaultImage)
		return NULL;
	
	size = [image size];
	
	if((_maxImageSize.width > 0.0 && size.width > _maxImageSize.width) ||
	   (_maxImageSize.height > 0.0 && size.height > _maxImageSize.height)) {
		image = [image scaledImageWithSize:_maxImageSize];
	}
	
	return image;
}



#pragma mark -

- (void)mouseDown:(NSEvent *)event {
	NSEvent		*nextEvent;
	
	if(![self isEnabled]) {
		[super mouseDown:event];
	} else {
		nextEvent = [[self window] nextEventMatchingMask:NSLeftMouseUpMask | NSLeftMouseDraggedMask | NSPeriodicMask
											   untilDate:[NSDate distantFuture]
												  inMode:NSEventTrackingRunLoopMode
												 dequeue:NO];
		
		if([nextEvent type] != NSLeftMouseDragged)
			[super mouseDown:event];
		
		if([event clickCount] == 2)
			[self _showImagePicker];
	}
}



- (void)keyDown:(NSEvent *)event {
	switch([event character]) {
		case NSEnterCharacter:
		case NSCarriageReturnCharacter:
			[self _showImagePicker];
			break;
		
		default:
			[super keyDown:event];
			break;
	}
}



#pragma mark -

- (void)pictureTakerDidEnd:(IKPictureTaker *)picker returnCode:(NSInteger)returnCode contextInfo:(void *)contextInfo {
	if(returnCode == NSOKButton) {
		[self setImage:[picker outputImage]];
		
		[[self target] performSelector:[self action] withObject:self];
	}
}

@end
