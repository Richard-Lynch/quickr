import Foundation

/// A wire DTO that maps to a QuickrCore domain model. Mapping throws `ContractError` when the
/// payload decodes but breaks a contract the types can't express (a malformed UUID, an unknown
/// question type, a time that isn't `HH:MM`).
public protocol DomainConvertible: Sendable {
    associatedtype Domain: Sendable
    func toDomain() throws -> Domain
}

extension Array: DomainConvertible where Element: DomainConvertible {
    public func toDomain() throws -> [Element.Domain] { try map { try $0.toDomain() } }
}

/// A response body type, with how it is read from the raw bytes.
public protocol WireResponse: Decodable, DomainConvertible {
    static func decode(_ data: Data, using decoder: JSONDecoder) throws -> Self
}

extension WireResponse {
    public static func decode(_ data: Data, using decoder: JSONDecoder) throws -> Self {
        try decoder.decode(Self.self, from: data)
    }
}

extension Array: WireResponse where Element: Decodable & DomainConvertible {}

/// The body of a request that has none, and the response of a 204.
public struct EmptyBody: Codable, Sendable, Hashable, WireResponse {
    public init() {}

    public init(from decoder: any Decoder) throws {}

    public func encode(to encoder: any Encoder) throws {}

    /// A 204 has no body; the fixtures record it as `null`.
    public static func decode(_ data: Data, using decoder: JSONDecoder) throws -> EmptyBody {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.isEmpty || text == "null" else {
            throw ContractError.invalid("expected an empty body, got \(data.count) bytes")
        }
        return EmptyBody()
    }

    public func toDomain() -> EmptyBody { self }
}

/// A CSV download (`exportEntriesCsv`). Not JSON, so it has no fixture.
public struct CSVBody: Sendable, Hashable, WireResponse {
    public var data: Data

    public init(data: Data) { self.data = data }

    public init(from decoder: any Decoder) throws {
        throw ContractError.invalid("CSV bodies are not JSON")
    }

    public static func decode(_ data: Data, using decoder: JSONDecoder) throws -> CSVBody { CSVBody(data: data) }

    public func toDomain() -> Data { data }
}

/// A DTO that decoded but can't be mapped to the domain.
public enum ContractError: Error, Sendable, Hashable, CustomStringConvertible {
    case invalid(String)

    public var description: String {
        switch self {
        case .invalid(let message): "contract violation: \(message)"
        }
    }
}

extension UUID {
    /// Lowercase canonical form, as the server writes ids and as notification identifiers require.
    public var wireString: String { uuidString.lowercased() }

    /// Parses a wire id, or throws `ContractError`.
    public static func wire(_ text: String, _ field: String) throws -> UUID {
        guard let uuid = UUID(uuidString: text) else { throw ContractError.invalid("\(field) is not a UUID: \(text)") }
        return uuid
    }
}

/// A PATCH field with three states: leave unchanged (key absent), clear (`null`), or set.
public enum Nullable<Value: Sendable & Hashable>: Sendable, Hashable {
    case absent
    case null
    case value(Value)
}

extension KeyedEncodingContainer {
    mutating func encode<Value: Encodable>(_ field: Nullable<Value>, forKey key: Key) throws {
        switch field {
        case .absent: break
        case .null: try encodeNil(forKey: key)
        case .value(let value): try encode(value, forKey: key)
        }
    }
}

extension KeyedDecodingContainer {
    func decodeNullable<Value: Decodable>(_ type: Value.Type, forKey key: Key) throws -> Nullable<Value> {
        guard contains(key) else { return .absent }
        if try decodeNil(forKey: key) { return .null }
        return .value(try decode(type, forKey: key))
    }
}

/// A response field that is **required but nullable** in `openapi.json`: decoding accepts `null`
/// but fails when the key is missing, and encoding writes an explicit `null`. Plain optionals
/// (`decodeIfPresent`) are for request fields, which may be omitted.
@propertyWrapper
public struct RequiredKey<Value: Codable & Sendable & Hashable>: Codable, Sendable, Hashable {
    public var wrappedValue: Value?

    public init(wrappedValue: Value?) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        wrappedValue = container.decodeNil() ? nil : try container.decode(Value.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        if let wrappedValue { try container.encode(wrappedValue) } else { try container.encodeNil() }
    }
}

/// The value a response field added at a later API level reads as when an older server leaves it
/// out (docs/specs/run-epic.md §1.9: the app ships before the server).
public protocol WireDefault {
    static var wireDefault: Self { get }
}

extension Bool: WireDefault {
    public static var wireDefault: Bool { false }
}

extension Int: WireDefault {
    public static var wireDefault: Int { 0 }
}

/// A response field **added at a later API level** (run-epic.md §1.1): required in today's
/// `openapi.json`, but an older server's response has no such key, and that must still decode.
/// Missing reads as the type's `wireDefault`; present, it decodes as usual (a wrong type still
/// fails). Encoding always writes it. For an added nullable field use a plain optional.
@propertyWrapper
public struct AddedKey<Value: Codable & Sendable & Hashable & WireDefault>: Codable, Sendable, Hashable {
    public var wrappedValue: Value

    public init(wrappedValue: Value) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: any Decoder) throws {
        wrappedValue = try decoder.singleValueContainer().decode(Value.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

extension KeyedDecodingContainer {
    /// Synthesised `Decodable` conformances call this for an `@AddedKey` property: a missing key is
    /// the default, not an error.
    public func decode<T>(_ type: AddedKey<T>.Type, forKey key: Key) throws -> AddedKey<T> {
        contains(key) ? try AddedKey(wrappedValue: decode(T.self, forKey: key)) : AddedKey(wrappedValue: .wireDefault)
    }
}
