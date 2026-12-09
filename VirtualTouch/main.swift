import Foundation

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
func runSelfTest(full: String, expected: String) -> Int32 {
    guard let fullData = hexData(atPath: full), let expectedData = hexData(atPath: expected) else {
        print("self-test: cannot read the fixtures"); return 2
    }
    var reason: NSString?
    guard let touch = VTTouchDescriptor(fromReportDescriptor: fullData, reason: &reason) else {
        print("self-test FAILED: \(reason ?? "no reason")"); return 1
    }
    let lengths = touch.inputReportLengths.map { "\($0.key.intValue): \($0.value.intValue)" }.sorted()
    print("full \(fullData.count) bytes -> touchscreen \(touch.data.count) bytes, input reports [id: length] \(lengths)")
    let same = touch.data == expectedData
    print(same ? "self-test passed: identical to the verified \(expectedData.count)-byte descriptor"
               : "self-test FAILED: differs from the verified \(expectedData.count)-byte descriptor")
    return same ? 0 : 1
}

let arguments = CommandLine.arguments
if arguments.count == 4, arguments[1] == "--selftest" {
    exit(runSelfTest(full: arguments[2], expected: arguments[3]))
} else if arguments.count > 1, !arguments[1].hasPrefix("-") {
    let argv = UnsafeMutableRawPointer(CommandLine.unsafeArgv)
        .assumingMemoryBound(to: UnsafePointer<CChar>.self)
    exit(VTLegacyMain(CommandLine.argc, argv))
} else {
    VirtualTouchApp.main()
}
