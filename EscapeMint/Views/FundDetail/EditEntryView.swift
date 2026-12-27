import SwiftUI

struct EditEntryView: View {
    @Environment(\.dismiss) private var dismiss
    private var store: FundDataStore { .shared }
    let entry: FundEntry
    let entryIndex: Int
    let fundId: String
    let fundType: FundType
    let fundConfig: FundConfig
    var existingEntries: [FundEntry] = []
    let onSaved: () -> Void

    enum FailureKind: Equatable, Sendable {
        case saveConflict
        case deleteFailed

        var message: String {
            switch self {
            case .saveConflict:
                "This entry changed on another device. Reopen it to edit."
            case .deleteFailed:
                "Couldn't delete this entry. It may have already changed on another device."
            }
        }

        var severity: BannerSeverity {
            switch self {
            case .saveConflict: .warning
            case .deleteFailed: .error
            }
        }
    }

    @State private var model: EntryFormModel
    @State private var isSaving = false
    @State private var failureBanner: BannerMessage? = nil
    @State private var showDeleteConfirm = false
    @State private var showDiscardConfirm = false
    @State private var showOptional = true

    private func handleCancel() {
        guard !isSaving else { return }
        if model.isDirty {
            showDiscardConfirm = true
        } else {
            dismiss()
        }
    }

    var amount: String { model.amount }

    init(entry: FundEntry, entryIndex: Int, fundId: String, fundType: FundType, fundConfig: FundConfig, existingEntries: [FundEntry] = [], onSaved: @escaping () -> Void) {
        self.entry = entry
        self.entryIndex = entryIndex
        self.fundId = fundId
        self.fundType = fundType
        self.fundConfig = fundConfig
        self.existingEntries = existingEntries
        self.onSaved = onSaved
        _model = State(initialValue: EntryFormModel.forEdit(
            entry: entry,
            entryIndex: entryIndex,
            fundId: fundId,
            fundType: fundType,
            fundConfig: fundConfig,
            existingEntries: existingEntries
        ))
    }

    var body: some View {
        NavigationStack {
            Form {
                FormValidationBanner(
                    message: !showOptional ? model.collapsedOptionalValidationMessage : nil,
                    actionTitle: "Expand Optional"
                ) {
                    showOptional = true
                }

                if model.isCash {
                    cashForm
                } else {
                    tradingForm
                }

                // MARK: - Delete
                Section {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        Label("Delete Entry", systemImage: "trash")
                    }
                    .disabled(isSaving)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Edit Entry")
            #if os(macOS)
            .frame(minWidth: 420, minHeight: 420)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { handleCancel() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(isSaving || !model.canSave)
                }
            }
            .confirmationDialog("Delete this entry?", isPresented: $showDeleteConfirm) {
                Button("Delete", role: .destructive) { deleteEntry() }
                Button("Cancel", role: .cancel) {}
            }
            .banner($failureBanner)
            .debouncedErrorAnnouncement(model.withdrawalIsTooLarge ? cashWithdrawalTooLargeMessage : nil)
        }
        .formSheetGuard(isDirty: model.isDirty, isSaving: isSaving, showDiscardConfirm: $showDiscardConfirm)
    }

    // MARK: - Cash Fund Form

    @ViewBuilder
    private var cashForm: some View {
        Section {
            DatePicker("Date", selection: $model.date, displayedComponents: .date)
        }

        Section {
            NumericFieldRow(label: "Cash Balance Before ($)", placeholder: "Balance before action", text: $model.equity)
            NumericFieldRow(label: "Amount ($)", placeholder: "+100 or -50", text: $model.amount)
            HStack {
                Text("Cash Balance After ($)")
                    .foregroundStyle(.textSecondary)
                Spacer()
                if let after = model.projectedCashBalanceAfter {
                    Text(formatCurrency(after, decimals: model.dd))
                        .fontWeight(.medium)
                        .foregroundStyle(.textPrimary)
                } else {
                    Text("—")
                        .foregroundStyle(.destructiveText)
                }
            }
        } header: {
            Text("Cash Balance Entry")
                .foregroundStyle(.mint)
        } footer: {
            cashEntryAmountFooter(errorMessage: model.withdrawalIsTooLarge ? cashWithdrawalTooLargeMessage : nil)
        }

        Section(isExpanded: $showOptional) {
            cashEntryDetailRows(
                feeLabel: "Fee ($)",
                supportsMargin: model.features.supportsMargin,
                cashInterest: $model.cashInterest,
                feeOrExpense: $model.fee,
                marginAvailable: $model.marginAvailable,
                marginBorrowed: $model.marginBorrowed,
                notes: $model.notes
            )
        } header: {
            CollapsibleSectionHeader(isExpanded: showOptional) {
                showOptional.toggle()
            } label: {
                HStack {
                    Text("Optional")
                    Spacer()
                    Image(systemName: showOptional ? "chevron.up" : "chevron.down")
                        .font(.caption2).foregroundStyle(.textMuted)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    // MARK: - Trading Fund Form

    @ViewBuilder
    private var tradingForm: some View {
        tradingEntryFormSections(
            features: model.features, existingEntries: existingEntries, dollarDecimals: model.dd,
            showOptionalChevron: true,
            date: $model.date, action: $model.action, value: $model.equity, amount: $model.amount,
            shares: $model.shares, price: $model.price, dividend: $model.dividend,
            marginAvailable: $model.marginAvailable, marginBorrowed: $model.marginBorrowed,
            notes: $model.notes, showOptional: $showOptional,
            afterDividend: { NumericFieldRow(label: "Fee ($)", text: $model.fee, sign: "-") },
            afterMargin: { NumericFieldRow(label: "Fund Size ($)", text: $model.fundSizeText) }
        )
    }

    func validatedUpdatedEntry(amount: String, notes: String) -> FundEntry? {
        model.buildEditedEntry(amountOverride: amount, notesOverride: notes)
    }

    func updatedEntry(amount: String, notes: String) -> FundEntry {
        model.buildEditedEntry(amountOverride: amount, notesOverride: notes) ?? entry
    }

    private func save() {
        guard !isSaving, let updated = model.buildEditedEntry() else { return }
        isSaving = true

        Task {
            let ok = await store.replaceEntry(fundId: fundId, original: entry, index: entryIndex, with: updated)
            finish(ok, failure: .saveConflict)
        }
    }

    private func finish(_ ok: Bool, failure: FailureKind) {
        if ok {
            dismiss()
            onSaved()
        } else {
            isSaving = false
            failureBanner = BannerMessage(message: failure.message, severity: failure.severity)
        }
    }

    private func deleteEntry() {
        guard !isSaving else { return }
        isSaving = true
        Task {
            let ok = await store.deleteEntry(fundId: fundId, original: entry, index: entryIndex)
            finish(ok, failure: .deleteFailed)
        }
    }
}
