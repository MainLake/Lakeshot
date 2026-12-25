import CaptureEngine
import CoreDomain
import Foundation
import LakeshotUI
import MacSystemBridge
import MediaEncoding

/// Explicit Dependency Injection Composition Root (Zero hidden global singletons).
@MainActor
final class DependencyContainer {
    let coordinator: LakeshotCoordinator

    init() {
        let settingsRepository = UserDefaultsSettingsRepository()
        let permissionService = MacPermissionService()
        let exportService = MacClipboardAndExportService()
        let captureEngine = ScreenCaptureKitEngine()
        let recordingEngine = HardwareScreenRecorder()
        let videoPostProcessor = VideoPostProcessor()
        let historyStore = FileCaptureHistoryStore()

        // Drag & Drop scratch files from previous sessions are never needed again.
        MacClipboardAndExportService.purgeTemporaryDragBuffer()
        Task.detached(priority: .utility) { await MacClipboardAndExportService.prepareTextRecognition() }

        let captureUseCase = CaptureScreenUseCase(
            captureEngine: captureEngine,
            exportService: exportService,
            settingsRepository: settingsRepository
        )

        self.coordinator = LakeshotCoordinator(
            captureUseCase: captureUseCase,
            captureEngine: captureEngine,
            recordingEngine: recordingEngine,
            exportService: exportService,
            permissionService: permissionService,
            settingsRepository: settingsRepository,
            scrollingCaptureEngine: ScreenCaptureKitScrollingEngine(),
            videoPostProcessor: videoPostProcessor,
            historyStore: historyStore
        )
    }
}
