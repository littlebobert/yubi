import Combine
import os
import SwiftUI
import UIKit

private let shortcutURLLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Sasu",
    category: "ShortcutURL"
)

@MainActor
private final class AnalysisBackgroundTask {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            Task { @MainActor in
                self?.end()
            }
        }
    }

    func end() {
        guard identifier != .invalid else {
            return
        }

        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

private enum ContentTab: String {
    case intro
    case setup
    case history
}

private enum OnboardingStep: Int, CaseIterable {
    case intro
    case backend
    case keyboard
    case shortcut
    case done
}

private enum SetupPane: String {
    case screenshots
    case textSelections
}

private enum HistoryPane: String {
    case screenshots
    case textEdits
}

private enum APIKeyField: Hashable {
    case openAI
    case claude
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("YubiHasCompletedOnboarding") private var hasCompletedOnboarding = false
    @AppStorage("YubiSelectedTab") private var selectedTabValue = ContentTab.intro.rawValue
    @AppStorage("YubiSelectedSetupPane") private var selectedSetupPaneValue = SetupPane.screenshots.rawValue
    @AppStorage("YubiSelectedHistoryAnalysisID") private var selectedHistoryAnalysisID = ""
    @AppStorage("YubiSelectedHistoryPane") private var selectedHistoryPaneValue = HistoryPane.screenshots.rawValue
    @AppStorage("YubiOnboardingStep") private var onboardingStepValue = OnboardingStep.intro.rawValue
    @State private var selectedTab: ContentTab
    @State private var selectedSetupPane: SetupPane
    @State private var selectedHistoryPane: HistoryPane
    @State private var historyPath: [UUID]
    @State private var analyses: [ScreenshotAnalysis]
    @State private var textEditHistory: [TextEditHistoryItem]
    @State private var analysisStatus: ScreenshotAnalysisStatus
    @State private var selectedAIBackend = AIBackendSettings.selectedBackend
    @State private var openAIAPIKey = AIBackendSettings.openAIAPIKey
    @State private var claudeAPIKey = AIBackendSettings.claudeAPIKey
    @State private var openAISpeed = AIBackendSettings.openAISpeed
    @State private var claudeFastEnabled = AIBackendSettings.claudeFastEnabled
    @State private var sasuCloudIsSetUp = SasuCloud.isSetUp
    @State private var sasuCloudDailyLimit = ContentView.currentSasuCloudDailyLimit
    @State private var sasuCloudIsLimited = SasuCloud.limitedUntil() != nil
    @State private var isTurningOnSasuCloud = false
    @State private var didTryTurningOnSasuCloud = false
    @State private var sasuCloudMessage: String?
    @State private var sharingIsAllowed = AIBackendSettings.isSharingAllowed(for: AIBackendSettings.selectedBackend)
    @State private var sharingPromptBackend: AIBackend?
    @State private var advancesOnboardingAfterSharingPrompt = false
    @State private var shortcutStatusMessage: String?
    @State private var isAnalyzingShortcutText = false
    @State private var resumingAnalysisIDs: Set<UUID> = []
    @State private var autoNavigatedAnalysisIDs: Set<UUID> = []
    @State private var isResolvingLaunchDestination = true
    @State private var destinationResolutionTask: Task<Void, Never>?
    @FocusState private var focusedAPIKeyField: APIKeyField?

    private let refreshTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private var onboardingStep: OnboardingStep {
        OnboardingStep(rawValue: onboardingStepValue) ?? .intro
    }

    init() {
        // Prefer the in-flight Action Button / shortcut analysis for the first paint so the
        // previous tab/detail never flashes before navigation catches up.
        let bootstrap = Self.bootstrapNavigation()
        _analyses = State(initialValue: bootstrap.analyses)
        _textEditHistory = State(initialValue: TextEditHistoryStore.loadHistory())
        _analysisStatus = State(initialValue: bootstrap.analysisStatus)
        _selectedTab = State(initialValue: bootstrap.selectedTab)
        _selectedSetupPane = State(initialValue: bootstrap.selectedSetupPane)
        _selectedHistoryPane = State(initialValue: bootstrap.selectedHistoryPane)
        _historyPath = State(initialValue: bootstrap.historyPath)
    }

    var body: some View {
        Group {
            if isResolvingLaunchDestination {
                launchCover
            } else if hasCompletedOnboarding || analysisStatus.phase == .running {
                mainTabs
            } else {
                onboarding
            }
        }
        .onAppear {
            beginDestinationResolution()
            refreshSasuCloud()
        }
        .alert(
            AppCopy.sharingPromptTitle(sharingPromptBackend ?? selectedAIBackend),
            isPresented: Binding(
                get: { sharingPromptBackend != nil },
                set: { isPresented in
                    if !isPresented {
                        sharingPromptBackend = nil
                    }
                }
            ),
            presenting: sharingPromptBackend
        ) { backend in
            Button(AppCopy.sharingAllow) {
                answerSharingPrompt(for: backend, isAllowed: true)
            }
            Button(AppCopy.sharingDontAllow, role: .cancel) {
                answerSharingPrompt(for: backend, isAllowed: false)
            }
        } message: { backend in
            Text(AppCopy.sharingPromptBody(backend))
        }
        .onChange(of: selectedTab) { _, newTab in
            selectedTabValue = newTab.rawValue

            if newTab != .history {
                selectedHistoryAnalysisID = ""
            }
        }
        .onChange(of: historyPath) { _, newPath in
            selectedHistoryAnalysisID = newPath.last?.uuidString ?? ""
        }
        .onChange(of: selectedSetupPane) { _, newPane in
            selectedSetupPaneValue = newPane.rawValue
        }
        .onChange(of: selectedHistoryPane) { _, newPane in
            selectedHistoryPaneValue = newPane.rawValue
        }
        .onChange(of: selectedAIBackend) { _, newBackend in
            AIBackendSettings.selectedBackend = newBackend
            sasuCloudMessage = nil
            refreshSasuCloudState()
            SasuCloud.warmIfSelected()
            // Choosing it is asking for it, whatever an earlier try came to.
            didTryTurningOnSasuCloud = false
            turnOnSasuCloudIfNeeded()
            refreshSharingState()
            askToAllowSharingIfNeeded(for: newBackend)
        }
        .onChange(of: openAIAPIKey) { _, newKey in
            AIBackendSettings.openAIAPIKey = newKey
        }
        .onChange(of: claudeAPIKey) { _, newKey in
            AIBackendSettings.claudeAPIKey = newKey
        }
        .onChange(of: openAISpeed) { _, speed in
            AIBackendSettings.openAISpeed = speed
        }
        .onChange(of: claudeFastEnabled) { _, isEnabled in
            AIBackendSettings.claudeFastEnabled = isEnabled
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                refreshSasuCloud()
                // Back from the app a setup guide follows people into: the same step,
                // unless the Action Button brought them here.
                if SetupGuidePlayerView.isGuideOnScreen {
                    refreshAnalysisState()
                    if analysisStatus.phase != .running {
                        ResumeCoverController.shared.hide()
                        return
                    }
                }
                beginDestinationResolution()
            case .inactive, .background:
                guard !SetupGuidePlayerView.isGuideOnScreen else {
                    return
                }
                destinationResolutionTask?.cancel()
                destinationResolutionTask = nil
                isResolvingLaunchDestination = true
                ResumeCoverController.shared.show()
            @unknown default:
                break
            }
        }
        .onReceive(refreshTimer) { _ in
            refreshAnalysisState()
        }
        .onOpenURL(perform: handleIncomingURL)
    }

    private var launchCover: some View {
        ZStack {
            Color(uiColor: .systemBackground)
                .ignoresSafeArea()

            Text("Sasu")
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(.primary)
        }
    }

    private func beginDestinationResolution() {
        destinationResolutionTask?.cancel()
        isResolvingLaunchDestination = true

        destinationResolutionTask = Task { @MainActor in
            restoreNavigationState()
            let deadline = ContinuousClock.now + .seconds(1)

            while !Task.isCancelled {
                refreshAnalysisState()

                if analysisStatus.phase == .running,
                   let analysisID = analysisStatus.analysisID,
                   historyPath == [analysisID] {
                    await Task.yield()
                    guard !Task.isCancelled else {
                        return
                    }
                    finishDestinationResolution()
                    return
                }

                guard ContinuousClock.now < deadline else {
                    break
                }

                try? await Task.sleep(for: .milliseconds(100))
            }

            guard !Task.isCancelled else {
                return
            }
            finishDestinationResolution()
        }
    }

    private func finishDestinationResolution() {
        destinationResolutionTask = nil
        isResolvingLaunchDestination = false

        Task { @MainActor in
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(100))
            guard scenePhase == .active, !isResolvingLaunchDestination else {
                return
            }
            ResumeCoverController.shared.hide()
            askToAllowSharingOnce()
        }
    }

    // MARK: Permission to send

    private func refreshSharingState() {
        sharingIsAllowed = AIBackendSettings.isSharingAllowed(for: selectedAIBackend)
    }

    /// Asks whether what is translated may go to this backend's provider, unless that
    /// is already allowed. Nothing is sent to a provider before the answer is yes.
    private func askToAllowSharingIfNeeded(for backend: AIBackend) {
        guard !AIBackendSettings.isSharingAllowed(for: backend) else {
            return
        }

        AIBackendSettings.noteAskedAboutSharing(for: backend)
        sharingPromptBackend = backend
    }

    /// When Sasu opens, to someone already set up who was never asked about the backend
    /// in use. Not on top of an analysis the Action Button just started.
    private func askToAllowSharingOnce() {
        guard hasCompletedOnboarding,
              analysisStatus.phase != .running,
              sharingPromptBackend == nil,
              !AIBackendSettings.hasAskedAboutSharing(for: selectedAIBackend)
        else {
            return
        }

        askToAllowSharingIfNeeded(for: selectedAIBackend)
    }

    private func answerSharingPrompt(for backend: AIBackend, isAllowed: Bool) {
        if isAllowed {
            AIBackendSettings.setSharingAllowed(true, for: backend)
        }
        refreshSharingState()

        if advancesOnboardingAfterSharingPrompt {
            advancesOnboardingAfterSharingPrompt = false
            advanceOnboarding()
        }
    }

    private func sharingPermission(recipient: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if sharingIsAllowed {
                Label(AppCopy.sharingAllowedStatus(recipient), systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)

                Button(AppCopy.sharingStopButton) {
                    AIBackendSettings.setSharingAllowed(false, for: selectedAIBackend)
                    refreshSharingState()
                }
                .font(.footnote)
            } else {
                Text(AppCopy.sharingNotAllowedStatus(recipient))
                    .font(.footnote)
                    .foregroundStyle(.orange)

                Button {
                    AIBackendSettings.noteAskedAboutSharing(for: selectedAIBackend)
                    sharingPromptBackend = selectedAIBackend
                } label: {
                    Text(AppCopy.sharingAllowButton(recipient))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private var mainTabs: some View {
        TabView(selection: $selectedTab) {
            introTab
                .tabItem {
                    Label(AppCopy.introTab, systemImage: "hand.point.up.left")
                }
                .tag(ContentTab.intro)

            setupTab
                .tabItem {
                    Label(AppCopy.setupTab, systemImage: "gearshape")
                }
                .tag(ContentTab.setup)

            historyTab
                .tabItem {
                    Label(AppCopy.historyTab, systemImage: "clock")
                }
                .tag(ContentTab.history)
        }
    }

    private var onboarding: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        Text(AppCopy.onboardingStepLabel(current: onboardingStep.rawValue + 1, total: OnboardingStep.allCases.count))
                            .font(.callout.bold())
                            .foregroundStyle(.secondary)

                        onboardingStepContent
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Divider()

                HStack(spacing: 12) {
                    Button(AppCopy.skipOnboarding) {
                        completeOnboarding()
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    if onboardingStep.rawValue > 0 {
                        Button(AppCopy.backButton) {
                            moveOnboardingBack()
                        }
                        .buttonStyle(.bordered)
                    }

                    Button(onboardingStep == .done ? AppCopy.doneButton : AppCopy.nextButton) {
                        moveOnboardingForward()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(16)
            }
            .navigationTitle(AppCopy.onboardingTitle)
        }
    }

    @ViewBuilder
    private var onboardingStepContent: some View {
        switch onboardingStep {
        case .intro:
            VStack(alignment: .leading, spacing: 16) {
                onboardingHeader(
                    title: AppCopy.onboardingWhatIsSasuTitle,
                    body: AppCopy.onboardingWhatIsSasuBody
                )
                featureSummary
                privacyBlurb
            }
        case .backend:
            VStack(alignment: .leading, spacing: 16) {
                onboardingHeader(
                    title: AppCopy.onboardingBackendTitle,
                    body: AppCopy.onboardingBackendBody
                )
                aiBackendSetup(showHeader: false)
            }
        case .keyboard:
            VStack(alignment: .leading, spacing: 16) {
                onboardingHeader(
                    title: AppCopy.onboardingKeyboardTitle,
                    body: AppCopy.onboardingKeyboardBody
                )
                if let guide = SetupGuide.named("keyboard", language: AppCopy.guideLanguage) {
                    SetupGuideCard(guide: guide, caption: AppCopy.keyboardGuideCaption)
                }
                setup
            }
        case .shortcut:
            VStack(alignment: .leading, spacing: 16) {
                onboardingHeader(
                    title: AppCopy.onboardingShortcutTitle,
                    body: AppCopy.actionButtonBody
                )
                if let guide = SetupGuide.named("shortcut", language: AppCopy.guideLanguage) {
                    SetupGuideCard(guide: guide, caption: AppCopy.shortcutGuideCaption)
                }
                actionButtonSteps
            }
        case .done:
            VStack(alignment: .leading, spacing: 16) {
                onboardingHeader(
                    title: AppCopy.onboardingDoneTitle
                )
                featureSummary
            }
        }
    }

    private func onboardingHeader(title: String, body: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.largeTitle.bold())
                .fixedSize(horizontal: false, vertical: true)

            if let body, !body.isEmpty {
                Text(body)
                    .foregroundStyle(.primary)
            }
        }
    }

    private func moveOnboardingForward() {
        // Leaving the backend step: the permission question for the backend chosen there,
        // the default included. Either answer moves on; Setup keeps the choice.
        if onboardingStep == .backend, !AIBackendSettings.isSharingAllowed(for: selectedAIBackend) {
            advancesOnboardingAfterSharingPrompt = true
            askToAllowSharingIfNeeded(for: selectedAIBackend)
            return
        }

        advanceOnboarding()
    }

    private func advanceOnboarding() {
        guard let nextStep = OnboardingStep(rawValue: onboardingStep.rawValue + 1) else {
            completeOnboarding()
            return
        }

        onboardingStepValue = nextStep.rawValue
    }

    private func moveOnboardingBack() {
        guard let previousStep = OnboardingStep(rawValue: onboardingStep.rawValue - 1) else {
            return
        }

        onboardingStepValue = previousStep.rawValue
    }

    private func completeOnboarding() {
        hasCompletedOnboarding = true
        onboardingStepValue = OnboardingStep.intro.rawValue
        selectedTab = .intro
        selectedTabValue = ContentTab.intro.rawValue
        askToAllowSharingOnce()
    }

    private func restartOnboarding() {
        onboardingStepValue = OnboardingStep.intro.rawValue
        hasCompletedOnboarding = false
    }

    private var introTab: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    introHero
                    featureSummary
                    privacyBlurb
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(AppCopy.introTitle)
        }
    }

    private var setupTab: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Button(action: restartOnboarding) {
                        Label(AppCopy.runSetupGuideAgain, systemImage: "list.bullet.clipboard")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.bordered)

                    aiBackendSetup()

                    Picker(AppCopy.setupTitle, selection: $selectedSetupPane) {
                        Text(AppCopy.screenshotsPane).tag(SetupPane.screenshots)
                        Text(AppCopy.textSelectionsPane).tag(SetupPane.textSelections)
                    }
                    .pickerStyle(.segmented)

                    if selectedSetupPane == .screenshots {
                        actionButtonSetup
                    } else {
                        textSelectionSetup
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(AppCopy.setupTitle)
        }
    }

    private var textSelectionSetup: some View {
        VStack(alignment: .leading, spacing: 24) {
            hero
            setup
        }
    }

    private func aiBackendSetup(showHeader: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if showHeader {
                Label(AppCopy.aiBackendTitle, systemImage: "brain")
                    .font(.title2.bold())
            }

            VStack(spacing: 10) {
                ForEach(AIBackend.allCases) { backend in
                    Button {
                        selectedAIBackend = backend
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: selectedAIBackend == backend ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selectedAIBackend == backend ? Color.accentColor : .secondary)
                                .padding(.top, 1)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(AppCopy.aiBackendOptionTitle(backend))
                                    .font(.headline)
                                    .foregroundStyle(.primary)

                                Text(AppCopy.aiBackendOptionDetail(backend))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()
                        }
                        .padding(12)
                        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }

            if selectedAIBackend == .openAI {
                HStack(spacing: 10) {
                    SecureField(AppCopy.openAIAPIKeyPlaceholder, text: $openAIAPIKey)
                        .focused($focusedAPIKeyField, equals: .openAI)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.password)
                        .submitLabel(.done)
                        .onSubmit {
                            focusedAPIKeyField = nil
                        }

                    if !openAIAPIKey.isEmpty {
                        Button(role: .destructive) {
                            openAIAPIKey = ""
                            focusedAPIKeyField = nil
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.red)
                        .accessibilityLabel(AppCopy.removeAPIKey)
                    }
                }
                .padding(12)
                .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))

                VStack(alignment: .leading, spacing: 8) {
                    Text(AppCopy.speedTitle)

                    Picker(AppCopy.speedTitle, selection: $openAISpeed) {
                        ForEach(OpenAISpeed.allCases) { speed in
                            Text(AppCopy.openAISpeedName(speed)).tag(speed)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    Text(AppCopy.openAISpeedDetail(openAISpeed))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))

                Text(AppCopy.openAIModelNote)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if selectedAIBackend == .claudeOpus {
                HStack(spacing: 10) {
                    SecureField(AppCopy.claudeAPIKeyPlaceholder, text: $claudeAPIKey)
                        .focused($focusedAPIKeyField, equals: .claude)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.password)
                        .submitLabel(.done)
                        .onSubmit {
                            focusedAPIKeyField = nil
                        }

                    if !claudeAPIKey.isEmpty {
                        Button(role: .destructive) {
                            claudeAPIKey = ""
                            focusedAPIKeyField = nil
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.red)
                        .accessibilityLabel(AppCopy.removeAPIKey)
                    }
                }
                .padding(12)
                .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))

                Toggle(isOn: $claudeFastEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AppCopy.claudeFastTitle)
                        Text(AppCopy.claudeFastDetail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            } else if selectedAIBackend == .sasuCloud {
                sasuCloudSetup
            }

            sharingPermission(recipient: selectedAIBackend.sharingRecipient)

            Text(AppCopy.aiBackendStorageNote)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var sasuCloudSetup: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(AppCopy.sasuCloudExplanation)
                .font(.footnote)
                .foregroundStyle(.secondary)

            if sasuCloudIsSetUp {
                Label(AppCopy.sasuCloudOn(dailyLimit: sasuCloudDailyLimit), systemImage: "checkmark.seal.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.green)

                if sasuCloudIsLimited {
                    Text(AppCopy.sasuCloudLimitReached)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            } else if SasuCloudInstall.isSupported {
                Button {
                    turnOnSasuCloud()
                } label: {
                    HStack(spacing: 8) {
                        if isTurningOnSasuCloud {
                            ProgressView()
                        }

                        Text(AppCopy.sasuCloudTurnOn)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isTurningOnSasuCloud)
            } else {
                Text(AppCopy.sasuCloudUnsupported)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            if let sasuCloudMessage {
                Text(sasuCloudMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    /// The daily limit to show: the token's, unless an invite, which has none, stands in.
    private static var currentSasuCloudDailyLimit: Int? {
        SasuCloud.inviteCode.isEmpty ? SasuCloud.token()?.dailyLimit : nil
    }

    private func refreshSasuCloudState() {
        refreshSharingState()
        sasuCloudIsSetUp = SasuCloud.isSetUp
        sasuCloudDailyLimit = Self.currentSasuCloudDailyLimit
        sasuCloudIsLimited = SasuCloud.limitedUntil() != nil
    }

    /// When Sasu opens: a token that is nearly over is renewed, Sasu Private Cloud is
    /// turned on if it's the backend in use, and the enclave is verified ahead of the
    /// first request.
    private func refreshSasuCloud() {
        refreshSasuCloudState()
        Task {
            await SasuCloudInstall.renewIfNeeded()
            refreshSasuCloudState()
            SasuCloud.warmIfSelected()
            turnOnSasuCloudIfNeeded()
        }
    }

    /// Sasu Private Cloud is the default, so it is turned on without being asked: once
    /// each launch, and when it's chosen. The button stays for another try.
    private func turnOnSasuCloudIfNeeded() {
        guard selectedAIBackend == .sasuCloud,
              !SasuCloud.isSetUp,
              SasuCloudInstall.isSupported,
              !isTurningOnSasuCloud,
              !didTryTurningOnSasuCloud
        else {
            return
        }

        didTryTurningOnSasuCloud = true
        turnOnSasuCloud()
    }

    private func turnOnSasuCloud() {
        isTurningOnSasuCloud = true
        sasuCloudMessage = nil

        Task {
            let result = await SasuCloudInstall.register()
            isTurningOnSasuCloud = false
            refreshSasuCloudState()

            switch result {
            case .success:
                SasuCloud.warmIfSelected()
            case .failure(let problem):
                sasuCloudMessage = AppCopy.sasuCloudProblem(problem)
            }
        }
    }

    /// A `sasu://cloud-invite?code=…` link: the invite is checked with the relay,
    /// saved, and Sasu Private Cloud chosen.
    private func handleSasuCloudInvite(_ url: URL) {
        selectedTab = .setup
        selectedAIBackend = .sasuCloud

        guard let code = SasuCloudInstall.inviteCode(in: url) else {
            sasuCloudMessage = AppCopy.sasuCloudInviteInvalid
            return
        }

        sasuCloudMessage = nil
        Task {
            switch await SasuCloudInstall.check(invite: code) {
            case .valid:
                SasuCloud.inviteCode = code
                refreshSasuCloudState()
                SasuCloud.warmIfSelected()
            case .invalid:
                sasuCloudMessage = AppCopy.sasuCloudInviteInvalid
            case .unreachable:
                sasuCloudMessage = AppCopy.sasuCloudProblem(.unreachable)
            }
        }
    }

    private var historyTab: some View {
        NavigationStack(path: $historyPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker(AppCopy.historyTitle, selection: $selectedHistoryPane) {
                        Text(AppCopy.screenshotsPane).tag(HistoryPane.screenshots)
                        Text(AppCopy.textEditsPane).tag(HistoryPane.textEdits)
                    }
                    .pickerStyle(.segmented)

                    if selectedHistoryPane == .screenshots && analysisStatus.phase == .running {
                        analysisProgressView
                    }

                    if selectedHistoryPane == .screenshots {
                        screenshotHistoryList
                    } else {
                        textEditHistoryList
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle(AppCopy.historyTitle)
            .navigationDestination(for: UUID.self) { analysisID in
                AnalysisDetailView(analysisID: analysisID)
            }
        }
    }

    @ViewBuilder
    private var screenshotHistoryList: some View {
        if screenshotAnalyses.isEmpty {
            ContentUnavailableView(
                AppCopy.noHistoryTitle,
                systemImage: "doc.text.magnifyingglass",
                description: Text(AppCopy.noHistoryBody)
            )
            .frame(maxWidth: .infinity)
            .padding(.top, 48)
        } else {
            ForEach(groupedAnalyses) { group in
                VStack(alignment: .leading, spacing: 10) {
                    Text(group.title)
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)

                    ForEach(group.analyses) { analysis in
                        NavigationLink(value: analysis.id) {
                            AnalysisHistoryCard(analysis: analysis)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var textEditHistoryList: some View {
        if textEditHistory.isEmpty {
            ContentUnavailableView(
                AppCopy.noTextEditHistoryTitle,
                systemImage: "text.cursor",
                description: Text(AppCopy.noTextEditHistoryBody)
            )
            .frame(maxWidth: .infinity)
            .padding(.top, 48)
        } else {
            ForEach(groupedTextEdits) { group in
                VStack(alignment: .leading, spacing: 10) {
                    Text(group.title)
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)

                    ForEach(group.items) { item in
                        TextEditHistoryCard(item: item)
                    }
                }
            }
        }
    }

    private var analysisProgressView: some View {
        HStack(spacing: 12) {
            ProgressView()

            VStack(alignment: .leading, spacing: 2) {
                Text(AppCopy.analysisRunningTitle)
                    .font(.headline)

                Text(analysisStatus.message ?? AppCopy.analysisRunningBody(backendName: AIBackendSettings.selectedBackend.displayName, isImage: true))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AppCopy.heroTitle)
                .font(.largeTitle.bold())
                .fixedSize(horizontal: false, vertical: true)

            Text(AppCopy.heroSubtitle)
                .font(.body)
                .foregroundStyle(.secondary)
        }
    }

    private var introHero: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AppCopy.introSubtitle)
                .font(.body)
                .foregroundStyle(.secondary)
        }
    }

    private var featureSummary: some View {
        VStack(alignment: .leading, spacing: 12) {
            FeatureRow(
                systemImage: "photo",
                title: AppCopy.screenshotsPane,
                description: AppCopy.introScreenshotsFeature
            )

            FeatureRow(
                systemImage: "text.cursor",
                title: AppCopy.textSelectionsPane,
                description: AppCopy.introTextSelectionsFeature
            )
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(AppCopy.enableKeyboard, systemImage: "keyboard")
                .font(.title2.bold())

            Button(action: openSettings) {
                Label(AppCopy.openSettings, systemImage: "gear")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)

            StepView(number: 1, text: AppCopy.stepOpenSettings)
            StepView(number: 2, text: AppCopy.stepAddKeyboard)
            StepView(number: 3, text: AppCopy.stepSwitchKeyboard)
            StepView(number: 4, text: AppCopy.stepTranslate)
        }
    }

    private var actionButtonSetup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(AppCopy.actionButtonTitle, systemImage: "button.programmable")
                .font(.title2.bold())

            Text(AppCopy.actionButtonBody)
                .foregroundStyle(.secondary)

            actionButtonSteps
        }
    }

    private var actionButtonSteps: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: addShortcut) {
                Label(AppCopy.addShortcut, systemImage: "plus.square.on.square")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)

            if isAnalyzingShortcutText {
                Label(AppCopy.analyzingShortcutText, systemImage: "sparkles")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if let shortcutStatusMessage {
                Text(shortcutStatusMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            StepView(number: 1, text: AppCopy.stepAddShortcut)
            StepView(number: 2, text: AppCopy.stepActionButton)
            StepView(number: 3, text: AppCopy.stepChooseShortcut)

            Text(AppCopy.actionButtonFooter)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
            return
        }

        UIApplication.shared.open(url)
    }

    /// The ready-made Shortcut: Take Screenshot, then Analyze Image with Sasu. Shortcuts
    /// opens the link to its Add Shortcut page.
    private func addShortcut() {
        guard let url = URL(string: "https://www.icloud.com/shortcuts/215f2d78e18f4104beb706c3af904a30") else {
            return
        }

        UIApplication.shared.open(url)
    }

    private func handleIncomingURL(_ url: URL) {
        // "yubi" is the app's first name: its links still open.
        guard let scheme = url.scheme?.lowercased(), SasuCloudInstall.urlSchemes.contains(scheme) else {
            return
        }

        let route = url.host?.lowercased() ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()

        if route == "cloud-invite" {
            handleSasuCloudInvite(url)
            return
        }

        #if DEBUG
        // sasu://cloud-dev?base=http://localhost:8787 points Sasu Private Cloud at a
        // relay run on this Mac; sasu://cloud-dev puts it back.
        if route == "cloud-dev" {
            let base = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "base" })?.value
            AIBackendSettings.sharedDefaults.set(base, forKey: SasuCloud.debugBaseURLKey)
            return
        }
        #endif

        guard route.isEmpty || route == "analyze" || route == "analyze-clipboard" else {
            shortcutURLLogger.warning("Ignoring unsupported URL route: \(route, privacy: .public)")
            return
        }

        let text = textParameter(from: url) ?? UIPasteboard.general.string
        let trimmedText = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        guard !trimmedText.isEmpty else {
            shortcutURLLogger.warning("Shortcut URL opened without text")
            shortcutStatusMessage = AppCopy.noShortcutText
            return
        }

        shortcutURLLogger.info("Shortcut URL analysis started; characters=\(trimmedText.count, privacy: .public)")
        isAnalyzingShortcutText = true
        shortcutStatusMessage = nil
        ScreenshotAnalysisStatusStore.markRunning(AppCopy.analyzingShortcutText)

        Task {
            do {
                let result = try await ScreenshotTextAnalyzer.analyze(trimmedText)
                let analysis = ScreenshotAnalysis(date: Date(), detectedText: trimmedText, result: result)
                ScreenshotAnalysisStore.save(analysis)
                ScreenshotAnalysisStatusStore.markCompleted(AppCopy.shortcutAnalysisComplete)

                await MainActor.run {
                    analyses = ScreenshotAnalysisStore.loadHistory()
                    analysisStatus = ScreenshotAnalysisStatusStore.load()
                    isAnalyzingShortcutText = false
                    shortcutStatusMessage = AppCopy.shortcutAnalysisComplete
                }
                shortcutURLLogger.info("Shortcut URL analysis completed; resultCharacters=\(result.count, privacy: .public)")
            } catch {
                await MainActor.run {
                    analysisStatus = ScreenshotAnalysisStatusStore.load()
                    isAnalyzingShortcutText = false
                    shortcutStatusMessage = AppCopy.shortcutAnalysisFailed
                }
                ScreenshotAnalysisStatusStore.markFailed(AppCopy.shortcutAnalysisFailed)
                shortcutURLLogger.error("Shortcut URL analysis failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func textParameter(from url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first { $0.name == "text" }?
            .value
    }

    private func refreshAnalysisState() {
        analyses = ScreenshotAnalysisStore.loadHistory()
        textEditHistory = TextEditHistoryStore.loadHistory()
        analysisStatus = ScreenshotAnalysisStatusStore.load()
        removeStaleHistoryPathIfNeeded()
        navigateToActiveAnalysisIfNeeded()
        resumePendingAnalysesIfNeeded()
    }

    private func restoreNavigationState() {
        let bootstrap = Self.bootstrapNavigation(
            selectedTabValue: selectedTabValue,
            selectedSetupPaneValue: selectedSetupPaneValue,
            selectedHistoryPaneValue: selectedHistoryPaneValue,
            selectedHistoryAnalysisID: selectedHistoryAnalysisID
        )
        analyses = bootstrap.analyses
        textEditHistory = TextEditHistoryStore.loadHistory()
        analysisStatus = bootstrap.analysisStatus
        selectedTab = bootstrap.selectedTab
        selectedSetupPane = bootstrap.selectedSetupPane
        selectedHistoryPane = bootstrap.selectedHistoryPane
        historyPath = bootstrap.historyPath

        if bootstrap.didForceRunningAnalysis,
           let analysisID = bootstrap.historyPath.last {
            // Persist so warm launches and back navigation stay on this run.
            hasCompletedOnboarding = true
            selectedTabValue = ContentTab.history.rawValue
            selectedHistoryPaneValue = HistoryPane.screenshots.rawValue
            selectedHistoryAnalysisID = analysisID.uuidString
            autoNavigatedAnalysisIDs.insert(analysisID)
        }
    }

    private func removeStaleHistoryPathIfNeeded() {
        guard let analysisID = historyPath.last else {
            return
        }

        if !analyses.contains(where: { $0.id == analysisID }) {
            historyPath = []
            selectedHistoryAnalysisID = ""
        }
    }

    private func navigateToActiveAnalysisIfNeeded() {
        guard analysisStatus.phase == .running
                || analysisStatus.phase == .completed
                || analysisStatus.phase == .failed,
              let analysisID = analysisStatus.analysisID,
              analyses.contains(where: { $0.id == analysisID })
        else {
            return
        }

        // Open each run once so an Action Button launch lands on it, then leave
        // navigation to the user so they can always back out of a slow or failing run.
        if !autoNavigatedAnalysisIDs.contains(analysisID) {
            autoNavigatedAnalysisIDs.insert(analysisID)
            presentAnalysis(analysisID)
        }

        // A finished run has been shown, so don't reopen it on every launch.
        if analysisStatus.phase != .running {
            ScreenshotAnalysisStatusStore.markIdle()
            analysisStatus = .idle
        }
    }

    private func presentAnalysis(_ analysisID: UUID) {
        hasCompletedOnboarding = true
        onboardingStepValue = OnboardingStep.intro.rawValue
        selectedHistoryPane = .screenshots
        selectedHistoryPaneValue = HistoryPane.screenshots.rawValue
        selectedTab = .history
        selectedTabValue = ContentTab.history.rawValue
        selectedHistoryAnalysisID = analysisID.uuidString

        if historyPath != [analysisID] {
            historyPath = [analysisID]
        }
    }

    private struct BootstrapNavigation {
        let analyses: [ScreenshotAnalysis]
        let analysisStatus: ScreenshotAnalysisStatus
        let selectedTab: ContentTab
        let selectedSetupPane: SetupPane
        let selectedHistoryPane: HistoryPane
        let historyPath: [UUID]
        let didForceRunningAnalysis: Bool
    }

    private static func bootstrapNavigation(
        selectedTabValue: String = UserDefaults.standard.string(forKey: "YubiSelectedTab") ?? ContentTab.intro.rawValue,
        selectedSetupPaneValue: String = UserDefaults.standard.string(forKey: "YubiSelectedSetupPane") ?? SetupPane.screenshots.rawValue,
        selectedHistoryPaneValue: String = UserDefaults.standard.string(forKey: "YubiSelectedHistoryPane") ?? HistoryPane.screenshots.rawValue,
        selectedHistoryAnalysisID: String = UserDefaults.standard.string(forKey: "YubiSelectedHistoryAnalysisID") ?? ""
    ) -> BootstrapNavigation {
        let analyses = ScreenshotAnalysisStore.loadHistory()
        let analysisStatus = ScreenshotAnalysisStatusStore.load()
        let setupPane = SetupPane(rawValue: selectedSetupPaneValue) ?? .screenshots

        if analysisStatus.phase == .running,
           let analysisID = analysisStatus.analysisID,
           analyses.contains(where: { $0.id == analysisID }) {
            return BootstrapNavigation(
                analyses: analyses,
                analysisStatus: analysisStatus,
                selectedTab: .history,
                selectedSetupPane: setupPane,
                selectedHistoryPane: .screenshots,
                historyPath: [analysisID],
                didForceRunningAnalysis: true
            )
        }

        let selectedTab = ContentTab(rawValue: selectedTabValue) ?? .intro
        let historyPane = HistoryPane(rawValue: selectedHistoryPaneValue) ?? .screenshots
        let historyPath: [UUID]
        if selectedTab == .history,
           let analysisID = UUID(uuidString: selectedHistoryAnalysisID),
           analyses.contains(where: { $0.id == analysisID }) {
            historyPath = [analysisID]
        } else {
            historyPath = []
        }

        return BootstrapNavigation(
            analyses: analyses,
            analysisStatus: analysisStatus,
            selectedTab: selectedTab,
            selectedSetupPane: setupPane,
            selectedHistoryPane: historyPane,
            historyPath: historyPath,
            didForceRunningAnalysis: false
        )
    }

    private func resumePendingAnalysesIfNeeded() {
        guard resumingAnalysisIDs.isEmpty else {
            return
        }

        let currentStatus = analysisStatus
        let pendingAnalyses = analyses.filter { analysis in
            !analysis.isComplete
                && (
                    !analysis.detectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || analysis.imageFilename != nil
                )
                && !resumingAnalysisIDs.contains(analysis.id)
                && analysis.failureMessage == nil
        }

        guard let analysis = pendingAnalyses.first(where: { $0.id == currentStatus.analysisID }) ?? pendingAnalyses.first else {
            return
        }

        resumingAnalysisIDs.insert(analysis.id)
        ScreenshotAnalysisStatusStore.markRunning(
            AppCopy.analysisRunningBody(
                backendName: AIBackendSettings.selectedBackend.displayName,
                isImage: analysis.imageFilename != nil
            ),
            analysisID: analysis.id
        )
        let backgroundTask = AnalysisBackgroundTask(name: "Screenshot analysis")

        Task {
            let notificationAuthorizationTask = Task {
                await ScreenshotAnalysisNotificationService.requestAuthorizationIfNeeded()
            }

            do {
                let resumedAnalysis = try await resumedScreenshotAnalysis(
                    for: analysis,
                    status: { message in
                        ScreenshotAnalysisStatusStore.markRunning(message, analysisID: analysis.id)
                    },
                    partialResult: { partialResult in
                        ScreenshotAnalysisStore.save(ScreenshotAnalysis(
                            id: analysis.id,
                            date: analysis.date,
                            detectedText: analysis.detectedText,
                            result: partialResult,
                            imageFilename: analysis.imageFilename,
                            isComplete: false
                        ))
                    }
                )
                ScreenshotAnalysisStore.save(ScreenshotAnalysis(
                    id: analysis.id,
                    date: analysis.date,
                    detectedText: resumedAnalysis.detectedText,
                    result: resumedAnalysis.result,
                    imageFilename: analysis.imageFilename,
                    isComplete: true
                ))
                ScreenshotAnalysisStatusStore.markCompleted(AppCopy.shortcutAnalysisComplete, analysisID: analysis.id)
                await notificationAuthorizationTask.value
                await ScreenshotAnalysisNotificationService.notifyCompleted(analysisID: analysis.id)

                await MainActor.run {
                    backgroundTask.end()
                    resumingAnalysisIDs.remove(analysis.id)
                    refreshAnalysisState()
                }
            } catch {
                notificationAuthorizationTask.cancel()
                let message = AppCopy.analysisFailedMessage(error)
                // Record the failure on the analysis itself so it is never auto-retried.
                let latest = ScreenshotAnalysisStore.loadHistory().first { $0.id == analysis.id } ?? analysis
                ScreenshotAnalysisStore.save(ScreenshotAnalysis(
                    id: analysis.id,
                    date: analysis.date,
                    detectedText: latest.detectedText,
                    result: latest.result,
                    imageFilename: analysis.imageFilename,
                    isComplete: false,
                    failureMessage: message
                ))
                ScreenshotAnalysisStatusStore.markFailed(message, analysisID: analysis.id)

                await MainActor.run {
                    backgroundTask.end()
                    resumingAnalysisIDs.remove(analysis.id)
                    refreshAnalysisState()
                }
                shortcutURLLogger.error("Foreground analysis resume failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func resumedScreenshotAnalysis(
        for analysis: ScreenshotAnalysis,
        status: AIBackendClient.StatusHandler? = nil,
        partialResult: AIBackendClient.PartialResultHandler? = nil
    ) async throws -> (detectedText: String, result: String) {
        if let imageData = ScreenshotAnalysisStore.imageData(for: analysis),
           let cgImage = UIImage(data: imageData)?.cgImage {
            let imageAnalysis = try await ScreenshotTextAnalyzer.analyzeImage(
                cgImage,
                status: status,
                partialResult: partialResult
            )
            return (
                detectedText: imageAnalysis.transcript.isEmpty ? analysis.detectedText : imageAnalysis.transcript,
                result: imageAnalysis.result
            )
        }

        let result = try await ScreenshotTextAnalyzer.analyze(
            analysis.detectedText,
            status: status,
            partialResult: partialResult
        )
        return (detectedText: analysis.detectedText, result: result)
    }

    private var groupedAnalyses: [AnalysisDayGroup] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: screenshotAnalyses) { analysis in
            calendar.startOfDay(for: analysis.date)
        }

        return grouped.keys
            .sorted(by: >)
            .map { day in
                AnalysisDayGroup(
                    date: day,
                    title: title(forAnalysisDay: day),
                    analyses: (grouped[day] ?? []).sorted { $0.date > $1.date }
                )
            }
    }

    private var screenshotAnalyses: [ScreenshotAnalysis] {
        analyses.filter { $0.imageFilename != nil }
    }

    private var groupedTextEdits: [TextEditDayGroup] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: textEditHistory) { item in
            calendar.startOfDay(for: item.date)
        }

        return grouped.keys
            .sorted(by: >)
            .map { day in
                TextEditDayGroup(
                    date: day,
                    title: title(forAnalysisDay: day),
                    items: (grouped[day] ?? []).sorted { $0.date > $1.date }
                )
            }
    }

    private func title(forAnalysisDay day: Date) -> String {
        let calendar = Calendar.current

        if calendar.isDateInToday(day) {
            return AppCopy.todaySection
        }

        if calendar.isDateInYesterday(day) {
            return AppCopy.yesterdaySection
        }

        return day.formatted(date: .abbreviated, time: .omitted)
    }

    private var privacyBlurb: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(AppCopy.privacyTitle, systemImage: "lock.shield")
                .font(.title2.bold())

            Text(AppCopy.privacyBody)

            Link(destination: URL(string: "https://github.com/littlebobert/yubi")!) {
                Text(AppCopy.githubRepoLink)
            }
            .font(.callout)
        }
        .font(.body)
    }
}

private enum AppCopy {
    private enum InterfaceLanguage {
        case english
        case japanese
        case chineseSimplified
        case chineseTraditional
        case korean

        static var current: InterfaceLanguage {
            let identifier = Locale.preferredLanguages.first?.lowercased() ?? Locale.current.identifier.lowercased()

            if identifier.hasPrefix("ja") {
                return .japanese
            }

            if identifier.hasPrefix("ko") {
                return .korean
            }

            if identifier.hasPrefix("zh") {
                if identifier.contains("hant")
                    || identifier.contains("-tw")
                    || identifier.contains("_tw")
                    || identifier.contains("-hk")
                    || identifier.contains("_hk")
                    || identifier.contains("-mo")
                    || identifier.contains("_mo") {
                    return .chineseTraditional
                }

                return .chineseSimplified
            }

            return .english
        }
    }

    static var title: String {
        localized(
            en: "Sasu Keyboard",
            ja: "Sasuキーボード",
            zhHans: "Sasu 键盘",
            zhHant: "Sasu 鍵盤",
            ko: "Sasu 키보드"
        )
    }

    static var onboardingTitle: String {
        localized(
            en: "Set Up Sasu",
            ja: "Sasuを設定",
            zhHans: "设置 Sasu",
            zhHant: "設定 Sasu",
            ko: "Sasu 설정"
        )
    }

    static func onboardingStepLabel(current: Int, total: Int) -> String {
        localized(
            en: "Step \(current) of \(total)",
            ja: "\(total)ステップ中\(current)",
            zhHans: "第 \(current) 步，共 \(total) 步",
            zhHant: "第 \(current) 步，共 \(total) 步",
            ko: "\(total)단계 중 \(current)단계"
        )
    }

    static var onboardingBackendTitle: String {
        localized(
            en: "Choose your AI backend",
            ja: "AIバックエンドを選択",
            zhHans: "选择你的 AI 后端",
            zhHant: "選擇你的 AI 後端",
            ko: "AI 백엔드 선택"
        )
    }

    static var onboardingWhatIsSasuTitle: String {
        localized(
            en: "What is Sasu?",
            ja: "Sasuとは？",
            zhHans: "Sasu 是什么？",
            zhHant: "Sasu 是什麼？",
            ko: "Sasu란?"
        )
    }

    static var onboardingWhatIsSasuBody: String {
        localized(
            en: "Sasu translates screenshots and selected text. Use Shortcuts for screenshots, or the Sasu keyboard for text you select in any app.",
            ja: "Sasuはスクリーンショットと選択したテキストを翻訳します。スクリーンショットにはショートカットを、任意のアプリで選択したテキストにはSasuキーボードを使います。",
            zhHans: "Sasu 可以翻译截图和选中的文本。截图使用快捷指令，任何 App 中选中的文本使用 Sasu 键盘。",
            zhHant: "Sasu 可以翻譯截圖和選取的文字。截圖使用捷徑，任何 App 中選取的文字使用 Sasu 鍵盤。",
            ko: "Sasu는 스크린샷과 선택한 텍스트를 번역합니다. 스크린샷은 단축어를, 어느 앱에서든 선택한 텍스트는 Sasu 키보드를 사용하세요."
        )
    }

    static var onboardingBackendBody: String {
        localized(
            en: "Sasu Private Cloud is private and free, with a daily limit. Your own OpenAI or Anthropic API key gives the best translations.",
            ja: "Sasu Private Cloudはプライベートで無料、1日の上限があります。ご自身のOpenAIまたはAnthropicのAPIキーを使うと、翻訳品質が最も高くなります。",
            zhHans: "Sasu Private Cloud 私密且免费，每日有用量上限。使用你自己的 OpenAI 或 Anthropic API 密钥可获得最佳翻译。",
            zhHant: "Sasu Private Cloud 私密且免費，每日有用量上限。使用你自己的 OpenAI 或 Anthropic API 金鑰可獲得最佳翻譯。",
            ko: "Sasu Private Cloud는 비공개이며 무료이고, 일일 사용 한도가 있습니다. 직접 발급받은 OpenAI 또는 Anthropic API 키를 사용하면 가장 좋은 번역을 얻을 수 있습니다."
        )
    }

    static var onboardingKeyboardTitle: String {
        localized(
            en: "Enable text selection translation",
            ja: "テキスト選択翻訳を有効にする",
            zhHans: "启用文本选择翻译",
            zhHant: "啟用文字選取翻譯",
            ko: "텍스트 선택 번역 활성화"
        )
    }

    static var onboardingKeyboardBody: String {
        localized(
            en: "Add Sasu as a keyboard so you can select text in any app, switch to Sasu, and translate it in place.",
            ja: "Sasuをキーボードとして追加すると、任意のアプリでテキストを選択し、Sasuに切り替えてその場で翻訳できます。",
            zhHans: "将 Sasu 添加为键盘后，你可以在任何 App 中选择文本，切换到 Sasu，并就地翻译。",
            zhHant: "將 Sasu 加入為鍵盤後，你可以在任何 App 中選取文字，切換到 Sasu，並就地翻譯。",
            ko: "Sasu를 키보드로 추가하면 어느 앱에서든 텍스트를 선택하고 Sasu로 전환해 바로 번역할 수 있습니다."
        )
    }

    static var onboardingShortcutTitle: String {
        localized(
            en: "Set up screenshot translation",
            ja: "スクリーンショット翻訳を設定",
            zhHans: "设置截图翻译",
            zhHant: "設定截圖翻譯",
            ko: "스크린샷 번역 설정"
        )
    }

    static var onboardingDoneTitle: String {
        localized(
            en: "You are ready",
            ja: "準備完了",
            zhHans: "准备就绪",
            zhHant: "準備就緒",
            ko: "준비 완료"
        )
    }

    static var skipOnboarding: String {
        localized(
            en: "Skip for Now",
            ja: "今はスキップ",
            zhHans: "暂时跳过",
            zhHant: "暫時跳過",
            ko: "지금은 건너뛰기"
        )
    }

    static var backButton: String {
        localized(
            en: "Back",
            ja: "戻る",
            zhHans: "返回",
            zhHant: "返回",
            ko: "뒤로"
        )
    }

    static var nextButton: String {
        localized(
            en: "Next",
            ja: "次へ",
            zhHans: "下一步",
            zhHant: "下一步",
            ko: "다음"
        )
    }

    static var doneButton: String {
        localized(
            en: "Done",
            ja: "完了",
            zhHans: "完成",
            zhHant: "完成",
            ko: "완료"
        )
    }

    static var runSetupGuideAgain: String {
        localized(
            en: "Run Setup Guide Again",
            ja: "設定ガイドを再実行",
            zhHans: "重新运行设置指南",
            zhHant: "重新執行設定指南",
            ko: "설정 가이드 다시 실행"
        )
    }

    static var introTab: String {
        localized(
            en: "Intro",
            ja: "紹介",
            zhHans: "简介",
            zhHant: "簡介",
            ko: "소개"
        )
    }

    static var introTitle: String {
        localized(
            en: "Sasu Translation",
            ja: "Sasu翻訳",
            zhHans: "Sasu 翻译",
            zhHant: "Sasu 翻譯",
            ko: "Sasu 번역"
        )
    }

    static var introSubtitle: String {
        localized(
            en: "Two quick ways to translate what you are looking at.",
            ja: "見ている内容をすばやく翻訳する2つの方法。",
            zhHans: "两种快速翻译当前内容的方式。",
            zhHant: "兩種快速翻譯目前內容的方式。",
            ko: "보고 있는 내용을 빠르게 번역하는 두 가지 방법."
        )
    }

    static var introScreenshotsFeature: String {
        localized(
            en: "Analyze a screenshot from Shortcuts, then get a summary and translation.",
            ja: "ショートカットからスクリーンショットを解析し、要約と翻訳を表示します。",
            zhHans: "从快捷指令分析截图，然后获取摘要和翻译。",
            zhHant: "從捷徑分析截圖，然後取得摘要和翻譯。",
            ko: "단축어에서 스크린샷을 분석한 뒤 요약과 번역을 받습니다."
        )
    }

    static var introTextSelectionsFeature: String {
        localized(
            en: "Select text in any app, switch to Sasu, and translate it in place.",
            ja: "任意のアプリでテキストを選択し、Sasuに切り替えて、その場で翻訳します。",
            zhHans: "在任何 App 中选中文本，切换到 Sasu，并就地翻译。",
            zhHant: "在任何 App 中選取文字，切換到 Sasu，並就地翻譯。",
            ko: "어느 앱에서든 텍스트를 선택하고 Sasu로 전환해 바로 번역합니다."
        )
    }

    static var aiBackendTitle: String {
        localized(
            en: "AI Backend",
            ja: "AIバックエンド",
            zhHans: "AI 后端",
            zhHant: "AI 後端",
            ko: "AI 백엔드"
        )
    }

    static func aiBackendOptionTitle(_ backend: AIBackend) -> String {
        switch backend {
        case .sasuCloud:
            return SasuCloud.displayName
        case .openAI:
            return "OpenAI"
        case .claudeOpus:
            return "Claude Opus 5.5"
        }
    }

    static func aiBackendOptionDetail(_ backend: AIBackend) -> String {
        switch backend {
        case .sasuCloud:
            return localized(
                en: "private and free, with a daily limit",
                ja: "プライベートで無料、1日の上限あり",
                zhHans: "私密且免费，每日有用量上限",
                zhHant: "私密且免費，每日有用量上限",
                ko: "비공개이며 무료, 일일 사용 한도 있음"
            )
        case .openAI:
            return localized(
                en: "your own API key, lower cost",
                ja: "自分のAPIキー、低コスト",
                zhHans: "使用自己的 API 密钥，成本较低",
                zhHant: "使用自己的 API 金鑰，成本較低",
                ko: "내 API 키 사용, 비용 낮음"
            )
        case .claudeOpus:
            return localized(
                en: "your own API key, higher cost",
                ja: "自分のAPIキー、高コスト",
                zhHans: "使用自己的 API 密钥，成本较高",
                zhHant: "使用自己的 API 金鑰，成本較高",
                ko: "내 API 키 사용, 비용 높음"
            )
        }
    }

    static var sasuCloudExplanation: String {
        localized(
            en: "Your iPhone encrypts what you translate and sends it to a private hardware enclave run by Tinfoil. It's built so that neither Tinfoil nor Sasu's server can read it. Free, with a daily limit.",
            ja: "翻訳する内容はiPhone上で暗号化され、Tinfoilが運用するプライベートなハードウェアエンクレーブに送信されます。TinfoilもSasuのサーバーも内容を読めない仕組みです。無料で、1日の上限があります。",
            zhHans: "你的 iPhone 会加密要翻译的内容，并将其发送到由 Tinfoil 运行的私有硬件安全区。其设计使 Tinfoil 和 Sasu 的服务器都无法读取内容。免费，每日有用量上限。",
            zhHant: "你的 iPhone 會加密要翻譯的內容，並將其傳送到由 Tinfoil 營運的私有硬體安全區。其設計讓 Tinfoil 和 Sasu 的伺服器都無法讀取內容。免費，每日有用量上限。",
            ko: "iPhone이 번역할 내용을 암호화하여 Tinfoil이 운영하는 비공개 하드웨어 엔클레이브로 보냅니다. Tinfoil도 Sasu 서버도 내용을 읽을 수 없도록 설계되어 있습니다. 무료이며 일일 사용 한도가 있습니다."
        )
    }

    static var sasuCloudTurnOn: String {
        localized(
            en: "Turn On Sasu Private Cloud",
            ja: "Sasu Private Cloudをオンにする",
            zhHans: "开启 Sasu Private Cloud",
            zhHant: "開啟 Sasu Private Cloud",
            ko: "Sasu Private Cloud 켜기"
        )
    }

    static func sasuCloudOn(dailyLimit: Int?) -> String {
        guard let dailyLimit else {
            return localized(en: "On", ja: "オン", zhHans: "已开启", zhHant: "已開啟", ko: "켜짐")
        }

        return localized(
            en: "On. Up to \(dailyLimit) requests a day.",
            ja: "オン。1日\(dailyLimit)回まで利用できます。",
            zhHans: "已开启。每天最多 \(dailyLimit) 次请求。",
            zhHant: "已開啟。每天最多 \(dailyLimit) 次要求。",
            ko: "켜짐. 하루 최대 \(dailyLimit)회 요청할 수 있습니다."
        )
    }

    static var sasuCloudLimitReached: String {
        localized(
            en: "Today's limit is used up. Try again later or choose another backend.",
            ja: "本日の上限に達しました。しばらくしてからもう一度試すか、別のバックエンドを選んでください。",
            zhHans: "今天的用量已用完。请稍后再试，或选择其他后端。",
            zhHant: "今天的用量已用完。請稍後再試，或選擇其他後端。",
            ko: "오늘의 한도를 모두 사용했습니다. 나중에 다시 시도하거나 다른 백엔드를 선택하세요."
        )
    }

    static var sasuCloudUnsupported: String {
        localized(
            en: "Sasu Private Cloud isn't available on this device.",
            ja: "このデバイスではSasu Private Cloudを利用できません。",
            zhHans: "此设备无法使用 Sasu Private Cloud。",
            zhHant: "此裝置無法使用 Sasu Private Cloud。",
            ko: "이 기기에서는 Sasu Private Cloud를 사용할 수 없습니다."
        )
    }

    static func sasuCloudProblem(_ problem: SasuCloudInstall.Problem) -> String {
        switch problem {
        case .full:
            return localized(
                en: "Sasu Private Cloud is full right now. Try again later.",
                ja: "Sasu Private Cloudは現在満員です。しばらくしてからもう一度お試しください。",
                zhHans: "Sasu Private Cloud 目前名额已满，请稍后再试。",
                zhHant: "Sasu Private Cloud 目前名額已滿，請稍後再試。",
                ko: "Sasu Private Cloud가 현재 가득 찼습니다. 나중에 다시 시도하세요."
            )
        case .unreachable:
            return localized(
                en: "Couldn't reach Sasu Private Cloud. Check your connection and try again.",
                ja: "Sasu Private Cloudに接続できませんでした。接続を確認して、もう一度お試しください。",
                zhHans: "无法连接 Sasu Private Cloud。请检查网络连接后重试。",
                zhHant: "無法連線到 Sasu Private Cloud。請檢查網路連線後再試一次。",
                ko: "Sasu Private Cloud에 연결할 수 없습니다. 연결을 확인한 후 다시 시도하세요."
            )
        case .unsupported, .revoked, .refused:
            return localized(
                en: "Sasu Private Cloud couldn't be turned on for this iPhone.",
                ja: "このiPhoneではSasu Private Cloudをオンにできませんでした。",
                zhHans: "无法在此 iPhone 上开启 Sasu Private Cloud。",
                zhHant: "無法在此 iPhone 上開啟 Sasu Private Cloud。",
                ko: "이 iPhone에서 Sasu Private Cloud를 켤 수 없습니다."
            )
        }
    }

    static func sharingPromptTitle(_ backend: AIBackend) -> String {
        let recipient = backend.sharingRecipient
        return localized(
            en: "Allow Sasu to send what you translate to \(recipient)?",
            ja: "翻訳する内容を\(recipient)に送信することを許可しますか？",
            zhHans: "允许 Sasu 将你要翻译的内容发送给 \(recipient) 吗？",
            zhHant: "允許 Sasu 將你要翻譯的內容傳送給 \(recipient) 嗎？",
            ko: "번역할 내용을 \(recipient)에 보내도록 허용하시겠습니까?"
        )
    }

    static func sharingPromptBody(_ backend: AIBackend) -> String {
        let recipient = backend.sharingRecipient
        switch backend {
        case .sasuCloud:
            return localized(
                en: "Sasu encrypts the screenshots and text you translate on your iPhone and sends them to a private enclave run by \(recipient), a third-party AI provider. It's built so that neither \(recipient) nor Sasu's server can read them. Nothing is sent until you translate something.",
                ja: "Sasuは、翻訳するスクリーンショットとテキストをiPhone上で暗号化し、第三者のAIプロバイダである\(recipient)が運用するプライベートなエンクレーブに送信します。\(recipient)もSasuのサーバーも内容を読めない仕組みです。翻訳を実行するまで何も送信されません。",
                zhHans: "Sasu 会在你的 iPhone 上加密要翻译的截图和文本，并发送到由第三方 AI 提供商 \(recipient) 运行的私有安全区。其设计使 \(recipient) 和 Sasu 的服务器都无法读取内容。在你进行翻译之前，不会发送任何内容。",
                zhHant: "Sasu 會在你的 iPhone 上加密要翻譯的截圖和文字，並傳送到由第三方 AI 供應商 \(recipient) 營運的私有安全區。其設計讓 \(recipient) 和 Sasu 的伺服器都無法讀取內容。在你進行翻譯之前，不會傳送任何內容。",
                ko: "Sasu는 번역할 스크린샷과 텍스트를 iPhone에서 암호화하여, 제3자 AI 제공업체인 \(recipient)이 운영하는 비공개 엔클레이브로 보냅니다. \(recipient)도 Sasu 서버도 내용을 읽을 수 없도록 설계되어 있습니다. 번역을 실행하기 전에는 아무것도 보내지 않습니다."
            )
        case .openAI, .claudeOpus:
            return localized(
                en: "Sasu sends the screenshots and text you translate to \(recipient), a third-party AI provider, using your API key. Nothing is sent until you translate something.",
                ja: "Sasuは、翻訳するスクリーンショットとテキストを、あなたのAPIキーを使って第三者のAIプロバイダである\(recipient)に送信します。翻訳を実行するまで何も送信されません。",
                zhHans: "Sasu 会使用你的 API 密钥，将要翻译的截图和文本发送给第三方 AI 提供商 \(recipient)。在你进行翻译之前，不会发送任何内容。",
                zhHant: "Sasu 會使用你的 API 金鑰，將要翻譯的截圖和文字傳送給第三方 AI 供應商 \(recipient)。在你進行翻譯之前，不會傳送任何內容。",
                ko: "Sasu는 사용자의 API 키를 사용해 번역할 스크린샷과 텍스트를 제3자 AI 제공업체인 \(recipient)에 보냅니다. 번역을 실행하기 전에는 아무것도 보내지 않습니다."
            )
        }
    }

    static var sharingAllow: String {
        localized(en: "Allow", ja: "許可", zhHans: "允许", zhHant: "允許", ko: "허용")
    }

    static var sharingDontAllow: String {
        localized(en: "Don't Allow", ja: "許可しない", zhHans: "不允许", zhHant: "不允許", ko: "허용 안 함")
    }

    static func sharingAllowedStatus(_ recipient: String) -> String {
        localized(
            en: "Sending to \(recipient) is allowed.",
            ja: "\(recipient)への送信を許可しています。",
            zhHans: "已允许发送给 \(recipient)。",
            zhHant: "已允許傳送給 \(recipient)。",
            ko: "\(recipient)에 보내기가 허용되어 있습니다."
        )
    }

    static func sharingNotAllowedStatus(_ recipient: String) -> String {
        localized(
            en: "Sasu needs your permission to send what you translate to \(recipient).",
            ja: "翻訳する内容を\(recipient)に送信するには、許可が必要です。",
            zhHans: "Sasu 需要你的许可，才能将要翻译的内容发送给 \(recipient)。",
            zhHant: "Sasu 需要你的許可，才能將要翻譯的內容傳送給 \(recipient)。",
            ko: "번역할 내용을 \(recipient)에 보내려면 허용이 필요합니다."
        )
    }

    static func sharingAllowButton(_ recipient: String) -> String {
        localized(
            en: "Allow Sending to \(recipient)",
            ja: "\(recipient)への送信を許可",
            zhHans: "允许发送给 \(recipient)",
            zhHant: "允許傳送給 \(recipient)",
            ko: "\(recipient)에 보내기 허용"
        )
    }

    static var sharingStopButton: String {
        localized(en: "Stop Allowing", ja: "許可を取り消す", zhHans: "停止允许", zhHant: "停止允許", ko: "허용 중단")
    }

    static var sasuCloudInviteInvalid: String {
        localized(
            en: "That invite doesn't work.",
            ja: "この招待は使用できません。",
            zhHans: "此邀请无法使用。",
            zhHant: "此邀請無法使用。",
            ko: "이 초대는 사용할 수 없습니다."
        )
    }

    static var openAIAPIKeyPlaceholder: String {
        localized(
            en: "OpenAI API key",
            ja: "OpenAI APIキー",
            zhHans: "OpenAI API 密钥",
            zhHant: "OpenAI API 金鑰",
            ko: "OpenAI API 키"
        )
    }

    static var claudeAPIKeyPlaceholder: String {
        localized(
            en: "Claude API key",
            ja: "Claude APIキー",
            zhHans: "Claude API 密钥",
            zhHant: "Claude API 金鑰",
            ko: "Claude API 키"
        )
    }

    static var removeAPIKey: String {
        localized(
            en: "Remove API key",
            ja: "APIキーを削除",
            zhHans: "移除 API 密钥",
            zhHant: "移除 API 金鑰",
            ko: "API 키 삭제"
        )
    }

    static var speedTitle: String {
        localized(en: "Speed", ja: "速度", zhHans: "速度", zhHant: "速度", ko: "속도")
    }

    static func openAISpeedName(_ speed: OpenAISpeed) -> String {
        switch speed {
        case .standard:
            return localized(en: "Standard", ja: "標準", zhHans: "标准", zhHant: "標準", ko: "표준")
        case .fast:
            return "Fast"
        case .ultrafast:
            return "Ultrafast"
        }
    }

    static func openAISpeedDetail(_ speed: OpenAISpeed) -> String {
        switch speed {
        case .standard:
            return localized(
                en: "Standard speed, at OpenAI's standard price.",
                ja: "標準の速度。料金はOpenAIの標準価格です。",
                zhHans: "标准速度，按 OpenAI 的标准价格计费。",
                zhHant: "標準速度，依 OpenAI 的標準價格計費。",
                ko: "표준 속도, OpenAI의 표준 가격입니다."
            )
        case .fast:
            return localized(
                en: "Faster responses, at 2× the standard price.",
                ja: "より速い応答。料金は標準価格の2倍です。",
                zhHans: "响应更快，费用是标准价格的 2 倍。",
                zhHant: "回應更快，費用是標準價格的 2 倍。",
                ko: "더 빠른 응답, 비용은 표준 가격의 2배입니다."
            )
        case .ultrafast:
            return localized(
                en: "Fastest responses, at 6× the standard price. Your OpenAI account needs access to Ultrafast. When it's busy, Sasu uses Fast.",
                ja: "最速の応答。料金は標準価格の6倍です。OpenAIアカウントでUltrafastを利用できる必要があります。混雑時はFastを使います。",
                zhHans: "响应最快，费用是标准价格的 6 倍。你的 OpenAI 账户需要有 Ultrafast 的使用权限。繁忙时 Sasu 会改用 Fast。",
                zhHant: "回應最快，費用是標準價格的 6 倍。你的 OpenAI 帳號需要有 Ultrafast 的使用權限。忙碌時 Sasu 會改用 Fast。",
                ko: "가장 빠른 응답, 비용은 표준 가격의 6배입니다. OpenAI 계정에 Ultrafast 사용 권한이 필요합니다. 혼잡할 때는 Fast를 사용합니다."
            )
        }
    }

    static var openAIModelNote: String {
        localized(
            en: "Uses GPT-6.1 Sol with medium reasoning.",
            ja: "GPT-6.1 Solを中程度の推論設定で使用します。",
            zhHans: "使用 GPT-6.1 Sol，并启用中等推理设置。",
            zhHant: "使用 GPT-6.1 Sol，並啟用中等推理設定。",
            ko: "GPT-6.1 Sol을 중간 추론 설정으로 사용합니다."
        )
    }

    static var claudeFastTitle: String {
        localized(en: "Fast Mode", ja: "高速モード", zhHans: "快速模式", zhHant: "快速模式", ko: "빠른 모드")
    }

    static var claudeFastDetail: String {
        localized(
            en: "Up to 2.5× faster output, at 2× the standard price. When it's busy, Sasu uses standard speed.",
            ja: "出力が最大2.5倍速くなります。料金は標準価格の2倍です。混雑時は標準の速度を使います。",
            zhHans: "输出速度最高可达 2.5 倍，费用是标准价格的 2 倍。繁忙时 Sasu 会改用标准速度。",
            zhHant: "輸出速度最高可達 2.5 倍，費用是標準價格的 2 倍。忙碌時 Sasu 會改用標準速度。",
            ko: "출력이 최대 2.5배 빨라지며, 비용은 표준 가격의 2배입니다. 혼잡할 때는 표준 속도를 사용합니다."
        )
    }

    static var aiBackendStorageNote: String {
        localized(
            en: "API keys are stored securely in this device's Keychain and shared only with the Sasu keyboard.",
            ja: "APIキーはこのデバイスのキーチェーンに安全に保存され、Sasuキーボードとのみ共有されます。",
            zhHans: "API 密钥安全地存储在此设备的钥匙串中，并且仅与 Sasu 键盘共享。",
            zhHant: "API 金鑰安全地儲存在此裝置的鑰匙圈中，並且僅與 Sasu 鍵盤共享。",
            ko: "API 키는 이 기기의 키체인에 안전하게 저장되며 Sasu 키보드와만 공유됩니다."
        )
    }

    static var setupTab: String {
        localized(
            en: "Setup",
            ja: "設定",
            zhHans: "设置",
            zhHant: "設定",
            ko: "설정"
        )
    }

    static var setupTitle: String {
        localized(
            en: "Sasu Translation",
            ja: "Sasu翻訳",
            zhHans: "Sasu 翻译",
            zhHant: "Sasu 翻譯",
            ko: "Sasu 번역"
        )
    }

    static var historyTab: String {
        localized(
            en: "History",
            ja: "履歴",
            zhHans: "历史",
            zhHant: "記錄",
            ko: "기록"
        )
    }

    static var heroTitle: String {
        localized(
            en: "Translate selected text.",
            ja: "選択したテキストを翻訳。",
            zhHans: "翻译选中的文本。",
            zhHant: "翻譯選取的文字。",
            ko: "선택한 텍스트를 번역하세요."
        )
    }

    static var heroSubtitle: String {
        localized(
            en: "Select text in any app, switch to Sasu, choose a language and tone, then tap Translate Selection.",
            ja: "どのアプリでもテキストを選択し、Sasuに切り替えて、言語とトーンを選び、「選択範囲を翻訳」をタップします。",
            zhHans: "在任何 App 中选中文本，切换到 Sasu，选择语言和语气，然后轻点“翻译所选内容”。",
            zhHant: "在任何 App 中選取文字，切換到 Sasu，選擇語言和語氣，然後點一下「翻譯選取內容」。",
            ko: "어느 앱에서든 텍스트를 선택하고 Sasu로 전환한 다음 언어와 어조를 고르고 ‘선택 항목 번역’을 탭하세요."
        )
    }

    static var enableKeyboard: String {
        localized(
            en: "Enable the keyboard",
            ja: "キーボードを有効にする",
            zhHans: "启用键盘",
            zhHant: "啟用鍵盤",
            ko: "키보드 활성화"
        )
    }

    static var actionButtonTitle: String {
        localized(
            en: "Action Button shortcut",
            ja: "アクションボタンのショートカット",
            zhHans: "操作按钮快捷指令",
            zhHant: "動作按鈕捷徑",
            ko: "동작 버튼 단축어"
        )
    }

    static var actionButtonBody: String {
        localized(
            en: "Add the Sasu Shortcut, then choose it for the Action Button. Press the button in any app, and Sasu translates the screen.",
            ja: "Sasuのショートカットを追加し、アクションボタンに割り当てます。どのアプリでもボタンを押すだけで、Sasuが画面を翻訳します。",
            zhHans: "添加 Sasu 快捷指令，然后将其设为操作按钮。在任何 App 中按下按钮，Sasu 就会翻译屏幕内容。",
            zhHant: "加入 Sasu 捷徑，然後將其設為動作按鈕。在任何 App 中按下按鈕，Sasu 就會翻譯螢幕內容。",
            ko: "Sasu 단축어를 추가한 다음 동작 버튼에 지정하세요. 어느 앱에서든 버튼을 누르면 Sasu가 화면을 번역합니다."
        )
    }

    static var addShortcut: String {
        localized(
            en: "Add the Shortcut",
            ja: "ショートカットを追加",
            zhHans: "添加快捷指令",
            zhHant: "加入捷徑",
            ko: "단축어 추가"
        )
    }

    static var stepAddShortcut: String {
        localized(
            en: "Tap the button above, then tap Add Shortcut.",
            ja: "上のボタンをタップし、「ショートカットを追加」をタップします。",
            zhHans: "轻点上方按钮，然后轻点“添加快捷指令”。",
            zhHant: "點一下上方按鈕，然後點一下「加入捷徑」。",
            ko: "위 버튼을 탭한 다음 ‘단축어 추가’를 탭하세요."
        )
    }

    static var stepActionButton: String {
        localized(
            en: "Open Settings, tap Action Button, and swipe to Shortcut.",
            ja: "「設定」を開いて「アクションボタン」をタップし、「ショートカット」までスワイプします。",
            zhHans: "打开“设置”，轻点“操作按钮”，然后滑动到“快捷指令”。",
            zhHant: "打開「設定」，點一下「動作按鈕」，然後滑到「捷徑」。",
            ko: "설정을 열고 ‘동작 버튼’을 탭한 다음 ‘단축어’까지 쓸어 넘기세요."
        )
    }

    static var stepChooseShortcut: String {
        localized(
            en: "Tap Choose a Shortcut, then Analyze Image with Sasu.",
            ja: "「ショートカットを選択」をタップし、「Analyze Image with Sasu」を選びます。",
            zhHans: "轻点“选取快捷指令”，然后选择“Analyze Image with Sasu”。",
            zhHant: "點一下「選擇捷徑」，然後選擇「Analyze Image with Sasu」。",
            ko: "‘단축어 선택’을 탭한 다음 ‘Analyze Image with Sasu’를 선택하세요."
        )
    }

    static var actionButtonFooter: String {
        localized(
            en: "No Action Button? In Settings, open Accessibility, Touch, then Back Tap, and choose the Shortcut for Double Tap or Triple Tap.",
            ja: "アクションボタンがない場合は、「設定」で「アクセシビリティ」、「タッチ」、「背面タップ」の順に開き、「ダブルタップ」か「トリプルタップ」にこのショートカットを選びます。",
            zhHans: "没有操作按钮？在“设置”中依次打开“无障碍”“触控”“轻点背面”，然后为“轻点两下”或“轻点三下”选择此快捷指令。",
            zhHant: "沒有動作按鈕？在「設定」中依序打開「輔助使用」、「觸控」、「背面輕點」，然後為「點兩下」或「點三下」選擇此捷徑。",
            ko: "동작 버튼이 없나요? 설정에서 손쉬운 사용, 터치, 뒷면 탭을 차례로 열고 ‘이중 탭’ 또는 ‘삼중 탭’에 이 단축어를 선택하세요."
        )
    }

    static var shortcutGuideCaption: String {
        localized(
            en: "This guide follows you into Shortcuts and Settings.",
            ja: "このガイドは、ショートカットと設定の画面でも表示されます。",
            zhHans: "此指南会随你进入“快捷指令”和“设置”。",
            zhHant: "此指南會隨你進入「捷徑」和「設定」。",
            ko: "이 가이드는 단축어와 설정 앱에서도 계속 표시됩니다."
        )
    }

    static var keyboardGuideCaption: String {
        localized(
            en: "This guide follows you into Settings.",
            ja: "このガイドは、設定の画面でも表示されます。",
            zhHans: "此指南会随你进入“设置”。",
            zhHant: "此指南會隨你進入「設定」。",
            ko: "이 가이드는 설정 앱에서도 계속 표시됩니다."
        )
    }

    /// Which language's setup guide videos match the text around them.
    static var guideLanguage: String {
        localized(en: "en", ja: "ja", zhHans: "zh-Hans", zhHant: "zh-Hant", ko: "ko")
    }

    static var analyzingShortcutText: String {
        localized(
            en: "Analyzing shortcut text...",
            ja: "ショートカットのテキストを解析中...",
            zhHans: "正在分析快捷指令文本...",
            zhHant: "正在分析捷徑文字...",
            ko: "단축어 텍스트 분석 중..."
        )
    }

    static var noShortcutText: String {
        localized(
            en: "Sasu opened, but there was no text in the URL or clipboard.",
            ja: "Sasuを開きましたが、URLまたはクリップボードにテキストがありませんでした。",
            zhHans: "Sasu 已打开，但 URL 或剪贴板中没有文本。",
            zhHant: "Sasu 已打開，但 URL 或剪貼簿中沒有文字。",
            ko: "Sasu가 열렸지만 URL 또는 클립보드에 텍스트가 없습니다."
        )
    }

    static var shortcutAnalysisComplete: String {
        localized(
            en: "Analysis complete.",
            ja: "解析が完了しました。",
            zhHans: "分析完成。",
            zhHant: "分析完成。",
            ko: "분석이 완료되었습니다."
        )
    }

    static var shortcutAnalysisFailed: String {
        localized(
            en: "Sasu could not analyze that text.",
            ja: "Sasuはそのテキストを解析できませんでした。",
            zhHans: "Sasu 无法分析该文本。",
            zhHant: "Sasu 無法分析該文字。",
            ko: "Sasu가 해당 텍스트를 분석할 수 없습니다."
        )
    }

    static func analysisFailedMessage(_ error: Error) -> String {
        let message = (error as? LocalizedError)?.errorDescription
            ?? (error as NSError).localizedDescription

        return localized(
            en: "Analysis failed: \(message)",
            ja: "解析に失敗しました: \(message)",
            zhHans: "分析失败：\(message)",
            zhHant: "分析失敗：\(message)",
            ko: "분석 실패: \(message)"
        )
    }

    static var latestAnalysisTitle: String {
        localized(
            en: "Latest screenshot analysis",
            ja: "最新のスクリーンショット解析",
            zhHans: "最新截图分析",
            zhHant: "最新截圖分析",
            ko: "최근 스크린샷 분석"
        )
    }

    static var historyTitle: String {
        localized(
            en: "History",
            ja: "履歴",
            zhHans: "历史",
            zhHant: "記錄",
            ko: "기록"
        )
    }

    static var screenshotsPane: String {
        localized(
            en: "Screenshots",
            ja: "スクリーンショット",
            zhHans: "截图",
            zhHant: "截圖",
            ko: "스크린샷"
        )
    }

    static var textSelectionsPane: String {
        localized(
            en: "Text Selections",
            ja: "テキスト選択",
            zhHans: "文本选择",
            zhHant: "文字選取",
            ko: "텍스트 선택"
        )
    }

    static var textEditsPane: String {
        localized(
            en: "Text Edits",
            ja: "テキスト編集",
            zhHans: "文本编辑",
            zhHant: "文字編輯",
            ko: "텍스트 편집"
        )
    }

    static var noHistoryTitle: String {
        localized(
            en: "No screenshots yet",
            ja: "スクリーンショットはまだありません",
            zhHans: "还没有截图",
            zhHant: "尚無截圖",
            ko: "아직 스크린샷이 없습니다"
        )
    }

    static var noHistoryBody: String {
        localized(
            en: "Run the Action Button shortcut or analyze an image from Shortcuts to see results here.",
            ja: "アクションボタンのショートカットを実行するか、ショートカットから画像を解析すると、ここに結果が表示されます。",
            zhHans: "运行操作按钮快捷指令，或从快捷指令分析图像，即可在此查看结果。",
            zhHant: "執行動作按鈕捷徑，或從捷徑分析影像，即可在此查看結果。",
            ko: "동작 버튼 단축어를 실행하거나 단축어에서 이미지를 분석하면 여기에 결과가 표시됩니다."
        )
    }

    static var noTextEditHistoryTitle: String {
        localized(
            en: "No text edits yet",
            ja: "テキスト編集はまだありません",
            zhHans: "还没有文本编辑",
            zhHant: "尚無文字編輯",
            ko: "아직 텍스트 편집이 없습니다"
        )
    }

    static var noTextEditHistoryBody: String {
        localized(
            en: "Translate selected text with the Sasu keyboard to keep those translations here.",
            ja: "Sasuキーボードで選択したテキストを翻訳すると、その翻訳がここに保存されます。",
            zhHans: "使用 Sasu 键盘翻译选中的文本后，翻译会保存在这里。",
            zhHant: "使用 Sasu 鍵盤翻譯選取的文字後，翻譯會儲存在這裡。",
            ko: "Sasu 키보드로 선택한 텍스트를 번역하면 해당 번역이 여기에 저장됩니다."
        )
    }

    static var sourceTextLabel: String {
        localized(
            en: "Source",
            ja: "原文",
            zhHans: "原文",
            zhHant: "原文",
            ko: "원문"
        )
    }

    static var analysisRunningTitle: String {
        localized(
            en: "Analyzing",
            ja: "解析中",
            zhHans: "正在分析",
            zhHant: "正在分析",
            ko: "분석 중"
        )
    }

    static func analysisRunningBody(backendName: String, isImage: Bool) -> String {
        if isImage {
            return localized(
                en: "\(backendName) is analyzing the image...",
                ja: "\(backendName)が画像を解析しています...",
                zhHans: "\(backendName) 正在分析图像...",
                zhHant: "\(backendName) 正在分析影像...",
                ko: "\(backendName)이(가) 이미지를 분석 중입니다..."
            )
        }

        return localized(
            en: "\(backendName) is analyzing the text...",
            ja: "\(backendName)がテキストを解析しています...",
            zhHans: "\(backendName) 正在分析文本...",
            zhHant: "\(backendName) 正在分析文字...",
            ko: "\(backendName)이(가) 텍스트를 분석 중입니다..."
        )
    }

    static var analysisStoppedTitle: String {
        localized(
            en: "Analysis stopped",
            ja: "解析が停止しました",
            zhHans: "分析已停止",
            zhHant: "分析已停止",
            ko: "분석이 중단됨"
        )
    }

    static var analysisStoppedBody: String {
        localized(
            en: "This analysis did not finish. Check your API key and try again.",
            ja: "この解析は完了しませんでした。APIキーを確認して、もう一度お試しください。",
            zhHans: "此分析未完成。请检查 API 密钥后重试。",
            zhHant: "此分析未完成。請檢查 API 金鑰後再試一次。",
            ko: "이 분석이 완료되지 않았습니다. API 키를 확인한 후 다시 시도하세요."
        )
    }

    static var analysisContinuingInApp: String {
        localized(
            en: "Continuing analysis in Sasu.",
            ja: "Sasuで解析を続行しています。",
            zhHans: "正在 Sasu 中继续分析。",
            zhHant: "正在 Sasu 中繼續分析。",
            ko: "Sasu에서 분석을 계속합니다."
        )
    }

    static var detectedTextLabel: String {
        localized(
            en: "Detected text",
            ja: "検出したテキスト",
            zhHans: "检测到的文本",
            zhHant: "偵測到的文字",
            ko: "감지된 텍스트"
        )
    }

    static var todaySection: String {
        localized(
            en: "Today",
            ja: "今日",
            zhHans: "今天",
            zhHant: "今天",
            ko: "오늘"
        )
    }

    static var yesterdaySection: String {
        localized(
            en: "Yesterday",
            ja: "昨日",
            zhHans: "昨天",
            zhHant: "昨天",
            ko: "어제"
        )
    }

    static var screenshotLabel: String {
        localized(
            en: "Screenshot",
            ja: "スクリーンショット",
            zhHans: "截图",
            zhHant: "截圖",
            ko: "스크린샷"
        )
    }

    static var summaryLabel: String {
        localized(
            en: "Summary",
            ja: "要約",
            zhHans: "摘要",
            zhHant: "摘要",
            ko: "요약"
        )
    }

    static var translationLabel: String {
        localized(
            en: "Translation",
            ja: "翻訳",
            zhHans: "翻译",
            zhHant: "翻譯",
            ko: "번역"
        )
    }

    static var transcriptLabel: String {
        localized(
            en: "Transcript",
            ja: "文字起こし",
            zhHans: "转录",
            zhHant: "逐字稿",
            ko: "전사"
        )
    }

    static var waitingForTranscript: String {
        localized(
            en: "Reading screenshot...",
            ja: "スクリーンショットを読み取り中...",
            zhHans: "正在读取截图...",
            zhHant: "正在讀取截圖...",
            ko: "스크린샷 읽는 중..."
        )
    }

    static var waitingForTranslation: String {
        localized(
            en: "Analyzing transcript...",
            ja: "文字起こしを解析中...",
            zhHans: "正在分析转录...",
            zhHant: "正在分析逐字稿...",
            ko: "전사 분석 중..."
        )
    }

    static var noScreenshotLabel: String {
        localized(
            en: "No screenshot saved for this analysis.",
            ja: "この解析にはスクリーンショットが保存されていません。",
            zhHans: "此分析没有保存截图。",
            zhHant: "此分析沒有保存截圖。",
            ko: "이 분석에는 스크린샷이 저장되지 않았습니다."
        )
    }

    static var openSettings: String {
        localized(
            en: "Open Settings",
            ja: "設定を開く",
            zhHans: "打开设置",
            zhHant: "打開設定",
            ko: "설정 열기"
        )
    }

    static var stepOpenSettings: String {
        localized(
            en: "Tap the button above to open Sasu's Settings page.",
            ja: "上のボタンをタップしてSasuの設定ページを開きます。",
            zhHans: "轻点上方按钮打开 Sasu 的设置页面。",
            zhHant: "點一下上方按鈕打開 Sasu 的設定頁面。",
            ko: "위 버튼을 탭해 Sasu 설정 페이지를 여세요."
        )
    }

    static var stepAddKeyboard: String {
        localized(
            en: "Open Keyboards, enable Sasu Keyboard, and Allow Full Access.",
            ja: "「キーボード」を開き、Sasuキーボードを有効にして、フルアクセスを許可します。",
            zhHans: "打开“键盘”，启用 Sasu 键盘，并允许完全访问。",
            zhHant: "打開「鍵盤」，啟用 Sasu 鍵盤，並允許完整取用。",
            ko: "키보드를 열고 Sasu 키보드를 활성화한 다음 전체 접근을 허용하세요."
        )
    }

    static var stepChooseKeyboard: String {
        localized(
            en: "Choose Sasu Keyboard.",
            ja: "Sasuキーボードを選択します。",
            zhHans: "选择 Sasu 键盘。",
            zhHant: "選擇 Sasu 鍵盤。",
            ko: "Sasu 키보드를 선택하세요."
        )
    }

    static var stepSwitchKeyboard: String {
        localized(
            en: "Select text in any app, then use the globe key to switch to Sasu.",
            ja: "任意のアプリでテキストを選択し、地球儀キーでSasuに切り替えます。",
            zhHans: "在任何 App 中选中文本，然后使用地球键切换到 Sasu。",
            zhHant: "在任何 App 中選取文字，然後使用地球鍵切換到 Sasu。",
            ko: "어느 앱에서든 텍스트를 선택한 뒤 지구본 키로 Sasu로 전환하세요."
        )
    }

    static var stepTranslate: String {
        localized(
            en: "Choose a language and tap Translate Selection.",
            ja: "言語を選び、「選択範囲を翻訳」をタップします。",
            zhHans: "选择语言并轻点“翻译所选内容”。",
            zhHant: "選擇語言並點一下「翻譯選取內容」。",
            ko: "언어를 선택하고 ‘선택 항목 번역’을 탭하세요."
        )
    }

    static var privacyTitle: String {
        localized(
            en: "Privacy and translation",
            ja: "プライバシーと翻訳",
            zhHans: "隐私与翻译",
            zhHant: "隱私與翻譯",
            ko: "개인정보 보호 및 번역"
        )
    }

    static var privacyBody: String {
        localized(
            en: "Sasu Private Cloud encrypts requests on your iPhone for a private enclave run by Tinfoil, with a daily limit. OpenAI and Claude send requests to the selected provider using your API key. Full Access lets the keyboard use that backend and save Text Edits history in Sasu.",
            ja: "Sasu Private CloudはリクエストをiPhone上で暗号化し、Tinfoilが運用するプライベートなエンクレーブに送信します。1日の上限があります。OpenAIとClaudeは、あなたのAPIキーを使って選択したプロバイダにリクエストを送信します。フルアクセスを許可すると、キーボードがそのバックエンドを使用し、テキスト編集履歴をSasuに保存できます。",
            zhHans: "Sasu Private Cloud 会在你的 iPhone 上加密请求，并发送到由 Tinfoil 运行的私有安全区，每日有用量上限。OpenAI 和 Claude 会使用你的 API 密钥向所选提供商发送请求。完全访问权限可让键盘使用该后端并将文本编辑历史保存到 Sasu。",
            zhHant: "Sasu Private Cloud 會在你的 iPhone 上加密要求，並傳送到由 Tinfoil 營運的私有安全區，每日有用量上限。OpenAI 和 Claude 會使用你的 API 金鑰向所選提供商傳送要求。完整取用權限可讓鍵盤使用該後端並將文字編輯記錄儲存到 Sasu。",
            ko: "Sasu Private Cloud는 iPhone에서 요청을 암호화하여 Tinfoil이 운영하는 비공개 엔클레이브로 보내며, 일일 사용 한도가 있습니다. OpenAI와 Claude는 사용자의 API 키로 선택한 제공업체에 요청을 보냅니다. 전체 접근 권한을 허용하면 키보드가 해당 백엔드를 사용하고 텍스트 편집 기록을 Sasu에 저장할 수 있습니다."
        )
    }

    static var githubRepoLink: String {
        localized(
            en: "Sasu is open source. See it on GitHub.",
            ja: "Sasuはオープンソースです。GitHubで見る。",
            zhHans: "Sasu 是开源的。在 GitHub 上查看。",
            zhHant: "Sasu 是開源的。在 GitHub 上查看。",
            ko: "Sasu는 오픈 소스입니다. GitHub에서 확인하세요."
        )
    }

    static var defaultsBody: String {
        localized(
            en: "English UI defaults to Japanese output. Japanese, Chinese, and Korean UI default to English output. Your last choices stay selected.",
            ja: "日本語、中国語、韓国語のUIでは出力言語の初期設定は英語です。英語UIでは日本語が初期設定です。最後に選んだ設定は保持されます。",
            zhHans: "日语、中文和韩语界面默认输出为英语；英语界面默认输出为日语。你上次的选择会保持选中。",
            zhHant: "日文、中文和韓文介面預設輸出為英文；英文介面預設輸出為日文。你上次的選擇會保持選取。",
            ko: "일본어, 중국어, 한국어 UI에서는 기본 출력 언어가 영어입니다. 영어 UI에서는 일본어가 기본입니다. 마지막 선택이 유지됩니다."
        )
    }

    private static func localized(en: String, ja: String, zhHans: String, zhHant: String, ko: String) -> String {
        switch InterfaceLanguage.current {
        case .english:
            return en
        case .japanese:
            return ja
        case .chineseSimplified:
            return zhHans
        case .chineseTraditional:
            return zhHant
        case .korean:
            return ko
        }
    }
}

private struct StepView: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("\(number)")
                .font(.callout.bold())
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.accentColor))

            Text(text)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct FeatureRow: View {
    let systemImage: String
    let title: String
    let description: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)

                Text(description)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct AnalysisDayGroup: Identifiable {
    let date: Date
    let title: String
    let analyses: [ScreenshotAnalysis]

    var id: Date {
        date
    }
}

private struct TextEditDayGroup: Identifiable {
    let date: Date
    let title: String
    let items: [TextEditHistoryItem]

    var id: Date {
        date
    }
}

private struct AnalysisHistoryCard: View {
    let analysis: ScreenshotAnalysis

    private let thumbnailSize: CGFloat = 64

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            thumbnail

            HStack(alignment: .top, spacing: 10) {
                if analysis.failureMessage != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .padding(.top, 2)
                } else if !analysis.isComplete {
                    ProgressView()
                        .padding(.top, 2)
                }

                Text(cardText)
                    .font(.body)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: thumbnailSize, alignment: .topLeading)
            }
        }
        .padding(14)
        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let screenshotImage {
            Image(uiImage: screenshotImage)
                .resizable()
                .scaledToFill()
                .frame(width: thumbnailSize, height: thumbnailSize)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            Image(systemName: "photo")
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: thumbnailSize, height: thumbnailSize)
                .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var screenshotImage: UIImage? {
        ScreenshotAnalysisStore.imageData(for: analysis).flatMap(UIImage.init(data:))
    }

    private var cardText: String {
        if let failureMessage = analysis.failureMessage {
            return failureMessage
        }

        if !analysis.isComplete {
            return analysis.detectedText.isEmpty ? AppCopy.waitingForTranscript : analysis.detectedText
        }

        return analysis.summary
    }
}

private struct TextEditHistoryCard: View {
    let item: TextEditHistoryItem

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.targetLanguage)
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)

                if let tone = item.tone {
                    Text(tone)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(item.date, style: .time)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text(item.preview.isEmpty ? item.translatedText : item.preview)
                .font(.body)
                .lineLimit(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text(AppCopy.sourceTextLabel)
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)

                Text(item.sourceText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        }
        .padding(14)
        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct AnalysisDetailView: View {
    let analysisID: UUID
    @State private var isShowingFullImage = false
    @State private var analysis: ScreenshotAnalysis?
    @State private var analysisStatus = ScreenshotAnalysisStatusStore.load()

    private let refreshTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private let streamingBottomAnchor = "streaming-analysis-bottom"

    private var screenshotImage: UIImage? {
        analysis.flatMap(ScreenshotAnalysisStore.imageData(for:)).flatMap(UIImage.init(data:))
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let analysis {
                        if !analysis.isComplete {
                            if analysisStatus.phase == .running && analysisStatus.analysisID == analysis.id {
                                analysisProgressView
                            } else {
                                analysisFailureView
                            }
                        }

                        screenshotSection

                        if !analysis.result.isEmpty {
                            detailSection(title: AppCopy.summaryLabel, text: analysis.summary)
                            markdownDetailSection(title: AppCopy.translationLabel, text: analysis.translation)
                        }
                    } else {
                        ContentUnavailableView(
                            AppCopy.noHistoryTitle,
                            systemImage: "doc.text.magnifyingglass",
                            description: Text(AppCopy.noHistoryBody)
                        )
                    }

                    Color.clear
                        .frame(height: 1)
                        .id(streamingBottomAnchor)
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: analysis?.result ?? "") { previousResult, currentResult in
                guard currentResult.count > previousResult.count,
                      analysisStatus.phase == .running,
                      analysisStatus.analysisID == analysisID
                else {
                    return
                }

                withAnimation(.easeOut(duration: 0.2)) {
                    scrollProxy.scrollTo(streamingBottomAnchor, anchor: .bottom)
                }
            }
        }
        .navigationTitle(analysis?.date.formatted(date: .abbreviated, time: .shortened) ?? AppCopy.historyTitle)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: refreshAnalysis)
        .onReceive(refreshTimer) { _ in
            refreshAnalysis()
        }
        .sheet(isPresented: $isShowingFullImage) {
            if let screenshotImage {
                FullScreenshotView(image: screenshotImage)
            }
        }
    }

    private var analysisProgressView: some View {
        HStack(spacing: 12) {
            ProgressView()

            VStack(alignment: .leading, spacing: 2) {
                Text(AppCopy.analysisRunningTitle)
                    .font(.headline)

                Text(analysisStatus.message ?? AppCopy.analysisRunningBody(
                    backendName: AIBackendSettings.selectedBackend.displayName,
                    isImage: analysis?.imageFilename != nil
                ))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }

    private var analysisFailureView: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text(AppCopy.analysisStoppedTitle)
                    .font(.headline)

                Text(analysisFailureMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
    }

    private var analysisFailureMessage: String {
        analysis?.failureMessage ?? AppCopy.analysisStoppedBody
    }

    @ViewBuilder
    private var screenshotSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let screenshotImage {
                Button {
                    isShowingFullImage = true
                } label: {
                    Image(uiImage: screenshotImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
            } else {
                Text(AppCopy.noScreenshotLabel)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func detailSection(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.title2.bold())

            Text(text)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }

    private func markdownDetailSection(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.title2.bold())

            Text(markdownAttributedString(from: text))
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
    }

    private func markdownAttributedString(from text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    private func refreshAnalysis() {
        analysis = ScreenshotAnalysisStore.loadHistory().first { $0.id == analysisID }
        analysisStatus = ScreenshotAnalysisStatusStore.load()
    }
}

private struct FullScreenshotView: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZoomableImageView(image: image)
            .background(Color.black.opacity(0.95))
            .navigationTitle(AppCopy.screenshotLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.backgroundColor = .black
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 5
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.bouncesZoom = true

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(imageView)
        context.coordinator.imageView = imageView

        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            imageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
        ])

        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.imageView?.image = image
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }
    }
}

#Preview {
    ContentView()
}
