#import "VTForwarder.h"
#import "VTDescriptor.h"
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/hid/IOHIDManager.h>
#import <IOKit/hid/IOHIDDevice.h>
#import <IOKit/hid/IOHIDKeys.h>
#import <IOKit/hid/IOHIDUsageTables.h>
#import <IOKit/hidsystem/IOHIDUserDevice.h>
#import <IOKit/hidsystem/IOHIDLib.h>
#import <mach/mach_time.h>
#import <time.h>

// Same identity as the command-line experiment that was verified on hardware.
static NSString * const kVirtualProductName = @"Virtual Touch Test";
static NSString * const kVirtualTransport = @"Virtual";

@interface VTPanel ()
@property (readwrite) NSString *name;
@property (readwrite) NSInteger vendorID;
@property (readwrite) NSInteger productID;
@property (readwrite) NSInteger locationID;
@end

@implementation VTPanel
- (NSString *)identifier {
    return [NSString stringWithFormat:@"%04lx:%04lx@%08lx", (long)self.vendorID, (long)self.productID, (long)self.locationID];
}
@end


@interface VTForwarder ()
@property (readwrite, getter=isRunning) BOOL running;
@property (readwrite) NSInteger forwardedCount;
@property (readwrite) NSInteger droppedCount;
@property (readwrite, nullable) VTPanel *panel;
@property (readwrite, nullable) NSString *displayUUID;
@property NSDictionary<NSNumber *, NSNumber *> *inputReportLengths;
@property VTTouchDescriptor *touchLayout;
- (void)handleReport:(const uint8_t *)report length:(CFIndex)length type:(IOHIDReportType)type reportID:(uint32_t)reportID;
- (void)panelWasRemoved;
@end

static void Handle_InputReport(void *context, IOReturn result, void *sender, IOHIDReportType type,
                               uint32_t reportID, uint8_t *report, CFIndex reportLength) {
    [(__bridge VTForwarder *)context handleReport:report length:reportLength type:type reportID:reportID];
}

static void Handle_DeviceRemoval(void *context, IOReturn result, void *sender, IOHIDDeviceRef device) {
    [(__bridge VTForwarder *)context panelWasRemoved];
}

static NSInteger IntegerProperty(IOHIDDeviceRef device, CFStringRef key) {
    id value = (__bridge id)IOHIDDeviceGetProperty(device, key);
    return [value isKindOfClass:NSNumber.class] ? [value integerValue] : 0;
}

static BOOL IsVirtual(IOHIDDeviceRef device) {
    id transport = (__bridge id)IOHIDDeviceGetProperty(device, CFSTR(kIOHIDTransportKey));
    return [transport isKindOfClass:NSString.class] && [transport isEqualToString:kVirtualTransport];
}


@implementation VTForwarder {
    IOHIDManagerRef _manager;
    IOHIDUserDeviceRef _virtualDevice;
    NSData *_touchDescriptor;
    FILE *_reportDump;      // diagnostics: every report from the panel, as hex
    BOOL _handShape;        // reports are rewritten so that macOS sees a hand of fingers
    // For the menu bar icon: where fingers touch, and when that was last told.
    CGPoint _touches[10];
    NSUInteger _touchCount;
    BOOL _touchNoticePending;
    uint64_t _lastTouchNotice;      // nanoseconds of uptime
}

static const uint64_t kTouchNoticeInterval = 125 * NSEC_PER_MSEC;

- (NSArray<NSValue *> *)touchPoints {
    NSMutableArray<NSValue *> *points = [NSMutableArray arrayWithCapacity:_touchCount];
    for (NSUInteger i = 0; i < _touchCount; i++) [points addObject:[NSValue valueWithPoint:_touches[i]]];
    return points;
}

- (void)setTouches:(const CGPoint *)touches count:(NSUInteger)count {
    if (count == _touchCount && (count == 0 || memcmp(touches, _touches, count * sizeof(CGPoint)) == 0)) return;
    if (count) memcpy(_touches, touches, count * sizeof(CGPoint));
    _touchCount = count;
    if (_touchNoticePending) return;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (now - _lastTouchNotice >= kTouchNoticeInterval) {
        _lastTouchNotice = now;
        if (self.touchPointsChangedHandler) self.touchPointsChangedHandler();
        return;
    }
    // Too soon after the last one: tell it once the interval is over, with whatever is true then.
    _touchNoticePending = YES;
    __weak VTForwarder *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(_lastTouchNotice + kTouchNoticeInterval - now)), dispatch_get_main_queue(), ^{
        VTForwarder *forwarder = weakSelf;
        if (!forwarder) return;
        forwarder->_touchNoticePending = NO;
        forwarder->_lastTouchNotice = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        if (forwarder.touchPointsChangedHandler) forwarder.touchPointsChangedHandler();
    });
}

#pragma mark - Discovery and consent

+ (NSArray<VTPanel *> *)connectedPanels {
    IOHIDManagerRef manager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    IOHIDManagerSetDeviceMatching(manager, (__bridge CFDictionaryRef)@{
        @kIOHIDDeviceUsagePageKey: @(kHIDPage_Digitizer),
        @kIOHIDDeviceUsageKey: @(kHIDUsage_Dig_TouchScreen),
    });
    NSSet *devices = CFBridgingRelease(IOHIDManagerCopyDevices(manager));
    NSMutableArray<VTPanel *> *panels = [NSMutableArray array];
    for (id object in devices) {
        IOHIDDeviceRef device = (__bridge IOHIDDeviceRef)object;
        if (IsVirtual(device)) continue;        // never offer a virtual touchscreen as a source
        VTPanel *panel = [VTPanel new];
        id product = (__bridge id)IOHIDDeviceGetProperty(device, CFSTR(kIOHIDProductKey));
        NSString *name = [product isKindOfClass:NSString.class]
            ? [product stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @"";
        panel.name = name.length ? name : NSLocalizedString(@"Touchscreen", nil);
        panel.vendorID = IntegerProperty(device, CFSTR(kIOHIDVendorIDKey));
        panel.productID = IntegerProperty(device, CFSTR(kIOHIDProductIDKey));
        panel.locationID = IntegerProperty(device, CFSTR(kIOHIDLocationIDKey));
        [panels addObject:panel];
    }
    CFRelease(manager);
    [panels sortUsingComparator:^NSComparisonResult(VTPanel *a, VTPanel *b) { return [a.identifier compare:b.identifier]; }];
    return panels;
}

+ (BOOL)hasPostEventAccess {
    return CGPreflightPostEventAccess();
}

+ (void)requestPostEventAccess {
    CGRequestPostEventAccess();
}

+ (VTConsent)inputMonitoringConsent {
    switch (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)) {
        case kIOHIDAccessTypeGranted: return VTConsentAllowed;
        case kIOHIDAccessTypeDenied: return VTConsentDenied;
        default: return VTConsentNotAsked;
    }
}

+ (NSString *)inputMonitoringDeniedReason {
    return NSLocalizedString(@"Virtual Touch isn't allowed to read the touchscreen. Allow it under Privacy & Security → Input Monitoring, then quit and reopen Virtual Touch.", nil);
}

#pragma mark - Start and stop

- (BOOL)startWithPanel:(VTPanel *)panel displayUUID:(NSString *)displayUUID reason:(NSString **)reason {
    NSString *failure = nil;
    if (self.running) {
        failure = NSLocalizedString(@"Already forwarding.", nil);
    } else if ([[NSUUID alloc] initWithUUIDString:displayUUID] == nil) {
        // WindowServer asserts on anything but a well-formed UUID string.
        failure = NSLocalizedString(@"The display has no valid identifier.", nil);
    } else {
        failure = [self openPanel:panel];
        if (!failure) failure = [self createVirtualTouchscreenForDisplayUUID:displayUUID];
        if (failure) [self tearDown];
    }
    if (failure) {
        if (reason) *reason = failure;
        return NO;
    }
    // Diagnostics: `defaults write dev.duma.virtualtouchscreen ReportDumpPath <file>` records the
    // panel's raw reports while forwarding.
    NSString *dumpPath = [NSUserDefaults.standardUserDefaults stringForKey:@"ReportDumpPath"];
    if (dumpPath.length) _reportDump = fopen(dumpPath.fileSystemRepresentation, "a");
    self.panel = panel;
    self.displayUUID = displayUUID;
    self.forwardedCount = 0;
    self.droppedCount = 0;
    self.running = YES;
    return YES;
}

/// Opens the real panel exclusively; returns a failure description or nil.
- (nullable NSString *)openPanel:(VTPanel *)panel {
    _manager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    IOHIDManagerSetDeviceMatching(_manager, (__bridge CFDictionaryRef)@{
        @kIOHIDVendorIDKey: @(panel.vendorID),
        @kIOHIDProductIDKey: @(panel.productID),
        @kIOHIDLocationIDKey: @(panel.locationID),
    });
    IOHIDManagerRegisterInputReportCallback(_manager, Handle_InputReport, (__bridge void *)self);
    IOHIDManagerRegisterDeviceRemovalCallback(_manager, Handle_DeviceRemoval, (__bridge void *)self);
    IOHIDManagerScheduleWithRunLoop(_manager, CFRunLoopGetMain(), kCFRunLoopCommonModes);

    IOReturn result = IOHIDManagerOpen(_manager, kIOHIDOptionsTypeSeizeDevice);
    // The system's refusal has its own code, and its own way out.
    if (result == kIOReturnNotPermitted) return VTForwarder.inputMonitoringDeniedReason;
    if (result != kIOReturnSuccess) {
        return [NSString stringWithFormat:NSLocalizedString(@"Couldn't open the touchscreen (%#x). Another app may be using it.", nil), result];
    }

    NSSet *devices = CFBridgingRelease(IOHIDManagerCopyDevices(_manager));
    if (devices.count != 1) {
        return devices.count == 0 ? NSLocalizedString(@"The panel is not connected.", nil) : NSLocalizedString(@"More than one device matches this panel.", nil);
    }
    IOHIDDeviceRef device = (__bridge IOHIDDeviceRef)devices.anyObject;
    if (IsVirtual(device)) return NSLocalizedString(@"This is a virtual device, not a panel.", nil);

    id descriptor = (__bridge id)IOHIDDeviceGetProperty(device, CFSTR(kIOHIDReportDescriptorKey));
    if (![descriptor isKindOfClass:NSData.class]) return NSLocalizedString(@"The panel does not expose its report descriptor.", nil);
    NSString *descriptorFailure = nil;
    VTTouchDescriptor *touch = [VTTouchDescriptor touchDescriptorFromReportDescriptor:descriptor reason:&descriptorFailure];
    if (!touch) return descriptorFailure ?: NSLocalizedString(@"The panel's descriptor is not supported.", nil);
    self.inputReportLengths = touch.inputReportLengths;
    self.touchLayout = touch;
    _touchDescriptor = touch.data;
    // The Dock only reacts to touch events shaped as a hand of fingers; see VTDescriptor.h.
    // For diagnostics, `defaults write dev.duma.virtualtouchscreen PlainReports -bool YES` passes
    // the panel's descriptor and reports on as they are (the Dock then ignores touch).
    NSData *handShaped = [NSUserDefaults.standardUserDefaults boolForKey:@"PlainReports"] ? nil : touch.handShapedData;
    _handShape = handShaped != nil;
    if (handShaped) _touchDescriptor = handShaped;

    // Windows-style panels power up as a mouse and only send touch reports in multi-input mode.
    // Feature report 7 is [report ID, device mode, device identifier] on the panels seen so far.
    uint8_t mode[3] = {0}; CFIndex length = sizeof(mode);
    if (IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 0x07, mode, &length) == kIOReturnSuccess
        && length == sizeof(mode) && mode[0] == 0x07 && mode[1] != 2) {
        uint8_t multiInput[3] = {0x07, 0x02, 0x00};
        IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 0x07, multiInput, sizeof(multiInput));
    }
    return nil;
}

- (nullable NSString *)createVirtualTouchscreenForDisplayUUID:(NSString *)displayUUID {
    NSDictionary *properties = @{
        @kIOHIDReportDescriptorKey: _touchDescriptor,
        @kIOHIDVendorIDKey: @0xF0F0,
        @kIOHIDProductIDKey: @0x7E57,
        @kIOHIDLocationIDKey: @0x7E570001,
        @kIOHIDProductKey: kVirtualProductName,
        @kIOHIDManufacturerKey: @"Touch Up experiment",
        @kIOHIDTransportKey: kVirtualTransport,
        // Must be a string: WindowServer crashes on any other class.
        @"displayUUID": [displayUUID copy],
    };
    _virtualDevice = IOHIDUserDeviceCreateWithProperties(kCFAllocatorDefault, (__bridge CFDictionaryRef)properties, 0);
    if (!_virtualDevice) {
        return NSLocalizedString(@"macOS refused to create the virtual touchscreen. Check the app's permission and signature.", nil);
    }

    IOHIDUserDeviceRegisterGetReportBlock(_virtualDevice, ^IOReturn(IOHIDReportType type, uint32_t reportID, uint8_t *report, CFIndex *reportLength) {
        if (type == kIOHIDReportTypeFeature && reportID == 0x08 && *reportLength >= 2) {
            report[0] = 0x08; report[1] = 10; *reportLength = 2;     // contact count maximum
            return kIOReturnSuccess;
        }
        return kIOReturnUnsupported;
    });
    IOHIDUserDeviceRegisterSetReportBlock(_virtualDevice, ^IOReturn(IOHIDReportType type, uint32_t reportID, const uint8_t *report, CFIndex reportLength) {
        return kIOReturnSuccess;
    });
    IOHIDUserDeviceRef device = _virtualDevice;
    IOHIDUserDeviceSetCancelHandler(device, ^{ CFRelease(device); });
    IOHIDUserDeviceSetDispatchQueue(device, dispatch_get_main_queue());
    IOHIDUserDeviceActivate(device);
    return nil;
}

- (void)tearDown {
    if (_manager) {
        IOHIDManagerUnscheduleFromRunLoop(_manager, CFRunLoopGetMain(), kCFRunLoopCommonModes);
        IOHIDManagerClose(_manager, kIOHIDOptionsTypeSeizeDevice);
        CFRelease(_manager);
        _manager = NULL;
    }
    if (_virtualDevice) {
        // Removing the device makes WindowServer cancel any touch that is still down.
        IOHIDUserDeviceCancel(_virtualDevice);      // released by its cancel handler
        _virtualDevice = NULL;
    }
    if (_reportDump) { fclose(_reportDump); _reportDump = NULL; }
    _touchDescriptor = nil;
    self.touchLayout = nil;
    self.inputReportLengths = @{};
}

- (void)stop {
    [self tearDown];
    self.running = NO;
    [self setTouches:NULL count:0];     // a finger that was down when the panel went away is gone
}

- (void)dealloc {
    [self tearDown];
}

#pragma mark - Events

- (void)handleReport:(const uint8_t *)report length:(CFIndex)length type:(IOHIDReportType)type reportID:(uint32_t)reportID {
    if (!_virtualDevice) return;
    if (_reportDump) {
        fprintf(_reportDump, "%.3f %d %02x %ld", CFAbsoluteTimeGetCurrent(), (int)type, reportID, (long)length);
        for (CFIndex i = 0; i < length; i++) fprintf(_reportDump, "%s%02x", i ? "" : " ", report[i]);
        fputc('\n', _reportDump);
        fflush(_reportDump);
    }
    // Only well-formed touch reports of the touchscreen collection ever reach the system.
    NSNumber *expected = self.inputReportLengths[@(reportID)];
    if (type != kIOHIDReportTypeInput || expected == nil || length != expected.integerValue
        || (reportID != 0 && report[0] != reportID)) {
        self.droppedCount++;
        return;
    }
    uint8_t tidied[256];
    if (length > (CFIndex)sizeof(tidied)) { self.droppedCount++; return; }
    memcpy(tidied, report, (size_t)length);
    // The hand shape first: its extra contact takes a slot, and the unused slots must avoid its identifier too.
    uint8_t followUp[256];
    BOOL needsFollowUp = _handShape && [self.touchLayout shapeHandInReport:tidied followUp:followUp length:(NSUInteger)length reportID:reportID];
    [self.touchLayout tidyUnusedSlotsInReport:tidied length:(NSUInteger)length reportID:reportID];
    if (needsFollowUp) [self.touchLayout tidyUnusedSlotsInReport:followUp length:(NSUInteger)length reportID:reportID];
    if (IOHIDUserDeviceHandleReportWithTimeStamp(_virtualDevice, mach_absolute_time(), tidied, length) == kIOReturnSuccess) {
        self.forwardedCount++;
    } else {
        self.droppedCount++;
    }
    if (needsFollowUp) IOHIDUserDeviceHandleReportWithTimeStamp(_virtualDevice, mach_absolute_time(), followUp, length);
    // For the menu bar icon, from the report as the panel sent it, and only once the touch has been
    // passed on: redrawing the icon must not delay it. Nothing here changes what is passed on.
    CGPoint touching[10];
    NSUInteger touchingCount = [self.touchLayout touchingPoints:touching capacity:10 inReport:report
                                                         length:(NSUInteger)length reportID:reportID];
    if (touchingCount != NSNotFound) [self setTouches:touching count:touchingCount];
}

- (void)panelWasRemoved {
    // Called from inside the HID manager, which still holds its lock: closing and releasing the
    // manager here aborts the process. Finish the callback first, then tear down.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.running) return;
        [self stop];
        if (self.stoppedHandler) self.stoppedHandler(NSLocalizedString(@"The panel was disconnected.", nil));
    });
}

@end
