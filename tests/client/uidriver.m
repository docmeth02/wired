/*
 * Drives the real client for tests. Loaded with DYLD_INSERT_LIBRARIES, it connects to
 * UIDRIVER_URL, opens every window, saves an image of each to UIDRIVER_OUTPUT and quits.
 * The app renders the images itself, so no screen recording permission is needed.
 */

#import <Cocoa/Cocoa.h>

@interface NSObject(UIDriver)

+ (id)URLWithString:(NSString *)string;
+ (id)serverConnectionWithURL:(id)url;
+ (id)preferences;
+ (id)dock;
+ (id)trackers;
- (void)connect:(id)sender;
- (BOOL)isConnected;
- (id)chat;
- (void)showWindow:(id)sender;
- (void)sendCommand:(NSString *)command withArgument:(NSString *)argument1 withArgument:(NSString *)argument2;

@end


static id						connection;
static NSString					*outputPath;


static void UILog(NSString *string) {
	fprintf(stderr, "uidriver: %s\n", [string UTF8String]);
}



static void UISaveWindow(NSWindow *window, NSString *name) {
	NSView				*view = [[window contentView] superview];
	NSBitmapImageRep	*imageRep;
	
	[window display];
	
	imageRep = [view bitmapImageRepForCachingDisplayInRect:[view bounds]];
	[view cacheDisplayInRect:[view bounds] toBitmapImageRep:imageRep];
	[[imageRep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
		writeToFile:[outputPath stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"png"]]
		 atomically:YES];
}



static void UISaveAllWindows(NSString *step) {
	NSUInteger		i = 0;
	
	for(NSWindow *window in [NSApp windows]) {
		if([window isVisible] && [window frame].size.height > 50.0) {
			NSString	*title = [[window title] stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
			
			UISaveWindow(window, [NSString stringWithFormat:@"%@-%lu-%@", step, (unsigned long) i++, title]);
			UILog([NSString stringWithFormat:@"%@: %@ \"%@\" %@", step, [[window windowController] class],
				[window title], NSStringFromSize([window frame].size)]);
		}
	}
}



static void UIRunSteps(NSArray *steps, NSUInteger index) {
	if(index == [steps count]) {
		UILog(@"done");
		exit(0);
	}
	
	NSString	*name = steps[index][0];
	void		(^block)(void) = steps[index][1];
	
	@try {
		block();
	}
	@catch(NSException *exception) {
		UILog([NSString stringWithFormat:@"EXCEPTION in %@: %@\n%@", name, exception, [exception callStackSymbols]]);
	}
	
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
		UISaveAllWindows(name);
		UIRunSteps(steps, index + 1);
	});
}



__attribute__((constructor))
static void UIStart(void) {
	NSDictionary	*environment = [[NSProcessInfo processInfo] environment];
	
	outputPath = environment[@"UIDRIVER_OUTPUT"];
	
	if(!outputPath)
		return;
	
	[[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *notification) {
		NSMutableArray		*steps = [NSMutableArray array];
		
		[steps addObject:@[@"01-start", ^{ }]];
		[steps addObject:@[@"02-connect", ^{
			connection = [NSClassFromString(@"WCServerConnection") serverConnectionWithURL:
				[NSClassFromString(@"WIURL") URLWithString:environment[@"UIDRIVER_URL"]]];
			[connection connect:nil];
		}]];
		[steps addObject:@[@"03-chat", ^{
			UILog([connection isConnected] ? @"connected" : @"NOT CONNECTED");
			[connection sendCommand:@"SAY" withArgument:@"1" withArgument:@"Grüße aus dem Test: äöüß 日本語 :-)"];
		}]];
		
		for(NSString *action in @[@"news:", @"messages:", @"files:", @"transfers:", @"accounts:", @"search:", @"serverInfo:", @"console:"]) {
			[steps addObject:@[[NSString stringWithFormat:@"%02lu-%@", (unsigned long) [steps count] + 1, [action substringToIndex:[action length] - 1]], ^{
				id		controller = [connection chat];
				
				for(NSWindow *window in [NSApp windows]) {
					if([window windowController] != controller)
						[window orderOut:nil];
				}
				
				[NSApp sendAction:NSSelectorFromString(action) to:controller from:nil];
			}]];
		}
		
		[steps addObject:@[@"12-preferences", ^{ [[NSClassFromString(@"WCPreferences") preferences] showWindow:nil]; }]];
		[steps addObject:@[@"13-dock", ^{ [[NSClassFromString(@"WCDock") dock] showWindow:nil]; }]];
		[steps addObject:@[@"14-trackers", ^{ [[NSClassFromString(@"WCTrackers") trackers] showWindow:nil]; }]];
		[steps addObject:@[@"15-about", ^{ [NSApp sendAction:@selector(about:) to:[NSApp delegate] from:nil]; }]];
		
		UIRunSteps(steps, 0);
	}];
}
