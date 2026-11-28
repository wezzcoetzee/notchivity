import NotchivityKit
import SwiftUI

struct CLIProxyConnectionView: View {
    let onSaved: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var url = Config.load().cliProxyURL ?? ""
    @State private var token = ""
    /// Save waits for the Keychain read so the field holds the stored token first; a failed read still enables it.
    @State private var loadAttempted = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("CLI proxy").font(.bodyStrong)
                Text("read usage from a shared proxy instead of this Mac").font(.detail).foregroundStyle(Color.dim)
            }
            labelled("Base URL") { TextField("https://proxy.example.com", text: $url) }
            labelled("Read-only token") { SecureField("USAGE_LIMITS_TOKEN", text: $token) }
            Text("the token is stored in Keychain; clear the URL to use this Mac's accounts again")
                .font(.detail).foregroundStyle(Color.dim)
            if let error { Text(error).font(.detail).foregroundStyle(Color.warn).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction).disabled(!loadAttempted)
            }
        }
        .padding(20)
        .frame(width: 460)
        .font(.bodyStrong)
        .background(.black)
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .task {
            defer { loadAttempted = true }
            do { token = try CLIProxyToken.load() } catch {
                self.error = (error as? UsageError)?.description ?? "could not read the CLI proxy token"
            }
        }
    }

    private func labelled(_ title: String, @ViewBuilder field: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            field()
                .textFieldStyle(.plain).font(.body).multilineTextAlignment(.trailing).padding(8)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.stroke))
                .accessibilityLabel(title)
        }
    }

    private func save() {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if !trimmedURL.isEmpty {
                _ = try CLIProxyUsageSource.endpoint(for: trimmedURL)
                guard !trimmedToken.isEmpty else { throw UsageError.other("enter the proxy's read-only USAGE_LIMITS_TOKEN") }
            }
            var config = try Config.loadForUpdate()
            config.cliProxyURL = trimmedURL.isEmpty ? nil : trimmedURL
            let previousToken = (try? CLIProxyToken.load()) ?? ""
            try CLIProxyToken.save(trimmedURL.isEmpty ? "" : trimmedToken)
            do { try config.save() } catch {
                try CLIProxyToken.save(previousToken)
                throw error
            }
            onSaved(trimmedURL)
            dismiss()
        } catch { self.error = (error as? UsageError)?.description ?? "could not save the CLI proxy connection" }
    }
}
