import Foundation

// Declaration order is the paywall's display order.
enum SubscriptionPlan: String, CaseIterable, Sendable {
    case monthly = "com.duliba.paywallkit.monthly"
    case yearly = "com.duliba.paywallkit.yearly"

    var billingMonths: Int {
        switch self {
        case .monthly: 1
        case .yearly: 12
        }
    }
}

struct SubscriptionProduct: Identifiable, Sendable {
    let plan: SubscriptionPlan
    let price: Decimal
    let displayPrice: String
    let priceFormat: Decimal.FormatStyle.Currency
    let introductoryOffer: IntroductoryOffer?

    var id: SubscriptionPlan { plan }

    var displayMonthlyPrice: String {
        (price / Decimal(plan.billingMonths)).formatted(priceFormat)
    }

    struct IntroductoryOffer: Sendable {
        enum PaymentMode: Sendable {
            case freeTrial, payAsYouGo, payUpFront
        }

        let paymentMode: PaymentMode
        let period: DateComponents
        let periodCount: Int
        let displayPrice: String
        let isEligible: Bool
    }
}
