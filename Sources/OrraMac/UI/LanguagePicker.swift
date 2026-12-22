import OrraCore
import SwiftUI

/// Opens a searchable checklist. A plain menu would close after every choice.
struct LanguagePicker: View {
    @Binding var selection: [String]
    @State private var open = false
    @State private var search = ""
    /// Chosen when the list opened. Shown first, and fixed so rows don't jump while clicking.
    @State private var pinned: [String] = []

    private var summary: String {
        selection.isEmpty ? "Automatic" : selection.map(SpeechLanguage.name).formatted(.list(type: .and))
    }

    private var codes: [String] {
        (SpeechLanguage.codes + selection.filter { !SpeechLanguage.codes.contains($0) })
            .filter { search.isEmpty || SpeechLanguage.name($0).localizedStandardContains(search) }
            .sorted {
                if pinned.contains($0) != pinned.contains($1) { return pinned.contains($0) }
                return SpeechLanguage.name($0).localizedCompare(SpeechLanguage.name($1)) == .orderedAscending
            }
    }

    var body: some View {
        LabeledContent("Spoken languages") {
            Button {
                pinned = selection
                open = true
            } label: {
                HStack(spacing: 6) {
                    Text(summary).lineLimit(1).truncationMode(.tail)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).accessibilityHidden(true)
                }
            }
            .help(summary)
            .accessibilityLabel("Spoken languages")
            .accessibilityValue(summary)
            .popover(isPresented: $open, arrowEdge: .bottom) { list }
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search languages", text: $search).textFieldStyle(.roundedBorder).multilineTextAlignment(.leading)
            Toggle("Automatic", isOn: Binding(get: { selection.isEmpty }, set: { if $0 { selection = [] } }))
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(codes, id: \.self) { code in
                        Toggle(SpeechLanguage.name(code), isOn: Binding(
                            get: { selection.contains(code) },
                            set: { on in if on { selection.append(code) } else { selection.removeAll { $0 == code } } }
                        ))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 260)
        }
        .toggleStyle(.checkbox)
        .padding(12)
        .frame(width: 240)
        .onDisappear { search = "" }
    }
}
