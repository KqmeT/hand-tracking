import SwiftUI

struct StreamSettingsView: View {
    @Binding var swapSides: Bool
    @Binding var enabled: Bool
    @Binding var transportRaw: String
    @Binding var host: String
    @Binding var port: Int
    @Binding var modeRaw: String
    @Environment(\.dismiss) private var dismiss

    private var mode: StreamMode { StreamMode(rawValue: modeRaw) ?? .osc }
    private var transport: StreamTransport { StreamTransport(rawValue: transportRaw) ?? .usb }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("左右の表示を入れ替える", isOn: $swapSides)
                } footer: {
                    Text("左手と右手が逆に表示されるときはオンにしてください。")
                }

                Section {
                    Toggle("PCへ送信する", isOn: $enabled)
                    Picker("つなぎ方", selection: $transportRaw) {
                        ForEach(StreamTransport.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    Picker("送信先", selection: $modeRaw) {
                        ForEach(StreamMode.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .onChange(of: modeRaw) { new in
                        port = Int((StreamMode(rawValue: new) ?? .osc).defaultPort)
                    }
                } footer: {
                    Text(transport == .usb
                         ? "iPhoneをUSBケーブルでPCにつなぎ、PCで usb_bridge を起動してください。"
                         : "iPhoneとPCを同じWi-Fiにつないでください。")
                }

                if transport == .wifi {
                Section("PC") {
                    TextField("PCのIPアドレス（例: 192.168.1.20）", text: $host)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Stepper(value: $port, in: 1...65535) {
                        HStack {
                            Text("ポート")
                            Spacer()
                            Text(String(port)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                }

                Section("使い方") {
                    switch mode {
                    case .osc:
                        Text("Unreal Engine の OSC プラグインなどで、ポート \(transport == .usb ? "9000（VMTは39570）" : String(port)) を受信してください。\n/hand/left/landmarks と /hand/right/landmarks に21点の座標（63個の数値）、/hand/<左右>/curl に指の曲がり具合（5個）が届きます。")
                    case .vmt:
                        Text("PCに Virtual Motion Tracker（VMT）を入れて SteamVR を起動してください。左手と右手が Index 互換のコントローラーとして現れ、指の曲げ伸ばしが反映されます。手の位置はヘッドセットの前に追従します（奥行きは推定しない簡易版です）。")
                    }
                }
            }
            .navigationTitle("PC連携")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完了") { dismiss() } }
            }
        }
    }
}
