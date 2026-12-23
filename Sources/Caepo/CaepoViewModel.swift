import AppKit
import Combine
import Foundation
import CCaepoAudio

struct AudioAppSource: Identifiable, Hashable {
    let pid: pid_t
    let name: String
    let bundleID: String
    let icon: NSImage?
    let isOutputtingAudio: Bool

    var id: pid_t { pid }

    static func == (lhs: AudioAppSource, rhs: AudioAppSource) -> Bool {
        lhs.pid == rhs.pid && lhs.isOutputtingAudio == rhs.isOutputtingAudio
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(pid)
    }
}

enum LatencyProfile: Int, CaseIterable, Identifiable {
    case video = 0
    case music = 1

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .video: return "Video"
        case .music: return "Music"
        }
    }

    var targetLabel: String {
        switch self {
        case .video: return "Low Latency"
        case .music: return "Max Quality"
        }
    }

    var cMode: CaepoLatencyMode {
        switch self {
        case .video: return CAEPO_LATENCY_VIDEO
        case .music: return CAEPO_LATENCY_MUSIC
        }
    }
}

@MainActor
final class CaepoViewModel: ObservableObject {
    private let defaults = UserDefaults.standard
    private var engine: OpaquePointer?
    private var meterTimer: Timer?
    private var appRefreshTimer: Timer?

    @Published var isActive: Bool = false {
        didSet {
            defaults.set(isActive, forKey: "caepo.isActive")
            syncActiveState()
        }
    }

    @Published var semitones: Double = 0 {
        didSet {
            let clamped = min(max(semitones, -12), 12)
            if clamped != semitones { semitones = clamped; return }
            defaults.set(semitones, forKey: "caepo.semitones")
            pushPitch()
        }
    }

    @Published var cents: Double = 0 {
        didSet {
            let clamped = min(max(cents, -50), 50)
            if clamped != cents { cents = clamped; return }
            defaults.set(cents, forKey: "caepo.cents")
            pushPitch()
        }
    }

    @Published var latencyProfile: LatencyProfile = .video {
        didSet {
            defaults.set(latencyProfile.rawValue, forKey: "caepo.latencyProfile")
            if let engine {
                caepo_engine_set_latency_mode(engine, latencyProfile.cMode)
            }
        }
    }

    @Published var preserveFormants: Bool = true {
        didSet {
            defaults.set(preserveFormants, forKey: "caepo.preserveFormants")
            if let engine {
                caepo_engine_set_formant_preserved(engine, preserveFormants)
            }
        }
    }

    @Published var limiterEnabled: Bool = true {
        didSet {
            defaults.set(limiterEnabled, forKey: "caepo.limiterEnabled")
            if let engine {
                caepo_engine_set_limiter_enabled(engine, limiterEnabled)
            }
        }
    }

    @Published var headroomDB: Double = -2.5 {
        didSet {
            defaults.set(headroomDB, forKey: "caepo.headroomDB")
            if let engine {
                caepo_engine_set_headroom_db(engine, Float(headroomDB))
            }
        }
    }

    // 0 means All System Audio
    @Published var selectedPID: pid_t = 0 {
        didSet {
            if isActive {
                restartEngineCapture()
            }
        }
    }

    @Published var availableApps: [AudioAppSource] = []
    @Published var outputDeviceName: String = "Default Output"
    @Published var inputPeakDB: Float = -96
    @Published var outputPeakDB: Float = -96
    @Published var gainReductionDB: Float = 0
    @Published var latencyMs: Double = 0
    @Published var sampleRate: Double = 48000
    @Published var engineRunning: Bool = false
    @Published var statusError: String?

    init() {
        // Restore saved preferences safely before starting engine.
        if defaults.object(forKey: "caepo.semitones") != nil {
            semitones = defaults.double(forKey: "caepo.semitones")
        }
        if defaults.object(forKey: "caepo.cents") != nil {
            cents = defaults.double(forKey: "caepo.cents")
        }
        if let raw = defaults.object(forKey: "caepo.latencyProfile") as? Int,
           let profile = LatencyProfile(rawValue: raw) {
            latencyProfile = profile
        }
        if defaults.object(forKey: "caepo.preserveFormants") != nil {
            preserveFormants = defaults.bool(forKey: "caepo.preserveFormants")
        }
        if defaults.object(forKey: "caepo.limiterEnabled") != nil {
            limiterEnabled = defaults.bool(forKey: "caepo.limiterEnabled")
        }
        if defaults.object(forKey: "caepo.headroomDB") != nil {
            headroomDB = defaults.double(forKey: "caepo.headroomDB")
        }

        engine = caepo_engine_create()
        if let engine {
            caepo_engine_set_pitch(engine, Float(semitones), Float(cents))
            caepo_engine_set_latency_mode(engine, latencyProfile.cMode)
            caepo_engine_set_formant_preserved(engine, preserveFormants)
            caepo_engine_set_limiter_enabled(engine, limiterEnabled)
            caepo_engine_set_headroom_db(engine, Float(headroomDB))
            caepo_engine_set_bypass(engine, true)
        }

        refreshApps()
        refreshStatus()

        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshStatus()
            }
        }
        appRefreshTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshApps()
            }
        }
    }

    deinit {
        meterTimer?.invalidate()
        appRefreshTimer?.invalidate()
        if let engine {
            caepo_engine_destroy(engine)
        }
    }

    var formattedSemitones: String {
        let rounded = Int(semitones.rounded())
        if rounded > 0 { return "+\(rounded)" }
        return "\(rounded)"
    }

    var formattedCents: String {
        let rounded = Int(cents.rounded())
        if rounded == 0 { return "0¢" }
        return rounded > 0 ? "+\(rounded)¢" : "\(rounded)¢"
    }

    var intervalName: String {
        switch abs(Int(semitones.rounded())) {
        case 0: return "Unison"
        case 1: return "Minor 2nd"
        case 2: return "Major 2nd"
        case 3: return "Minor 3rd"
        case 4: return "Major 3rd"
        case 5: return "Perfect 4th"
        case 6: return "Tritone"
        case 7: return "Perfect 5th"
        case 8: return "Minor 6th"
        case 9: return "Major 6th"
        case 10: return "Minor 7th"
        case 11: return "Major 7th"
        case 12: return "Octave"
        default: return ""
        }
    }

    var selectedSourceName: String {
        if selectedPID == 0 { return "All System Audio" }
        return availableApps.first(where: { $0.pid == selectedPID })?.name ?? "Unknown App"
    }

    func stepSemitones(_ delta: Double) {
        semitones = min(max((semitones + delta).rounded(), -12), 12)
    }

    func resetPitch() {
        semitones = 0
        cents = 0
    }

    func openAudioCaptureSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func pushPitch() {
        guard let engine else { return }
        caepo_engine_set_pitch(engine, Float(semitones), Float(cents))
    }

    private func syncActiveState() {
        guard let engine else { return }
        if isActive {
            statusError = nil
            caepo_engine_set_bypass(engine, false)
            if !engineRunning {
                let ok = caepo_engine_start(engine, selectedPID)
                if !ok {
                    isActive = false
                    updateErrorFromEngine()
                }
            }
        } else {
            caepo_engine_set_bypass(engine, true)
            // Stop capture when turned off so original system audio bypasses Caepo completely with zero latency.
            caepo_engine_stop(engine)
            engineRunning = false
            inputPeakDB = -96
            outputPeakDB = -96
            gainReductionDB = 0
        }
        refreshStatus()
    }

    private func restartEngineCapture() {
        guard let engine else { return }
        statusError = nil
        caepo_engine_stop(engine)
        let ok = caepo_engine_start(engine, selectedPID)
        if !ok {
            isActive = false
            updateErrorFromEngine()
        }
        refreshStatus()
    }

    private func refreshStatus() {
        guard let engine else { return }
        var status = CaepoEngineStatus()
        caepo_engine_get_status(engine, &status)

        engineRunning = status.isRunning
        sampleRate = status.sampleRate
        inputPeakDB = status.dspMetrics.inputPeakDB
        outputPeakDB = status.dspMetrics.outputPeakDB
        gainReductionDB = status.dspMetrics.gainReductionDB
        latencyMs = status.dspMetrics.algorithmicLatencyMs

        var nameBuf = [CChar](repeating: 0, count: 128)
        caepo_engine_get_output_device_name(engine, &nameBuf, nameBuf.count)
        let name = String(cString: nameBuf)
        if !name.isEmpty {
            outputDeviceName = name
        }

        if status.hasError && status.isRunning == false {
            updateErrorFromEngine()
        }
    }

    private func updateErrorFromEngine() {
        guard let engine else { return }
        var errBuf = [CChar](repeating: 0, count: 256)
        caepo_engine_get_last_error(engine, &errBuf, errBuf.count)
        let msg = String(cString: errBuf)
        statusError = msg.isEmpty ? "Could not start system audio capture." : msg
    }

    func refreshApps() {
        let myPID = ProcessInfo.processInfo.processIdentifier
        var list = [CaepoProcessInfo](repeating: CaepoProcessInfo(), count: 128)
        let count = caepo_engine_list_audio_processes(&list, Int32(list.count))

        var apps: [AudioAppSource] = []
        var seen = Set<pid_t>()

        // Active Core Audio output processes first.
        for i in 0..<Int(count) {
            let entry = list[i]
            if entry.pid <= 0 || entry.pid == myPID || seen.contains(entry.pid) { continue }
            seen.insert(entry.pid)

            let runningApp = NSRunningApplication(processIdentifier: entry.pid)
            let cName = withUnsafePointer(to: entry.name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.name)) {
                    String(cString: $0)
                }
            }
            let cBundle = withUnsafePointer(to: entry.bundleID) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.bundleID)) {
                    String(cString: $0)
                }
            }

            let displayName = runningApp?.localizedName ?? (cName.isEmpty ? "Process \(entry.pid)" : cName)
            let bundle = runningApp?.bundleIdentifier ?? cBundle
            apps.append(AudioAppSource(
                pid: entry.pid,
                name: displayName,
                bundleID: bundle,
                icon: runningApp?.icon,
                isOutputtingAudio: entry.isRunningOutput
            ))
        }

        // Keep currently selected PID in the list even if it momentarily paused audio.
        if selectedPID != 0 && !seen.contains(selectedPID) {
            if let runningApp = NSRunningApplication(processIdentifier: selectedPID) {
                apps.append(AudioAppSource(
                    pid: selectedPID,
                    name: runningApp.localizedName ?? "App \(selectedPID)",
                    bundleID: runningApp.bundleIdentifier ?? "",
                    icon: runningApp.icon,
                    isOutputtingAudio: false
                ))
            }
        }

        apps.sort { lhs, rhs in
            if lhs.isOutputtingAudio != rhs.isOutputtingAudio {
                return lhs.isOutputtingAudio && !rhs.isOutputtingAudio
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        availableApps = apps
    }
}
