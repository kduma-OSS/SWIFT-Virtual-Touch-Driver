#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The part of a HID report descriptor that describes a touchscreen.
@interface VTTouchDescriptor : NSObject

/// The top-level Touch Screen application collection, cut out of the panel's descriptor unchanged.
@property (readonly) NSData *data;

/// Length in bytes of each input report of that collection as the panel sends it, by report ID.
/// Includes the leading report ID byte when the panel uses report IDs.
@property (readonly) NSDictionary<NSNumber *, NSNumber *> *inputReportLengths;

/// Returns nil when the descriptor has no touchscreen collection, or has one that cannot be cut
/// out without changing its meaning.
+ (nullable instancetype)touchDescriptorFromReportDescriptor:(NSData *)descriptor
                                                      reason:(NSString * _Nullable * _Nullable)reason;

@end

NS_ASSUME_NONNULL_END
