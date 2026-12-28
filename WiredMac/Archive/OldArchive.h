#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Reads an object that the original Wired Classic has saved with NSArchiver, which Swift can't use. Returns nil for anything else.
id _Nullable WMUnarchiveObject(Class objectClass, NSData *data);

NS_ASSUME_NONNULL_END
