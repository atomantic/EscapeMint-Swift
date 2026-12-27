import SwiftUI

/// Dismissible banner displayed when sample/test funds are active, offering a one-tap
/// button to remove test data via `FundDataStore.shared.deleteTestFunds()`.
struct SampleDataBanner: View {
    let sampleFundCount: Int
    @Binding var isDismissed: Bool
    var onRemoved: ((Int) -> Void)?
    @State private var isRemoving = false

    var body: some View {
        if sampleFundCount > 0 && !isDismissed {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "flask.fill")
                    .font(.title3)
                    .foregroundStyle(.mint)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Sample data active")
                        .font(.subheadline).fontWeight(.semibold)
                        .foregroundStyle(.textPrimary)
                    Text("Exploring \(sampleFundCount) demo \(sampleFundCount == 1 ? "fund" : "funds"). Remove anytime without affecting real funds.")
                        .font(.caption)
                        .foregroundStyle(.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Button(role: .destructive) {
                    removeSampleData()
                } label: {
                    if isRemoving {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Remove")
                            .font(.caption).fontWeight(.semibold)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.destructiveText)
                .disabled(isRemoving)
                .accessibilityLabel("Remove sample data")

                Button {
                    isDismissed = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.textSecondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isRemoving)
                .accessibilityLabel("Dismiss sample data banner")
            }
            .padding(12)
            .cardStyle(borderColor: Color.mint.opacity(0.35))
        }
    }

    private func removeSampleData() {
        isRemoving = true
        Task {
            defer { isRemoving = false }
            if let deleted = try? await FundDataStore.shared.deleteTestFunds() {
                onRemoved?(deleted)
            }
        }
    }
}

#if DEBUG
#Preview("Sample Data Banner") {
    SampleDataBanner(sampleFundCount: 5, isDismissed: .constant(false))
        .padding()
        .background(Color.bg)
}
#endif
