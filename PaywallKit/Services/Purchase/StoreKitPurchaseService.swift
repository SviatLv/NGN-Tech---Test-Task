import Foundation
import StoreKit

actor StoreKitPurchaseService: PurchaseService {
    private var catalog: [SubscriptionPlan: Product] = [:]
    private var isLoadingProducts = false
    private var operationInProgress = false
    private var observer: SubscriptionUpdates.Continuation?
    private var observationID = UUID()

    deinit {
        observer?.finish()
    }

    func products() async throws -> [SubscriptionProduct] {
        try Task.checkCancellation()
        guard !isLoadingProducts else { throw PurchaseError.operationInProgress }
        isLoadingProducts = true
        defer { isLoadingProducts = false }

        try await requireLocalStore()
        let plans = SubscriptionPlan.allCases
        let products = try await Product.products(for: plans.map(\.rawValue))
        try Task.checkCancellation()

        guard products.count == plans.count,
              Set(products.compactMap { $0.subscription?.subscriptionGroupID }).count == 1 else {
            throw PurchaseError.invalidCatalog
        }

        var loaded: [SubscriptionPlan: Product] = [:]
        var subscriptions: [SubscriptionProduct] = []
        for plan in plans {
            guard let product = products.first(where: { $0.id == plan.rawValue }),
                  product.type == .autoRenewable, let info = product.subscription,
                  info.subscriptionPeriod.value == 1,
                  info.subscriptionPeriod.unit == (plan == .monthly ? .month : .year) else {
                throw PurchaseError.invalidCatalog
            }

            let offer = await introductoryOffer(for: info)
            try Task.checkCancellation()
            loaded[plan] = product
            subscriptions.append(SubscriptionProduct(
                plan: plan,
                price: product.price,
                displayPrice: product.displayPrice,
                priceFormat: product.priceFormatStyle,
                introductoryOffer: offer
            ))
        }
        catalog = loaded
        return subscriptions
    }

    func purchase(_ plan: SubscriptionPlan) async throws -> PurchaseResult {
        try Task.checkCancellation()
        guard !operationInProgress else { throw PurchaseError.operationInProgress }
        guard let product = catalog[plan] else { throw PurchaseError.invalidCatalog }
        operationInProgress = true
        defer { operationInProgress = false }
        try await requireLocalStore()

        let result: Product.PurchaseResult
        do {
            result = try await product.purchase()
        } catch StoreKitError.userCancelled {
            return .userCancelled
        }

        switch result {
        case .success(let verification):
            guard case .verified(let transaction) = verification,
                  transaction.environment == .xcode,
                  transaction.productID == plan.rawValue,
                  transaction.productType == .autoRenewable else {
                throw PurchaseError.verificationFailed
            }
            guard try await process(transaction, for: plan, notifying: observer) else {
                throw PurchaseError.entitlementMissing
            }
            return .success
        case .pending:
            return .pending
        case .userCancelled:
            return .userCancelled
        @unknown default:
            throw PurchaseError.purchaseFailed
        }
    }

    func restorePurchases() async throws -> SubscriptionStatus {
        try Task.checkCancellation()
        guard !operationInProgress else { throw PurchaseError.operationInProgress }
        operationInProgress = true
        defer { operationInProgress = false }

        try await requireLocalStore()
        try await AppStore.sync()
        return try await readEntitlement().status
    }

    func currentStatus() async throws -> SubscriptionStatus {
        try await requireLocalStore()
        return try await readEntitlement().status
    }

    func statusUpdates() async throws -> SubscriptionUpdates {
        try Task.checkCancellation()
        let id = UUID()
        observationID = id
        observer?.finish()
        observer = nil
        try await requireLocalStore()
        guard observationID == id else { throw CancellationError() }

        let (stream, continuation) = SubscriptionUpdates.makeStream()
        observer = continuation
        let listener = Task { [weak self] in
            for await update in Transaction.updates {
                guard !Task.isCancelled, let self else { break }
                await self.processUpdate(update, observationID: id)
            }
            await self?.clearObserver(id)
        }
        continuation.onTermination = { _ in
            listener.cancel()
        }
        return stream
    }

    private func clearObserver(_ id: UUID) {
        guard observationID == id else { return }
        observer?.finish()
        observer = nil
    }

    private func processUpdate(_ update: VerificationResult<Transaction>, observationID id: UUID) async {
        guard observationID == id, let observer, !Task.isCancelled else { return }
        do {
            switch update {
            case .unverified(let transaction, _):
                if SubscriptionPlan(rawValue: transaction.productID) != nil {
                    throw PurchaseError.verificationFailed
                }
            case .verified(let transaction):
                guard transaction.environment == .xcode,
                      transaction.productType == .autoRenewable,
                      let plan = SubscriptionPlan(rawValue: transaction.productID) else { return }
                _ = try await process(transaction, for: plan, notifying: observer)
            }
        } catch {
            if !Task.isCancelled { observer.yield(.failure(error)) }
        }
    }

    // A renewal has a new ID. An older entitlement in the same chain must not
    // confirm a new purchase, and a later plan change must not count as its success.
    private func process(
        _ transaction: Transaction,
        for plan: SubscriptionPlan,
        notifying observer: SubscriptionUpdates.Continuation?
    ) async throws -> Bool {
        let (status, current) = try await readEntitlement()
        try Task.checkCancellation()
        let currentOrRenewed = current.map {
            $0.id == transaction.id ||
                ($0.originalID == transaction.originalID && $0.purchaseDate > transaction.purchaseDate)
        } ?? false
        let withdrawn = transaction.isUpgraded || transaction.revocationDate != nil
        let delivered = currentOrRenewed && status == .active(plan) && !withdrawn
        let replaced = current.map {
            $0.subscriptionGroupID != nil && $0.subscriptionGroupID == transaction.subscriptionGroupID
                && $0.purchaseDate > transaction.purchaseDate
        } ?? false

        // Expiration only determines whether an old delivery can be closed.
        // Access comes from currentEntitlements, including any billing grace period.
        let expired = transaction.expirationDate.map { $0 <= Date() } ?? false
        guard delivered || replaced || expired || withdrawn else {
            throw PurchaseError.entitlementMissing
        }

        observer?.yield(.success(status))
        await transaction.finish()
        return delivered
    }

    private func readEntitlement() async throws -> (status: SubscriptionStatus, transaction: Transaction?) {
        try Task.checkCancellation()
        var verificationFailed = false
        for await result in Transaction.currentEntitlements {
            try Task.checkCancellation()
            switch result {
            case .unverified(let transaction, _):
                if SubscriptionPlan(rawValue: transaction.productID) != nil {
                    verificationFailed = true
                }
            case .verified(let transaction):
                guard transaction.environment == .xcode,
                      transaction.productType == .autoRenewable,
                      let plan = SubscriptionPlan(rawValue: transaction.productID),
                      transaction.revocationDate == nil, !transaction.isUpgraded else { continue }
                return (.active(plan), transaction)
            }
        }
        try Task.checkCancellation()
        if verificationFailed { throw PurchaseError.verificationFailed }
        return (.inactive, nil)
    }

    private func requireLocalStore() async throws {
        try Task.checkCancellation()
        let result: VerificationResult<AppTransaction>
        do {
            result = try await AppTransaction.shared
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw PurchaseError.localStoreUnavailable(underlying: error)
        }
        try Task.checkCancellation()
        guard case .verified(let app) = result, app.environment == .xcode else {
            throw PurchaseError.localStoreUnavailable(underlying: nil)
        }
    }

    private func introductoryOffer(
        for info: Product.SubscriptionInfo
    ) async -> SubscriptionProduct.IntroductoryOffer? {
        guard let offer = info.introductoryOffer else { return nil }
        let mode: SubscriptionProduct.IntroductoryOffer.PaymentMode
        switch offer.paymentMode {
        case .freeTrial: mode = .freeTrial
        case .payAsYouGo: mode = .payAsYouGo
        case .payUpFront: mode = .payUpFront
        default: return nil
        }

        let value = offer.period.value
        let period: DateComponents
        switch offer.period.unit {
        case .day: period = DateComponents(day: value)
        case .week: period = DateComponents(weekOfMonth: value)
        case .month: period = DateComponents(month: value)
        case .year: period = DateComponents(year: value)
        @unknown default: return nil
        }
        return .init(
            paymentMode: mode,
            period: period,
            periodCount: offer.periodCount,
            displayPrice: offer.displayPrice,
            isEligible: await info.isEligibleForIntroOffer
        )
    }
}
