import Foundation

/// Values as JSON APIs give them.
public enum JSONValue {
    /// A number given as a string («1.5») or as a number; nil when it's neither, or the string isn't one.
    public static func decimal(_ v: Any?) -> Decimal? { (v as? String).flatMap { Decimal(string: $0) } ?? (v as? NSNumber)?.decimalValue }
}
