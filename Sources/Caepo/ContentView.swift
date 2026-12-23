import SwiftUI

struct ContentView: View {
    @ObservedObject var vm: CaepoViewModel

    private let accent = Color(red: 0.96, green: 0.56, blue: 0.24)

    var body: some View {
        VStack(spacing: 14) {
            headerSection
            if let error = vm.statusError {
                errorBanner(error)
            }
            sourceCard
            pitchCard
            qualityCard
            meterCard
            footerBar
        }
        .padding(16)
        .frame(width: 392)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - Header

    private var headerLogo: some View {
        Group {
            if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "png"),
               let nsImage = NSImage(contentsOf: url) {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                vm.isActive ? Color(red: 0.22, green: 0.82, blue: 0.96).opacity(0.65) : Color.primary.opacity(0.12),
                                lineWidth: 1
                            )
                    )
                    .opacity(vm.isActive ? 1.0 : 0.82)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(vm.isActive ? accent.opacity(0.22) : Color.secondary.opacity(0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(vm.isActive ? accent : .secondary)
                }
            }
        }
    }

    private var headerSection: some View {
        HStack(alignment: .center) {
            HStack(spacing: 10) {
                headerLogo
                VStack(alignment: .leading, spacing: 1) {
                    Text("Caepo")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                    Text(vm.isActive ? "Transposing live audio" : "Bypassed (direct output)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                vm.isActive.toggle()
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(vm.isActive ? Color.green : Color.secondary.opacity(0.55))
                        .frame(width: 7, height: 7)
                    Text(vm.isActive ? "ON" : "OFF")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(vm.isActive ? accent.opacity(0.22) : Color.secondary.opacity(0.15))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(vm.isActive ? accent.opacity(0.6) : Color.secondary.opacity(0.25), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [.command])
        }
    }

    // MARK: - Error Banner

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
                .font(.system(size: 12))
                .padding(.top, 1)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("Settings") {
                vm.openAudioCaptureSettings()
            }
            .font(.system(size: 11, weight: .medium))
            .buttonStyle(.bordered)
            .controlSize(.mini)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.yellow.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.yellow.opacity(0.3), lineWidth: 1)
        )
    }

    // MARK: - Source Selector

    private var sourceCard: some View {
        cardContainer {
            HStack(spacing: 8) {
                Text("SOURCE")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .tracking(0.8)

                Spacer()

                Button {
                    vm.refreshApps()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Refresh running audio apps")
            }

            Picker("Source", selection: $vm.selectedPID) {
                Label("All System Audio", systemImage: "speaker.wave.2.fill")
                    .tag(pid_t(0))

                if !vm.availableApps.isEmpty {
                    Divider()
                    ForEach(vm.availableApps) { app in
                        HStack {
                            Text(app.isOutputtingAudio ? "● \(app.name)" : app.name)
                        }
                        .tag(app.pid)
                    }
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Pitch Control Card

    private var pitchCard: some View {
        cardContainer {
            HStack {
                Text("PITCH")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .tracking(0.8)

                Spacer()

                Button("Reset") {
                    withAnimation(.easeOut(duration: 0.12)) {
                        vm.resetPitch()
                    }
                }
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.plain)
                .foregroundStyle((vm.semitones == 0 && vm.cents == 0) ? Color.secondary.opacity(0.45) : accent)
                .disabled(vm.semitones == 0 && vm.cents == 0)
            }

            HStack(alignment: .center, spacing: 14) {
                Button {
                    vm.stepSemitones(-1)
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.secondary.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.downArrow, modifiers: [])

                VStack(spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(vm.formattedSemitones)
                            .font(.system(size: 38, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(vm.isActive ? .primary : .secondary)
                        Text("st")
                            .font(.system(size: 15, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }

                    Text("\(vm.intervalName)\(vm.cents.rounded() != 0 ? "  •  \(vm.formattedCents)" : "")")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(vm.isActive ? accent : .secondary)
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity)

                Button {
                    vm.stepSemitones(1)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.secondary.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.upArrow, modifiers: [])
            }
            .padding(.vertical, 4)

            VStack(spacing: 4) {
                Slider(value: $vm.semitones, in: -12...12, step: 1)
                    .tint(accent)
                HStack {
                    Text("-12")
                    Spacer()
                    Text("-6")
                    Spacer()
                    Text("0")
                    Spacer()
                    Text("+6")
                    Spacer()
                    Text("+12")
                }
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(.tertiary)
            }

            Divider().opacity(0.5)

            HStack(spacing: 10) {
                Text("Fine")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, alignment: .leading)
                Slider(value: $vm.cents, in: -50...50, step: 1)
                    .tint(accent.opacity(0.85))
                Text(vm.formattedCents)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .trailing)
            }
        }
    }

    // MARK: - Quality & Latency Card

    private var qualityCard: some View {
        cardContainer {
            HStack {
                Text("ENGINE • RUBBER BAND R3")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .tracking(0.8)

                Spacer()

                Text(vm.latencyMs > 0 ? String(format: "%.0f ms", vm.latencyMs) : "—")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Picker("Latency Mode", selection: $vm.latencyProfile) {
                ForEach(LatencyProfile.allCases) { profile in
                    Text("\(profile.title) (\(profile.targetLabel))")
                        .tag(profile)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            VStack(spacing: 8) {
                Toggle(isOn: $vm.preserveFormants) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Preserve Formants")
                            .font(.system(size: 12, weight: .medium))
                        Text("Keeps vocals natural at larger pitch shifts")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                Toggle(isOn: $vm.limiterEnabled) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Headroom & Limiter")
                            .font(.system(size: 12, weight: .medium))
                        Text(String(format: "%.1f dB trim • -0.3 dBFS stereo-linked ceiling", vm.headroomDB))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Meters

    private var meterCard: some View {
        cardContainer {
            VStack(spacing: 7) {
                meterRow(
                    label: "OUT",
                    dbText: vm.outputPeakDB <= -90 ? "-∞" : String(format: "%.1f dB", vm.outputPeakDB),
                    fraction: normalizedDB(vm.outputPeakDB, floor: -60, ceiling: 0),
                    barColor: vm.outputPeakDB > -0.5 ? .red : (vm.outputPeakDB > -6 ? accent : .green)
                )
                meterRow(
                    label: "GR",
                    dbText: vm.gainReductionDB > -0.05 ? "0.0 dB" : String(format: "%.1f dB", vm.gainReductionDB),
                    fraction: min(max(Double(-vm.gainReductionDB) / 12.0, 0), 1),
                    barColor: accent
                )
            }
        }
    }

    private func meterRow(label: String, dbText: String, fraction: Double, barColor: Color) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 26, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color.secondary.opacity(0.16))
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(barColor.opacity(0.9))
                        .frame(width: max(0, geo.size.width * fraction))
                        .animation(.linear(duration: 0.05), value: fraction)
                }
            }
            .frame(height: 6)

            Text(dbText)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .trailing)
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "hifispeaker.fill")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(vm.outputDeviceName)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Text(String(format: "%.1f kHz", vm.sampleRate / 1000.0))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Helpers

    @ViewBuilder
    private func cardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func normalizedDB(_ db: Float, floor: Float, ceiling: Float) -> Double {
        let clamped = min(max(db, floor), ceiling)
        return Double((clamped - floor) / (ceiling - floor))
    }
}
