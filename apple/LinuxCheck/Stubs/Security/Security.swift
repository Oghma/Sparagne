import Foundation

// The Keychain calls the app makes, over a dictionary in memory. The Core
// Foundation names are Swift types, so the casts in the app compile.

public typealias OSStatus = Int32
public typealias CFTypeRef = Any
public typealias CFDictionary = [String: Any]

public let errSecSuccess: OSStatus = 0
public let errSecItemNotFound: OSStatus = -25300
public let errSecInteractionNotAllowed: OSStatus = -25308

public let kSecClass = "class"
public let kSecClassGenericPassword = "genp"
public let kSecAttrService = "svce"
public let kSecAttrAccount = "acct"
public let kSecAttrLabel = "labl"
public let kSecAttrAccessible = "pdmn"
public let kSecAttrAccessibleAfterFirstUnlock = "ck"
public let kSecUseDataProtectionKeychain = "nleg"
public let kSecValueData = "v_Data"
public let kSecReturnData = "r_Data"
public let kSecMatchLimit = "m_Limit"
public let kSecMatchLimitOne = "m_LimitOne"

private final class Items: @unchecked Sendable {
    static let shared = Items()
    private let lock = NSLock()
    private var data: [[String]: Data] = [:]

    func with<T>(_ query: CFDictionary, _ body: (inout Data?) -> T) -> T {
        let key = [kSecAttrService, kSecAttrAccount].map { query[$0] as? String ?? "" }
        return lock.withLock { body(&data[key]) }
    }
}

public func SecCopyErrorMessageString(_ status: OSStatus, _ reserved: UnsafeMutableRawPointer?) -> String? {
    "OSStatus \(status)"
}

public func SecItemCopyMatching(_ query: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
    guard let found = Items.shared.with(query, { $0 }) else { return errSecItemNotFound }
    result?.pointee = found
    return errSecSuccess
}

public func SecItemUpdate(_ query: CFDictionary, _ attributes: CFDictionary) -> OSStatus {
    let value = attributes[kSecValueData] as? Data
    return Items.shared.with(query) { item in
        guard item != nil else { return errSecItemNotFound }
        item = value ?? item
        return errSecSuccess
    }
}

public func SecItemAdd(_ attributes: CFDictionary, _ result: UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus {
    let value = attributes[kSecValueData] as? Data
    Items.shared.with(attributes) { $0 = value ?? Data() }
    return errSecSuccess
}

public func SecItemDelete(_ query: CFDictionary) -> OSStatus {
    Items.shared.with(query) { item in
        defer { item = nil }
        return item == nil ? errSecItemNotFound : errSecSuccess
    }
}
