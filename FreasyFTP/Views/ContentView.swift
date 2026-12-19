import SwiftUI

/// Root layout: a two-pane interface matching the wireframe —
/// a fixed-width sites sidebar on the left and the remote file
/// browser on the right.
struct ContentView: View {
    @Environment(SessionManager.self) private var session
    @State private var showError = false

    var body: some View {
        HSplitView {
            SitesPane()
                .frame(minWidth: 220, idealWidth: 280, maxHeight: .infinity)

            RemotePane()
                .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 720, minHeight: 480)
        .alert("Error", isPresented: $showError) {
            Button("OK", role: .cancel) {
                session.clearError()
            }
        } message: {
            Text(session.error ?? "Unknown error")
        }
        .onChange(of: session.error) {
            showError = session.error != nil
        }
        .onAppear {
            showError = session.error != nil
        }
    }
}

#Preview {
    ContentView()
}