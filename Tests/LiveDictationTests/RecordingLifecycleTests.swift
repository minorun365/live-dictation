import Testing
@testable import LiveDictation

struct RecordingLifecycleTests {
    private func recording(owner: RecordingLifecycle.Owner) -> RecordingLifecycle {
        var lifecycle = RecordingLifecycle()
        _ = lifecycle.beginStart(owner: owner)
        lifecycle.startSucceeded()
        return lifecycle
    }

    @Test func startsOnlyFromIdle() {
        var lifecycle = RecordingLifecycle()
        let r1 = lifecycle.beginStart(owner: .manual)
        #expect(r1)
        let r2 = lifecycle.beginStart(owner: .detector)
        #expect(!r2, "準備中に2本目を始めない")
        lifecycle.startSucceeded()
        #expect(lifecycle.isRecording)
        let r3 = lifecycle.beginStart(owner: .manual)
        #expect(!r3, "録音中に始めない")
    }

    @Test func failedStartReturnsToIdleAsManual() {
        var lifecycle = RecordingLifecycle()
        _ = lifecycle.beginStart(owner: .detector)
        lifecycle.startFailed()
        #expect(lifecycle.phase == .idle)
        #expect(lifecycle.owner == .manual, "失敗した検知の録音が、後の手動の録音を止めない")
    }

    @Test func meetingAppStartsAndEndsItsOwnRecording() {
        var lifecycle = RecordingLifecycle()
        let r4 = lifecycle.meetingStarted()
        #expect(r4 == .startRecording)
        lifecycle = recording(owner: .detector)
        let r5 = lifecycle.meetingEnded()
        #expect(r5 == .stopRecording)
        #expect(lifecycle.owner == .manual)
    }

    @Test func meetingEndLeavesManualRecordingRunning() {
        var lifecycle = recording(owner: .manual)
        let r6 = lifecycle.meetingEnded()
        #expect(r6 == .none)
        #expect(lifecycle.isRecording)
    }

    @Test func stoppingByHandTakesRecordingFromDetector() {
        var lifecycle = recording(owner: .detector)
        lifecycle.releaseToManual()
        let r7 = lifecycle.meetingEnded()
        #expect(r7 == .none)
    }

    @Test func meetingDuringRecordingAsksForWebMeetingSwitch() {
        var lifecycle = recording(owner: .manual)
        let r8 = lifecycle.meetingStarted()
        #expect(r8 == .switchToWebMeeting)
    }

    @Test func meetingDuringStopStartsAfterCaptureIsReleased() {
        var lifecycle = recording(owner: .manual)
        let r9 = lifecycle.beginStop()
        #expect(r9)
        let r10 = lifecycle.meetingStarted()
        #expect(r10 == .none)
        let r11 = lifecycle.captureReleased()
        #expect(r11 == .detectorStart)
        #expect(lifecycle.phase == .idle)
        let r12 = lifecycle.captureReleased()
        #expect(r12 == .none, "次の動きは1回だけ")
    }

    @Test func meetingThatEndsDuringStopIsNotRecorded() {
        var lifecycle = recording(owner: .manual)
        _ = lifecycle.beginStop()
        _ = lifecycle.meetingStarted()
        let r13 = lifecycle.meetingEnded()
        #expect(r13 == .none)
        let r14 = lifecycle.captureReleased()
        #expect(r14 == .none, "終わった会議のために録音を始めない")
    }

    @Test func switchReopensInNewModeWithSameOwner() {
        var lifecycle = recording(owner: .detector)
        let r15 = lifecycle.requestRestart(to: .englishTranslation, from: .japanese)
        #expect(r15)
        let r16 = lifecycle.requestRestart(to: .englishTranslation, from: .japanese)
        #expect(!r16, "切り替えは1つだけ")
        _ = lifecycle.beginStop()
        let expected = RecordingLifecycle.Restart(mode: .englishTranslation, fallback: .japanese, owner: .detector)
        let r17 = lifecycle.captureReleased()
        #expect(r17 == .restart(expected))
    }

    @Test func pendingSwitchWinsOverMeetingDuringStop() {
        var lifecycle = recording(owner: .manual)
        _ = lifecycle.requestRestart(to: .japanese, from: .inPerson, owner: .detector)
        _ = lifecycle.beginStop()
        let r18 = lifecycle.meetingStarted()
        #expect(r18 == .none)
        if case .restart = lifecycle.captureReleased() {} else {
            Issue.record("切り替えの予約が残る")
        }
    }

    @Test func detectorSwitchIsDroppedWhenMeetingEndsDuringStop() {
        var lifecycle = recording(owner: .manual)
        _ = lifecycle.requestRestart(to: .japanese, from: .inPerson, owner: .detector)
        _ = lifecycle.beginStop()
        _ = lifecycle.meetingEnded()
        let r19 = lifecycle.captureReleased()
        #expect(r19 == .none)
    }

    @Test func manualSwitchSurvivesMeetingEnd() {
        var lifecycle = recording(owner: .manual)
        _ = lifecycle.requestRestart(to: .englishTranslation, from: .japanese)
        _ = lifecycle.beginStop()
        _ = lifecycle.meetingEnded()
        if case .restart = lifecycle.captureReleased() {} else {
            Issue.record("手動の録音の切り替えは会議アプリと関係なく続く")
        }
    }

    @Test func meetingReportsDuringStartAreReplayed() {
        // 検知が始めた録音の準備中に会議が終わったら、始まった直後に止める
        var lifecycle = RecordingLifecycle()
        _ = lifecycle.beginStart(owner: .detector)
        let r20 = lifecycle.meetingEnded()
        #expect(r20 == .none)
        lifecycle.startSucceeded()
        let r21 = lifecycle.takeMeetingRecheck()
        #expect(r21)
        let r22 = lifecycle.takeMeetingRecheck()
        #expect(!r22, "読み直しは1回だけ")
        let r23 = lifecycle.recheckAfterStart(meetingActive: false)
        #expect(r23 == .stopRecording)
    }

    @Test func meetingDuringManualStartSwitchesAfterwards() {
        var lifecycle = RecordingLifecycle()
        _ = lifecycle.beginStart(owner: .manual)
        let r24 = lifecycle.meetingStarted()
        #expect(r24 == .none)
        lifecycle.startSucceeded()
        let r25 = lifecycle.takeMeetingRecheck()
        #expect(r25)
        let r26 = lifecycle.recheckAfterStart(meetingActive: true)
        #expect(r26 == .switchToWebMeeting)
    }

    @Test func meetingDuringFailedStartStillGetsRecorded() {
        var lifecycle = RecordingLifecycle()
        _ = lifecycle.beginStart(owner: .manual)
        _ = lifecycle.meetingStarted()
        lifecycle.startFailed()
        let r27 = lifecycle.recheckAfterStart(meetingActive: true)
        #expect(r27 == .startRecording)
    }

    @Test func detectorRecordingIgnoresItsOwnMeetingOnRecheck() {
        var lifecycle = RecordingLifecycle()
        _ = lifecycle.beginStart(owner: .detector)
        _ = lifecycle.meetingStarted()
        lifecycle.startSucceeded()
        let r28 = lifecycle.recheckAfterStart(meetingActive: true)
        #expect(r28 == .none)
    }

    @Test func terminationBlocksNewRecordings() {
        var lifecycle = recording(owner: .detector)
        _ = lifecycle.requestRestart(to: .englishTranslation, from: .japanese)
        lifecycle.beginTermination()
        #expect(lifecycle.owner == .manual)
        _ = lifecycle.beginStop()
        let r29 = lifecycle.meetingStarted()
        #expect(r29 == .none)
        let r30 = lifecycle.captureReleased()
        #expect(r30 == .none, "終了待ちの間は切り替えも始めない")
        let r31 = lifecycle.beginStart(owner: .manual)
        #expect(!r31)
        let r32 = lifecycle.meetingStarted()
        #expect(r32 == .none)
    }

    @Test func startStoppedMidwayStaysStopped() {
        var lifecycle = RecordingLifecycle()
        _ = lifecycle.beginStart(owner: .manual)
        lifecycle.startSucceeded()
        _ = lifecycle.beginStop()
        lifecycle.startSucceeded()
        lifecycle.startFailed()
        #expect(lifecycle.isStopping, "止めている途中の録音を、遅れた成功や失敗の報告で動かさない")
    }
}
