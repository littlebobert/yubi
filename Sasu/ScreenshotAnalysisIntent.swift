import AppIntents
import os
import UIKit

private let screenshotIntentLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "Sasu",
    category: "ScreenshotIntent"
)

public struct AnalyzeImageIntent: AppIntent {
    public static var title: LocalizedStringResource = "Analyze Image with Sasu"
    public static var description = IntentDescription("Extract text from an image, then summarize and translate it.")
    public static var openAppWhenRun = true

    @Parameter(
        title: "Image",
        description: "Screenshot or image to analyze",
        supportedTypeIdentifiers: ["public.image"],
        inputConnectionBehavior: .connectToPreviousIntentResult
    )
    public var image: IntentFile

    public init() {}

    public static var parameterSummary: some ParameterSummary {
        Summary("Analyze \(\.$image) with Sasu")
    }

    public func perform() async throws -> some IntentResult {
        screenshotIntentLogger.info("Analyze Image intent started; imageBytes=\(image.data.count, privacy: .public)")
        let analysisID = UUID()
        let imageFilename = ScreenshotAnalysisStore.saveImageData(image.data, for: analysisID)
        ScreenshotAnalysisStore.save(ScreenshotAnalysis(
            id: analysisID,
            date: Date(),
            detectedText: "",
            result: "",
            imageFilename: imageFilename,
            isComplete: false
        ))
        ScreenshotAnalysisStatusStore.markRunning("Reading screenshot", analysisID: analysisID)

        let backend = AIBackendSettings.selectedBackend
        ScreenshotAnalysisStatusStore.markRunning("\(backend.displayName) is analyzing the image...", analysisID: analysisID)
        screenshotIntentLogger.info("Analyze Image intent saved pending image for selected backend")
        return .result()
    }
}

public struct AnalyzeTextIntent: AppIntent {
    public static var title: LocalizedStringResource = "Analyze Text with Sasu"
    public static var description = IntentDescription("Summarize and translate text extracted from a screenshot.")
    public static var openAppWhenRun = true

    @Parameter(title: "Text", description: "Text extracted from a screenshot")
    public var text: String

    public init() {}

    public static var parameterSummary: some ParameterSummary {
        Summary("Analyze \(\.$text) with Sasu")
    }

    public func perform() async throws -> some IntentResult {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            screenshotIntentLogger.warning("Analyze Text intent ran without text")
            return .result()
        }

        screenshotIntentLogger.info("Analyze Text intent started; characters=\(trimmedText.count, privacy: .public)")
        let analysisID = UUID()
        ScreenshotAnalysisStore.save(ScreenshotAnalysis(
            id: analysisID,
            date: Date(),
            detectedText: trimmedText,
            result: "",
            isComplete: false
        ))
        let message = "\(AIBackendSettings.selectedBackend.displayName) is analyzing the text..."
        ScreenshotAnalysisStatusStore.markRunning(message, analysisID: analysisID)
        screenshotIntentLogger.info("Analyze Text intent saved pending result")
        return .result()
    }
}
