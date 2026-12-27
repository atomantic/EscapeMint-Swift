import SwiftUI

struct FundTypeFeatures {
    let allowsTrading: Bool
    let allowsRecommendations: Bool
    let supportsDividends: Bool
    let supportsCashInterest: Bool
    let supportsShares: Bool
    let supportsMargin: Bool
    let label: String
    let color: Color
}

let fundTypeFeatures: [FundType: FundTypeFeatures] = [
    .cash: FundTypeFeatures(
        allowsTrading: false, allowsRecommendations: false,
        supportsDividends: false, supportsCashInterest: true,
        supportsShares: false, supportsMargin: false,
        label: "Cash", color: .chartBlue
    ),
    .stock: FundTypeFeatures(
        allowsTrading: true, allowsRecommendations: true,
        supportsDividends: true, supportsCashInterest: true,
        supportsShares: true, supportsMargin: true,
        label: "Stock", color: .chartGreen
    ),
    .crypto: FundTypeFeatures(
        allowsTrading: true, allowsRecommendations: true,
        supportsDividends: false, supportsCashInterest: true,
        supportsShares: true, supportsMargin: false,
        label: "Crypto", color: .chartAmber
    ),
    .derivatives: FundTypeFeatures(
        allowsTrading: true, allowsRecommendations: false,
        supportsDividends: false, supportsCashInterest: true,
        supportsShares: false, supportsMargin: true,
        label: "Futures", color: .chartOrange
    ),
]

let fundTypeDefaults: [FundType: FundConfig] = [
    .cash: FundConfig(
        fund_type: .cash, status: .active,
        target_apy: 0, interval_days: 1,
        input_min_usd: 0, input_mid_usd: 0, input_max_usd: 0,
        max_at_pct: 0, min_profit_usd: 0, cash_apy: 0.04,
        manage_cash: true, accumulate: true
    ),
    .stock: FundConfig(
        fund_type: .stock, status: .active,
        target_apy: 0.25, interval_days: 7,
        input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
        max_at_pct: -0.25, min_profit_usd: 100, cash_apy: 0.044,
        manage_cash: true, accumulate: true
    ),
    .crypto: FundConfig(
        fund_type: .crypto, status: .active,
        target_apy: 0.25, interval_days: 7,
        input_min_usd: 100, input_mid_usd: 150, input_max_usd: 200,
        max_at_pct: -0.25, min_profit_usd: 100, cash_apy: 0.05,
        manage_cash: true, accumulate: true
    ),
    .derivatives: FundConfig(
        fund_type: .derivatives, status: .active,
        target_apy: 0, interval_days: 1,
        input_min_usd: 0, input_mid_usd: 0, input_max_usd: 0,
        max_at_pct: 0, min_profit_usd: 0, cash_apy: 0.05,
        manage_cash: true, margin_enabled: true, accumulate: false
    ),
]

let categoryConfig: [FundCategory: (label: String, shortLabel: String, color: Color)] = [
    .liquidity: ("Liquidity", "Liq", .chartBlue),
    .yield: ("Yield", "Yld", .chartGreen),
    .sov: ("Store of Value", "SoV", .chartAmber),
    .volatility: ("Volatility", "Vol", .chartRed),
]

func isCashFund(_ type: FundType?) -> Bool {
    type == .cash
}

func getFeatures(_ type: FundType?) -> FundTypeFeatures {
    fundTypeFeatures[type ?? .stock] ?? FundTypeFeatures(
        allowsTrading: true, allowsRecommendations: true,
        supportsDividends: true, supportsCashInterest: true,
        supportsShares: true, supportsMargin: false,
        label: "Unknown", color: .gray
    )
}
