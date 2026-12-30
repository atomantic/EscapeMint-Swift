import SwiftUI

/// Unified adaptive entry sheet presenting either the Guided wizard or Quick single-screen
/// form over one shared `EntryFormModel`, with an in-sheet header toggle synced to
/// `AppStorageKeys.advancedEntryMode`.
struct EntrySheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var isStepTitleFocused: Bool
    @AppStorage(AppStorageKeys.advancedEntryMode) private var advancedEntryMode = false

    let fund: FundData
    let onSaved: () -> Void

    @State private var model: EntryFormModel
    @State private var showDerivativesOptional = false
    @State private var isSaving = false
    @State private var showDiscardConfirm = false
    @State private var saveError: String? = nil
    @State private var showSaveError = false

    init(fund: FundData, onSaved: @escaping () -> Void) {
        self.fund = fund
        self.onSaved = onSaved
        let startQuick = UserDefaults.standard.bool(forKey: AppStorageKeys.advancedEntryMode)
        let cashFundId = resolveCashFundId(config: fund.config, platform: fund.platform)
        let externalCash = platformCashBalance(FundDataStore.shared.fund(byId: cashFundId))
        _model = State(initialValue: EntryFormModel.forCreate(
            fund: fund,
            externalCashAvailable: externalCash,
            startInQuickLayout: startQuick
        ))
    }

    private var layoutBinding: Binding<Bool> {
        Binding(
            get: { advancedEntryMode },
            set: { newValue in
                advancedEntryMode = newValue
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    model.switchLayout(toQuick: newValue)
                }
            }
        )
    }

    private var navigationTitleText: String {
        if model.isDerivatives {
            return "Add Futures Entry"
        }
        if advancedEntryMode {
            return model.isCash ? "Cash Balance Entry" : "Add Entry"
        }
        return model.stepTitle
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.isDerivatives {
                    Form {
                        #if os(iOS)
                        Section {
                            Text("Add Futures Entry")
                                .font(.title2.bold())
                                .foregroundStyle(.textPrimary)
                                .sectionHeading()
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 0, trailing: 4))
                        }
                        #endif
                        DerivativesEntryFormSection(model: model, showOptional: $showDerivativesOptional)
                    }
                    .formStyle(.grouped)
                } else if advancedEntryMode {
                    QuickEntryFormContent(model: model, showInlineTitle: true)
                } else {
                    GuidedAddEntryContent(
                        model: model,
                        fund: fund,
                        isSaving: isSaving,
                        isStepTitleFocused: $isStepTitleFocused,
                        onSave: save
                    )
                }
            }
            .environment(\.entryDollarDecimals, model.dd)
            .navigationTitle(navigationTitleText)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            #if os(macOS)
            .frame(minWidth: 460, minHeight: model.isCash && advancedEntryMode ? 420 : 540)
            .safeAreaInset(edge: .top) {
                macHeaderBar
            }
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismissIfNotSaving(isDirty: model.isDirty, isSaving: isSaving, showDiscardConfirm: &showDiscardConfirm) {
                            dismiss()
                        }
                    }
                    .disabled(isSaving)
                }
                #if os(iOS)
                if !model.isDerivatives {
                    ToolbarItem(placement: .principal) {
                        layoutToggle
                    }
                }
                #endif
                if model.isDerivatives || advancedEntryMode {
                    ToolbarItem(placement: .confirmationAction) {
                        let saveDisabled = isSaving || !model.canSave
                        Button("Save") { save() }
                            .disabled(saveDisabled)
                            .disabledReasonHint(
                                isSaving ? "Saving entry." : model.saveDisabledReason,
                                isDisabled: saveDisabled
                            )
                    }
                }
            }
            .onChange(of: advancedEntryMode) { _, newValue in
                guard !model.isDerivatives else { return }
                model.switchLayout(toQuick: newValue)
            }
            .onChange(of: model.step) { _, _ in
                guard !model.isDerivatives && !advancedEntryMode else { return }
                Task { @MainActor in
                    isStepTitleFocused = true
                }
            }
            .debouncedErrorAnnouncement(sheetErrorAnnouncement)
        }
        .formSheetGuard(isDirty: model.isDirty, isSaving: isSaving, showDiscardConfirm: $showDiscardConfirm)
        .banner(isPresented: $showSaveError, message: saveError ?? "Couldn't save entry. Please try again.", severity: .error)
    }

    private var sheetErrorAnnouncement: String? {
        if (advancedEntryMode || model.step >= 2) && model.withdrawalIsTooLarge {
            return cashWithdrawalTooLargeMessage
        }
        return model.derivativesSheetValidationError
    }

    @ViewBuilder
    private var layoutToggle: some View {
        Picker("Entry Layout", selection: layoutBinding) {
            Text("Guided").tag(false)
            Text("Quick").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 200)
        .accessibilityLabel("Entry layout mode")
    }

    #if os(macOS)
    @ViewBuilder
    private var macHeaderBar: some View {
        VStack(spacing: 8) {
            HStack {
                Text(navigationTitleText)
                    .font(.headline)
                    .foregroundStyle(.textPrimary)
                    .sectionHeading()
                    .accessibilityFocused($isStepTitleFocused)
                Spacer()
                if !model.isDerivatives {
                    layoutToggle
                }
            }
            if !model.isDerivatives && !advancedEntryMode {
                GuidedStepIndicator(step: model.step, total: 3)
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(Color.bg)
    }
    #endif

    private func save() {
        guard !isSaving, let entry = model.buildNewEntry() else { return }
        isSaving = true

        var writes: [(fundId: String, entry: FundEntry)] = [(fund.id, entry)]
        if !model.isCash && !model.isDerivatives, let cashWrite = buildCashSyncWrite(fundId: fund.id, entry: entry) {
            writes.append(cashWrite)
        }

        Task {
            let ok = await FundDataStore.shared.appendEntries(writes: writes)
            if ok {
                onSaved()
                dismiss()
            } else {
                isSaving = false
                saveError = FundDataStore.shared.lastDiskWriteError ?? "Couldn't save entry. Please try again."
                showSaveError = true
            }
        }
    }
}
