import StoreKit
import StoreKitTest
import XCTest

final class StoreTests: XCTestCase {
    func testVerifiedStoreKitTransactionsAndRestoredEntitlement() async throws {
        let configuration = try XCTUnwrap(Bundle(for: StoreTests.self).url(forResource: "PDFMerge", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: configuration)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions() }
        let paid = "com.hgsldswk.pdfmerge.pro"
        let products = try await Product.products(for: [paid])
        XCTAssertEqual(products.map(\.id), [paid])
        XCTAssertTrue(products.allSatisfy { $0.type == .nonConsumable })
        _ = try await session.buyProduct(identifier: paid, options: [])
        try await AppStore.sync()
        var restored = Entitlement(firstOpen: .now)
        var observed: Set<String> = []
        for await entry in StoreKit.Transaction.currentEntitlements {
            guard case .verified(let transaction) = entry, transaction.revocationDate == nil else { continue }
            observed.insert(transaction.productID)
            if transaction.productID == paid { restored.purchasedPro = true }
        }
        XCTAssertEqual(observed, [paid])
        XCTAssertEqual(restored.trialDays, 0)
        XCTAssertTrue(restored.hasPro(at: .now, free: false))
    }

    func testLegacyStoreKitReceiptPreservesOriginalWindow() async throws {
        let configuration = try XCTUnwrap(Bundle(for: StoreTests.self).url(forResource: "PDFMergeLegacy", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: configuration)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions() }
        let trial = "com.hgsldswk.pdfmerge.trial"
        _ = try await session.buyProduct(identifier: trial, options: [])
        try await AppStore.sync()
        let receipt = await StoreKit.Transaction.latest(for: trial)
        guard case .verified(let transaction)? = receipt else { XCTFail("Missing legacy receipt"); return }
        let date = transaction.originalPurchaseDate
        var restored = Entitlement(firstOpen: date.addingTimeInterval(86_400))
        restored.recordTrial(date)
        XCTAssertEqual(restored.trialReceiptAt, date)
        XCTAssertEqual(restored.remainingDays(at: date.addingTimeInterval(86_400)), 29)
        XCTAssertTrue(restored.hasPro(at: date.addingTimeInterval(86_400), free: false))
        XCTAssertFalse(restored.hasPro(at: restored.trialEnd, free: false))
    }
}
