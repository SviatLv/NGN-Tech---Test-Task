enum PurchaseResult: Sendable {
    case success
    case pending
    case userCancelled
}

enum SubscriptionStatus: Equatable, Sendable {
    case inactive
    case active(SubscriptionPlan)
}
