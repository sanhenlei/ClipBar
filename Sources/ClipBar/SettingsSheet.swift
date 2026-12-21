import SwiftUI
import Carbon.HIToolbox

// MARK: - 设置面板：呼出快捷键录制 + 历史最大条数
struct SettingsSheet: View {
    @ObservedObject var history: ClipboardHistory
    @ObservedObject var updateState: UpdateState
    var applyHotKey: (UInt32, UInt32) -> Bool // 返回是否注册成功
    var onCheckForUpdates: () -> Void
    var onDone: () -> Void

    @State private var keyCode: UInt32 = HotKeyCenter.currentKey
    @State private var mods: UInt32 = HotKeyCenter.currentMods
    @State private var histMax: String = ""
    @AppStorage("ClipBarCatSize") private var catSize: Double = 12
    @AppStorage("ClipBarCardSize") private var cardSize: Double = 12
    @AppStorage("ClipBarPinned") private var pinnedDefault = true
    @State private var recording = false
    @State private var monitor: Any?
    @State private var msg = ""

    var body: some View {
        VStack(spacing: 14) {
            Text("设置").font(.system(size: 14, weight: .semibold))

            HStack(spacing: 8) {
                Text("呼出快捷键").font(.system(size: 12))
                Spacer()
                Button {
                    startRecording()
                } label: {
                    Text(recording ? "请按下新快捷键（Esc 取消）" : hotKeyDisplay(keyCode, mods))
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 3)
                        .background(recording ? Color.red.opacity(0.15) : Color(.textBackgroundColor))
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .frame(minWidth: 150)
            }

            HStack(spacing: 8) {
                Text("历史最大条数").font(.system(size: 12))
                Spacer()
                TextField("50", text: $histMax)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 70)
                    .multilineTextAlignment(.trailing)
                Text("条（10-500）").font(.system(size: 11)).foregroundColor(.secondary)
            }

            HStack(spacing: 8) {
                Text("窗口悬停").font(.system(size: 12))
                Spacer()
                Toggle("启用悬停", isOn: $pinnedDefault).toggleStyle(.checkbox).font(.system(size: 12))
                Text("（默认固定在最前，与顶栏图钉同步）").font(.system(size: 11)).foregroundColor(.secondary)
            }

            HStack(spacing: 8) {
                Text("分类文字大小").font(.system(size: 12))
                Spacer()
                Slider(value: $catSize, in: 10...20, step: 1).frame(width: 140)
                Text("\(Int(catSize))").font(.system(size: 11)).frame(width: 22, alignment: .trailing)
            }

            HStack(spacing: 8) {
                Text("卡片文字大小").font(.system(size: 12))
                Spacer()
                Slider(value: $cardSize, in: 10...20, step: 1).frame(width: 140)
                Text("\(Int(cardSize))").font(.system(size: 11)).frame(width: 22, alignment: .trailing)
            }

            Divider()

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前版本：\(updateState.currentDisplay)").font(.system(size: 12))
                    Text("最新版本：\(updateState.latestDisplay)\(updateState.hasUpdate ? "（有新版本）" : "")")
                        .font(.system(size: 11))
                        .foregroundColor(updateState.hasUpdate ? .accentColor : .secondary)
                }
                Spacer()
                Button("检查更新") {
                    onCheckForUpdates()
                }
                .disabled(!updateState.canCheckForUpdates)
            }

            if !msg.isEmpty {
                Text(msg)
                    .font(.system(size: 11))
                    .foregroundColor(msg.hasPrefix("✓") ? .green : .red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Spacer()
                Button("关闭") { cleanup(); onDone() }
                Button("保存") { save() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 420)
        .onAppear {
            keyCode = HotKeyCenter.currentKey
            mods = HotKeyCenter.currentMods
            histMax = String(history.maxCount)
            updateState.refreshLatestVersion()
        }
        .onDisappear { cleanup() }
    }

    private func startRecording() {
        stopRecording()
        recording = true
        msg = ""
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { ev in
            if ev.keyCode == UInt16(kVK_Escape) { // Esc 取消录制
                stopRecording()
                return nil
            }
            let m = carbonMods(ev.modifierFlags)
            guard m != 0 else { return ev } // 必须带修饰键，避免吞掉系统级单键
            keyCode = UInt32(ev.keyCode)
            mods = m
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        recording = false
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
    }

    private func cleanup() { stopRecording() }

    private func save() {
        guard let n = Int(histMax.trimmingCharacters(in: .whitespaces)), (10...500).contains(n) else {
            msg = "历史条数需为 10-500 的数字"
            return
        }
        let hotKeyChanged = keyCode != HotKeyCenter.currentKey || mods != HotKeyCenter.currentMods
        if hotKeyChanged && !applyHotKey(keyCode, mods) {
            msg = "快捷键注册失败（可能被其他软件占用），换一个组合试试"
            return
        }
        history.setMax(n)
        msg = "✓ 已保存并即时生效"
    }
}
