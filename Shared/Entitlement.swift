import Foundation
import Security

struct Entitlement: Codable, Equatable {
    static let newTrialDays = 0
    static let legacyTrialDays = 30
    private static let day: TimeInterval = 86_400

    var firstOpen: Date
    var proStartedAt: Date?
    var trialReceiptAt: Date?
    var purchasedPro = false
    var latestSeen: Date?
    var trialDays: Int

    init(firstOpen: Date = .now, trialDays: Int = Entitlement.newTrialDays) {
        self.firstOpen = firstOpen
        self.trialDays = trialDays
    }

    enum CodingKeys: String, CodingKey {
        case firstOpen, proStartedAt, trialReceiptAt, purchasedPro, latestSeen, trialDays
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        firstOpen = try values.decode(Date.self, forKey: .firstOpen)
        proStartedAt = try values.decodeIfPresent(Date.self, forKey: .proStartedAt)
        trialReceiptAt = try values.decodeIfPresent(Date.self, forKey: .trialReceiptAt)
        purchasedPro = try values.decodeIfPresent(Bool.self, forKey: .purchasedPro) ?? false
        latestSeen = try values.decodeIfPresent(Date.self, forKey: .latestSeen)
        trialDays = try values.decodeIfPresent(Int.self, forKey: .trialDays) ?? Self.legacyTrialDays
    }

    var trialStart: Date {
        let local = proStartedAt ?? firstOpen
        return min(local, trialReceiptAt ?? local)
    }

    var trialEnd: Date { trialStart.addingTimeInterval(Double(trialDays) * Self.day) }

    func remainingDays(at now: Date) -> Int {
        let effective = max(now, latestSeen ?? now)
        guard trialDays > 0, effective >= trialStart, effective < trialEnd else { return 0 }
        return Int(ceil(trialEnd.timeIntervalSince(effective) / Self.day))
    }

    mutating func observe(_ now: Date, free: Bool) {
        let effective = max(latestSeen ?? now, now)
        latestSeen = effective
        if !free && trialDays > 0 && proStartedAt == nil { proStartedAt = effective }
    }

    func hasPro(at now: Date, free: Bool = Launch.isFree) -> Bool {
        free || purchasedPro || remainingDays(at: now) > 0
    }

    mutating func recordTrial(_ date: Date) {
        trialDays = Self.legacyTrialDays
        trialReceiptAt = min(trialReceiptAt ?? date, date)
    }
}

actor EntitlementVault {
    let service: String

    init(service: String) {
        self.service = service
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "entitlement-v1"]
    }

    func read() throws -> Entitlement? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw Issue.unreadable }
        return try JSONDecoder().decode(Entitlement.self, from: data)
    }

    func save(_ state: Entitlement) throws {
        let update: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(state)]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query.merging(update) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw Issue.writeFailed }
        } else if status != errSecSuccess { throw Issue.writeFailed }
    }

    func initialize(at now: Date, free: Bool, legacyWorkspace: Bool) throws -> (Entitlement, Bool) {
        let stored = try read()
        let days = legacyWorkspace ? Entitlement.legacyTrialDays : Entitlement.newTrialDays
        var state = stored ?? Entitlement(firstOpen: now, trialDays: days)
        state.observe(now, free: free)
        try save(state)
        return (state, stored == nil)
    }

    func update(at now: Date, free: Bool, edit: (inout Entitlement) -> Void = { _ in }) throws -> Entitlement {
        var state = try read() ?? Entitlement(firstOpen: now)
        state.observe(now, free: free)
        edit(&state)
        try save(state)
        return state
    }
}
