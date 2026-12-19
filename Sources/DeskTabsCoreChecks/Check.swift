import Foundation

nonisolated(unsafe) var passed = 0
nonisolated(unsafe) var failed = 0

func check(_ condition: @autoclosure () -> Bool, _ label: String, file: String = #fileID, line: Int = #line) {
    if condition() { passed += 1 } else { failed += 1; print("FAIL \(file):\(line) \(label)") }
}

func checkEqual<T: Equatable>(_ a: T, _ b: T, _ label: String, file: String = #fileID, line: Int = #line) {
    if a == b { passed += 1 } else { failed += 1; print("FAIL \(file):\(line) \(label): \(a) != \(b)") }
}
