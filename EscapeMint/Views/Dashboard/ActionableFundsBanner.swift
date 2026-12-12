import SwiftUI

struct ActionableFundsBanner: View {
    let actionableFunds: [ActionableFund]
    @Binding var dismissedIds: Set<String>
    @State private var showDismissed = false

    var visibleFunds: [ActionableFund] {
        showDismissed ? actionableFunds : actionableFunds.filter { !dismissedIds.contains($0.id) }
    }

    var dismissedCount: Int {
        actionableFunds.filter { dismissedIds.contains($0.id) }.count
    }

    var body: some View {
        if !visibleFunds.isEmpty || dismissedCount > 0 {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: "bell.badge.fill")
                        .foregroundColor(.orange)
                        .accessibilityHidden(true)
                    Text("\(actionableFunds.count) fund\(actionableFunds.count == 1 ? "" : "s") need\(actionableFunds.count == 1 ? "s" : "") attention")
                        .font(.headline).foregroundColor(.textPrimary)
                    Spacer()
                    if dismissedCount > 0 {
                        Button {
                            showDismissed.toggle()
                        } label: {
                            Text(showDismissed ? "Hide dismissed" : "Show \(dismissedCount) dismissed")
                                .font(.caption2).foregroundColor(.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(visibleFunds) { af in
                            ActionableFundCard(actionableFund: af, isDismissed: dismissedIds.contains(af.id)) {
                                if !dismissedIds.insert(af.id).inserted {
                                    dismissedIds.remove(af.id)
                                }
                                if dismissedCount == 0 { showDismissed = false }
                            }
                        }
                    }
                }
            }
            .padding(12)
            .cardStyle()
        }
    }
}

struct ActionableFundCard: View {
    let actionableFund: ActionableFund
    let isDismissed: Bool
    let onDismiss: () -> Void

    private var borderColor: Color {
        switch actionableFund.urgency {
        case .overdue: return .red
        case .dueToday: return .orange
        case .upcoming: return .yellow
        }
    }

    private var statusText: String {
        if actionableFund.needsCashDeposit { return "Deposit cash to start DCA" }
        switch actionableFund.urgency {
        case .overdue: return "\(actionableFund.daysOverdue)d overdue"
        case .dueToday: return "Due today"
        case .upcoming: return "Due in \(abs(actionableFund.daysOverdue))d"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            #if os(macOS)
            Button {
                NotificationCenter.default.postSelectFund(id: actionableFund.fund.id)
                NotificationCenter.default.postShowAddEntry(id: actionableFund.fund.id)
            } label: { cardContent }
            #else
            NavigationLink(destination: FundDetailView(fundId: actionableFund.fund.id, autoShowAddEntry: true)) {
                cardContent
            }
            #endif

            // Keep dismissal outside the link so it never opens the entry form.
            Button(action: onDismiss) {
                Image(systemName: isDismissed ? "arrow.uturn.backward" : "xmark")
                    .font(.caption).foregroundColor(.textSecondary)
                    #if os(iOS)
                    .frame(width: 44, height: 44)
                    #else
                    .padding(10)
                    #endif
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("\(isDismissed ? "Restore" : "Dismiss") \(actionableFund.fund.ticker.uppercased()) reminder")
        }
        .buttonStyle(.plain)
        .frame(minWidth: 160)
        .background(Color.bgCard)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(borderColor, lineWidth: 1))
        .cornerRadius(8)
    }

    @ViewBuilder
    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(actionableFund.fund.ticker.uppercased())
                    .font(.callout).fontWeight(.bold).foregroundColor(.textPrimary)
                Text(actionableFund.fund.platform.capitalized)
                    .font(.caption).foregroundColor(.textSecondary)
            }
            Text(statusText)
                .font(.caption).foregroundColor(actionableFund.needsCashDeposit ? .orange : .textSecondary)
            if !actionableFund.needsCashDeposit {
                Text("\(actionableFund.intervalDays)d interval")
                    .font(.caption2).foregroundColor(.textSecondary)
            }
        }
        .padding([.leading, .vertical], 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
