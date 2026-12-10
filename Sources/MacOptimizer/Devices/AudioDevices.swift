// 2.17：输入 / 输出音频设备枚举与默认设备读写（CoreAudio 公开 API）。
import AudioToolbox
import CoreAudio
import Foundation

// MARK: - 设备枚举（纯系统读写）
struct AudioDeviceInfo: Equatable, Identifiable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

enum AudioDevices {
    static func globalAddr(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    static var defaultInputAddr: AudioObjectPropertyAddress { globalAddr(kAudioHardwarePropertyDefaultInputDevice) }
    static var defaultOutputAddr: AudioObjectPropertyAddress { globalAddr(kAudioHardwarePropertyDefaultOutputDevice) }
    static var devicesAddr: AudioObjectPropertyAddress { globalAddr(kAudioHardwarePropertyDevices) }

    /// 当前默认输入 / 输出设备（读不到返回 nil）
    static func defaultDevice(input: Bool) -> AudioDeviceID? {
        var id = AudioDeviceID(0); var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var a = input ? defaultInputAddr : defaultOutputAddr
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &id) == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }

    /// 全部有对应方向声道的设备（保持系统返回顺序，轮换顺序可预期）
    static func devices(input: Bool) -> [AudioDeviceInfo] {
        var a = devicesAddr; var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids) == noErr else { return [] }
        let scope: AudioObjectPropertyScope = input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
        return ids.compactMap { id in
            guard channels(id, scope: scope) > 0 else { return nil }
            return AudioDeviceInfo(id: id, uid: stringProp(id, kAudioDevicePropertyDeviceUID) ?? "\(id)", name: name(id) ?? "未知设备")
        }
    }

    /// 设备在指定方向的声道数（0 = 不是这个方向的设备）
    static func channels(_ d: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(d, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let buf = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { buf.deallocate() }
        guard AudioObjectGetPropertyData(d, &a, 0, nil, &size, buf) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(buf.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func name(_ d: AudioDeviceID) -> String? { stringProp(d, kAudioObjectPropertyName) }
    static func stringProp(_ d: AudioDeviceID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<CFString>.size)
        let buf = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<CFString>.alignment)
        defer { buf.deallocate() }
        guard AudioObjectGetPropertyData(d, &a, 0, nil, &size, buf) == noErr else { return nil }
        let s = buf.load(as: CFString.self) as String
        return s.isEmpty ? nil : s
    }

    @discardableResult
    static func setDefault(_ d: AudioDeviceID, input: Bool) -> Bool {
        var a = input ? defaultInputAddr : defaultOutputAddr
        var id = d
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &id) == noErr
    }

    /// 轮换：当前设备的下一个；不在列表里就切到第一个；空列表不动（纯函数便于测试）
    static func next(_ list: [AudioDeviceInfo], current: AudioDeviceID?) -> AudioDeviceID? {
        guard let first = list.first else { return nil }
        guard let i = list.firstIndex(where: { $0.id == current }) else { return first.id }
        return list[(i + 1) % list.count].id
    }
}

