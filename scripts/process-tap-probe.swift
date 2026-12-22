// 第3段の検証用。画面収録（SCStream）を通さず、Core Audio のプロセスタップで
// Mac の再生音を直接受け取れるか、画面のロック中やスリープ中も受け取り続けるかを確かめる。
//
//   swiftc -O scripts/process-tap-probe.swift -o /tmp/process-tap-probe
//   /tmp/process-tap-probe 120
//
// 引数は秒数（既定60秒）。1秒ごとに受け取った音の大きさ（RMS）とフレーム数を出し、
// 画面のロック・解除とディスプレイのスリープ・復帰を同じ時刻の列に並べる。
// 音は鳴らさない。会議や動画など、ふだん再生している音がそのまま入力になる。
// 初回は「システムオーディオの録音」の許可を、起動したターミナルのアプリに求められる。
import AppKit
import AudioToolbox
import CoreAudio
import Foundation

func check(_ status: OSStatus, _ what: String) {
    guard status != noErr else { return }
    FileHandle.standardError.write("\(what) に失敗: OSStatus \(status)\n".data(using: .utf8)!)
    exit(1)
}

func property<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T) -> T {
    var address = AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value), "プロパティ \(selector) の取得")
    return value
}

/// 文字列のプロパティは、保持済みの CFString を受け取る。
func stringProperty(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
    var address = AudioObjectPropertyAddress(
        mSelector: selector,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value), "プロパティ \(selector) の取得")
    return value?.takeRetainedValue() as String? ?? ""
}

let seconds = CommandLine.arguments.count > 1 ? Double(CommandLine.arguments[1]) ?? 60 : 60

// 1. 全プロセスの再生音を、出力を消さずに写し取るタップを作る。
let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
description.uuid = UUID()
description.isPrivate = true
description.muteBehavior = .unmuted
var tapID = AudioObjectID(kAudioObjectUnknown)
check(AudioHardwareCreateProcessTap(description, &tapID), "プロセスタップの作成")
let tapUID = stringProperty(tapID, kAudioTapPropertyUID)
let format = property(tapID, kAudioTapPropertyFormat, AudioStreamBasicDescription())

// 2. タップは集約デバイスに入れて初めて読める。既定の出力を時計の基準にする。
let outputID = property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0))
let outputUID = stringProperty(outputID, kAudioDevicePropertyDeviceUID)
let aggregate: [String: Any] = [
    kAudioAggregateDeviceNameKey: "LiveDictation Process Tap Probe",
    kAudioAggregateDeviceUIDKey: UUID().uuidString,
    kAudioAggregateDeviceMainSubDeviceKey: outputUID,
    kAudioAggregateDeviceIsPrivateKey: true,
    kAudioAggregateDeviceIsStackedKey: false,
    kAudioAggregateDeviceTapAutoStartKey: true,
    kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
    kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: true]],
]
var aggregateID = AudioObjectID(kAudioObjectUnknown)
check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "集約デバイスの作成")

// 3. 届いた音を1秒ごとに集計する。IOProc は専用のキューで動くので、集計はロックで守る。
let lock = NSLock()
var frames = 0
var sumSquares = 0.0
var samples = 0
var procID: AudioDeviceIOProcID?
check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, DispatchQueue(label: "probe.io")) { _, input, _, _, _ in
    let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
    var localSquares = 0.0
    var localSamples = 0
    for buffer in buffers {
        guard let data = buffer.mData else { continue }
        let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
        let floats = data.assumingMemoryBound(to: Float.self)
        for index in 0..<count { localSquares += Double(floats[index] * floats[index]) }
        localSamples += count
    }
    lock.lock()
    frames += localSamples / max(Int(format.mChannelsPerFrame), 1)
    sumSquares += localSquares
    samples += localSamples
    lock.unlock()
}, "IOProc の登録")
check(AudioDeviceStart(aggregateID, procID), "集約デバイスの開始")

func log(_ message: String) {
    let time = Date().formatted(.dateTime.hour().minute().second())
    print("\(time)  \(message)")
    fflush(stdout)
}

log("開始: \(Int(format.mSampleRate))Hz \(format.mChannelsPerFrame)ch、出力 \(outputUID)、\(Int(seconds))秒")
for (center, name, label) in [
    (DistributedNotificationCenter.default(), "com.apple.screenIsLocked", "画面ロック"),
    (DistributedNotificationCenter.default(), "com.apple.screenIsUnlocked", "ロック解除"),
] {
    center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { _ in log("— \(label)") }
}
let workspace = NSWorkspace.shared.notificationCenter
workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { _ in log("— ディスプレイのスリープ") }
workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in log("— ディスプレイの復帰") }

let started = Date()
Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
    lock.lock()
    let rms = samples > 0 ? (sumSquares / Double(samples)).squareRoot() : 0
    let received = frames
    frames = 0; sumSquares = 0; samples = 0
    lock.unlock()
    let level = rms > 0 ? String(format: "%.1f dBFS", 20 * log10(rms)) : "無音"
    log("フレーム \(received)  \(level)")
    guard Date().timeIntervalSince(started) >= seconds else { return }
    timer.invalidate()
    AudioDeviceStop(aggregateID, procID)
    AudioDeviceDestroyIOProcID(aggregateID, procID!)
    AudioHardwareDestroyAggregateDevice(aggregateID)
    AudioHardwareDestroyProcessTap(tapID)
    log("終了")
    exit(0)
}
RunLoop.main.run()
