import AVFoundation
import CoreAudio
import Foundation
import Testing
@testable import tinySR

// Optional hardware check. Rebind only this stopped engine, never the macOS
// default. No tap, recording or permission request is needed.
@Test(.enabled(if: ProcessInfo.processInfo.environment["TINYSR_TEST_VIRTUAL_INPUT"] != nil))
func rebindingTheAudioUnitRejectsTheNewDevice() throws {
    let second = try #require(ProcessInfo.processInfo.environment["TINYSR_TEST_VIRTUAL_INPUT"].flatMap(UInt32.init))
    try #require(AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)

    func property(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: value))
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
        try #require(status == noErr)
        return value
    }

    let system = AudioObjectID(kAudioObjectSystemObject)
    let first = try property(system, kAudioHardwarePropertyDefaultInputDevice)
    try #require(try property(first, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn)
    try #require(try property(second, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeVirtual)
    let engine = AVAudioEngine()
    let node = engine.inputNode
    let unit = try #require(node.audioUnit)
    func bind(_ device: AudioDeviceID) throws {
        var selected = device
        var size = UInt32(MemoryLayout.size(ofValue: selected))
        let set = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                       0, &selected, size)
        try #require(set == noErr)
        var actual = AudioDeviceID()
        let read = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                        0, &actual, &size)
        try #require(read == noErr && actual == device)
    }

    try bind(first)
    let original = try #require(InputRoute.current(node))
    let buffer = try SampleBuffer(format: original.tapFormat)
    let monitor = InputRouteMonitor(engine: engine, original: original, buffer: buffer)
    // Keep the running signal true to isolate rejection by the hardware route.
    try #require(monitor.validate(running: true) { InputRoute.current(node) })
    try bind(second)
    NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
    #expect(!monitor.validate(running: true) { InputRoute.current(node) })
    #expect(buffer.meter.failure == .audioUnavailable)
    #expect(!engine.isRunning)
    #expect(try property(system, kAudioHardwarePropertyDefaultInputDevice) == first)
}
