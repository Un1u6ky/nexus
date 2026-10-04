import Foundation

struct TestFailure: Error, CustomStringConvertible {
    var description: String
}

func expect(
    _ condition: @autoclosure () -> Bool,
    _ message: String = "expectation failed",
    file: StaticString = #fileID,
    line: UInt = #line
) throws {
    if !condition() {
        throw TestFailure(description: "\(file):\(line) \(message)")
    }
}

func expectEqual<T: Equatable>(
    _ actual: T,
    _ expected: T,
    file: StaticString = #fileID,
    line: UInt = #line
) throws {
    if actual != expected {
        throw TestFailure(description: "\(file):\(line) \(actual) != \(expected)")
    }
}

func expectThrows(
    _ body: () throws -> some Any,
    file: StaticString = #fileID,
    line: UInt = #line
) throws {
    do {
        _ = try body()
    } catch is TestFailure {
        throw TestFailure(description: "\(file):\(line) expected an error")
    } catch {
        return
    }
    throw TestFailure(description: "\(file):\(line) expected an error")
}

func expectThrows<E: Error & Equatable>(
    _ expected: E,
    _ body: () throws -> some Any,
    file: StaticString = #fileID,
    line: UInt = #line
) throws {
    do {
        _ = try body()
    } catch let error as E {
        if error != expected {
            throw TestFailure(description: "\(file):\(line) \(error) != \(expected)")
        }
        return
    } catch is TestFailure {
        throw TestFailure(description: "\(file):\(line) expected \(expected)")
    } catch {
        throw TestFailure(description: "\(file):\(line) \(error) != \(expected)")
    }
    throw TestFailure(description: "\(file):\(line) expected \(expected)")
}
