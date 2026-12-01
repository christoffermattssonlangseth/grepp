import Foundation

/// Writing a Codable value to UserDefaults without ever losing the last one
/// that saved.
///
/// `defaults.set(try? JSONEncoder().encode(x), forKey:)` reads as "save x",
/// but when the encode fails the `try?` hands `set` a nil, and a nil *removes*
/// the key: the queue, the draft or the outbox that was there is gone. Here a
/// failed encode leaves the stored value as it was and says so; only an
/// explicit nil clears it.
enum SafeDefaults {
    /// Store `value` under `key`, or remove the key when `value` is nil.
    /// False when the value couldn't be encoded — then nothing changed.
    @discardableResult
    static func store<T: Encodable>(_ value: T?, forKey key: String, in defaults: UserDefaults,
                                    encoder: JSONEncoder = JSONEncoder()) -> Bool {
        guard let value else {
            defaults.removeObject(forKey: key)
            return true
        }
        guard let data = try? encoder.encode(value) else {
            #if DEBUG
            print("SafeDefaults: couldn't encode \(T.self) for \(key); the saved value is kept")
            #endif
            return false
        }
        defaults.set(data, forKey: key)
        return true
    }

    static func load<T: Decodable>(_ type: T.Type, forKey key: String, in defaults: UserDefaults) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}
