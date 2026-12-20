import CoreDomain
import CoreMedia
@testable import MediaEncoding
import Testing

struct RecordingSessionTests {
    @Test func transitionReservations() {
        var phase = RecordingPhase.idle
        #expect(!phase.beginStop() == true)
        #expect(phase.beginStart() == true)
        #expect(!phase.beginStart() == true)
        #expect(!phase.beginStop() == true)
        #expect(phase == .starting)
        phase = .recording
        #expect(!phase.beginStart() == true)
        #expect(phase.beginStop() == true)
        #expect(!phase.beginStart() == true)
        #expect(!phase.beginStop() == true)
        #expect(phase == .stopping)
    }

    @Test func applicationAllowList() throws {
        let apps = ["other", "target", "target", "target.helper", ""]
        let selected = try HardwareScreenRecorder.audioApplications(apps, target: "target", id: \.self)
        #expect(selected == ["target", "target"])
        for id in ["", "missing"] {
            #expect(throws: LakeshotError.self) {
                try HardwareScreenRecorder.audioApplications(apps, target: id, id: \.self)
            }
        }
    }

    @Test func independentSampleTimes() {
        let timeline = RecordingTimeline()
        let first = CMTime(value: 1, timescale: 1)
        #expect(!timeline.accepts(.invalid, on: .video))
        #expect(!timeline.accepts(.indefinite, on: .video))
        timeline.begin(at: first)
        #expect(!timeline.accepts(first, on: .system))
        timeline.record(true, at: first, on: .video)
        #expect(!timeline.accepts(first, on: .video))
        #expect(!timeline.accepts(.zero, on: .system))
        #expect(timeline.accepts(first, on: .system))
        timeline.record(true, at: first + first, on: .system)
        #expect(!timeline.accepts(first, on: .system))
        #expect(timeline.accepts(first, on: .microphone))
        timeline.record(false, at: first, on: .microphone)
        #expect(!timeline.accepts(first + first, on: .video))
    }
}
