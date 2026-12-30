import SwiftUI

struct EditEntryView: View {
    @AppStorage(AppStorageKeys.showInstruments) private var showInstruments = true
    private var dismiss = DismissFundEditor()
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
    @State private var showOptional = true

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
        FundEditorForm(title: "Edit Entry", isSaving: isSaving, canSave: model.canSave,
                       isDirty: model.isDirty, saveDisabledReason: model.saveDisabledReason, save: save) {
            Form {
                FormValidationBanner(
                    message: !showOptional ? model.collapsedOptionalValidationMessage : nil,
                    actionTitle: "Expand Optional"
                ) {
                    showOptional = true
                }

                if model.isCash {
                    CashEntryFormSection(
                        model: model,
                        separateDateSection: true,
                        balancePlaceholder: "Balance before action",
                        entrySectionHeader: "Cash Balance Entry",
                        showOptional: $showOptional
                    )
                } else if model.isDerivatives {
                    DerivativesEntryFormSection(
                        model: model,
                        showOptional: $showOptional,
                        showValidationBanner: false
                    )
                } else {
                    tradingForm
                }

                if showInstruments, model.isDirty, !model.isDerivatives, let draft = model.buildEditedEntry() {
                    let before = model.isCash ? entry.cashFundBalance : entry.postActionValue
                    let after = model.isCash ? draft.cashFundBalance : draft.postActionValue
                    if before != after {
                        Section(model.isCash ? "Balance after entry" : "Equity after entry") {
                            ValueComparison(label: "Draft", amount: after, referenceLabel: "Saved",
                                            reference: before, decimals: model.dd)
                        }
                    }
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
            .environment(\.entryDollarDecimals, model.dd)
            .confirmationDialog("Delete this entry?", isPresented: $showDeleteConfirm) {
                Button("Delete", role: .destructive) { deleteEntry() }
                Button("Cancel", role: .cancel) {}
            }
            .banner($failureBanner)
            .debouncedErrorAnnouncement(sheetErrorAnnouncement)
        }
    }

    private var sheetErrorAnnouncement: String? {
        if model.withdrawalIsTooLarge {
            return cashWithdrawalTooLargeMessage
        }
        return model.derivativesSheetValidationError
    }

    // MARK: - Trading Fund Form

    @ViewBuilder
    private var tradingForm: some View {
        TradingEntryFormSection(model: model, showOptional: $showOptional)
        if !model.deposit.isEmpty || !model.withdrawal.isEmpty {
            Section("Cash movements in notes") {
                if !model.deposit.isEmpty {
                    LabeledContent("Deposit", value: model.deposit)
                }
                if !model.withdrawal.isEmpty {
                    LabeledContent("Withdrawal", value: model.withdrawal)
                }
            }
            .monospacedDigit()
        }
    }

    static func failureBannerMessage(
        for failure: FailureKind,
        storeError: String?,
        storeSeverity: BannerSeverity
    ) -> BannerMessage {
        if let storeError, !storeError.isEmpty {
            return BannerMessage(message: storeError, severity: storeSeverity)
        }
        return BannerMessage(message: failure.message, severity: failure.severity)
    }

    private func save() {
        guard !isSaving, let updated = model.buildEditedEntry() else { return }
        isSaving = true

        Task {
            let errorRevisionBefore = store.lastDiskWriteErrorRevision
            let ok = await store.replaceEntry(fundId: fundId, original: entry, index: entryIndex, with: updated)
            finish(ok, failure: .saveConflict, errorRevisionBefore: errorRevisionBefore)
        }
    }

    private func finish(_ ok: Bool, failure: FailureKind, errorRevisionBefore: Int) {
        if ok {
            dismiss()
            onSaved()
        } else {
            isSaving = false
            let hasFreshStoreError = store.lastDiskWriteErrorRevision != errorRevisionBefore
            failureBanner = Self.failureBannerMessage(
                for: failure,
                storeError: hasFreshStoreError ? store.lastDiskWriteError : nil,
                storeSeverity: store.lastDiskWriteSeverity
            )
        }
    }

    private func deleteEntry() {
        guard !isSaving else { return }
        isSaving = true
        Task {
            let errorRevisionBefore = store.lastDiskWriteErrorRevision
            let ok = await store.deleteEntry(fundId: fundId, original: entry, index: entryIndex)
            finish(ok, failure: .deleteFailed, errorRevisionBefore: errorRevisionBefore)
        }
    }
}
