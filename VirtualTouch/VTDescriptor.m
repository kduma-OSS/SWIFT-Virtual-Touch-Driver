#import "VTDescriptor.h"

typedef struct { NSUInteger tipByte; uint8_t tipMask; NSUInteger identifierByte; } VTFingerSlot;
// Where one coordinate of a finger sits: a little-endian value of `bits` bits at a whole byte.
typedef struct { BOOL known; NSUInteger byte; uint32_t bits; int32_t minimum, maximum; } VTAxis;
typedef struct { VTAxis x, y; } VTFingerPosition;

static int32_t SignedItemValue(uint32_t value, NSUInteger size) {
    if (size == 1) return (int8_t)value;
    if (size == 2) return (int16_t)value;
    return (int32_t)value;
}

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
    // Where each slot's position sits; only for showing touches, never for what is passed on.
    VTFingerPosition _positions[32];
    BOOL _positionsUnderstood;
    // Hand shape: the extra contact that stays in range while fingers are down.
    BOOL _hoverActive;
    uint8_t _hoverSlot[64];
}

- (NSUInteger)fingerSlotCount {
    return _layoutUnderstood ? _slotCount : 0;
}

- (BOOL)understandsPositions {
    return _layoutUnderstood && _positionsUnderstood;
}

static BOOL ReadAxis(VTAxis axis, const uint8_t *report, NSUInteger length, CGFloat *result) {
    if (axis.byte + 1 >= length) return NO;
    uint32_t raw = (uint32_t)report[axis.byte] | ((uint32_t)report[axis.byte + 1] << 8);
    if (axis.bits < 16) raw &= (1u << axis.bits) - 1;
    CGFloat value = ((CGFloat)raw - axis.minimum) / (CGFloat)(axis.maximum - axis.minimum);
    *result = MIN(MAX(value, 0), 1);
    return YES;
}

- (NSUInteger)touchingPoints:(CGPoint *)points capacity:(NSUInteger)capacity
                    inReport:(const uint8_t *)report length:(NSUInteger)length reportID:(uint32_t)reportID {
    if (!self.understandsPositions || reportID != _touchReportID || _contactCountByte >= length) return NSNotFound;
    NSUInteger count = report[_contactCountByte];
    if (count == 0) return 0;                                     // some panels end a touch this way
    if (count > _slotCount) return NSNotFound;                    // not a frame we understand
    NSUInteger written = 0;
    for (NSUInteger i = 0; i < count && written < capacity; i++) {
        if (_slots[i].tipByte >= length) return NSNotFound;
        if (!(report[_slots[i].tipByte] & _slots[i].tipMask)) continue;       // lifting
        CGFloat x, y;
        if (!ReadAxis(_positions[i].x, report, length, &x) || !ReadAxis(_positions[i].y, report, length, &y)) return NSNotFound;
        points[written++] = CGPointMake(x, y);
    }
    return written;
}

- (NSString *)layoutDescription {
    if (!_layoutUnderstood) return NSLocalizedString(@"finger layout not understood; reports are passed on unchanged", nil);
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

- (nullable NSData *)handShapedData {
    const uint8_t *bytes = self.data.bytes;
    NSUInteger length = self.data.length;
    NSMutableData *output = [NSMutableData dataWithCapacity:length + 128];
    uint32_t usagePage = 0, reportSize = 0, reportCount = 0, firstUsage = 0, usageCount = 0;
    NSInteger countItem = -1;       // where the latest one-byte Report Count item sits in `output`
    NSInteger tipInputEnd = -1;     // set while the padding after a tip switch still owes two bits
    NSUInteger fingers = 0;

    NSUInteger i = 0;
    while (i < length) {
        uint8_t prefix = bytes[i];
        if (prefix == 0xFE) return nil;
        NSUInteger size = prefix & 0x03; if (size == 3) size = 4;
        uint8_t type = (prefix >> 2) & 0x03, tag = prefix >> 4;
        if (i + 1 + size > length) return nil;
        uint32_t value = 0;
        for (NSUInteger b = 0; b < size; b++) value |= (uint32_t)bytes[i + 1 + b] << (8 * b);
        NSUInteger itemStart = output.length;
        [output appendBytes:bytes + i length:1 + size];

        if (type == 1) {
            if (tag == 0) usagePage = value;
            else if (tag == 7) reportSize = value;
            else if (tag == 9) { reportCount = value; countItem = size == 1 ? (NSInteger)itemStart : -1; }
        } else if (type == 2) {
            if (tag == 0 && usageCount++ == 0) firstUsage = value;
        } else if (type == 0) {
            if (tag == 8) {
                BOOL isData = (value & 0x01) == 0;
                if (isData && usageCount == 1 && usagePage == 0x0D && firstUsage == 0x42) {
                    if (reportSize != 1 || reportCount != 1 || tipInputEnd >= 0) return nil;
                    // Usage (In Range), Input (Data,Var,Abs), Usage (Confidence), Input (Data,Var,Abs)
                    const uint8_t added[] = { 0x09, 0x32, 0x81, 0x02, 0x09, 0x47, 0x81, 0x02 };
                    [output appendBytes:added length:sizeof(added)];
                    tipInputEnd = (NSInteger)output.length;
                    fingers++;
                } else if (tipInputEnd >= 0) {
                    // The item after a tip switch must be its padding; it gives up the two bits.
                    if (isData || reportSize != 1 || reportCount < 3 || reportCount > 255 || countItem < tipInputEnd) return nil;
                    ((uint8_t *)output.mutableBytes)[countItem + 1] = (uint8_t)(reportCount - 2);
                    reportCount -= 2;
                    tipInputEnd = -1;
                }
            }
            usageCount = 0;
        }
        i += 1 + size;
    }
    if (tipInputEnd >= 0 || fingers == 0) return nil;

    // The variant must describe reports of exactly the same lengths and finger layout.
    VTTouchDescriptor *check = [VTTouchDescriptor touchDescriptorFromReportDescriptor:output reason:NULL];
    if (!check || ![check.inputReportLengths isEqual:self.inputReportLengths]) return nil;
    if (!_layoutUnderstood || fingers != _slotCount || ![check.layoutDescription isEqualToString:self.layoutDescription]) return nil;
    return output;
}

- (BOOL)shapeHandInReport:(uint8_t *)report followUp:(uint8_t *)followUp
                   length:(NSUInteger)length reportID:(uint32_t)reportID {
    if (!_layoutUnderstood || reportID != _touchReportID || _contactCountByte >= length || _slotCount < 2) return NO;
    NSUInteger count = report[_contactCountByte];
    if (count == 0 || count > _slotCount) return NO;
    // Finger slots are laid out one after another, each `stride` bytes long.
    NSUInteger stride = _slots[1].tipByte - _slots[0].tipByte;
    if (stride == 0 || stride > sizeof(_hoverSlot)) return NO;
    for (NSUInteger i = 0; i < _slotCount; i++) {
        VTFingerSlot slot = _slots[i];
        if (slot.tipByte != _slots[0].tipByte + i * stride || slot.tipMask != _slots[0].tipMask || slot.tipMask > 0x20) return NO;
        if (slot.identifierByte < slot.tipByte || slot.identifierByte >= slot.tipByte + stride) return NO;
        if (slot.tipByte + stride > length || slot.tipByte + stride > _contactCountByte) return NO;
    }
    const uint8_t tip = _slots[0].tipMask, inRange = (uint8_t)(tip << 1), confidence = (uint8_t)(tip << 2);
    const uint8_t hoverIdentifier = 0xFA;       // an identifier no panel seen so far uses for a finger

    BOOL anyTouching = NO, anyLifting = NO, identifierTaken = NO;
    for (NSUInteger i = 0; i < count; i++) {
        uint8_t *flags = &report[_slots[i].tipByte];
        if (*flags & tip) anyTouching = YES; else anyLifting = YES;
        *flags |= inRange | confidence;
        if (report[_slots[i].identifierByte] == hoverIdentifier) identifierTaken = YES;
    }

    // The extra contact: where the first finger came down, in range, a finger, never touching.
    NSInteger hoverIndex = -1;
    if (!identifierTaken && count < _slotCount && (_hoverActive || anyTouching)) {
        if (!_hoverActive) {
            memcpy(_hoverSlot, &report[_slots[0].tipByte], stride);
            _hoverActive = YES;
        }
        hoverIndex = (NSInteger)count;
        VTFingerSlot slot = _slots[count];
        memcpy(&report[slot.tipByte], _hoverSlot, stride);
        report[slot.tipByte] = (uint8_t)((report[slot.tipByte] & ~tip) | inRange | confidence);
        report[slot.identifierByte] = hoverIdentifier;
        report[_contactCountByte] = (uint8_t)(count + 1);
    }

    if (!anyLifting) return NO;
    memcpy(followUp, report, length);
    for (NSUInteger i = 0; i < count; i++) {
        if (!(report[_slots[i].tipByte] & tip)) followUp[_slots[i].tipByte] &= (uint8_t)~inRange;
    }
    if (!anyTouching) {                          // the last finger left: the extra contact leaves too
        if (hoverIndex >= 0) followUp[_slots[hoverIndex].tipByte] &= (uint8_t)~inRange;
        _hoverActive = NO;
    }
    return YES;
}

+ (nullable instancetype)touchDescriptorFromReportDescriptor:(NSData *)descriptor reason:(NSString **)reason {
    const uint8_t *bytes = descriptor.bytes;
    NSUInteger length = descriptor.length;

    NSUInteger depth = 0;
    NSUInteger topLevelStart = 0;       // where the items of the current top-level collection begin
    BOOL insideTouchScreen = NO;
    uint32_t usagePage = 0, usage = 0, reportSize = 0, reportCount = 0, reportID = 0;
    int32_t logicalMinimum = 0, logicalMaximum = 0; uint32_t rawLogicalMaximum = 0;
    VTFingerPosition positions[32]; memset(positions, 0, sizeof(positions));
    BOOL hasUsage = NO;
    NSMutableDictionary<NSNumber *, NSNumber *> *bits = [NSMutableDictionary dictionary];
    // Finger layout: bit offsets within the report payload (after the report ID byte).
    VTFingerSlot slots[32]; NSUInteger slotCount = 0;
    NSInteger pendingTipBit = -1, contactCountBit = -1;
    uint32_t layoutReportID = 0; BOOL layoutValid = YES;
    NSString *failure = NSLocalizedString(@"The panel's descriptor has no touchscreen collection.", nil);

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
            else if (tag == 1) logicalMinimum = SignedItemValue(value, size);
            else if (tag == 2) { logicalMaximum = SignedItemValue(value, size); rawLogicalMaximum = value; }
            else if (tag == 7) reportSize = value;
            else if (tag == 8) reportID = value;
            else if (tag == 9) reportCount = value;
            else if (tag == 10 || tag == 11) {
                failure = NSLocalizedString(@"The panel's descriptor uses push/pop items, which are not supported.", nil);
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
                        failure = NSLocalizedString(@"The touchscreen is not the first collection of the panel's descriptor; this layout is not supported yet.", nil);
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
                        if (lengths.count == 0) { failure = NSLocalizedString(@"The touchscreen collection has no input reports.", nil); break; }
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
                            BOOL everyPositionKnown = YES;
                            for (NSUInteger s = 0; s < slotCount; s++) {
                                result->_positions[s] = positions[s];
                                result->_positions[s].x.byte += header;
                                result->_positions[s].y.byte += header;
                                if (!positions[s].x.known || !positions[s].y.known) everyPositionKnown = NO;
                            }
                            result->_positionsUnderstood = everyPositionKnown;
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
                // A finger's position follows its identifier. Anything else leaves the position
                // unknown, which only costs the picture of the touch: it is never passed on.
                if (isData && usagePage == 0x01 && hasUsage && (usage == 0x30 || usage == 0x31)
                    && slotCount > 0 && pendingTipBit < 0 && reportID == layoutReportID) {
                    VTAxis *axis = usage == 0x30 ? &positions[slotCount - 1].x : &positions[slotCount - 1].y;
                    // A maximum such as FF FF reads as -1 when taken as signed; it is meant unsigned.
                    int32_t maximum = logicalMaximum > logicalMinimum ? logicalMaximum : (int32_t)rawLogicalMaximum;
                    if (!axis->known && reportCount == 1 && reportSize > 8 && reportSize <= 16 && offset % 8 == 0
                        && logicalMinimum >= 0 && maximum > logicalMinimum) {
                        *axis = (VTAxis){ YES, offset / 8, reportSize, logicalMinimum, maximum };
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
