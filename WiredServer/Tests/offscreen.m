// Compiled into the test build of the application only: it must never touch the data of the user, and its windows stay
// off screen and don't take the keyboard.

#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>

#import "WCSettings.h"

@implementation NSWindow(Offscreen)

- (void)offscreen_orderWindow:(NSWindowOrderingMode)mode relativeTo:(NSInteger)otherWindow {
	[self setFrameOrigin:NSMakePoint(-10000.0, -10000.0)];
	[self offscreen_orderWindow:mode relativeTo:otherWindow];
	[self setFrameOrigin:NSMakePoint(-10000.0, -10000.0)];
}



- (NSRect)offscreen_constrainFrameRect:(NSRect)rect toScreen:(NSScreen *)screen {
	return rect;
}



- (BOOL)offscreen_canBecomeKeyWindow {
	return NO;
}

@end



static void exchange(SEL original, SEL replacement) {
	method_exchangeImplementations(class_getInstanceMethod([NSWindow class], original),
								   class_getInstanceMethod([NSWindow class], replacement));
}



__attribute__((constructor)) static void initialize(void) {
	if(!getenv([WCDataPathEnvironmentKey UTF8String])) {
		fprintf(stderr, "This is a test build: set WIRED_SERVER_ROOT\n");
		exit(1);
	}
	
	exchange(@selector(orderWindow:relativeTo:), @selector(offscreen_orderWindow:relativeTo:));
	exchange(@selector(constrainFrameRect:toScreen:), @selector(offscreen_constrainFrameRect:toScreen:));
	exchange(@selector(canBecomeKeyWindow), @selector(offscreen_canBecomeKeyWindow));
}
