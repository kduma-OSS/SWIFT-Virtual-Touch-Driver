#import "VTDescriptor.h"

typedef struct { NSUInteger tipByte; uint8_t tipMask; NSUInteger identifierByte; } VTFingerSlot;

@interface VTTouchDescriptor ()
@property (readwrite) NSData *data;
@property (readwrite) NSDictionary<NSNumber *, NSNumber *> *inputReportLengths;
@end

@implementation VTTouchDescriptor {
    // Layout of the multi-touch input report, byte offsets counted from the start of the report
    // as the panel sends it (including the report ID byte).
    VTFingerSlot _slots[32];
    NSUInteger _slotCount;
    NSUInteger _contactCountByte;
    uint32_t _touchReportID;
    BOOL _layoutUnderstood;
}

- (NSUInteger)fingerSlotCount {
    return _layoutUnderstood ? _slotCount : 0;
}

- (NSString *)layoutDescription {
    if (!_layoutUnderstood) return @"finger layout not understood; reports are passed on unchanged";
    NSMutableString *text = [NSMutableString stringWithFormat:@"report %u: %lu finger slots, contact count at byte %lu; slots [tip byte/mask, id byte]:",
                             _touchReportID, (unsigned long)_slotCount, (unsigned long)_contactCountByte];
    for (NSUInteger i = 0; i < _slotCount; i++) {
        [text appendFormat:@" [%lu/%#x, %lu]", (unsigned long)_slots[i].tipByte, _slots[i].tipMask, (unsigned long)_slots[i].identifierByte];
    }
    return text;
}

- (void)tidyUnusedSlotsInReport:(uint8_t *)report length:(NSUInteger)length reportID:(uint32_t)reportID {
    if (!_layoutUnderstood || reportID != _touchReportID) return;
    if (_contactCountByte >= length) return;
    NSUInteger count = report[_contactCountByte];
    if (count == 0 || count > _slotCount) return;       // not a frame we understand: leave it alone

    BOOL inUse[256] = {NO};
    for (NSUInteger i = 0; i < count; i++) {
        if (_slots[i].identifierByte >= length) return;
        inUse[report[_slots[i].identifierByte]] = YES;
    }
    NSUInteger candidate = 0;
    for (NSUInteger i = count; i < _slotCount; i++) {
        VTFingerSlot slot = _slots[i];
        if (slot.tipByte >= length || slot.identifierByte >= length) return;
        if (report[slot.tipByte] & slot.tipMask) return;    // a touching finger beyond the count: do not guess
        while (candidate < 256 && inUse[candidate]) candidate++;
        if (candidate >= 256) return;
        report[slot.identifierByte] = (uint8_t)candidate++;
    }
}

+ (nullable instancetype)touchDescriptorFromReportDescriptor:(NSData *)descriptor reason:(NSString **)reason {
    const uint8_t *bytes = descriptor.bytes;
    NSUInteger length = descriptor.length;

    NSUInteger depth = 0;
    NSUInteger topLevelStart = 0;       // where the items of the current top-level collection begin
    BOOL insideTouchScreen = NO;
    uint32_t usagePage = 0, usage = 0, reportSize = 0, reportCount = 0, reportID = 0;
    BOOL hasUsage = NO;
    NSMutableDictionary<NSNumber *, NSNumber *> *bits = [NSMutableDictionary dictionary];
    // Finger layout: bit offsets within the report payload (after the report ID byte).
    VTFingerSlot slots[32]; NSUInteger slotCount = 0;
    NSInteger pendingTipBit = -1, contactCountBit = -1;
    uint32_t layoutReportID = 0; BOOL layoutValid = YES;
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
                        if (layoutValid && slotCount > 0 && contactCountBit >= 0 && contactCountBit % 8 == 0) {
                            NSUInteger header = layoutReportID != 0 ? 1 : 0;
                            for (NSUInteger s = 0; s < slotCount; s++) {
                                result->_slots[s] = slots[s];
                                result->_slots[s].tipByte += header;
                                result->_slots[s].identifierByte += header;
                            }
                            result->_slotCount = slotCount;
                            result->_contactCountByte = (NSUInteger)contactCountBit / 8 + header;
                            result->_touchReportID = layoutReportID;
                            result->_layoutUnderstood = YES;
                        }
                        return result;
                    }
                    topLevelStart = next;
                }
            } else if (tag == 8 && insideTouchScreen) {   // input
                NSUInteger offset = bits[@(reportID)].unsignedIntegerValue;
                BOOL isData = (value & 0x01) == 0;
                if (isData && usagePage == 0x0D && hasUsage && (usage == 0x42 || usage == 0x51 || usage == 0x54)) {
                    if (slotCount == 0 && pendingTipBit < 0 && contactCountBit < 0) layoutReportID = reportID;
                    if (reportID != layoutReportID || reportCount != 1) {
                        layoutValid = NO;
                    } else if (usage == 0x42) {                       // tip switch
                        if (reportSize == 1) pendingTipBit = (NSInteger)offset; else layoutValid = NO;
                    } else if (usage == 0x51) {                       // contact identifier
                        if (reportSize == 8 && offset % 8 == 0 && pendingTipBit >= 0 && slotCount < 32) {
                            slots[slotCount++] = (VTFingerSlot){ (NSUInteger)pendingTipBit / 8, (uint8_t)(1u << (pendingTipBit % 8)), offset / 8 };
                            pendingTipBit = -1;
                        } else {
                            layoutValid = NO;
                        }
                    } else {                                          // contact count
                        if (reportSize == 8 && contactCountBit < 0) contactCountBit = (NSInteger)offset; else layoutValid = NO;
                    }
                }
                bits[@(reportID)] = @(offset + (NSUInteger)reportSize * reportCount);
            }
            hasUsage = NO;
        }
        i = next;
    }
    if (reason) *reason = failure;
    return nil;
}

@end
