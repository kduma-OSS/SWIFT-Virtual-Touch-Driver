// Experiment: a virtual HID touchscreen that carries a displayUUID property from creation,
// to see whether macOS 27 binds it to a display and treats its reports as native touch.
// The device exists only while this process runs.
//
// usage: VirtualTouch <descriptor.hex> <none|string|data> <display uuid> <seconds> [touch <x 0..1> <y 0..1>]
//        VirtualTouch <descriptor.hex> string <display uuid> <seconds> forward <vendor id> <product id> <max fingers>
#import <Foundation/Foundation.h>
#import <IOKit/hidsystem/IOHIDUserDevice.h>
#import <IOKit/hid/IOHIDKeys.h>
#import <mach/mach_time.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/hid/IOHIDManager.h>
#import <IOKit/hid/IOHIDDevice.h>
#import <IOKit/hidsystem/IOHIDLib.h>

static IOHIDUserDeviceRef gDevice;

// Forward mode: raw multi-touch reports of the real panel are passed on to the virtual one.
#define kTouchReportID 0x10
#define kTouchReportLength 64
#define kMaxContactsPerReport 10
static int gMaxFingers = 1;          // reports with more contacts are dropped
static long gForwarded, gDroppedShape, gDroppedFingers;
static BOOL gPrintedFirst;

static void forwardReport(void *context, IOReturn result, void *sender, IOHIDReportType type,
                          uint32_t reportID, uint8_t *report, CFIndex reportLength) {
    if (!gPrintedFirst) {
        gPrintedFirst = YES;
        printf("first report from the panel: id=%#x length=%ld bytes:", reportID, (long)reportLength);
        for (CFIndex i = 0; i < reportLength && i < 16; i++) printf(" %02x", report[i]);
        printf("\n");
    }
    // Only well-formed touch reports ever reach the system.
    if (type != kIOHIDReportTypeInput || reportLength != kTouchReportLength || report[0] != kTouchReportID) {
        gDroppedShape++;
        return;
    }
    int touching = 0;
    for (int finger = 0; finger < kMaxContactsPerReport; finger++) {
        if (report[1 + finger * 6] & 0x01) touching++;
    }
    if (touching > gMaxFingers || report[61] > kMaxContactsPerReport) {
        gDroppedFingers++;
        return;
    }
    if (!gDevice) return;
    IOReturn r = IOHIDUserDeviceHandleReportWithTimeStamp(gDevice, mach_absolute_time(), report, reportLength);
    if (r == kIOReturnSuccess) gForwarded++;
    else printf("handle report failed: %#x\n", r);
}

// Opens the real panel (never a virtual device) and makes sure it is in multi-input mode.
static IOHIDManagerRef openPanel(int vendor, int product) {
    IOHIDManagerRef manager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    IOHIDManagerSetDeviceMatching(manager, (__bridge CFDictionaryRef)@{
        @kIOHIDVendorIDKey: @(vendor), @kIOHIDProductIDKey: @(product), @kIOHIDTransportKey: @"USB" });
    IOHIDManagerRegisterInputReportCallback(manager, forwardReport, NULL);
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), kCFRunLoopDefaultMode);

    printf("input monitoring access at launch: %d (0 = granted)\n", IOHIDCheckAccess(kIOHIDRequestTypeListenEvent));
    IOReturn r = kIOReturnError;
    for (int attempt = 0; attempt < 900; attempt++) {
        r = IOHIDManagerOpen(manager, kIOHIDOptionsTypeSeizeDevice);
        if (r == kIOReturnSuccess) break;
        if (attempt == 0) {
            printf("could not open the panel: %#x; requesting input monitoring and waiting up to 15 minutes\n", r);
            IOHIDRequestAccess(kIOHIDRequestTypeListenEvent);
        }
        sleep(1);
    }
    if (r != kIOReturnSuccess) { printf("giving up: %#x\n", r); return NULL; }

    NSSet *devices = CFBridgingRelease(IOHIDManagerCopyDevices(manager));
    printf("panel opened exclusively, devices matched: %lu\n", (unsigned long)devices.count);
    if (devices.count != 1) { printf("expected exactly one panel\n"); return NULL; }
    IOHIDDeviceRef panel = (__bridge IOHIDDeviceRef)devices.anyObject;
    NSString *transport = (__bridge NSString *)IOHIDDeviceGetProperty(panel, CFSTR(kIOHIDTransportKey));
    if (![transport isEqualToString:@"USB"]) { printf("unexpected transport %s\n", transport.UTF8String); return NULL; }

    uint8_t mode[3] = {0}; CFIndex length = sizeof(mode);
    r = IOHIDDeviceGetReport(panel, kIOHIDReportTypeFeature, 0x07, mode, &length);
    printf("device mode feature: result %#x, bytes %02x %02x %02x\n", r, mode[0], mode[1], mode[2]);
    if (r == kIOReturnSuccess && mode[1] != 2) {
        uint8_t multiInput[3] = {0x07, 0x02, 0x00};
        r = IOHIDDeviceSetReport(panel, kIOHIDReportTypeFeature, 0x07, multiInput, sizeof(multiInput));
        printf("switched the panel to multi-input mode: %#x\n", r);
    }
    return manager;
}

static NSData *hexData(NSString *path) {
    NSString *hex = [[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]
                     stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableData *data = [NSMutableData data];
    for (NSUInteger i = 0; i + 1 < hex.length; i += 2) {
        unsigned b = 0;
        sscanf([[hex substringWithRange:NSMakeRange(i, 2)] UTF8String], "%2x", &b);
        uint8_t byte = (uint8_t)b;
        [data appendBytes:&byte length:1];
    }
    return data;
}

// Report 0x10: ten fingers of [tip, contact id, x(16), y(16)], then contact count and scan time.
static void sendTouch(BOOL down, double x, double y, uint16_t scanTime) {
    uint8_t report[64] = {0};
    report[0] = 0x10;
    uint16_t lx = (uint16_t)(x * 4095), ly = (uint16_t)(y * 4095);
    report[1] = down ? 1 : 0;
    report[2] = 0;
    report[3] = lx & 0xff; report[4] = lx >> 8;
    report[5] = ly & 0xff; report[6] = ly >> 8;
    report[61] = 1;
    report[62] = scanTime & 0xff; report[63] = scanTime >> 8;
    IOReturn r = IOHIDUserDeviceHandleReportWithTimeStamp(gDevice, mach_absolute_time(), report, sizeof(report));
    if (r != kIOReturnSuccess) printf("handle report failed: %#x\n", r);
}

int VTLegacyMain(int argc, const char *argv[]) {
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        if (argc < 5) { printf("usage: see source\n"); return 64; }
        NSData *descriptor = hexData(@(argv[1]));
        NSString *variant = @(argv[2]);
        NSString *uuid = @(argv[3]);
        double seconds = atof(argv[4]);
        BOOL touch = argc >= 8 && !strcmp(argv[5], "touch");
        double tx = touch ? atof(argv[6]) : 0, ty = touch ? atof(argv[7]) : 0;
        BOOL forward = argc >= 9 && !strcmp(argv[5], "forward");
        IOHIDManagerRef panelManager = NULL;
        if (forward) {
            if (![variant isEqualToString:@"string"]) { printf("forward needs the string variant\n"); return 64; }
            gMaxFingers = atoi(argv[8]);
            if (gMaxFingers < 1 || gMaxFingers > kMaxContactsPerReport) { printf("max fingers must be 1..10\n"); return 64; }
            // The real panel is opened first, so no bound-but-idle touchscreen sits around while waiting for consent.
            panelManager = openPanel((int)strtol(argv[6], NULL, 0), (int)strtol(argv[7], NULL, 0));
            if (!panelManager) return 3;
            printf("forwarding touch reports with at most %d finger(s) for %.0f s\n", gMaxFingers, seconds);
        }

        NSMutableDictionary *properties = [@{
            @kIOHIDReportDescriptorKey: descriptor,
            @kIOHIDVendorIDKey: @0xF0F0,
            @kIOHIDProductIDKey: @0x7E57,
            @kIOHIDLocationIDKey: @0x7E570001,
            @kIOHIDProductKey: @"Virtual Touch Test",
            @kIOHIDManufacturerKey: @"Touch Up experiment",
            @kIOHIDTransportKey: @"Virtual",
        } mutableCopy];

        if ([variant isEqualToString:@"string"]) {
            properties[@"displayUUID"] = uuid;
        } else if ([variant isEqualToString:@"data"]) {
            // Never pass displayUUID as anything but a string: on macOS 27.2.1 WindowServer asserts
            // on a non-string value (BKSHIDEventDisplay.m:66) and crashes, ending the login session.
            printf("the data variant is disabled: it crashes WindowServer\n");
            return 64;
        }

        // Experiment: claim to be the built-in digitizer. The value must be a boolean; WindowServer
        // asserts on property values of an unexpected class.
        for (int i = 5; i < argc; i++) {
            if (!strcmp(argv[i], "builtin")) {
                properties[@kIOHIDBuiltInKey] = @YES;
                printf("claiming Built-In = true\n");
            }
        }

        // Creating a virtual HID device needs the user's "post event" consent (granted under
        // Accessibility). Ask once, so the app shows up in that list, then wait for the grant.
        printf("post-event access at launch: %s\n", CGPreflightPostEventAccess() ? "granted" : "not granted");
        if (!CGPreflightPostEventAccess()) {
            printf("requesting post-event access: %s\n", CGRequestPostEventAccess() ? "granted" : "pending");
        }
        for (int attempt = 0; attempt < 900 && !gDevice; attempt++) {
            gDevice = IOHIDUserDeviceCreateWithProperties(kCFAllocatorDefault, (__bridge CFDictionaryRef)properties, 0);
            if (!gDevice) {
                if (attempt == 0) printf("create refused; waiting up to 15 minutes for the Accessibility grant\n");
                sleep(1);
            } else if (attempt > 0) {
                printf("create succeeded after %d s\n", attempt);
            }
        }
        printf("variant=%s: create -> %s\n", variant.UTF8String, gDevice ? "CREATED" : "NULL (refused)");
        if (!gDevice) return 2;

        // Hosts (e.g. Touch Up) may read or set the device mode / contact count maximum.
        IOHIDUserDeviceRegisterGetReportBlock(gDevice, ^IOReturn(IOHIDReportType type, uint32_t reportID, uint8_t *report, CFIndex *reportLength) {
            if (type == kIOHIDReportTypeFeature && reportID == 0x08 && *reportLength >= 2) {
                report[0] = 0x08; report[1] = 10; *reportLength = 2;
                return kIOReturnSuccess;
            }
            return kIOReturnUnsupported;
        });
        IOHIDUserDeviceRegisterSetReportBlock(gDevice, ^IOReturn(IOHIDReportType type, uint32_t reportID, const uint8_t *report, CFIndex reportLength) {
            return kIOReturnSuccess;
        });
        IOHIDUserDeviceSetDispatchQueue(gDevice, dispatch_get_main_queue());
        IOHIDUserDeviceActivate(gDevice);

        if (touch) {
            // One finger: down, a short drag to the right, up.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                printf("sending a short one-finger drag at (%.2f, %.2f)\n", tx, ty);
                __block int step = 0;
                dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
                dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC, 1 * NSEC_PER_MSEC);
                dispatch_source_set_event_handler(timer, ^{
                    if (step < 40) {
                        sendTouch(YES, tx + 0.001 * step, ty, (uint16_t)(step * 100));
                    } else {
                        sendTouch(NO, tx + 0.001 * 40, ty, (uint16_t)(step * 100));
                        dispatch_source_cancel(timer);
                        printf("touch sequence sent\n");
                    }
                    step++;
                });
                dispatch_resume(timer);
            });
        }

        if (forward) {
            dispatch_source_t stats = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            dispatch_source_set_timer(stats, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), 5 * NSEC_PER_SEC, NSEC_PER_SEC);
            dispatch_source_set_event_handler(stats, ^{
                printf("forwarded %ld, dropped %ld (not a touch report), %ld (too many fingers)\n",
                       gForwarded, gDroppedShape, gDroppedFingers);
            });
            dispatch_resume(stats);
        }

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            printf("done: forwarded %ld, dropped %ld + %ld\n", gForwarded, gDroppedShape, gDroppedFingers);
            exit(0);
        });
        CFRunLoopRun();
    }
}
