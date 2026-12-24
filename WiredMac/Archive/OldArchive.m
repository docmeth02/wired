#import "NSUnarchiver-WCAdditions.h"
#import "OldArchive.h"

id WMUnarchiveObject(Class objectClass, NSData *data) {
	return [NSUnarchiver unarchiveObjectOfClass:objectClass withData:data];
}
