import Foundation

// A failed refresh leaves the last confirmed status intact and observation running.
typealias SubscriptionUpdates = AsyncStream<Result<SubscriptionStatus, any Error>>

protocol PurchaseService: Sendable {
    func products() async throws -> [SubscriptionProduct]
    func purchase(_ plan: SubscriptionPlan) async throws -> PurchaseResult
    func restorePurchases() async throws -> SubscriptionStatus
    func currentStatus() async throws -> SubscriptionStatus

    /// One consumer per service. Cancel the consuming task when leaving the paywall.
    func statusUpdates() async throws -> SubscriptionUpdates
}

enum PurchaseError: LocalizedError {
    case operationInProgress
    case localStoreUnavailable(underlying: (any Error)?)
    case invalidCatalog
    case verificationFailed
    case entitlementMissing
    case purchaseFailed
    case restoreFailed

    var errorDescription: String? {
        switch self {
        case .operationInProgress:
            "Please wait for the current operation to finish."
        case .localStoreUnavailable:
            "Local StoreKit testing could not be verified. Run from Xcode with Products.storekit selected."
        case .invalidCatalog:
            "The subscription plans are unavailable. Please reload the paywall."
        case .verificationFailed:
            "The subscription could not be verified."
        case .entitlementMissing:
            "Premium access could not be confirmed. Try restoring your purchases."
        case .purchaseFailed:
            "The purchase could not be completed. Please try again."
        case .restoreFailed:
            "Purchases could not be restored. Please try again."
        }
    }
}
