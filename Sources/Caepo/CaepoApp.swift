import SwiftUI

@main
struct CaepoApp: App {
    @StateObject private var vm = CaepoViewModel()

    private static let menuBarTemplateImage: NSImage? = {
        guard let url1x = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png") else {
            return nil
        }
        let img = NSImage(size: NSSize(width: 18, height: 18))
        if let data1x = try? Data(contentsOf: url1x), let rep1x = NSBitmapImageRep(data: data1x) {
            rep1x.size = NSSize(width: 18, height: 18)
            img.addRepresentation(rep1x)
        }
        if let url2x = Bundle.main.url(forResource: "MenuBarIcon@2x", withExtension: "png"),
           let data2x = try? Data(contentsOf: url2x),
           let rep2x = NSBitmapImageRep(data: data2x) {
            rep2x.size = NSSize(width: 18, height: 18)
            img.addRepresentation(rep2x)
        }
        img.isTemplate = true
        return img.representations.isEmpty ? nil : img
    }()

    var body: some Scene {
        Window("Caepo", id: "main") {
            ContentView(vm: vm)
                .preferredColorScheme(.dark)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        MenuBarExtra {
            MenuBarContent(vm: vm)
        } label: {
            HStack(spacing: 4) {
                if let icon = Self.menuBarTemplateImage {
                    Image(nsImage: icon)
                        .opacity(vm.isActive ? 1.0 : 0.6)
                } else {
                    Image(systemName: vm.isActive ? "waveform.path.ecg" : "waveform")
                }
                if vm.isActive && Int(vm.semitones.rounded()) != 0 {
                    Text(vm.formattedSemitones)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarContent: View {
    @ObservedObject var vm: CaepoViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Caepo")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                Spacer()
                Toggle("", isOn: $vm.isActive)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }

            Divider()

            HStack {
                Button {
                    vm.stepSemitones(-1)
                } label: {
                    Image(systemName: "minus.circle.fill")
                }
                .buttonStyle(.plain)

                Spacer()
                Text("\(vm.formattedSemitones) st")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Spacer()

                Button {
                    vm.stepSemitones(1)
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
                .buttonStyle(.plain)
            }

            Slider(value: $vm.semitones, in: -12...12, step: 1)

            HStack {
                Text(vm.selectedSourceName)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if vm.semitones != 0 || vm.cents != 0 {
                    Button("Reset") {
                        vm.resetPitch()
                    }
                    .font(.system(size: 10))
                    .buttonStyle(.plain)
                    .foregroundStyle(.orange)
                }
            }

            Divider()

            HStack {
                Button("Open Window") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))

                Spacer()

                Button("Quit") {
                    vm.isActive = false
                    NSApp.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(width: 240)
    }
}
