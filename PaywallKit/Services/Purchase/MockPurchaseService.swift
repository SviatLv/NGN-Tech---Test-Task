import Foundation

actor MockPurchaseService: PurchaseService {
    private var status: SubscriptionStatus
    private var observer: SubscriptionUpdates.Continuation?
    private var observationID = UUID()
    private var operationInProgress = false
    private let purchaseResult: Result<PurchaseResult, PurchaseError>
    private let loadFails: Bool
    private let restoreFails: Bool
    private var trialEligible: Bool
    private let delay: Duration

    init(
        initialStatus: SubscriptionStatus = .inactive,
        purchaseResult: Result<PurchaseResult, PurchaseError> = .success(.success),
        loadFails: Bool = false,
        restoreFails: Bool = false,
        trialEligible: Bool = true,
        delay: Duration = .zero
    ) {
        self.status = initialStatus
        self.purchaseResult = purchaseResult
        self.loadFails = loadFails
        self.restoreFails = restoreFails
        self.trialEligible = trialEligible && initialStatus == .inactive
        self.delay = delay
    }

    deinit {
        observer?.finish()
    }

    func products() async throws -> [SubscriptionProduct] {
        try await simulateDelay()
        if loadFails { throw PurchaseError.invalidCatalog }

        let format = Decimal.FormatStyle.Currency(code: "USD", locale: Locale(identifier: "en_US"))
        let trial = SubscriptionProduct.IntroductoryOffer(
            paymentMode: .freeTrial,
            period: DateComponents(weekOfMonth: 1),
            periodCount: 1,
            displayPrice: Decimal.zero.formatted(format),
            isEligible: trialEligible
        )
        return SubscriptionPlan.allCases.map { plan in
            let price: Decimal = switch plan {
            case .monthly: 14.99
            case .yearly: 129.99
            }
            return SubscriptionProduct(
                plan: plan,
                price: price,
                displayPrice: price.formatted(format),
                priceFormat: format,
                introductoryOffer: plan == .monthly ? trial : nil
            )
        }
    }

    func purchase(_ plan: SubscriptionPlan) async throws -> PurchaseResult {
        try Task.checkCancellation()
        guard !operationInProgress else { throw PurchaseError.operationInProgress }
        operationInProgress = true
        defer { operationInProgress = false }

        try await simulateDelay()
        let result = try purchaseResult.get()
        if case .success = result {
            status = .active(plan)
            trialEligible = false
            observer?.yield(.success(status))
        }
        return result
    }

    func restorePurchases() async throws -> SubscriptionStatus {
        try Task.checkCancellation()
        guard !operationInProgress else { throw PurchaseError.operationInProgress }
        operationInProgress = true
        defer { operationInProgress = false }

        try await simulateDelay()
        if restoreFails { throw PurchaseError.restoreFailed }
        return status
    }

    func currentStatus() async throws -> SubscriptionStatus {
        try Task.checkCancellation()
        return status
    }

    func statusUpdates() throws -> SubscriptionUpdates {
        try Task.checkCancellation()
        observer?.finish()
        let id = UUID()
        observationID = id
        let (stream, continuation) = SubscriptionUpdates.makeStream()
        continuation.onTermination = { [weak self] _ in
            Task { await self?.clearObserver(id) }
        }
        observer = continuation
        return stream
    }

    private func clearObserver(_ id: UUID) {
        if observationID == id { observer = nil }
    }

    private func simulateDelay() async throws {
        try await Task.sleep(for: delay)
        try Task.checkCancellation()
    }
}
