/*
 * Part of an application built with WIRED_SERVER_TEST: goes through the first start in the folder
 * WIRED_SERVER_ROOT with the port UIDRIVER_PORT, saves an image of every tab and dialog to
 * UIDRIVER_OUTPUT, starts and stops the server and quits. The windows stay outside of the screen,
 * so that nobody takes them for the real application, and never get the keyboard.
 */

#import "WCApplicationController.h"
#import "WCConfig.h"
#import "WCServer.h"
#import "WCSettings.h"
#import <dlfcn.h>
#import <objc/runtime.h>
#import <sys/file.h>
#import <sys/stat.h>

static NSString					*outputPath;


static void UILog(NSString *string) {
	fprintf(stderr, "uidriver: %s\n", [string UTF8String]);
}



static void UISaveWindow(NSWindow *window, NSString *name) {
	CGImageRef			(*createImage)(CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption);
	NSBitmapImageRep	*imageRep;
	CGImageRef			image;
	
	[window display];
	
	/* Not in current SDKs any more, but still allowed for the windows of the process itself */
	createImage = dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
	image = createImage(CGRectNull, kCGWindowListOptionIncludingWindow, (CGWindowID) [window windowNumber],
		kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution);
	
	if(!image) {
		UILog([NSString stringWithFormat:@"FAILED: no image for %@", name]);
		
		return;
	}
	
	imageRep = [[NSBitmapImageRep alloc] initWithCGImage:image];
	CGImageRelease(image);
	[[imageRep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
		writeToFile:[outputPath stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"png"]]
		 atomically:YES];
	[imageRep release];
}



@implementation NSWindow(UIDriver)

- (void)uidriver_orderWindow:(NSWindowOrderingMode)mode relativeTo:(NSInteger)otherWindow {
	[self setFrameOrigin:NSMakePoint(-10000.0, -10000.0)];
	[self uidriver_orderWindow:mode relativeTo:otherWindow];
	[self setFrameOrigin:NSMakePoint(-10000.0, -10000.0)];
}



- (NSRect)uidriver_constrainFrameRect:(NSRect)rect toScreen:(NSScreen *)screen {
	return rect;
}



- (BOOL)uidriver_canBecomeKeyWindow {
	return NO;
}

@end



static void UIExchange(SEL original, SEL replacement) {
	method_exchangeImplementations(class_getInstanceMethod([NSWindow class], original),
								   class_getInstanceMethod([NSWindow class], replacement));
}



/* Does not wait for the block, because a dialog in it runs until the next step answers it */
static void UIStep(NSTimeInterval seconds, void (^block)(void)) {
	/* The main dispatch queue would not run it while a dialog is open */
	CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, block);
	CFRunLoopWakeUp(CFRunLoopGetMain());
	[NSThread sleepForTimeInterval:seconds];
}



/* Until the server has started or stopped and the application is done with it; a new key can take a while */
static void UIWaitForServer(NSWindow *window, BOOL running) {
	__block BOOL	busy = YES;
	NSUInteger		i;
	
	for(i = 0; i < 40 && (busy || [[WCServer server] isRunning] != running); i++)
		UIStep(1.0, ^{ busy = ([window attachedSheet] != NULL); });
}



static id UIOutlet(id object, NSString *name) {
	return [object valueForKey:name];
}



static void UISetText(NSTextField *textField, NSString *string) {
	[textField setStringValue:string];
	[[NSNotificationCenter defaultCenter] postNotificationName:NSControlTextDidChangeNotification object:textField];
}



static NSArray * UIViews(NSView *view, Class class) {
	NSMutableArray	*views = [NSMutableArray array];
	
	for(NSView *subview in [view subviews]) {
		if([subview isKindOfClass:class])
			[views addObject:subview];
		
		[views addObjectsFromArray:UIViews(subview, class)];
	}
	
	return views;
}



static void UICheck(BOOL success, NSString *name) {
	UILog([NSString stringWithFormat:@"%@: %@", success ? @"ok" : @"FAILED", name]);
}



static void UIAnswerDialog(NSString *name, NSModalResponse response) {
	NSWindow	*window = [NSApp modalWindow];
	
	if(!window) {
		UILog([NSString stringWithFormat:@"FAILED: no dialog for %@", name]);
		
		return;
	}
	
	UICheck(![NSApp isActive], @"the test does not take the keyboard");
	UISaveWindow(window, name);
	
	for(NSTextField *textField in UIViews([window contentView], [NSSecureTextField class]))
		[textField setStringValue:@"secret"];
	
	[NSApp stopModalWithCode:response];
}



static NSString * UIRead(NSString *path) {
	return [NSString stringWithContentsOfFile:WCExpandWiredPath(path) encoding:NSUTF8StringEncoding error:NULL];
}



static NSArray * UIBanners(void) {
	return [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:WCDataPath() error:NULL]
		filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'banner-'"]];
}



static void UIRun(void) {
	WCApplicationController		*controller = [WCApplicationController applicationController];
	WCServer					*server = [WCServer server];
	NSTabView					*tabView = UIOutlet(controller, @"_tabView");
	NSTabView					*accountsTabView = UIOutlet(controller, @"_accountsTabView");
	NSWindow					*window = UIOutlet(controller, @"_window");
	id							dashboard = UIOutlet(controller, @"_dashboardController");
	id							config = UIOutlet(controller, @"_configController");
	id							accounts = UIOutlet(controller, @"_accountsController");
	NSString					*port = [[[NSProcessInfo processInfo] environment] objectForKey:@"UIDRIVER_PORT"];
	
	NSString					*users, *file;
	NSArray						*banner;
	__block int					lock = -1;
	
	/* Shows the interface in light mode, too */
	if(getenv("UIDRIVER_LIGHT"))
		UIStep(0.5, ^{ [NSApp setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameAqua]]; });
	
	UICheck([UIRead(@"etc/wired.conf") containsString:@"port = 2000"], @"first start creates the folder");
	
	/* Without a password the server does not start, however often the user cancels */
	UIStep(1.0, ^{ UIAnswerDialog(@"dialog-first-start", NSAlertSecondButtonReturn); });
	UIStep(1.0, ^{ UISaveWindow(window, @"tab-1-no-password"); });
	UIStep(0.5, ^{ [tabView selectTabViewItemAtIndex:1]; });
	UIStep(0.5, ^{ UISaveWindow(window, @"tab-2-no-certificate"); });
	UIStep(0.5, ^{ [tabView selectTabViewItemAtIndex:0]; });
	UIStep(1.0, ^{ [dashboard start:NULL]; });
	UIStep(1.0, ^{ UIAnswerDialog(@"dialog-password", NSAlertSecondButtonReturn); });
	UICheck(![server isRunning] && [server administratorNameWithoutPassword], @"no start without a password");
	
	/* Another program changes the file, the user changes another setting */
	UIStep(1.0, ^{
		WCConfig	*file = [[WCConfig alloc] initWithContentsOfFile:WCExpandWiredPath(@"etc/wired.conf") error:NULL];
		
		[file setString:@"127.0.0.1" forKey:@"address"];
		[file setString:@"no" forKey:@"zeroconf"];
		[file setString:@"" forKey:@"tracker"];
		[file save:NULL];
		
		UISetText(UIOutlet(config, @"_controlPortTextField"), port);
		UISetText(UIOutlet(config, @"_nameTextField"), @"Tëst Server");
		[controller save];
	});
	UIStep(1.0, ^{ UIAnswerDialog(@"dialog-external-change", NSAlertFirstButtonReturn); });
	UICheck([UIRead(@"etc/wired.conf") containsString:[NSString stringWithFormat:@"port = %@", port]] &&
			[UIRead(@"etc/wired.conf") containsString:@"name = Tëst Server"] &&
			[UIRead(@"etc/wired.conf") containsString:@"address = 127.0.0.1"], @"changes of both are kept");
	
	if(![UIRead(@"etc/wired.conf") containsString:[NSString stringWithFormat:@"port = %@", port]]) {
		UIStep(1.0, ^{ [NSApp terminate:NULL]; });
		
		return;
	}
	
	UIStep(1.0, ^{ [dashboard start:NULL]; });
	UIStep(1.0, ^{ UIAnswerDialog(@"dialog-password", NSAlertFirstButtonReturn); });
	UIWaitForServer(window, YES);
	UICheck([server isRunning], @"start after setting a password");
	UICheck([UIRead(@"users") containsString:@"admin:$pbkdf2-sha256$i=600000$"], @"administrator password");
	
	for(NSUInteger i = 0; i < 5; i++) {
		UIStep(1.5, ^{ [tabView selectTabViewItemAtIndex:i]; });
		UIStep(0.5, ^{ UISaveWindow(window, [NSString stringWithFormat:@"tab-%lu", (unsigned long) i + 1]); });
	}
	
	/* Old clients */
	file = UIRead(@"etc/wired.conf");
	
	for(NSString *value in @[@"yes", @"no"]) {
		UIStep(1.0, ^{
			[UIOutlet(config, @"_legacyTLSButton") performClick:NULL];
			[controller save];
		});
		UICheck([file containsString:@"\nlegacy tls = no\n"] &&
				[UIRead(@"etc/wired.conf") isEqualToString:[file stringByReplacingOccurrencesOfString:@"\nlegacy tls = no\n"
					withString:[NSString stringWithFormat:@"\nlegacy tls = %@\n", value]]],
			[NSString stringWithFormat:@"only legacy tls changes to %@", value]);
	}
	
	UIStep(0.5, ^{ [tabView selectTabViewItemAtIndex:2]; });
	
	for(NSUInteger i = 1; i < 3; i++) {
		UIStep(0.5, ^{ [accountsTabView selectTabViewItemAtIndex:i]; });
		UIStep(0.5, ^{ UISaveWindow(window, [NSString stringWithFormat:@"tab-3-%lu", (unsigned long) i + 1]); });
	}
	
	UIStep(0.5, ^{ [accounts add:NULL]; });
	UIStep(0.5, ^{
		UISetText(UIOutlet(accounts, @"_nameTextField"), @"jörg");
		UISetText(UIOutlet(accounts, @"_passwordTextField"), @"secret");
		[controller save];
	});
	UIStep(2.0, ^{ });
	UICheck([UIRead(@"users") containsString:@"\njörg:$pbkdf2-sha256$i=600000$"], @"new account");
	UICheck([UIRead(@"users") containsString:@"# This file contains"], @"comments are kept");
	
	/* Rights without a password are not saved while the server runs, and neither is an emptied password */
	users = UIRead(@"users");
	UIStep(0.5, ^{
		[accounts add:NULL];
		[UIOutlet(accounts, @"_kickUsersButton") setState:NSControlStateValueOn];
		[controller save];
	});
	UIStep(1.0, ^{ UIAnswerDialog(@"dialog-rights", NSAlertSecondButtonReturn); });
	UICheck([UIRead(@"users") isEqualToString:users], @"no rights without a password");
	UIStep(0.5, ^{
		[UIOutlet(accounts, @"_kickUsersButton") setState:NSControlStateValueOff];
		[UIOutlet(accounts, @"_tableView") selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
		UISetText(UIOutlet(accounts, @"_passwordTextField"), @"");
		[controller save];
	});
	UIStep(1.0, ^{ UIAnswerDialog(@"dialog-empty-password", NSAlertSecondButtonReturn); });
	UICheck([UIRead(@"users") isEqualToString:users], @"the password is not emptied");
	UIStep(0.5, ^{ [controller save]; });
	UIStep(1.5, ^{ UIAnswerDialog(@"dialog-empty-password", NSAlertFirstButtonReturn); });
	UICheck(![UIRead(@"users") isEqualToString:users] && ![server administratorNameWithoutPassword], @"new password");
	
	/* A name that exists */
	UIStep(0.5, ^{
		[UIOutlet(accounts, @"_nameTextField") setStringValue:@"guest"];
		[controller save];
	});
	UIStep(1.0, ^{ UIAnswerDialog(@"dialog-name", NSAlertFirstButtonReturn); });
	UICheck([UIRead(@"users") containsString:@"\nadmin:"], @"the name stays");
	
	/* Somebody adds the same name in the meantime, and then holds the lock */
	UIStep(0.5, ^{ [accounts add:NULL]; });
	UIStep(0.5, ^{
		[[UIRead(@"users") stringByAppendingString:@"karin:::1\n"] writeToFile:WCExpandWiredPath(@"users")
																	atomically:YES encoding:NSUTF8StringEncoding error:NULL];
		UISetText(UIOutlet(accounts, @"_nameTextField"), @"karin");
		[controller save];
	});
	UIStep(1.0, ^{ UIAnswerDialog(@"dialog-external-change", NSAlertFirstButtonReturn); });
	UIStep(1.0, ^{ UIAnswerDialog(@"dialog-name-in-use", NSAlertFirstButtonReturn); });
	UICheck([[UIRead(@"users") componentsSeparatedByString:@"\nkarin:"] count] == 2, @"no second account with the name");
	UICheck([[UIOutlet(accounts, @"_nameTextField") stringValue] isEqualToString:@"karin"], @"the edits are kept");
	
	UIStep(0.5, ^{
		lock = open([WCDataPath() fileSystemRepresentation], O_RDONLY | O_CLOEXEC);
		flock(lock, LOCK_EX);
		UISetText(UIOutlet(accounts, @"_nameTextField"), @"karla");
		[controller save];
	});
	UIStep(1.0, ^{ UIAnswerDialog(@"dialog-external-change", NSAlertFirstButtonReturn); });
	UIStep(6.5, ^{ UIAnswerDialog(@"dialog-locked", NSAlertFirstButtonReturn); });
	UICheck(![UIRead(@"users") containsString:@"\nkarla:"] &&
			[[UIOutlet(accounts, @"_nameTextField") stringValue] isEqualToString:@"karla"], @"the edits are kept while the folder is locked");
	close(lock);
	UIStep(0.5, ^{ [controller save]; });
	UIStep(1.0, ^{ UIAnswerDialog(@"dialog-external-change", NSAlertFirstButtonReturn); });
	UICheck([UIRead(@"users") containsString:@"\nkarla:"] && [UIRead(@"users") containsString:@"\nkarin:::1\n"], @"both accounts are saved");
	
	/* The old banner survives until the configuration names the new one */
	UIStep(1.0, ^{ [config performSelector:@selector(_setBanner:) withObject:[NSImage imageNamed:@"Wired"]]; });
	banner = UIBanners();
	chmod([WCExpandWiredPath(@"etc") fileSystemRepresentation], 0500);
	UIStep(1.0, ^{ [config performSelector:@selector(_setBanner:) withObject:[NSImage imageNamed:@"Wired"]]; });
	UIStep(1.0, ^{ UIAnswerDialog(@"dialog-save-error", NSAlertFirstButtonReturn); });
	chmod([WCExpandWiredPath(@"etc") fileSystemRepresentation], 0700);
	UICheck([banner count] == 1 && [UIBanners() containsObject:[banner firstObject]], @"the old banner is kept");
	UIStep(1.0, ^{ [controller save]; });
	UICheck([UIBanners() count] == 1 && ![UIBanners() isEqualToArray:banner] &&
			[UIRead(@"etc/wired.conf") containsString:[UIBanners() firstObject]], @"saving again works");
	
	UIStep(0.5, ^{
		[tabView selectTabViewItemAtIndex:0];
		[window setContentSize:NSMakeSize(800.0, 650.0)];
	});
	
	for(NSUInteger i = 0; i < 5; i++) {
		UIStep(0.5, ^{ [tabView selectTabViewItemAtIndex:i]; });
		UIStep(0.5, ^{ UISaveWindow(window, [NSString stringWithFormat:@"large-%lu", (unsigned long) i + 1]); });
	}
	
	UIStep(1.0, ^{ [dashboard start:NULL]; });
	UIWaitForServer(window, NO);
	UICheck(![server isRunning], @"stop");
	UIStep(1.0, ^{ [dashboard start:NULL]; });
	UIWaitForServer(window, YES);
	UICheck([server isRunning], @"start again");
	
	/* The server must outlive the application; the script checks that and stops it */
	UIStep(1.0, ^{ [NSApp terminate:NULL]; });
}



__attribute__((constructor)) static void UIInitialize(void) {
	const char		*path = getenv("UIDRIVER_OUTPUT");
	
	/* A test build must never touch the data of the user or wait for one */
	if(!path || !getenv("UIDRIVER_PORT") || !getenv([WCDataPathEnvironmentKey UTF8String])) {
		fprintf(stderr, "This is a test build: set WIRED_SERVER_ROOT, UIDRIVER_PORT and UIDRIVER_OUTPUT\n");
		exit(1);
	}
	
	UIExchange(@selector(orderWindow:relativeTo:), @selector(uidriver_orderWindow:relativeTo:));
	UIExchange(@selector(constrainFrameRect:toScreen:), @selector(uidriver_constrainFrameRect:toScreen:));
	UIExchange(@selector(canBecomeKeyWindow), @selector(uidriver_canBecomeKeyWindow));
	
	outputPath = [[NSString alloc] initWithUTF8String:path];
	
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
		@autoreleasepool {
			UIRun();
		}
	});
}
