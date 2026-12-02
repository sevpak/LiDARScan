//
//  SignInView.swift
//  Lidar_Scan
//
//  Created by Sean Evpak on 12/1/26.
//

import SwiftUI

/// Sign in / sign up sheet. Only shows up when you try to upload or pull
/// scans without being signed in, the rest of the app doesn't need it.
/// Calls onDone once signed in so whatever you tapped can carry on.
struct SignInView: View {
    var onDone: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var working = false

    var body: some View {
        NavigationStack {
            Form {
                SignInForm(working: $working) {
                    dismiss()
                    onDone()
                }
            }
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                if working {
                    ToolbarItem(placement: .confirmationAction) { ProgressView() }
                }
            }
        }
    }
}

/// The email/password fields and the two buttons, as Form sections. Used by
/// the sheet above and by the account page when you're signed out.
struct SignInForm: View {
    @Binding var working: Bool
    var onDone: () -> Void

    @State private var email = ""
    @State private var password = ""
    @State private var error: String?

    var body: some View {
        Section {
            TextField("Email", text: $email)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Password", text: $password)
                .textContentType(.password)
        } footer: {
            Text("Same account as the site, \(ScanServer.baseURL.absoluteString)")
        }
        if let error {
            Text(error).foregroundStyle(.red)
        }
        Section {
            Button("Sign in") { go(ScanServer.signIn) }
            Button("Sign up") { go(ScanServer.signUp) }
        }
        .disabled(email.isEmpty || password.isEmpty || working)
    }

    // sign in and sign up work the same from here, just a different call
    private func go(_ action: @escaping (String, String) async throws -> Void) {
        error = nil
        working = true
        Task {
            do {
                try await action(email, password)
                onDone()
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }
}

#Preview {
    SignInView {}
}
