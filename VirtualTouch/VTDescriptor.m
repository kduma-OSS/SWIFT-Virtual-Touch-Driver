#import "VTDescriptor.h"

@interface VTTouchDescriptor ()
@property (readwrite) NSData *data;
@property (readwrite) NSDictionary<NSNumber *, NSNumber *> *inputReportLengths;
@end

@implementation VTTouchDescriptor

+ (nullable instancetype)touchDescriptorFromReportDescriptor:(NSData *)descriptor reason:(NSString **)reason {
    const uint8_t *bytes = descriptor.bytes;
    NSUInteger length = descriptor.length;

    NSUInteger depth = 0;
    NSUInteger topLevelStart = 0;       // where the items of the current top-level collection begin
    BOOL insideTouchScreen = NO;
    uint32_t usagePage = 0, usage = 0, reportSize = 0, reportCount = 0, reportID = 0;
    BOOL hasUsage = NO;
    NSMutableDictionary<NSNumber *, NSNumber *> *bits = [NSMutableDictionary dictionary];
    NSString *failure = @"The panel's descriptor has no touchscreen collection.";

    NSUInteger i = 0;
    while (i < length) {
        uint8_t prefix = bytes[i];
        if (prefix == 0xFE) {           // long item: not used by any touchscreen we know, skip it
            if (i + 1 >= length) break;
            i += 3 + bytes[i + 1];
            continue;
        }
        NSUInteger size = prefix & 0x03; if (size == 3) size = 4;
        uint8_t type = (prefix >> 2) & 0x03, tag = prefix >> 4;
        if (i + 1 + size > length) break;
        uint32_t value = 0;
        for (NSUInteger b = 0; b < size; b++) value |= (uint32_t)bytes[i + 1 + b] << (8 * b);
        NSUInteger next = i + 1 + size;

        if (type == 1) {                // global
            if (tag == 0) usagePage = value;
            else if (tag == 7) reportSize = value;
            else if (tag == 8) reportID = value;
            else if (tag == 9) reportCount = value;
            else if (tag == 10 || tag == 11) {
                failure = @"The panel's descriptor uses push/pop items, which are not supported.";
                break;
            }
        } else if (type == 2) {         // local
            if (tag == 0 && !hasUsage) { usage = value; hasUsage = YES; }
        } else if (type == 0) {         // main
            if (tag == 10) {            // collection
                if (depth == 0) {
                    insideTouchScreen = (value == 1 && usagePage == 0x0D && hasUsage && usage == 0x04);
                    if (insideTouchScreen && topLevelStart != 0) {
                        // Global items set by the collections before it would be lost by the cut.
                        failure = @"The touchscreen is not the first collection of the panel's descriptor; this layout is not supported yet.";
                        break;
                    }
                }
                depth++;
            } else if (tag == 12) {     // end collection
                if (depth == 0) break;
                depth--;
                if (depth == 0) {
                    if (insideTouchScreen) {
                        VTTouchDescriptor *result = [VTTouchDescriptor new];
                        result.data = [descriptor subdataWithRange:NSMakeRange(topLevelStart, next - topLevelStart)];
                        NSMutableDictionary *lengths = [NSMutableDictionary dictionary];
                        for (NSNumber *identifier in bits) {
                            NSUInteger byteCount = (bits[identifier].unsignedIntegerValue + 7) / 8;
                            lengths[identifier] = @(byteCount + (identifier.unsignedIntValue != 0 ? 1 : 0));
                        }
                        result.inputReportLengths = lengths;
                        if (lengths.count == 0) { failure = @"The touchscreen collection has no input reports."; break; }
                        return result;
                    }
                    topLevelStart = next;
                }
            } else if (tag == 8 && insideTouchScreen) {   // input
                bits[@(reportID)] = @(bits[@(reportID)].unsignedIntegerValue + (NSUInteger)reportSize * reportCount);
            }
            hasUsage = NO;
        }
        i = next;
    }
    if (reason) *reason = failure;
    return nil;
}

@end
