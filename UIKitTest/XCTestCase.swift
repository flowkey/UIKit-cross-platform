open class XCTestCase {
    public required init() {}

    open func setUp() {}
    open func tearDown() {}
}

@MainActor private var failures: [String] = []

private func recordFailure(_ description: String, _ message: String, file: StaticString, line: UInt) {
    let failure = "\(file):\(line): \(description)" + (message.isEmpty ? "" : " - \(message)")
    onMain { failures.append(failure) }
}

public func XCTFail(_ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    recordFailure("failed", message, file: file, line: line)
}

public func XCTAssertTrue(
    _ expression: @autoclosure () -> Bool,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    if !expression() { recordFailure("XCTAssertTrue failed", message(), file: file, line: line) }
}

public func XCTAssertFalse(
    _ expression: @autoclosure () -> Bool,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    if expression() { recordFailure("XCTAssertFalse failed", message(), file: file, line: line) }
}

public func XCTAssertEqual<T: Equatable>(
    _ expression1: @autoclosure () -> T,
    _ expression2: @autoclosure () -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    let (value1, value2) = (expression1(), expression2())
    if value1 != value2 {
        recordFailure("XCTAssertEqual failed: (\"\(value1)\") is not equal to (\"\(value2)\")", message(), file: file, line: line)
    }
}

public func XCTAssertGreaterThan<T: Comparable>(
    _ expression1: @autoclosure () -> T,
    _ expression2: @autoclosure () -> T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    let (value1, value2) = (expression1(), expression2())
    if !(value1 > value2) {
        recordFailure("XCTAssertGreaterThan failed: (\"\(value1)\") is not greater than (\"\(value2)\")", message(), file: file, line: line)
    }
}

/// Runs one test with its own `XCTestCase` instance on the calling thread, which must not be the main thread.
/// Returns nil when it passes, otherwise its failures.
public func runSingleTest<T: XCTestCase>(
    _ suiteName: String,
    _ tests: [(String, (T) -> () throws -> Void)],
    named name: String
) -> String? {
    guard let test = tests.first(where: { $0.0 == name })?.1 else {
        return "unknown test '\(name)' in suite \(suiteName)"
    }

    onMain { failures = [] }
    let testCase = T()
    testCase.setUp()
    do { try test(testCase)() } catch { XCTFail("caught error: \"\(error)\"") }
    testCase.tearDown()
    return onMain { failures.isEmpty ? nil : failures.joined(separator: "; ") }
}
