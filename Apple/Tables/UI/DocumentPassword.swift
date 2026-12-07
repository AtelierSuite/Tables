import SwiftUI

/// The password a workbook opens with: asked for over a locked one, and
/// set, changed or taken away for the next save.
struct DocumentPassword: ViewModifier {
    var isLocked: Bool
    var fileName: String?
    var current: String?
    @Binding var isSetting: Bool
    /// Opens the workbook, or says why it couldn't.
    var unlock: (String) -> String?
    var set: (String?) -> Void

    @State private var entry = ""
    @State private var failure: String?
    @State private var first = ""
    @State private var second = ""
    @State private var isShowingMismatch = false
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(isLocked)
            .allowsHitTesting(!isLocked)
            .overlay { if isLocked { lock } }
            .alert("Password.Set.Title", isPresented: $isSetting) {
                SecureField("Password.Set.Placeholder", text: $first)
                SecureField("Password.Set.Again", text: $second)
                Button("Common.OK") {
                    if first == second {
                        set(first.isEmpty ? nil : first)
                    } else {
                        isShowingMismatch = true
                    }
                }
                Button("Common.Cancel", role: .cancel) {}
            } message: {
                Text("Password.Set.Message")
            }
            .alert("Password.Set.Mismatch", isPresented: $isShowingMismatch) {
                Button("Common.OK", role: .cancel) {}
            }
            .onChange(of: isSetting) { _, showing in
                guard showing else { return }
                first = current ?? ""
                second = current ?? ""
            }
    }

    private var lock: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(String(format: String(localized: "Password.Open.Title"), fileName ?? ""))
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(failure ?? String(localized: "Password.Open.Message"))
                .font(.subheadline)
                .foregroundStyle(failure == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                .multilineTextAlignment(.center)
            SecureField("Protection.Password", text: $entry)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 320)
                .focused($isFocused)
                .submitLabel(.go)
                #if os(iOS)
                // Not a login: keeps the system from offering to save it.
                .textContentType(.oneTimeCode)
                #endif
                .onSubmit(open)
                .accessibilityIdentifier("openPassword")
            Button("Password.Open.Confirm", action: open)
                .buttonStyle(.borderedProminent)
                .disabled(entry.isEmpty)
                .accessibilityIdentifier("openPasswordConfirm")
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .onAppear { isFocused = true }
    }

    private func open() {
        guard !entry.isEmpty else { return }
        failure = unlock(entry)
        if failure != nil { entry = "" }
    }
}
