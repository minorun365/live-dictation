import Foundation

/// The recording's progress as one table: which phase it is in, who started it, and
/// what should happen once the current capture is released. Every rule for "this
/// happened while in that phase" lives here as a plain function, so the rules can be
/// tested without a microphone, and `AppModel` only carries out what they return.
///
/// It replaces six flags that used to be read and written between `await`s
/// (`isRecording`, `isStoppingCapture`, `deferredDetectorStart`, `pendingRestart`,
/// `startedByDetector`, `isTerminating`).
struct RecordingLifecycle: Equatable {
    enum Phase: Equatable {
        /// Nothing is being captured. A previous session may still be finalizing.
        case idle
        /// Recognizers and capture are being prepared.
        case starting
        /// Audio is being captured.
        case recording
        /// The capture is being released. Finalizing continues after it.
        case stopping
    }

    /// Who decides when the recording ends. A recording started by the meeting
    /// detector ends when the meeting app lets go of the microphone; one started by
    /// hand, or from the calendar, keeps running until it is stopped.
    enum Owner: Equatable {
        case manual
        case detector
    }

    /// A recording closed only to reopen in another mode.
    struct Restart: Equatable {
        let mode: TranscriptionMode
        /// The mode to go back to if the new one cannot start, so a failed switch does
        /// not leave the rest of the meeting unrecorded.
        let fallback: TranscriptionMode
        let owner: Owner
    }

    /// What to do as soon as the stopping capture is released.
    enum FollowUp: Equatable {
        case none
        case restart(Restart)
        /// A meeting began while the previous recording was stopping.
        case detectorStart
    }

    /// What the meeting detector's report asks the model to do.
    enum MeetingAction: Equatable {
        case none
        case startRecording
        case stopRecording
        /// Recording in a room, but a meeting app took the microphone: switch to the
        /// matching web-meeting mode if the current mode has one.
        case switchToWebMeeting
    }

    private(set) var phase: Phase = .idle
    private(set) var owner: Owner = .manual
    private(set) var followUp: FollowUp = .none
    private(set) var isTerminating = false
    /// The detector reported a change while a start was in progress. The report could
    /// not be acted on then, so it is looked at again once the start settles.
    private(set) var meetingChangedWhileStarting = false

    var isRecording: Bool { phase == .recording }
    var isStopping: Bool { phase == .stopping }

    // MARK: Starting

    /// Claims the start. Returns false when another start, a recording, a stop, or
    /// quitting is already under way.
    mutating func beginStart(owner: Owner) -> Bool {
        guard phase == .idle, !isTerminating else { return false }
        phase = .starting
        self.owner = owner
        meetingChangedWhileStarting = false
        return true
    }

    /// Capture is running. Only a start still in progress can succeed; one that was
    /// stopped in the meantime stays stopped.
    mutating func startSucceeded() {
        guard phase == .starting else { return }
        phase = .recording
    }

    /// The start gave up, before or after capture began.
    mutating func startFailed() {
        guard phase == .starting || phase == .recording else { return }
        phase = .idle
        owner = .manual
    }

    /// Whether the detector's report has to be looked at again now that the start
    /// has settled. Reading it clears it.
    mutating func takeMeetingRecheck() -> Bool {
        defer { meetingChangedWhileStarting = false }
        return meetingChangedWhileStarting
    }

    // MARK: Stopping

    /// Stopping by hand. The recording no longer belongs to the detector.
    mutating func releaseToManual() {
        owner = .manual
    }

    /// Claims the stop. Returns false when nothing is recording.
    mutating func beginStop() -> Bool {
        guard phase == .recording else { return false }
        phase = .stopping
        owner = .manual
        return true
    }

    /// The capture is released. Returns what to do next and forgets it.
    mutating func captureReleased() -> FollowUp {
        guard phase == .stopping else { return .none }
        phase = .idle
        let next = followUp
        followUp = .none
        return next
    }

    /// Asks for the current recording to reopen in `mode` once it has stopped.
    /// Returns false when there is no recording to switch, or a switch is already
    /// pending.
    mutating func requestRestart(to mode: TranscriptionMode, from current: TranscriptionMode, owner: Owner? = nil) -> Bool {
        guard phase == .recording, followUp == .none else { return false }
        followUp = .restart(Restart(mode: mode, fallback: current, owner: owner ?? self.owner))
        return true
    }

    // MARK: Meeting detector

    /// The meeting app started using the microphone.
    mutating func meetingStarted() -> MeetingAction {
        switch phase {
        case .idle:
            return isTerminating ? .none : .startRecording
        case .starting:
            meetingChangedWhileStarting = true
            return .none
        case .recording:
            return .switchToWebMeeting
        case .stopping:
            // A pending switch already reopens the recording.
            if followUp == .none, !isTerminating {
                followUp = .detectorStart
            }
            return .none
        }
    }

    /// The meeting app let go of the microphone.
    mutating func meetingEnded() -> MeetingAction {
        switch phase {
        case .idle:
            return .none
        case .starting:
            meetingChangedWhileStarting = true
            return .none
        case .recording:
            // Recordings started by hand are left alone: the meeting app releasing the
            // microphone says nothing about whether that recording is finished.
            guard owner == .detector else { return .none }
            owner = .manual
            return .stopRecording
        case .stopping:
            // The meeting that was waiting to be recorded is already over, and a
            // switch the detector owned would reopen a recording nothing ends.
            switch followUp {
            case .detectorStart:
                followUp = .none
            case .restart(let restart) where restart.owner == .detector:
                followUp = .none
            case .none, .restart:
                break
            }
            return .none
        }
    }

    /// Looks at the detector's current state after a start settled, for a report that
    /// arrived while it was in progress.
    mutating func recheckAfterStart(meetingActive: Bool) -> MeetingAction {
        if meetingActive {
            switch phase {
            case .idle:
                return isTerminating ? .none : .startRecording
            case .recording:
                // The detector's own recording is the meeting that was reported.
                return owner == .manual ? .switchToWebMeeting : .none
            case .starting, .stopping:
                return .none
            }
        }
        return meetingEnded()
    }

    // MARK: Quitting

    /// Quitting waits for the recording to be saved, and nothing new starts meanwhile.
    mutating func beginTermination() {
        isTerminating = true
        followUp = .none
        owner = .manual
    }
}
