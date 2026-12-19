import SwiftUI

struct SiteEditorView: View {
    @Environment(\.dismiss) private var dismiss

    let site: Site
    let isNew: Bool
    let onSave: (Site, String) -> Void

    @State private var name: String
    @State private var host: String
    @State private var portText: String
    @State private var username: String
    @State private var password: String

    init(
        site: Site,
        isNew: Bool,
        initialPassword: String = "",
        onSave: @escaping (Site, String) -> Void
    ) {
        self.site = site
        self.isNew = isNew
        self.onSave = onSave
        _name = State(initialValue: site.name)
        _host = State(initialValue: site.host)
        _portText = State(initialValue: String(site.port))
        _username = State(initialValue: site.username)
        _password = State(initialValue: initialPassword)
    }

    private var isValidPort: Bool {
        guard let port = Int(portText), !portText.isEmpty else { return false }
        return (1...65535).contains(port)
    }

    private var canSave: Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmedName.isEmpty && !trimmedHost.isEmpty && isValidPort
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Name:", text: $name)
                TextField("Address:", text: $host)
                TextField("Port:", text: $portText)
                TextField("Username:", text: $username)
                SecureField("Password:", text: $password)
            }
            .formStyle(.grouped)
            .padding()

            Divider()

            HStack {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button(isNew ? "Add" : "Save") {
                    var updated = site
                    updated.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.port = Int(portText) ?? 21
                    updated.username = username
                    onSave(updated, password)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
            .padding()
        }
        .frame(width: 420, height: 320)
    }
}