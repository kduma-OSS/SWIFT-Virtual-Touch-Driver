import AppKit

// With arguments the app behaves as the original command-line experiment, so scripted tests
// keep working; without them it is a menu bar app.

func hexData(atPath path: String) -> Data? {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
    let hex = Array(text.filter(\.isHexDigit))
    guard hex.count % 2 == 0 else { return nil }
    return Data(stride(from: 0, to: hex.count, by: 2).map { UInt8(String(hex[$0...$0 + 1]), radix: 16)! })
}

/// Checks that the descriptor parser cuts the same bytes out of a panel's descriptor as the
/// hand-made descriptor that was verified on hardware.
/// With a third fixture, also checks the hand-shaped descriptor against the one verified on hardware.
func runSelfTest(full: String, expected: String, expectedHand: String? = nil) -> Int32 {
    guard let fullData = hexData(atPath: full), let expectedData = hexData(atPath: expected) else {
        print("self-test: cannot read the fixtures"); return 2
    }
    var reason: NSString?
    guard let touch = VTTouchDescriptor(fromReportDescriptor: fullData, reason: &reason) else {
        print("self-test FAILED: \(reason ?? "no reason")"); return 1
    }
    let lengths = touch.inputReportLengths.map { "\($0.key.intValue): \($0.value.intValue)" }.sorted()
    print("full \(fullData.count) bytes -> touchscreen \(touch.data.count) bytes, input reports [id: length] \(lengths)")
    print(touch.layoutDescription)
    // The report that froze a four-finger swipe: three fingers down (ids 3, 0, 1), slot 3 zeroed.
    var frozen = [UInt8](repeating: 0, count: 64)
    frozen[0] = 0x10
    for (slot, id) in [3, 0, 1].enumerated() { frozen[1 + slot * 6] = 1; frozen[2 + slot * 6] = UInt8(id) }
    frozen[61] = 3
    touch.tidyUnusedSlots(inReport: &frozen, length: 64, reportID: 0x10)
    let ids = (0..<10).map { frozen[2 + $0 * 6] }
    let tidyWorks = touch.fingerSlotCount == 10 && ids == [3, 0, 1, 2, 4, 5, 6, 7, 8, 9]
        && (3..<10).allSatisfy { frozen[1 + $0 * 6] == 0 } && frozen[61] == 3
    print("unused slots after tidying carry ids \(ids.dropFirst(3).map(String.init).joined(separator: ",")): \(tidyWorks ? "ok" : "WRONG")")
    guard tidyWorks else { return 1 }
    // Hand shape, one finger (id 0): down, then lifting. An extra contact (id 0xFA) joins it, in
    // range and never touching; on the lift both stay in range and leave it in the follow-up.
    guard let hand = touch.handShapedData else { print("self-test FAILED: no hand-shaped descriptor"); return 1 }
    var down = [UInt8](repeating: 0, count: 64), lifting = [UInt8](repeating: 0, count: 64), last = [UInt8](repeating: 0, count: 64)
    down[0] = 0x10; down[1] = 1; down[2] = 0; down[3] = 0x34; down[4] = 0x02; down[61] = 1
    let downNeedsFollowUp = touch.shapeHand(inReport: &down, followUp: &last, length: 64, reportID: 0x10)
    let downOK = !downNeedsFollowUp && down[1] == 7 && down[7] == 6 && down[8] == 0xFA && down[9] == 0x34 && down[10] == 0x02 && down[61] == 2
    lifting[0] = 0x10; lifting[1] = 0; lifting[2] = 0; lifting[3] = 0x50; lifting[61] = 1
    let liftNeedsFollowUp = touch.shapeHand(inReport: &lifting, followUp: &last, length: 64, reportID: 0x10)
    let liftOK = liftNeedsFollowUp && lifting[1] == 6 && lifting[7] == 6 && lifting[9] == 0x34 && lifting[61] == 2
        && last[1] == 4 && last[7] == 4 && last[8] == 0xFA && last[61] == 2
    // Two fingers (ids 0 and 1), then finger 0 lifts while finger 1 stays: only finger 0 leaves the
    // range, and no unused slot may carry an identifier that is in use.
    var two = [UInt8](repeating: 0, count: 64), one = [UInt8](repeating: 0, count: 64), oneAfter = [UInt8](repeating: 0, count: 64)
    two[0] = 0x10; two[1] = 1; two[2] = 0; two[7] = 1; two[8] = 1; two[61] = 2
    let twoNeedsFollowUp = touch.shapeHand(inReport: &two, followUp: &oneAfter, length: 64, reportID: 0x10)
    one[0] = 0x10; one[1] = 0; one[2] = 0; one[7] = 1; one[8] = 1; one[61] = 2
    let oneNeedsFollowUp = touch.shapeHand(inReport: &one, followUp: &oneAfter, length: 64, reportID: 0x10)
    touch.tidyUnusedSlots(inReport: &one, length: 64, reportID: 0x10)
    touch.tidyUnusedSlots(inReport: &oneAfter, length: 64, reportID: 0x10)
    let spareIDs = (3..<10).map { oneAfter[2 + $0 * 6] }
    let staggeredOK = !twoNeedsFollowUp && two[1] == 7 && two[7] == 7 && two[13] == 6 && two[14] == 0xFA && two[61] == 3
        && oneNeedsFollowUp && one[1] == 6 && one[7] == 7 && one[13] == 6 && one[61] == 3
        && oneAfter[1] == 4 && oneAfter[7] == 7 && oneAfter[13] == 6 && oneAfter[14] == 0xFA && oneAfter[61] == 3
        && spareIDs == [2, 3, 4, 5, 6, 7, 8] && (3..<10).allSatisfy { oneAfter[1 + $0 * 6] == 0 }
    // The last finger of that pair lifts: the extra contact leaves with it.
    var end = [UInt8](repeating: 0, count: 64), endAfter = [UInt8](repeating: 0, count: 64)
    end[0] = 0x10; end[1] = 0; end[2] = 1; end[61] = 1
    let endNeedsFollowUp = touch.shapeHand(inReport: &end, followUp: &endAfter, length: 64, reportID: 0x10)
    let endOK = endNeedsFollowUp && end[1] == 6 && end[7] == 6 && end[8] == 0xFA && endAfter[1] == 4 && endAfter[7] == 4 && endAfter[61] == 2
    print("hand shape: descriptor \(hand.count) bytes; finger down \(downOK ? "ok" : "WRONG"), lift \(liftOK ? "ok" : "WRONG"), one of two lifting \(staggeredOK ? "ok" : "WRONG"), last one lifting \(endOK ? "ok" : "WRONG")")
    guard downOK, liftOK, staggeredOK, endOK else { return 1 }
    if let expectedHand {
        guard let expectedHandData = hexData(atPath: expectedHand) else { print("self-test: cannot read the hand fixture"); return 2 }
        guard hand == expectedHandData else {
            print("self-test FAILED: hand-shaped descriptor differs from the verified \(expectedHandData.count)-byte one"); return 1
        }
        print("hand-shaped descriptor identical to the verified \(expectedHandData.count)-byte one")
    }
    // Where the fingers are, for the menu bar icon: two real reports of the panel. One finger at
    // (0x0DB4, 0x0B12) of 4095; then a second one arriving at (0x0D2D, 0x09A3); then a lift.
    func points(_ report: [UInt8]) -> [CGPoint]? {
        var found = [CGPoint](repeating: .zero, count: 10)
        let count = touch.touchingPoints(&found, capacity: 10, inReport: report, length: UInt(report.count), reportID: 0x10)
        return count == UInt(NSNotFound) ? nil : Array(found.prefix(Int(count)))
    }
    func near(_ point: CGPoint, _ x: Double, _ y: Double) -> Bool { abs(point.x - x) < 0.0005 && abs(point.y - y) < 0.0005 }
    var single = [UInt8](repeating: 0, count: 64)
    single[0] = 0x10; single[1] = 1; single[2] = 0; single[3] = 0xB4; single[4] = 0x0D; single[5] = 0x12; single[6] = 0x0B; single[61] = 1
    var pair = single
    pair[7] = 1; pair[8] = 1; pair[9] = 0x2D; pair[10] = 0x0D; pair[11] = 0xA3; pair[12] = 0x09; pair[61] = 2
    var lifted = single; lifted[1] = 0
    var empty = single; empty[61] = 0
    let singlePoints = points(single), pairPoints = points(pair)
    let positionsOK = touch.understandsPositions
        && singlePoints?.count == 1 && near(singlePoints![0], 3508.0 / 4095, 2834.0 / 4095)
        && pairPoints?.count == 2 && near(pairPoints![0], 3508.0 / 4095, 2834.0 / 4095) && near(pairPoints![1], 3373.0 / 4095, 2467.0 / 4095)
        && points(lifted)?.isEmpty == true && points(empty)?.isEmpty == true
    print("finger positions: \(positionsOK ? "ok" : "WRONG")")
    guard positionsOK else { return 1 }
    let same = touch.data == expectedData
    print(same ? "self-test passed: identical to the verified \(expectedData.count)-byte descriptor"
               : "self-test FAILED: differs from the verified \(expectedData.count)-byte descriptor")
    guard TouchDecision.selfTest(), SessionMarker.selfTest(), Placement.selfTest() else { return 1 }
    return same ? 0 : 1
}

/// Two copies would fight over the touchscreen, and each would show its own menu bar icon.
@MainActor
func quitIfAnotherCopyIsRunning() {
    guard let identifier = Bundle.main.bundleIdentifier,
          NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) else { return }
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    let alert = NSAlert()
    alert.messageText = String(localized: "Virtual Touch is already running")
    alert.informativeText = String(localized: "Quit the copy that is running from its menu bar icon, then open this one again.")
    application.activate(ignoringOtherApps: true)
    alert.runModal()
    exit(0)
}

let arguments = CommandLine.arguments
if arguments.count == 4 || arguments.count == 5, arguments[1] == "--selftest" {
    exit(runSelfTest(full: arguments[2], expected: arguments[3], expectedHand: arguments.count == 5 ? arguments[4] : nil))
} else if arguments.count >= 3, arguments[1] == "--snapshot" {
    exit(MainActor.assumeIsolated { writeSnapshots(to: arguments[2], options: Array(arguments.dropFirst(3))) })
} else if arguments.count >= 2, arguments[1] == "--exercise-menu" {
    exit(MainActor.assumeIsolated { exerciseMenuBar() })
} else if arguments.count > 1, !arguments[1].hasPrefix("-") {
    let argv = UnsafeMutableRawPointer(CommandLine.unsafeArgv)
        .assumingMemoryBound(to: UnsafePointer<CChar>.self)
    exit(VTLegacyMain(CommandLine.argc, argv))
} else {
    MainActor.assumeIsolated {
        quitIfAnotherCopyIsRunning()
        let application = NSApplication.shared
        let delegate = AppDelegate(model: ForwardingModel())
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
