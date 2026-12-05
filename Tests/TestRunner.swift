import Foundation

// Minimal assertion runner: the CLT-only toolchain has no XCTest / swift-testing entry point.
nonisolated(unsafe) var __failures = 0
nonisolated(unsafe) var __checks = 0
nonisolated(unsafe) var __currentSuite = ""

func suite(_ name: String, _ body: () throws -> Void) {
    __currentSuite = name
    print("== \(name)")
    do { try body() } catch {
        __failures += 1
        print("  FAIL [\(name)] threw \(error)")
    }
}

func check(_ cond: Bool, _ msg: String, file: String = #file, line: Int = #line) {
    __checks += 1
    if cond { print("  ok   \(msg)") }
    else { __failures += 1; print("  FAIL \(msg)  (\((file as NSString).lastPathComponent):\(line))") }
}

func checkEq<T: Equatable>(_ a: T, _ b: T, _ msg: String, file: String = #file, line: Int = #line) {
    __checks += 1
    if a == b { print("  ok   \(msg)") }
    else { __failures += 1; print("  FAIL \(msg): got \(String(describing: a)) expected \(String(describing: b))  (\((file as NSString).lastPathComponent):\(line))") }
}

func finish() -> Never {
    print(__failures == 0 ? "ALL PASSED (\(__checks) checks)" : "\(__failures) FAILED of \(__checks) checks")
    exit(__failures == 0 ? 0 : 1)
}
