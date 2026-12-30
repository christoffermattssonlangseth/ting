import SwiftUI
import LuntaReaderKit

/// Settings: the sources, and About.
struct SettingsView: View {
    private var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "") (\(i?["CFBundleVersion"] as? String ?? ""))"
    }

    var body: some View {
        Form {
            Section {
                NavigationLink { SourcesView() } label: { Label("Sources", systemImage: "slider.horizontal.3") }
            }
            Section {
                SummarySettingToggle()
            } footer: {
                Text("A few sentences on what the piece argues, at the top of the reading view. Written on this device by Apple Intelligence and kept with the piece. Summaries can be wrong: check them against the piece.")
            }
            Section("About") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Image(systemName: "text.bubble.fill").font(.largeTitle).foregroundStyle(Color.ting)
                        VStack(alignment: .leading) {
                            Text("Ting").font(.title2.weight(.semibold))
                            Text("Version \(version)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text("A free reader for opinion: columns, editorials and debate, from the sources you choose. A *ting* was the old Nordic assembly where people met to speak their minds.")
                    Text("Each piece comes straight from its site. Ting has no account, no ads and no tracking; your library stays on your devices.")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .padding(.vertical, 4)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
    }
}
