#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A touchscreen digitizer that is connected to this Mac.
@interface VTPanel : NSObject
@property (readonly) NSString *name;
@property (readonly) NSInteger vendorID;
@property (readonly) NSInteger productID;
@property (readonly) NSInteger locationID;
/// Stable across launches while the panel stays on the same port.
@property (readonly) NSString *identifier;
@end

/// Passes the raw touch reports of a real panel on to a virtual touchscreen that carries the
/// `displayUUID` property, which is what lets macOS bind it to a display and treat it as native touch.
@interface VTForwarder : NSObject

@property (readonly, getter=isRunning) BOOL running;
@property (readonly) NSInteger forwardedCount;
@property (readonly) NSInteger droppedCount;
@property (readonly, nullable) VTPanel *panel;
@property (readonly, nullable) NSString *displayUUID;

/// Called on the main thread when forwarding stops on its own, e.g. the panel was unplugged.
@property (copy, nullable) void (^stoppedHandler)(NSString *reason);

+ (NSArray<VTPanel *> *)connectedPanels;

/// Creating a virtual HID device needs the user's "post event" consent (granted under Accessibility).
+ (BOOL)hasPostEventAccess;
/// Makes the app show up in the system's list and asks for the consent.
+ (void)requestPostEventAccess;

/// Fails fast: returns NO and a reason instead of waiting for a permission or a device.
- (BOOL)startWithPanel:(VTPanel *)panel
           displayUUID:(NSString *)displayUUID
                reason:(NSString * _Nullable * _Nullable)reason;

/// Releases the panel and removes the virtual touchscreen.
- (void)stop;

@end

NS_ASSUME_NONNULL_END
