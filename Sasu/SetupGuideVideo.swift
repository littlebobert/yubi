import AVFoundation
import AVKit
import SwiftUI

/// The steps of a setup screen that sends people to another app, as a short video. It
/// plays on the setup step, and iOS moves it into picture in picture when they leave
/// Sasu, so the steps stay in view over Shortcuts and Settings. Made by
/// `Scripts/make-setup-guide-video.swift`.
struct SetupGuide: Equatable {
    let url: URL
    /// Where each card starts, in seconds, then where the video ends. Card 0 is the setup
    /// screen's own; the steps done outside Sasu follow. From `guide-timings.json`, which
    /// the generator script writes beside the videos: a card lasts as long as its spoken
    /// line, which differs by language.
    let cardStarts: [Double]

    private static let folder = "SetupGuide"

    /// The guide in the app's language, or nil if this build has none for it.
    static func named(_ name: String, language: String, bundle: Bundle = .main) -> SetupGuide? {
        let file = "\(name)-guide-\(language)"
        guard let timingsURL = bundle.url(forResource: "guide-timings", withExtension: "json", subdirectory: folder),
              let data = try? Data(contentsOf: timingsURL),
              let timings = try? JSONDecoder().decode([String: [Double]].self, from: data),
              let cardStarts = timings[file], cardStarts.count >= 3,
              let url = bundle.url(forResource: file, withExtension: "mp4", subdirectory: folder)
        else {
            return nil
        }
        return SetupGuide(url: url, cardStarts: cardStarts)
    }
}

/// The guide as it sits on a setup step, with the line saying it follows along.
struct SetupGuideCard: View {
    let guide: SetupGuide
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SetupGuideVideoView(guide: guide)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(.primary.opacity(0.08), lineWidth: 1)
                }
                .id(guide.url)
                .accessibilityHidden(true)

            Text(caption)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

private struct SetupGuideVideoView: UIViewRepresentable {
    let guide: SetupGuide

    func makeUIView(context: Context) -> SetupGuidePlayerView {
        SetupGuidePlayerView(guide: guide)
    }

    func updateUIView(_ view: SetupGuidePlayerView, context: Context) {}

    static func dismantleUIView(_ view: SetupGuidePlayerView, coordinator: ()) {
        view.stop()
    }
}

/// On the setup screen the first card replays. Once the video is floating over another
/// app it pauses at the end of each card, and play shows the next one, so people go at
/// their own pace.
final class SetupGuidePlayerView: UIView, AVPictureInPictureControllerDelegate {
    override static var layerClass: AnyClass { AVPlayerLayer.self }

    private let guide: SetupGuide
    private let player: AVPlayer
    private var pictureInPicture: AVPictureInPictureController?
    private var boundaryObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var isFloating = false
    private var isStopped = false

    private static let timescale: CMTimeScale = 600
    /// Just before a card ends, so the pause lands on that card and not the next.
    private static let margin = 0.15

    /// How many guides are on screen. Going from one setup step with a guide to another,
    /// the new guide appears before the old one is taken down, so the old one must not
    /// switch off the audio session the new one needs to float.
    private static var activeGuides = 0
    /// While one is, leaving Sasu must not replace the screen it sits on: iOS floats the
    /// video from there, and taking it down would close the floating window.
    static var isGuideOnScreen: Bool { activeGuides > 0 }
    /// One queue, so the session is switched on and off in the order asked.
    private static let audioSessionQueue = DispatchQueue(label: "com.justin.yubi.setupGuideAudio", qos: .userInitiated)

    private static func guideStarted() {
        activeGuides += 1
        if activeGuides == 1 { setAudioSessionActive(true) }
    }

    private static func guideStopped() {
        activeGuides -= 1
        if activeGuides == 0 { setAudioSessionActive(false) }
    }

    /// Off the main thread: changing or activating the audio session can block for a moment.
    private static func setAudioSessionActive(_ isActive: Bool) {
        audioSessionQueue.async {
            let session = AVAudioSession.sharedInstance()
            // Picture in picture needs the playback category. The steps are spoken over
            // whatever the person is listening to instead of pausing it.
            if isActive, session.category != .playback {
                try? session.setCategory(.playback, mode: .moviePlayback, options: .mixWithOthers)
            }
            try? session.setActive(isActive, options: isActive ? [] : .notifyOthersOnDeactivation)
        }
    }

    private static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: timescale)
    }

    init(guide: SetupGuide) {
        self.guide = guide
        player = AVPlayer(url: guide.url)
        super.init(frame: .zero)
        Self.guideStarted()

        // Each step is spoken, but only in the floating window: the setup screen's card
        // replays, and would repeat itself aloud.
        player.isMuted = true
        player.actionAtItemEnd = .pause
        // Without this, AirPlay could take the guide to a TV.
        player.allowsExternalPlayback = false

        let playerLayer = layer as! AVPlayerLayer
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect

        if AVPictureInPictureController.isPictureInPictureSupported() {
            let controller = AVPictureInPictureController(playerLayer: playerLayer)
            // Leaving Sasu is the cue: no button to press. iOS only does this for a video
            // that's playing, which is why the first card replays instead of pausing.
            controller?.canStartPictureInPictureAutomaticallyFromInline = true
            controller?.delegate = self
            pictureInPicture = controller
        }

        let cardEnds = guide.cardStarts.dropFirst().map { NSValue(time: Self.time($0 - Self.margin)) }
        boundaryObserver = player.addBoundaryTimeObserver(forTimes: cardEnds, queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.reachedCardEnd() }
        }
        statusObservation = player.observe(\.timeControlStatus) { [weak self] player, _ in
            guard player.timeControlStatus == .playing else { return }
            Task { @MainActor in self?.resumed() }
        }
        player.play()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// Card 0 is the setup screen's; the steps done elsewhere start at card 1.
    private var firstStep: CMTime { Self.time(guide.cardStarts[1]) }

    private func reachedCardEnd() {
        if isFloating {
            player.pause()
        } else {
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    /// Play in the floating window: the next step, or the first again after the last.
    private func resumed() {
        guard isFloating, let end = guide.cardStarts.last,
              player.currentTime().seconds >= end - Self.margin * 2
        else {
            return
        }
        player.seek(to: firstStep, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isFloating = true
            player.isMuted = false
            player.seek(to: firstStep, toleranceBefore: .zero, toleranceAfter: .zero)
            player.play()
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            isFloating = false
            player.isMuted = true
            guard !isStopped else { return }
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            player.play()
        }
    }

    /// Setup moved on: the guide and its floating window go away.
    func stop() {
        guard !isStopped else { return }
        isStopped = true
        pictureInPicture?.stopPictureInPicture()
        player.pause()
        if let boundaryObserver { player.removeTimeObserver(boundaryObserver) }
        boundaryObserver = nil
        statusObservation = nil
        Self.guideStopped()
    }
}
