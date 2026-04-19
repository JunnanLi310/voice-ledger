import Foundation

/// Shared JSON coders aligned with the Mac `ledger-server` wire format
/// (snake_case fields).
public extension JSONDecoder {
    static let ledger: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()
}

public extension JSONEncoder {
    static let ledger: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        return e
    }()
}
