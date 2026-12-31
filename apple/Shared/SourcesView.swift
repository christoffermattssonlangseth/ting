import SwiftUI
import TingCore

/// The sources, each on or off; your own sites, with Sign in… and Remove; Add a Site….
struct SourcesView: View {
    @ObservedObject private var center = FeedCenter.shared
    @State private var adding = false
    @State private var signingIn: Site?

    var body: some View {
        Form {
            Section {
                ForEach(builtIns) { s in toggle(s) }
            } header: { Text("Sources") } footer: {
                Text("Looked at once a day at your morning time, and when you refresh. Only free pieces are listed from Fokus, Di, VG, Aftenposten and SvD. Science and Cell pieces may need your institution’s access.")
            }
            if !center.groups.isEmpty {
                Section {
                    ForEach(center.groups) { g in
                        Toggle(isOn: Binding(get: { g.on > 0 }, set: { center.setGroup(g.id, on: $0) })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(g.name)
                                Text(g.sites.formatted(.list(type: .and))).font(.caption).foregroundStyle(.secondary)
                                if g.on > 0, Int(g.on) < g.sites.count {
                                    HStack {
                                        Text("\(Int(g.on)) of \(g.sites.count) on").foregroundStyle(.secondary)
                                        Button("Turn On All") { center.setGroup(g.id, on: true) }.buttonStyle(.borderless)
                                    }
                                    .font(.caption)
                                }
                            }
                        }
                        .tint(.ting)
                    }
                } header: { Text("Groups") } footer: {
                    Text("Turns on several sites at once. They are then among your sites below, where each can be turned off.")
                }
            }
            Section {
                ForEach(center.sites) { site in
                    VStack(alignment: .leading, spacing: 6) {
                        if let s = center.view?.sources.first(where: { $0.id == site.id }) { toggle(s) }
                        HStack(spacing: 12) {
                            Text(site.kind == .feed ? "Feed" : "Page").font(.caption).foregroundStyle(.secondary)
                            let here = site.login && CookieJar.shared.signedIn(site)
                            if here {
                                Label("Signed in", systemImage: "person.crop.circle.badge.checkmark").font(.caption).foregroundStyle(.secondary)
                            } else if site.login {
                                Label("Not signed in on this device", systemImage: "person.crop.circle.badge.questionmark").font(.caption).foregroundStyle(.orange)
                            }
                            Spacer()
                            if here {
                                Button("Sign Out") { center.signOut(site) }.font(.caption)
                            } else {
                                Button("Sign in…") { signingIn = site }.font(.caption)
                            }
                            Button("Remove", role: .destructive) { center.removeSite(site) }.font(.caption)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                Button { adding = true } label: { Label("Add a Site…", systemImage: "plus") }
            } header: { Text("Your Sites") } footer: {
                Text("Any site with a feed, or a page Ting watches for new links. For a site you subscribe to, Sign in… opens it here: you sign in on the site’s own page, and Ting keeps only the cookies it sets, in your Keychain, never your password.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Sources")
        .sheet(isPresented: $adding) { AddSiteSheet { adding = false } }
        .sheet(item: $signingIn) { site in SignInSheet(site: site) { _ in signingIn = nil } }
        .onAppear { center.reload() }
    }

    private var builtIns: [OpinionSourceView] {
        let mine = Set(center.sites.map(\.id))
        return (center.view?.sources ?? []).filter { !mine.contains($0.id) }
    }

    private func toggle(_ s: OpinionSourceView) -> some View {
        Toggle(isOn: Binding(get: { s.on }, set: { center.setSource(s.id, on: $0) })) {
            VStack(alignment: .leading, spacing: 1) {
                Text(s.name)
                Text(s.about).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .tint(.ting)
    }
}

/// Paste an address; Ting finds its feed, or watches the page for new pieces.
struct AddSiteSheet: View {
    var done: () -> Void
    @ObservedObject private var center = FeedCenter.shared
    @State private var address = ""
    @State private var busy = false
    @State private var found: Site?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Address", text: $address, prompt: Text("www.example.com/opinion"))
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .onSubmit { Task { await add() } }
                } footer: {
                    Text("A site’s opinion page or its feed. Ting asks the site itself; nothing goes through another service.")
                }
                if busy {
                    HStack { ProgressView().controlSize(.small); Text("Looking at the site…").foregroundStyle(.secondary) }
                }
                if let problem {
                    Text(problem).foregroundStyle(.orange)
                }
                if let s = found {
                    Section("Added") {
                        LabeledContent("Name", value: s.name)
                        LabeledContent("Found", value: s.kind == .feed ? "A feed" : "No feed: Ting watches the page for new links")
                        Text(s.listUrl).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        Text("Its pieces come with the next look, started now. If you subscribe to it, use Sign in… in Sources.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Add a Site")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(found == nil ? "Cancel" : "Close", action: done) }
                ToolbarItem(placement: .confirmationAction) {
                    if found != nil {
                        Button("Done", action: done)
                    } else {
                        Button("Add") { Task { await add() } }.disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 320)
        #endif
    }

    private func add() async {
        guard !busy else { return }
        busy = true
        problem = nil
        defer { busy = false }
        switch await center.addSite(address) {
        case .success(let s): found = s
        case .failure(let e): problem = e.localizedDescription
        }
    }
}
