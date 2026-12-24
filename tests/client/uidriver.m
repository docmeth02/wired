/*
 * Lets a test drive the real client. Loaded with DYLD_INSERT_LIBRARIES, it connects to the Unix
 * socket named by UIDRIVER_SOCKET and executes the commands that it receives, one JSON object per
 * line; see driver.py. The app renders images of its windows itself, so no screen recording
 * permission is needed.
 *
 * The windows are transparent and outside of the screen, and the app never becomes active or gets
 * the keyboard, so that a test does not disturb whoever uses the machine. UIDRIVER_VISIBLE=1 shows
 * them. Notifications, sounds and the keychain
 * are replaced, because they would leave traces outside the test.
 */

#import <Cocoa/Cocoa.h>
#import <UserNotifications/UserNotifications.h>
#import <objc/runtime.h>
#import <sys/socket.h>
#import <sys/un.h>

static NSMutableDictionary		*variables;
static NSMutableDictionary		*passwords;
static BOOL						visible;
static NSWindow					*actionWindow;


#pragma mark Replacements

// Lets a test see what happens if the preferences can not be written.
static Boolean UIPreferencesSynchronize(CFStringRef application) {
	return variables[@"preferencesFail"] ? false : CFPreferencesAppSynchronize(application);
}

__attribute__((used, section("__DATA,__interpose")))
static const void * const UIInterposed[] = { (const void *) UIPreferencesSynchronize, (const void *) CFPreferencesAppSynchronize };



static void UIReplaceMethod(Class class, SEL selector, id block) {
	Method		method = class_getInstanceMethod(class, selector);
	
	if(method && !class_addMethod(class, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method)))
		method_setImplementation(class_getInstanceMethod(class, selector), imp_implementationWithBlock(block));
}



static void UIHideWindow(NSWindow *window) {
	if(!visible) {
		[window setAlphaValue:0.0];
		[window setIgnoresMouseEvents:YES];
		
		if(![window sheetParent])
			[window setFrameOrigin:NSMakePoint(-10000.0, -10000.0)];
	}
}



static void UIHideWindowsOrderedBySelector(SEL selector) {
	IMP		original = class_getMethodImplementation([NSWindow class], selector);
	
	UIReplaceMethod([NSWindow class], selector, ^(NSWindow *window, id sender) {
		UIHideWindow(window);
		((void (*)(id, SEL, id)) original)(window, selector, sender);
	});
}



static void UIInstallReplacements(void) {
	SEL		orderWindow = @selector(orderWindow:relativeTo:);
	IMP		originalOrderWindow = class_getMethodImplementation([NSWindow class], orderWindow);
	Class	keychain = NSClassFromString(@"WCKeychain");
	
	UIHideWindowsOrderedBySelector(@selector(makeKeyAndOrderFront:));
	UIHideWindowsOrderedBySelector(@selector(orderFront:));
	UIReplaceMethod([NSWindow class], orderWindow, ^(NSWindow *window, NSWindowOrderingMode mode, NSInteger other) {
		UIHideWindow(window);
		((void (*)(id, SEL, NSWindowOrderingMode, NSInteger)) originalOrderWindow)(window, orderWindow, mode, other);
	});
	
	// Sheets and panels of the system are not ordered through these methods.
	[[NSNotificationCenter defaultCenter] addObserverForName:NSWindowDidUpdateNotification object:nil queue:nil usingBlock:^(NSNotification *notification) {
		UIHideWindow([notification object]);
	}];
	
	UIReplaceMethod([NSWindow class], @selector(constrainFrameRect:toScreen:), ^(NSWindow *window, NSRect rect, NSScreen *screen) { return rect; });
	
	for(Class class in @[[NSWindow class], [NSPanel class]])
		UIReplaceMethod(class, @selector(canBecomeKeyWindow), ^(NSWindow *window) { return visible; });
	
	// Draw everything as in the active application.
	UIReplaceMethod([NSWindow class], @selector(isKeyWindow), ^(NSWindow *window) { return YES; });
	UIReplaceMethod([NSWindow class], @selector(isMainWindow), ^(NSWindow *window) { return YES; });
	
	for(NSString *name in @[@"hasKeyAppearance", @"hasMainAppearance", @"_hasActiveAppearance", @"_hasActiveControls"])
		UIReplaceMethod([NSWindow class], NSSelectorFromString(name), ^(NSWindow *window) { return YES; });
	
	// Actions without a target are sent to this window.
	UIReplaceMethod([NSApplication class], @selector(keyWindow), ^(NSApplication *application) { return actionWindow; });
	UIReplaceMethod([NSApplication class], @selector(mainWindow), ^(NSApplication *application) { return actionWindow; });
	
	UIReplaceMethod([NSApplication class], @selector(activateIgnoringOtherApps:), ^(NSApplication *application, BOOL flag) { });
	UIReplaceMethod([NSApplication class], @selector(activate), ^(NSApplication *application) { });
	UIReplaceMethod([NSApplication class], @selector(requestUserAttention:), ^(NSApplication *application, NSRequestUserAttentionType type) { return (NSInteger) 0; });
	UIReplaceMethod([NSNetServiceBrowser class], @selector(searchForServicesOfType:inDomain:), ^(NSNetServiceBrowser *browser, NSString *type, NSString *domain) { });
	UIReplaceMethod([NSSound class], @selector(play), ^(NSSound *sound) { return YES; });
	
	UIReplaceMethod([UNUserNotificationCenter class], @selector(requestAuthorizationWithOptions:completionHandler:),
		^(id center, UNAuthorizationOptions options, id handler) { });
	UIReplaceMethod([UNUserNotificationCenter class], @selector(addNotificationRequest:withCompletionHandler:),
		^(id center, UNNotificationRequest *request, id handler) { [variables[@"notifications"] addObject:[[request content] title]]; });
	
	UIReplaceMethod(keychain, NSSelectorFromString(@"passwordForBookmark:"), ^(id object, NSDictionary *bookmark) {
		return passwords[bookmark[@"Identifier"]];
	});
	UIReplaceMethod(keychain, NSSelectorFromString(@"setPassword:forBookmark:"), ^(id object, NSString *password, NSDictionary *bookmark) {
		passwords[bookmark[@"Identifier"]] = password;
	});
	UIReplaceMethod(keychain, NSSelectorFromString(@"deletePasswordForBookmark:"), ^(id object, NSDictionary *bookmark) {
		[passwords removeObjectForKey:bookmark[@"Identifier"]];
	});
	UIReplaceMethod(keychain, NSSelectorFromString(@"passwordForURL:"), ^(id object, id url) { return (id) nil; });
	UIReplaceMethod(keychain, NSSelectorFromString(@"setPassword:forURL:"), ^(id object, NSString *password, id url) { });
	UIReplaceMethod(keychain, NSSelectorFromString(@"deletePasswordForURL:"), ^(id object, id url) { });
}



#pragma mark -
#pragma mark Calls

static id UIInvoke(id target, SEL selector, NSArray *arguments);


static id UIController(NSString *name) {
	for(NSWindow *window in [NSApp windows]) {
		if([window isVisible] && [NSStringFromClass([[window windowController] class]) isEqualToString:name])
			return [window windowController];
	}
	
	return nil;
}



// A path starts with a variable, a class, or "@" and the class of the controller of a visible
// window. Each further component is a method without arguments, an instance variable or an index.
static id UIResolve(NSString *path) {
	NSArray		*components = [path componentsSeparatedByString:@"."];
	id			object;
	
	if([components[0] hasPrefix:@"@"])
		object = UIController([components[0] substringFromIndex:1]);
	else
		object = variables[components[0]] ?: NSClassFromString(components[0]);
	
	if(!object)
		[NSException raise:NSInvalidArgumentException format:@"\"%@\" is not a variable, a class or a visible window", components[0]];
	
	for(NSString *component in [components subarrayWithRange:NSMakeRange(1, [components count] - 1)]) {
		SEL		selector = NSSelectorFromString(component);
		
		if([component rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location == NSNotFound)
			object = [object objectAtIndex:[component integerValue]];
		else if([object respondsToSelector:selector])
			object = UIInvoke(object, selector, @[]);
		else
			object = [object valueForKey:component];
	}
	
	return object;
}



static id UIArgument(id argument) {
	if(argument == [NSNull null])
		return nil;
	
	if([argument isKindOfClass:[NSDictionary class]]) {
		if(argument[@"path"])
			return UIResolve(argument[@"path"]);
		
		if(argument[@"rows"]) {
			NSMutableIndexSet	*rows = [NSMutableIndexSet indexSet];
			
			for(NSNumber *row in argument[@"rows"])
				[rows addIndex:[row unsignedIntegerValue]];
			
			return rows;
		}
		
		if(argument[@"value"])
			return argument[@"value"];
	}
	
	return argument;
}



static id UIInvoke(id target, SEL selector, NSArray *arguments) {
	NSMethodSignature	*signature = [target methodSignatureForSelector:selector];
	NSInvocation		*invocation;
	NSUInteger			i;
	
	if(!target)
		return nil;
	
	if(!signature || [signature numberOfArguments] != [arguments count] + 2)
		[NSException raise:NSInvalidArgumentException format:@"%@ does not have %@ with %lu arguments", [target class], NSStringFromSelector(selector), (unsigned long) [arguments count]];
	
	invocation = [NSInvocation invocationWithMethodSignature:signature];
	[invocation setTarget:target];
	[invocation setSelector:selector];
	[invocation retainArguments];
	
	for(i = 0; i < [arguments count]; i++) {
		id				argument = UIArgument(arguments[i]);
		const char		*type = [signature getArgumentTypeAtIndex:i + 2];
		long long		value[1] = { 0 };
		void			*buffer = value;
		
		switch(type[0]) {
			case '@': case '#':		*(void **) buffer = (__bridge void *) argument; break;
			case ':':				*(SEL *) buffer = NSSelectorFromString(argument); break;
			case 'f':				*(float *) buffer = [argument floatValue]; break;
			case 'd':				*(double *) buffer = [argument doubleValue]; break;
			default:				*(long long *) buffer = [argument longLongValue]; break;
		}
		
		[invocation setArgument:buffer atIndex:i + 2];
	}
	
	[invocation invoke];
	
	const char		*type = [signature methodReturnType];
	long long		result = 0;
	
	switch(type[0]) {
		case 'v':
			return nil;
		
		case '@': case '#': {
			__unsafe_unretained id		object;
			
			[invocation getReturnValue:&object];
			
			return object;
		}
		
		case '{': {
			void	*buffer = calloc(1, [signature methodReturnLength]);
			id		value;
			
			[invocation getReturnValue:buffer];
			value = [[NSValue valueWithBytes:buffer objCType:type] description];
			free(buffer);
			
			return value;
		}
		
		case 'f': {
			float	value;
			
			[invocation getReturnValue:&value];
			
			return @(value);
		}
		
		case 'd': {
			double	value;
			
			[invocation getReturnValue:&value];
			
			return @(value);
		}
		
		case ':': {
			SEL		value;
			
			[invocation getReturnValue:&value];
			
			return NSStringFromSelector(value);
		}
	}
	
	[invocation getReturnValue:&result];
	
	switch(type[0]) {
		case 'c':	return @((char) result);
		case 's':	return @((short) result);
		case 'i':	return @((int) result);
		case 'I':	return @((unsigned int) result);
		case 'Q':	return @((unsigned long long) result);
	}
	
	return @(result);
}



static id UIJSONValue(id object) {
	if(!object)
		return [NSNull null];
	
	if([object isKindOfClass:[NSString class]] || [object isKindOfClass:[NSNumber class]] || object == [NSNull null])
		return object;
	
	if([object isKindOfClass:[NSAttributedString class]])
		return [object string];
	
	if([object isKindOfClass:[NSColor class]]) {
		NSColor		*color = [object colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
		
		return @[@([color redComponent]), @([color greenComponent]), @([color blueComponent])];
	}
	
	if([object isKindOfClass:[NSArray class]]) {
		NSMutableArray	*array = [NSMutableArray array];
		
		for(id value in object)
			[array addObject:UIJSONValue(value)];
		
		return array;
	}
	
	if([object isKindOfClass:[NSDictionary class]]) {
		NSMutableDictionary		*dictionary = [NSMutableDictionary dictionary];
		
		for(id key in object)
			dictionary[[key description]] = UIJSONValue(object[key]);
		
		return dictionary;
	}
	
	return [NSString stringWithFormat:@"<%@>", [object class]];
}



#pragma mark -
#pragma mark Windows

static NSString * UIWindowName(NSWindow *window) {
	id		controller = [window windowController] ?: [window delegate];
	
	return controller ? NSStringFromClass([controller class]) : NSStringFromClass([window class]);
}



// Whether the text of a button or a label does not fit.
static BOOL UIIsClipped(NSControl *control) {
	NSCell		*cell = [control cell];
	NSRect		bounds = [control bounds];
	
	if([control isKindOfClass:[NSPopUpButton class]] || [[control stringValue] length] == 0)
		return NO;
	
	if([control isKindOfClass:[NSButton class]])
		return [[(NSButton *) control attributedTitle] size].width > [cell titleRectForBounds:bounds].size.width + 1.0;
	
	if([cell isEditable] || [cell isScrollable])
		return NO;
	
	return [cell cellSizeForBounds:NSMakeRect(0.0, 0.0, bounds.size.width, 10000.0)].height > bounds.size.height + 2.0;
}



static void UICollectControls(NSView *view, NSMutableArray *controls) {
	if([view isHiddenOrHasHiddenAncestor])
		return;
	
	if([view isKindOfClass:[NSButton class]] || [view isKindOfClass:[NSTextField class]]) {
		NSControl	*control = (NSControl *) view;
		BOOL		button = [view isKindOfClass:[NSButton class]];
		
		[controls addObject:@{
			@"class":	NSStringFromClass([view class]),
			@"text":	(button ? [(NSButton *) control title] : [control stringValue]) ?: @"",
			@"action":	[control action] ? NSStringFromSelector([control action]) : @"",
			@"tip":		[control toolTip] ?: @"",
			@"enabled":	@([control isEnabled]),
			@"clipped":	@(UIIsClipped(control)),
			@"frame":	NSStringFromRect([control convertRect:[control bounds] toView:nil]),
			@"size":	NSStringFromSize([[control cell] cellSize])
		}];
	}
	
	if([view isKindOfClass:[NSSearchField class]])
		return;
	
	for(NSView *subview in [view subviews])
		UICollectControls(subview, controls);
}



static NSButton * UIButton(NSView *view, NSString *name) {
	if([view isKindOfClass:[NSButton class]] && ![view isHiddenOrHasHiddenAncestor]) {
		NSButton	*button = (NSButton *) view;
		
		if([[button title] isEqualToString:name] || ([button action] && [NSStringFromSelector([button action]) isEqualToString:name]))
			return button;
	}
	
	for(NSView *subview in [view subviews]) {
		NSButton	*button = UIButton(subview, name);
		
		if(button)
			return button;
	}
	
	return nil;
}



static NSArray * UIControls(NSWindow *window) {
	NSMutableArray	*controls = [NSMutableArray array];
	
	UICollectControls([window contentView], controls);
	
	return controls;
}



static NSArray * UIWindows(void) {
	NSMutableArray	*windows = [NSMutableArray array];
	
	for(NSWindow *window in [NSApp windows]) {
		if([window isVisible] && [window frame].size.height > 50.0) {
			[windows addObject:@{
				@"name":		UIWindowName(window),
				@"title":		[window title] ?: @"",
				@"number":		@([window windowNumber]),
				@"frame":		NSStringFromRect([window frame]),
				@"sheet":		@([window isSheet]),
				@"parent":		[window sheetParent] ? UIWindowName([window sheetParent]) : @"",
				@"hiddenItems":	@([[[window toolbar] items] count] - [[[window toolbar] visibleItems] count]),
				@"controls":	UIControls(window)
			}];
		}
	}
	
	return windows;
}



// The selected tab has a glass background, and its label is missing in the image of the view.
static void UIDrawSelectedTabs(NSView *view, NSView *windowView) {
	if([view isHiddenOrHasHiddenAncestor])
		return;
	
	if([view isKindOfClass:[NSTabView class]] && [(NSTabView *) view tabViewType] == NSTopTabsBezelBorder) {
		NSTabView		*tabView = (NSTabView *) view;
		NSTabViewItem	*item = [tabView selectedTabViewItem];
		NSRect			tab = NSZeroRect;
		
		for(CGFloat y = 0.0; y < [tabView bounds].size.height; y += 2.0) {
			for(CGFloat x = 0.0; x < [tabView bounds].size.width; x += 1.0) {
				if([tabView tabViewItemAtPoint:NSMakePoint(x, y)] == item)
					tab = NSUnionRect(tab, NSMakeRect(x, y, 1.0, 2.0));
			}
		}
		
		NSDictionary	*attributes = @{ NSFontAttributeName: [tabView font], NSForegroundColorAttributeName: [NSColor labelColor] };
		NSSize			size = [[item label] sizeWithAttributes:attributes];
		
		tab = [windowView convertRect:[tabView convertRect:tab toView:nil] fromView:nil];
		[[item label] drawAtPoint:NSMakePoint(NSMidX(tab) - size.width / 2.0, NSMidY(tab) - size.height / 2.0) withAttributes:attributes];
	}
	
	for(NSView *subview in [view subviews])
		UIDrawSelectedTabs(subview, windowView);
}



static NSImage * UIImageOfWindow(NSWindow *window, CGFloat scale) {
	NSView				*view = [[window contentView] superview];
	NSRect				bounds = [view bounds];
	NSBitmapImageRep	*imageRep;
	NSImage				*image;
	
	[window display];
	
	imageRep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:bounds.size.width * scale pixelsHigh:bounds.size.height * scale
		bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
	[imageRep setSize:bounds.size];
	[view cacheDisplayInRect:bounds toBitmapImageRep:imageRep];
	
	[NSGraphicsContext saveGraphicsState];
	[NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:imageRep]];
	UIDrawSelectedTabs(view, view);
	[NSGraphicsContext restoreGraphicsState];
	
	image = [[NSImage alloc] initWithSize:bounds.size];
	[image addRepresentation:imageRep];
	
	return image;
}



// Saves the window together with its sheet, on the background that the window server would draw.
// Returns the average brightness.
static NSNumber * UISaveWindow(NSWindow *window, NSString *path, CGFloat scale) {
	NSWindow			*sheet = [window attachedSheet];
	NSRect				frame = [window frame];
	NSBitmapImageRep	*imageRep;
	
	if(sheet)
		frame = NSUnionRect(frame, [sheet frame]);
	
	imageRep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:frame.size.width * scale pixelsHigh:frame.size.height * scale
		bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
	[imageRep setSize:frame.size];
	
	[NSGraphicsContext saveGraphicsState];
	[NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:imageRep]];
	
	[[window effectiveAppearance] performAsCurrentDrawingAppearance:^{
		for(NSWindow *each in sheet ? @[window, sheet] : @[window]) {
			NSRect			rect = NSOffsetRect([each frame], -frame.origin.x, -frame.origin.y);
			CGFloat			radius = [[each delegate] isKindOfClass:[NSAlert class]] ? 26.0 : 10.0;
			NSBezierPath	*shape = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius];
			
			[NSGraphicsContext saveGraphicsState];
			
			if(each == sheet) {
				NSShadow	*shadow = [[NSShadow alloc] init];
				
				[[NSColor colorWithWhite:0.0 alpha:0.2] set];
				[[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect([window frame], -frame.origin.x, -frame.origin.y) xRadius:10.0 yRadius:10.0] fill];
				
				[shadow setShadowBlurRadius:20.0];
				[shadow setShadowColor:[NSColor colorWithWhite:0.0 alpha:0.5]];
				[shadow set];
			}
			
			[[NSColor windowBackgroundColor] set];
			[shape fill];
			[NSGraphicsContext restoreGraphicsState];
			
			[NSGraphicsContext saveGraphicsState];
			[shape addClip];
			[UIImageOfWindow(each, scale) drawInRect:rect];
			[NSGraphicsContext restoreGraphicsState];
		}
	}];
	
	[NSGraphicsContext restoreGraphicsState];
	
	[[imageRep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
	
	double		brightness = 0.0;
	NSUInteger	count = 0;
	
	for(NSInteger y = 0; y < [imageRep pixelsHigh]; y += 7) {
		for(NSInteger x = 0; x < [imageRep pixelsWide]; x += 7) {
			brightness += [[imageRep colorAtX:x y:y] brightnessComponent];
			count++;
		}
	}
	
	return @(brightness / count);
}



#pragma mark -
#pragma mark Dragging

// Rows of a table on a pasteboard of their own. Can be dropped on another table like an
// NSDraggingInfo. An NSFilePromiseReceiver only works during a real drag, so the drop in
// a folder asks the providers directly.
@interface UIDrag : NSObject {
	NSArray		*_providers;
}

@property (readonly) NSPasteboard		*draggingPasteboard;
@property (readonly) NSTableView		*draggingSource;
@property (readonly) NSMutableArray		*names;
@property (readonly) NSMutableArray		*errors;

@end


@implementation UIDrag

- (id)initWithTableView:(NSTableView *)tableView rows:(NSArray *)rows {
	NSMutableArray	*providers = [NSMutableArray array];
	
	self = [super init];
	
	_draggingPasteboard = [NSPasteboard pasteboardWithUniqueName];
	_draggingSource = tableView;
	_names = [NSMutableArray array];
	_errors = [NSMutableArray array];
	
	for(NSNumber *row in rows)
		[providers addObject:[[tableView dataSource] tableView:tableView pasteboardWriterForRow:[row integerValue]]];
	
	[_draggingPasteboard clearContents];
	[_draggingPasteboard writeObjects:providers];
	
	_providers = providers;
	
	return self;
}



- (void)dealloc {
	[_draggingPasteboard releaseGlobally];
}



- (NSArray *)fileTypes {
	NSMutableArray	*types = [NSMutableArray array];
	
	for(NSFilePromiseReceiver *receiver in [_draggingPasteboard readObjectsForClasses:@[[NSFilePromiseReceiver class]] options:nil])
		[types addObjectsFromArray:[receiver fileTypes]];
	
	return types;
}



- (void)dropInFolder:(NSString *)folder {
	for(NSFilePromiseProvider *provider in _providers) {
		id <NSFilePromiseProviderDelegate>		delegate = [provider delegate];
		NSString								*name = [delegate filePromiseProvider:provider fileNameForType:[provider fileType]];
		
		[[delegate operationQueueForFilePromiseProvider:provider] addOperationWithBlock:^{
			[delegate filePromiseProvider:provider writePromiseToURL:[NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]] completionHandler:^(NSError *error) {
				if(error)
					[self->_errors addObject:[error description]];
				else
					[self->_names addObject:name];
			}];
		}];
	}
}

@end



#pragma mark -
#pragma mark Commands

static id UIExecute(NSDictionary *command) {
	NSString	*operation = command[@"do"];
	id			value = nil;
	
	if([operation isEqualToString:@"get"]) {
		value = UIResolve(command[@"path"]);
	}
	else if([operation isEqualToString:@"call"]) {
		id			target = UIResolve(command[@"path"]);
		SEL			selector = NSSelectorFromString(command[@"selector"]);
		NSArray		*arguments = command[@"arguments"];
		
		if(!target)
			[NSException raise:NSInvalidArgumentException format:@"%@ is nil", command[@"path"]];
		
		// Actions may run a modal dialog, and the test has to answer it.
		if([command[@"later"] boolValue])
			CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{ UIInvoke(target, selector, arguments); });
		else
			value = UIInvoke(target, selector, arguments);
	}
	else if([operation isEqualToString:@"drag"]) {
		value = [[UIDrag alloc] initWithTableView:UIResolve(command[@"path"]) rows:command[@"rows"]];
	}
	else if([operation isEqualToString:@"windows"]) {
		value = UIWindows();
	}
	else if([operation isEqualToString:@"press"]) {
		NSButton	*button = UIButton([[NSApp windowWithWindowNumber:[command[@"window"] integerValue]] contentView], command[@"button"]);
		
		if(![button isEnabled])
			[NSException raise:NSInvalidArgumentException format:@"There is no enabled button \"%@\"", command[@"button"]];
		
		CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
			actionWindow = [button window];
			[button performClick:nil];
			actionWindow = nil;
		});
	}
	else if([operation isEqualToString:@"save"]) {
		value = UISaveWindow([NSApp windowWithWindowNumber:[command[@"window"] integerValue]], command[@"file"], [command[@"scale"] doubleValue]);
	}
	else if([operation isEqualToString:@"appearance"]) {
		[NSApp setAppearance:[NSAppearance appearanceNamed:[command[@"name"] isEqualToString:@"dark"] ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua]];
	}
	
	if(command[@"as"])
		variables[command[@"as"]] = value;
	
	return UIJSONValue(value);
}



static void UIReadCommands(int sd) {
	FILE		*file = fdopen(sd, "r");
	char		*line = NULL;
	size_t		size = 0;
	
	while(getline(&line, &size, file) > 0) {
		@autoreleasepool {
			NSDictionary			*command = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:strlen(line)] options:0 error:NULL];
			dispatch_semaphore_t	done = dispatch_semaphore_create(0);
			__block NSDictionary	*reply;
			
			// Unlike the main queue, this also runs while a modal dialog is open.
			CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
				@try {
					reply = @{ @"value": UIExecute(command) };
				}
				@catch(NSException *exception) {
					reply = @{ @"error": [exception description] };
				}
				
				dispatch_semaphore_signal(done);
			});
			CFRunLoopWakeUp(CFRunLoopGetMain());
			dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
			
			NSMutableData	*data = [[NSJSONSerialization dataWithJSONObject:reply options:0 error:NULL] mutableCopy];
			
			[data appendBytes:"\n" length:1];
			
			for(NSUInteger offset = 0; offset < [data length];) {
				ssize_t		bytes = write(sd, (const char *) [data bytes] + offset, [data length] - offset);
				
				if(bytes <= 0)
					_exit(0);
				
				offset += bytes;
			}
		}
	}
	
	// The test has ended or died.
	_exit(0);
}



__attribute__((constructor))
static void UIStart(void) {
	const char				*path = getenv("UIDRIVER_SOCKET");
	struct sockaddr_un		address = { .sun_family = AF_UNIX };
	int						sd;
	
	if(!path)
		return;
	
	// Not for the processes that the client starts.
	unsetenv("DYLD_INSERT_LIBRARIES");
	
	visible = (getenv("UIDRIVER_VISIBLE") != NULL);
	sd = socket(AF_UNIX, SOCK_STREAM, 0);
	strlcpy(address.sun_path, path, sizeof(address.sun_path));
	
	if(connect(sd, (struct sockaddr *) &address, sizeof(address)) < 0) {
		perror("uidriver");
		_exit(1);
	}
	
	@autoreleasepool {
		variables = [@{ @"notifications": [NSMutableArray array] } mutableCopy];
		passwords = [[NSMutableDictionary alloc] init];
		
		UIInstallReplacements();
		
		[[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *notification) {
			variables[@"app"] = NSApp;
			
			[NSThread detachNewThreadWithBlock:^{
				UIReadCommands(sd);
			}];
		}];
	}
}
