/// An emulator's serialized state ABI, independent of its build and signing identity.
public struct CoreStateFormat: RawRepresentable, Codable, Hashable, Sendable {
    public static let mgba = CoreStateFormat(rawValue: "mgba-0756cfb/v1")
    public static let melonDS = CoreStateFormat(rawValue: "melonds-16f127d/v1")
    public static let azahar = CoreStateFormat(rawValue: "azahar-2127.1.1/v1")

    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
