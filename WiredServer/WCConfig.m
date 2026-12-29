/* $Id$ */

/*
 *  Copyright (c) 2003-2006 Axel Andersson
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


#import "WCConfig.h"
#import "WCSettings.h"

@interface WCConfig(Private)

- (NSString *)_keyOfLine:(NSString *)line;
- (NSString *)_valueOfLine:(NSString *)line;
- (void)_readValues;

@end


@implementation WCConfig(Private)

- (NSString *)_keyOfLine:(NSString *)line {
	NSRange		range;
	
	range = [line rangeOfString:@"="];
	
	if([line hasPrefix:@"#"] || range.location == NSNotFound)
		return NULL;
	
	return [[[line substringToIndex:range.location]
		stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] lowercaseString];
}



- (NSString *)_valueOfLine:(NSString *)line {
	return [[line substringFromIndex:NSMaxRange([line rangeOfString:@"="])]
		stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}



- (void)_readValues {
	NSMutableArray	*values;
	NSString		*line, *key;
	
	[_values removeAllObjects];
	[_changedKeys removeAllObjects];
	
	for(line in [self lines]) {
		key = [self _keyOfLine:line];
		
		if(!key)
			continue;
		
		values = [_values objectForKey:key];
		
		if(!values) {
			values = [NSMutableArray array];
			[_values setObject:values forKey:key];
		}
		
		[values addObject:[self _valueOfLine:line]];
	}
}

@end


@implementation WCConfig

- (id)initWithContentsOfFile:(NSString *)path error:(NSError **)error {
	self = [super initWithContentsOfFile:path error:error];
	
	if(self) {
		_values			= [[NSMutableDictionary alloc] init];
		_changedKeys	= [[NSMutableSet alloc] init];
		
		[self _readValues];
	}
	
	return self;
}



- (void)dealloc {
	[_values release];
	[_changedKeys release];
	
	[super dealloc];
}



#pragma mark -

/* What the server uses for a setting that is not in the file, see wd_wi_settings_spec in wired/wired/settings.c */
+ (NSDictionary *)_defaultValues {
	static NSDictionary		*values;
	static dispatch_once_t	onceToken;
	
	dispatch_once(&onceToken, ^{
		values = [[NSDictionary alloc] initWithObjectsAndKeys:
			@"Wired Server",		@"name",
			@"Wired Server",		@"description",
			@"2000",				@"port",
			@"10",					@"total downloads",
			@"10",					@"total uploads",
			@"1",					@"client downloads",
			@"1",					@"client uploads",
			@"files",				@"files",
			@"wired.pid",			@"pid",
			@"wired.status",		@"status",
			@"users",				@"users",
			@"groups",				@"groups",
			@"news",				@"news",
			@"banlist",				@"banlist",
			@"database",			@"database",
			@"pictures",			@"picture folder",
			@"etc/certificate.pem",	@"certificate",
			@"invite",				@"new accounts",
			@"720",					@"connects time",
			@"720",					@"events time",
			@"604800",				@"history time",
			@"50000000",			@"history size",
			@"yes",					@"pictures",
			@"1000000000",			@"picture space",
			@"yes",					@"attachments",
			@"Attachments",			@"attachments folder",
			NULL];
	});
	
	return values;
}



/* Those in the file */
- (NSArray *)keys {
	return [_values allKeys];
}



- (NSString *)stringForKey:(NSString *)key {
	NSString	*string;
	
	/* The server uses the last one if a setting appears more than once */
	string = [[_values objectForKey:key] lastObject];
	
	if(!string)
		string = [[[self class] _defaultValues] objectForKey:key];
	
	return string ? string : @"";
}



- (NSArray *)arrayForKey:(NSString *)key {
	NSArray		*array;
	
	array = [_values objectForKey:key];
	
	return array ? array : [NSArray array];
}



- (NSString *)pathForKey:(NSString *)key {
	return WCExpandWiredPath([self stringForKey:key]);
}



- (BOOL)boolForKey:(NSString *)key {
	NSString	*string;
	
	string = [self stringForKey:key];
	
	return ([string caseInsensitiveCompare:@"yes"] == NSOrderedSame ||
			[string caseInsensitiveCompare:@"true"] == NSOrderedSame ||
			[string intValue] > 0);
}



- (int)intForKey:(NSString *)key {
	return [[self stringForKey:key] intValue];
}



- (void)setString:(NSString *)string forKey:(NSString *)key {
	[self setArray:([string length] > 0) ? [NSArray arrayWithObject:string] : NULL forKey:key];
}



- (void)setArray:(NSArray *)array forKey:(NSString *)key {
	NSMutableArray	*values;
	NSString		*value;
	
	values = [NSMutableArray array];
	
	for(value in array) {
		value = [[value componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] componentsJoinedByString:@" "];
		[values addObject:[value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]];
	}
	
	if([values isEqualToArray:[self arrayForKey:key]])
		return;
	
	[_changedKeys addObject:key];
	
	if([values count] > 0)
		[_values setObject:values forKey:key];
	else
		[_values removeObjectForKey:key];
}



#pragma mark -

- (BOOL)isChanged {
	return ([_changedKeys count] > 0);
}



- (NSArray *)linesByApplyingChangesToLines:(NSArray *)lines error:(NSError **)error {
	NSMutableArray		*result, *newLines;
	NSString			*key, *value, *line, *prefix;
	NSIndexSet			*indexes;
	NSUInteger			index;
	
	result = [NSMutableArray arrayWithArray:lines];
	
	for(key in [[_changedKeys allObjects] sortedArrayUsingSelector:@selector(compare:)]) {
		newLines = [NSMutableArray array];
		
		for(value in [self arrayForKey:key])
			[newLines addObject:[NSString stringWithFormat:@"%@ = %@", key, value]];
		
		indexes = [result indexesOfObjectsPassingTest:^BOOL(id object, NSUInteger i, BOOL *stop) {
			return [[self _keyOfLine:object] isEqualToString:key];
		}];
		
		if([indexes count] > 0) {
			index = [indexes firstIndex];
			[result removeObjectsAtIndexes:indexes];
		} else {
			/* Place a new setting below its commented out example */
			prefix	= [NSString stringWithFormat:@"#%@ =", key];
			index	= [result indexOfObjectPassingTest:^BOOL(id object, NSUInteger i, BOOL *stop) {
				return [object hasPrefix:prefix];
			}];
			index	= (index == NSNotFound) ? [result count] : index + 1;
		}
		
		for(line in newLines)
			[result insertObject:line atIndex:index++];
	}
	
	return result;
}



- (void)didSave {
	[self _readValues];
}

@end
