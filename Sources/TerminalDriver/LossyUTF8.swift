/// UTF-8 to text where every invalid or cut-short sequence becomes U+FFFD, so no input is silently lost.
enum LossyUTF8 {
    static func string(_ bytes: some Sequence<UInt8>) -> String {
        var scalars = String.UnicodeScalarView()
        var codec = UTF8()
        var iterator = bytes.makeIterator()
        while true {
            switch codec.decode(&iterator) {
            case .scalarValue(let scalar):
                scalars.append(scalar)
            case .error:
                scalars.append("\u{FFFD}")
            case .emptyInput:
                return String(scalars)
            }
        }
    }
}
