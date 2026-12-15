import SwiftUI

struct FITSStretchControlsView: View {
    @ObservedObject var model: ImageDocumentModel
    @Binding var stages: [FITSStretchConfiguration]
    @Binding var selectedStageIndex: Int
    @Binding var background: FITSBackgroundConfiguration?
    @Binding var deconvolution: FITSDeconvolutionConfiguration?
    @Binding var ai: AIProcessing?
    @Binding var region: AIRegion?
    @Binding var fullPreview: Bool
    @Binding var showOutline: Bool
    let undo: () -> Void
    let redo: () -> Void
    let pickSymmetryPoint: () -> Void
    let popOut: (() -> Void)?
    let contentMaxHeight: CGFloat?
    let preview: (
        FITSStretchStack,
        FITSBackgroundConfiguration?,
        FITSDeconvolutionConfiguration?, AIProcessing?, AIRegion?
    ) -> Void
    let clearPreview: () -> Void
    let save: (
        FITSStretchStack,
        FITSBackgroundConfiguration?,
        FITSDeconvolutionConfiguration?, AIProcessing?
    ) async throws -> Void
    let cancel: () -> Void

    @State private var saveTask: Task<Void, Never>?
    @State private var saveError: String?
    @State private var handledDismissal = false
    @State private var retainedBackground = FITSBackgroundConfiguration.default

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Processing")
                    .font(.headline)
                Spacer()
                if let popOut {
                    Button {
                        handledDismissal = true
                        popOut()
                    } label: {
                        Label("Open in Separate Panel", systemImage: "arrow.up.right.square")
                            .labelStyle(.iconOnly)
                    }
                    .controlSize(.small)
                    .help("Keep Stretch Controls Open in a Separate Panel")
                }
                Button("Reset Stage") {
                    stages[selectedStageIndex] = .default
                }
                .controlSize(.small)
            }
            .padding([.horizontal, .top], 16)
            .padding(.bottom, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    AIProcessingControls(model: model, settings: $ai, region: $region,
                                         fullPreview: $fullPreview, showOutline: $showOutline)
                    AIFileToolControls(source: model.url)
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Stretch Stages")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Button(action: addStage) {
                                Label("Add Stage", systemImage: "plus")
                            }
                            .help("Add another stretch stage")
                            .disabled(stages.count >= 64)
                            Button(action: undo) {
                                Label("Undo Stretch", systemImage: "arrow.uturn.backward")
                                    .labelStyle(.iconOnly)
                            }
                            .disabled(!model.stretchHistory.canUndo)
                            .help("Undo last stretch")
                            Button(action: redo) {
                                Label("Redo Stretch", systemImage: "arrow.uturn.forward")
                                    .labelStyle(.iconOnly)
                            }
                            .disabled(!model.stretchHistory.canRedo)
                            .help("Redo stretch")
                        }

                        ForEach(Array(stages.enumerated()), id: \.offset) { index, stage in
                            HStack(spacing: 4) {
                                Button {
                                    selectedStageIndex = index
                                } label: {
                                    HStack(spacing: 8) {
                                        Text("\(index + 1)")
                                            .monospacedDigit()
                                            .foregroundStyle(.secondary)
                                            .frame(width: 16, alignment: .trailing)
                                        Text(stage.type.title)
                                            .lineLimit(1)
                                        Spacer()
                                        if index == 0 {
                                            Text("First")
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 5)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(
                                                index == selectedStageIndex
                                                    ? Color.accentColor.opacity(0.18)
                                                    : .clear
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Stage \(index + 1), \(stage.type.title)")
                                .accessibilityValue(
                                    index == selectedStageIndex ? "Selected" : ""
                                )

                                Button {
                                    moveStage(at: index, by: -1)
                                } label: {
                                    Label("Move Stage Up", systemImage: "chevron.up")
                                        .labelStyle(.iconOnly)
                                }
                                .disabled(index == 0)
                                .help("Move stage earlier")

                                Button {
                                    moveStage(at: index, by: 1)
                                } label: {
                                    Label("Move Stage Down", systemImage: "chevron.down")
                                        .labelStyle(.iconOnly)
                                }
                                .disabled(index == stages.count - 1)
                                .help("Move stage later")

                                Button(role: .destructive) {
                                    removeStage(at: index)
                                } label: {
                                    Label("Remove Stage", systemImage: "xmark")
                                        .labelStyle(.iconOnly)
                                }
                                .disabled(stages.count == 1)
                                .help("Remove stage")
                            }
                            .controlSize(.small)
                            .font(.caption)
                        }

                        Text("Stages run from top to bottom at full floating-point precision. Select one to edit it; add, remove, or reorder without closing this window.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Linear Processing")
                            .font(.subheadline.weight(.semibold))
                        Toggle("Correct background gradient", isOn: backgroundEnabledBinding)
                        Text("Fit and correct a smooth background in linear FITS or XISF samples before deconvolution and stretching.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        if background != nil {
                            backgroundParameterControls
                                .padding(.top, 2)
                        }

                        Toggle("Apply light deconvolution", isOn: deconvolutionEnabledBinding)
                        Text("Restore stellar detail with a measured Gaussian PSF after background correction and before display stretching. Conservative defaults reduce, but cannot eliminate, noise amplification and ringing.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        if deconvolution != nil {
                            deconvolutionParameterControls
                                .padding(.top, 2)
                        }
                    }

                    Divider()

                    LabeledContent("Method") {
                        Picker("Method", selection: configurationBinding.type) {
                            Section("Automatic") {
                                stretchChoices(FITSStretchType.automatic)
                            }
                            Section("Manual") {
                                stretchChoices(FITSStretchType.manual)
                            }
                            Section("Utility") {
                                stretchChoices(FITSStretchType.utility)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 190)
                    }

                    Text(configuration.type.help)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Divider()

                    VStack(alignment: .leading, spacing: 10) {
                        Text(configuration.type.title)
                            .font(.subheadline.weight(.semibold))
                        parameterControls
                    }

                    if model.supportsColorStretch {
                        Divider()
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Color")
                                .font(.subheadline.weight(.semibold))
                            Picker("Color handling", selection: configurationBinding.colorStrategy) {
                                ForEach(FITSStretchColorStrategy.allCases.filter { configuration.type != .layered || $0 != .unlinked }) { strategy in
                                    Text(strategy.title)
                                        .tag(strategy)
                                        .help(strategy.help)
                                }
                            }
                            .pickerStyle(.radioGroup)
                            Text(configuration.colorStrategy.help)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let validationMessage = configuration.validationMessage {
                        Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if model.isPreviewRendering {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(model.previewProgress ?? "Updating live preview…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if let previewError = model.previewError {
                        Label(previewError, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
            }
            .frame(maxHeight: contentMaxHeight)
            .disabled(saveTask != nil)

            Divider()

            HStack {
                Button("Cancel") {
                    saveTask?.cancel()
                    handledDismissal = true
                    cancel()
                }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if saveTask != nil { ProgressView("Applying processing…").controlSize(.small) }
                Button("Save Changes") {
                    saveTask = Task { @MainActor in
                        defer { saveTask = nil }
                        do {
                            try await save(FITSStretchStack(stages: stages), background, deconvolution, ai)
                            handledDismissal = true
                        } catch {
                            if !Task.isCancelled { saveError = error.localizedDescription }
                        }
                    }
                }
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        saveTask != nil || (ai != nil && (try? ai?.validate()) == nil) || stages.contains { $0.validationMessage != nil }
                            || background?.validationMessage != nil
                            || deconvolution?.validationMessage != nil
                    )
            }
            .padding(12)
        }
        .frame(minWidth: 430, idealWidth: 430)
        .environment(\.finishStretchDrag, model.finishPreviewDrag)
        .onAppear {
            selectedStageIndex = min(max(selectedStageIndex, 0), stages.count - 1)
            if let background {
                retainedBackground = background
            }
            schedulePreview()
        }
        .onChange(of: ai) { _, _ in schedulePreview() }
        .onChange(of: region) { _, _ in schedulePreview() }
        .onChange(of: fullPreview) { _, _ in schedulePreview() }
        .onChange(of: stages) { _, _ in
            schedulePreview()
        }
        .onChange(of: background) { _, _ in
            if let background {
                retainedBackground = background
            }
            schedulePreview()
        }
        .onChange(of: deconvolution) { _, _ in
            schedulePreview()
        }
        .alert("Couldn’t Apply Processing", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(saveError ?? "") }
        .onDisappear {
            saveTask?.cancel()
            if !handledDismissal {
                clearPreview()
            }
        }
    }

    @ViewBuilder
    private func stretchChoices(_ choices: [FITSStretchType]) -> some View {
        ForEach(choices) { type in
            Text(type.title)
                .tag(type)
                .help(type.help)
        }
    }

    @ViewBuilder
    private var parameterControls: some View {
        switch configuration.type {
        case .medianAnchor:
            StretchParameterRow(title: "Target median", value: configurationBinding.targetMedian, range: 0.01...0.95, step: 0.01)
            StretchParameterRow(title: "Curves boost", value: configurationBinding.curvesBoost, range: 0...0.9, step: 0.01)
            StretchParameterRow(title: "Highlight compression", value: configurationBinding.hdrAmount, range: 0...1, step: 0.01)
            StretchParameterRow(title: "Highlight knee", value: configurationBinding.hdrKnee, range: 0.01...0.99, step: 0.01)
            Toggle("Use image minimum as black point", isOn: Binding(
                get: { configuration.blackPointSigma == nil },
                set: { configurationBinding.wrappedValue.blackPointSigma = $0 ? nil : 2.7 }))
            if configuration.blackPointSigma != nil {
                StretchParameterRow(title: "Black point (sigma)", value: Binding(
                    get: { configuration.blackPointSigma ?? 2.7 },
                    set: { configurationBinding.wrappedValue.blackPointSigma = $0 }), range: 0.1...10, step: 0.1)
            }
            Toggle("Normalize brightest sample", isOn: configurationBinding.normalize)
        case .layered:
            StretchParameterRow(title: "Target background", value: configurationBinding.targetBackground, range: 0.01...0.95, step: 0.01)
            StretchParameterRow(title: "Aggressiveness", value: configurationBinding.aggressiveness, range: 0...1, step: 0.01)
            StretchParameterRow(title: "Star-core compression", value: configurationBinding.dynamicRangeCompression, range: 0...1, step: 0.01)
            StretchParameterRow(title: "Contrast recovery", value: configurationBinding.contrastRecovery, range: 0...1, step: 0.01)
            StretchParameterRow(title: "Saturation lift", value: configurationBinding.saturationAmount, range: 0...1, step: 0.01)
            StretchParameterRow(title: "Saturation boost", value: configurationBinding.saturationBoost, range: 0...1, step: 0.01)
            Stepper("Structure scale: \(configuration.scaleSeparation) px", value: configurationBinding.scaleSeparation, in: 8...1024, step: 8)
            Toggle("Protect dark noise from saturation", isOn: configurationBinding.lightnessMask)
        case .autoMtf:
            StretchParameterRow(
                title: "Target median",
                value: configurationBinding.targetMedian,
                range: 0.01...0.95,
                step: 0.01
            )
            StretchParameterRow(
                title: "Shadows clipping",
                value: configurationBinding.shadowsClip,
                range: -10...0,
                step: 0.1
            )
        case .percentileAsinh:
            StretchParameterRow(
                title: "Black percentile",
                value: configurationBinding.blackPercentile,
                range: 0...0.99,
                step: 0.001
            )
            StretchParameterRow(
                title: "White percentile",
                value: configurationBinding.whitePercentile,
                range: 0.01...1,
                step: 0.001
            )
            StretchParameterRow(
                title: "Strength",
                value: configurationBinding.strength,
                range: 0.1...50,
                step: 0.1
            )
        case .linear:
            blackAndWhiteControls
        case .asinh:
            blackAndWhiteControls
            StretchParameterRow(
                title: "Strength",
                value: configurationBinding.strength,
                range: 0.1...50,
                step: 0.1
            )
        case .mtf:
            StretchParameterRow(
                title: "Shadows",
                value: configurationBinding.shadows,
                range: 0...0.99,
                step: 0.001
            )
            StretchParameterRow(
                title: "Midtone",
                value: configurationBinding.midtone,
                range: 0.01...0.99,
                step: 0.001
            )
            StretchParameterRow(
                title: "Highlights",
                value: configurationBinding.highlights,
                range: 0.01...1,
                step: 0.001
            )
        case .ghs:
            StretchParameterRow(
                title: "Stretch factor",
                value: configurationBinding.stretchFactor,
                range: 0...20,
                step: 0.1
            )
            StretchParameterRow(
                title: "Local intensity",
                value: configurationBinding.localIntensity,
                range: -5...15,
                step: 0.1
            )
            VStack(alignment: .trailing, spacing: 6) {
                StretchParameterRow(
                    title: "Symmetry point",
                    value: configurationBinding.symmetryPoint,
                    range: 0...1,
                    step: 0.001
                )
                Button("Pick from Image…", systemImage: "eyedropper", action: pickSymmetryPoint)
                    .controlSize(.small)
            }
            StretchParameterRow(
                title: "Shadow protection",
                value: configurationBinding.protectShadows,
                range: 0...max(configuration.symmetryPoint, 0.001),
                step: 0.001
            )
            StretchParameterRow(
                title: "Highlight protection",
                value: configurationBinding.protectHighlights,
                range: min(configuration.symmetryPoint, 0.999)...1,
                step: 0.001
            )
            blackAndWhiteControls
        case .identity:
            Text("Normalized samples are clamped directly to the display range.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var blackAndWhiteControls: some View {
        StretchParameterRow(
            title: "Black point",
            value: configurationBinding.black,
            range: 0...0.99,
            step: 0.001
        )
        StretchParameterRow(
            title: "White point",
            value: configurationBinding.white,
            range: 0.01...1,
            step: 0.001
        )
    }

    @ViewBuilder
    private var deconvolutionParameterControls: some View {
        StretchParameterRow(
            title: "PSF FWHM",
            value: deconvolutionBinding.psfFWHMPixels,
            range: 0.25...15,
            step: 0.05
        )
        DeconvolutionIntegerParameterRow(
            title: "Iterations",
            value: deconvolutionBinding.iterations,
            range: 1...50
        )
        StretchParameterRow(
            title: "Amount",
            value: deconvolutionBinding.amount,
            range: 0...1,
            step: 0.01
        )
        StretchParameterRow(
            title: "Noise damping",
            value: deconvolutionBinding.noiseFraction,
            range: 0...0.05,
            step: 0.0005
        )
        StretchParameterRow(
            title: "Correction limit",
            value: deconvolutionBinding.maxCorrection,
            range: 1...10,
            step: 0.1
        )

        if let validationMessage = deconvolution?.validationMessage {
            Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var configuration: FITSStretchConfiguration {
        stages[selectedStageIndex]
    }

    private var configurationBinding: Binding<FITSStretchConfiguration> {
        Binding(
            get: { stages[selectedStageIndex] },
            set: { stages[selectedStageIndex] = $0 }
        )
    }

    private var deconvolutionEnabledBinding: Binding<Bool> {
        Binding(
            get: { deconvolution != nil },
            set: { isEnabled in
                deconvolution = isEnabled ? (deconvolution ?? .default) : nil
            }
        )
    }

    private var backgroundEnabledBinding: Binding<Bool> {
        Binding(
            get: { background != nil },
            set: { isEnabled in
                if isEnabled {
                    background = retainedBackground
                } else {
                    if let background {
                        retainedBackground = background
                    }
                    background = nil
                }
            }
        )
    }

    private var backgroundBinding: Binding<FITSBackgroundConfiguration> {
        Binding(
            get: { background ?? .default },
            set: { background = $0 }
        )
    }

    @ViewBuilder
    private var backgroundParameterControls: some View {
        Picker("Correction", selection: backgroundBinding.mode) {
            ForEach(FITSBackgroundCorrectionMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }

        Text(backgroundBinding.wrappedValue.mode.help)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

        StretchParameterRow(
            title: "Amount",
            value: backgroundBinding.strength,
            range: 0...1,
            step: 0.05
        )

        Picker("Background model", selection: backgroundBinding.modelType) {
            ForEach(FITSBackgroundModelType.allCases) { modelType in
                Text(modelType.title).tag(modelType)
            }
        }

        Text(backgroundBinding.wrappedValue.modelType.help)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

        switch backgroundBinding.wrappedValue.modelType {
        case .automatic:
            BackgroundIntegerParameterRow(
                title: "Maximum degree",
                value: backgroundBinding.automaticMaxDegree,
                range: 0...4
            )
            BackgroundNumberFieldRow(title: "Ridge", value: backgroundBinding.ridge)
            StretchParameterRow(
                title: "Required improvement",
                value: backgroundBinding.minimumImprovement,
                range: 0...0.75,
                step: 0.01
            )
            Toggle(
                "Consider radial-basis model",
                isOn: backgroundBinding.allowRadialBasisInAutomatic
            )
            if backgroundBinding.wrappedValue.allowRadialBasisInAutomatic {
                radialBasisControls
                backgroundModelWarning
            }
        case .polynomial:
            BackgroundIntegerParameterRow(
                title: "Degree",
                value: backgroundBinding.polynomialDegree,
                range: 0...4
            )
            BackgroundNumberFieldRow(title: "Ridge", value: backgroundBinding.ridge)
        case .radialBasis:
            radialBasisControls
            backgroundModelWarning
        }

        if let validationMessage = background?.validationMessage {
            Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var radialBasisControls: some View {
        StretchParameterRow(
            title: "Smoothing",
            value: backgroundBinding.rbfSmoothing,
            range: 0...1,
            step: 0.005
        )
        BackgroundIntegerParameterRow(
            title: "Control points",
            value: backgroundBinding.maxControlPoints,
            range: 16...512,
            step: 16
        )
    }

    private var backgroundModelWarning: some View {
        Label(
            "A flexible model can remove real nebula or galaxy detail. Inspect the preview before saving.",
            systemImage: "exclamationmark.triangle"
        )
        .font(.caption)
        .foregroundStyle(.orange)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var deconvolutionBinding: Binding<FITSDeconvolutionConfiguration> {
        Binding(
            get: { deconvolution ?? .default },
            set: { deconvolution = $0 }
        )
    }

    private func addStage() {
        stages.append(.identity)
        selectedStageIndex = stages.count - 1
    }

    private func removeStage(at index: Int) {
        guard stages.count > 1, stages.indices.contains(index) else { return }
        stages.remove(at: index)
        if selectedStageIndex > index {
            selectedStageIndex -= 1
        } else if selectedStageIndex == index {
            selectedStageIndex = min(index, stages.count - 1)
        }
    }

    private func moveStage(at index: Int, by offset: Int) {
        let destination = index + offset
        guard stages.indices.contains(index), stages.indices.contains(destination) else { return }
        stages.swapAt(index, destination)
        if selectedStageIndex == index {
            selectedStageIndex = destination
        } else if selectedStageIndex == destination {
            selectedStageIndex = index
        }
    }

    private func schedulePreview() {
        guard saveTask == nil else { return }
        guard
            stages.allSatisfy({ $0.validationMessage == nil }),
            background?.validationMessage == nil,
            deconvolution?.validationMessage == nil
        else {
            clearPreview()
            return
        }
        let selected = model.metadata.map { AIRegion.center(width: $0.width, height: $0.height) }
        preview(FITSStretchStack(stages: stages), background, deconvolution, ai,
                fullPreview ? nil : (region ?? selected))
    }
}

private struct FinishStretchDragKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

private extension EnvironmentValues {
    var finishStretchDrag: () -> Void {
        get { self[FinishStretchDragKey.self] }
        set { self[FinishStretchDragKey.self] = newValue }
    }
}

private struct StretchParameterRow: View {
    @Environment(\.finishStretchDrag) private var finishStretchDrag
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .frame(width: 118, alignment: .leading)
            Slider(value: $value, in: range, step: step) { editing in
                if !editing { finishStretchDrag() }
            }
            TextField(
                title,
                value: $value,
                format: .number.precision(.fractionLength(0...4))
            )
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .frame(width: 68)
        }
        .controlSize(.small)
    }
}

private struct DeconvolutionIntegerParameterRow: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .frame(width: 118, alignment: .leading)
            Spacer()
            Stepper(value: $value, in: range) {
                TextField(title, value: $value, format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 68)
            }
            .fixedSize()
        }
        .controlSize(.small)
    }
}

private struct BackgroundIntegerParameterRow: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 1

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .frame(width: 118, alignment: .leading)
            Spacer()
            Stepper(value: $value, in: range, step: step) {
                TextField(title, value: $value, format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 68)
            }
            .fixedSize()
        }
        .controlSize(.small)
    }
}

private struct BackgroundNumberFieldRow: View {
    let title: String
    @Binding var value: Double

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .frame(width: 118, alignment: .leading)
            Spacer()
            TextField(
                title,
                value: $value,
                format: .number.precision(.significantDigits(1...6))
            )
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .frame(width: 92)
        }
        .controlSize(.small)
    }
}
