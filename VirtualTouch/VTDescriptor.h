#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The part of a HID report descriptor that describes a touchscreen.
@interface VTTouchDescriptor : NSObject

/// The top-level Touch Screen application collection, cut out of the panel's descriptor unchanged.
@property (readonly) NSData *data;

/// Length in bytes of each input report of that collection as the panel sends it, by report ID.
/// Includes the leading report ID byte when the panel uses report IDs.
@property (readonly) NSDictionary<NSNumber *, NSNumber *> *inputReportLengths;

/// Number of finger slots whose layout was understood; 0 when reports cannot be tidied.
@property (readonly) NSUInteger fingerSlotCount;

/// Rewrites the unused finger slots of an input report in place, so that they cannot be mistaken
/// for a real contact. Panels leave slots beyond Contact Count zeroed, which reads as "contact 0,
/// not touching"; macOS acts on that and lifts the real contact 0 for a moment, which leaves
/// multi-finger system gestures stuck. Each unused slot gets a contact identifier that no
/// touching finger uses. Does nothing when the layout was not understood.
- (void)tidyUnusedSlotsInReport:(uint8_t *)report length:(NSUInteger)length reportID:(uint32_t)reportID;

/// One line describing the understood layout, for the self-test.
@property (readonly) NSString *layoutDescription;

/// Returns nil when the descriptor has no touchscreen collection, or has one that cannot be cut
/// out without changing its meaning.
+ (nullable instancetype)touchDescriptorFromReportDescriptor:(NSData *)descriptor
                                                      reason:(NSString * _Nullable * _Nullable)reason;

@end

NS_ASSUME_NONNULL_END
