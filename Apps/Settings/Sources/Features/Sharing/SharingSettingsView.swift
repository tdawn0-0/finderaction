import SwiftUI
import FinderActionsCore

struct SharingSettingsView: View {
    private static let tokenDocsURL = URL(string: "https://developers.cloudflare.com/r2/api/tokens/")!
    private static let customDomainDocsURL = URL(string: "https://developers.cloudflare.com/r2/buckets/public-buckets/#custom-domains")!

    @Environment(AppState.self) private var state
    @State private var draft = R2Configuration.empty
    @State private var saveResult: R2SettingsSaveResult?
    @State private var didLoad = false

    private var isDirty: Bool {
        draft.normalized() != state.r2Configuration
    }

    private var saveFailureMessage: String? {
        if let saveResult, case .failed(let message) = saveResult { return message }
        return nil
    }

    var body: some View {
        Form {
            introductionSection
            bucketSection
            credentialsSection
            saveSection
            helpSection
        }
        .formStyle(.grouped)
        .navigationTitle("Sharing")
        .onAppear {
            guard !didLoad else { return }
            draft = state.r2Configuration
            didLoad = true
        }
        .onChange(of: state.r2Configuration) { _, newValue in
            if !isDirty { draft = newValue }
        }
    }

    private var introductionSection: some View {
        Section {
            Toggle("Enable Sharing Action", isOn: $draft.isEnabled)
                .accessibilityIdentifier(SettingsAccessibilityID.r2Enabled)

            Text("Adds a Finder action that uploads selected files to your R2 bucket and copies the share link.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("Cloudflare R2")
        }
    }

    private var bucketSection: some View {
        Section("Bucket") {
            TextField("Account ID", text: $draft.accountID, prompt: Text("Cloudflare account ID"))
            TextField("Bucket", text: $draft.bucket, prompt: Text("my-share-bucket"))
            TextField(
                "Custom Domain",
                text: $draft.publicBaseURL,
                prompt: Text("https://files.example.com")
            )
            TextField("Key Prefix", text: $draft.keyPrefix, prompt: Text("shared"))

            Text("Bind a custom domain to the bucket in Cloudflare, then enter it here. Uploaded links use this domain.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var credentialsSection: some View {
        Section("Credentials") {
            TextField("Access Key ID", text: $draft.accessKeyID, prompt: Text("R2 access key ID"))
            SecureField("Secret Access Key", text: $draft.secretAccessKey)
            Text("Create an R2 API token with Object Read & Write access. The secret is stored only on this Mac, next to the actions configuration.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var saveSection: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                Button("Save") {
                    let result = state.saveR2Configuration(draft)
                    saveResult = result
                    if case .failed = result {
                        // Keep the user's edits so they can fix and retry.
                    } else {
                        draft = state.r2Configuration
                    }
                }
                .accessibilityIdentifier(SettingsAccessibilityID.r2Save)
                .disabled(!isDirty)

                statusView
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private var statusView: some View {
        if let message = saveFailureMessage {
            Label(String(localized: "Could not save Cloudflare R2 settings: \(message)"), systemImage: "xmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.red)
        } else if isDirty {
            Label("Unsaved changes", systemImage: "circle.dashed")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else if let saveResult {
            switch saveResult {
            case .saved:
                if state.r2Configuration.isReady {
                    Label("Saved. The upload action is available in Finder.", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.green)
                } else {
                    Label("Saved. The upload action is off.", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.green)
                }
            case .needsAttention(let message):
                Label(String(localized: String.LocalizationValue(message)), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            case .failed:
                EmptyView()
            }
        } else if let validationError = state.r2Configuration.validationError {
            Label(String(localized: String.LocalizationValue(validationError)), systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
        } else if state.r2Configuration.isReady {
            Label("Finder shows “Upload to Cloudflare R2” for selected files.", systemImage: "checkmark.circle.fill")
                .font(.callout)
                .foregroundStyle(.green)
        } else {
            Text("Upload action is off.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var helpSection: some View {
        Section("Setup") {
            Link("Create R2 API Token", destination: Self.tokenDocsURL)
            Link("Set Up a Custom Domain", destination: Self.customDomainDocsURL)
            Text("The bucket must be publicly readable through the custom domain so copied links open in a browser. Each file is uploaded as-is; the single-upload limit is 5 GiB.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
