import SwiftUI

struct AuthView: View {
    @EnvironmentObject var telegram: TelegramService

    @State private var phoneNumber = ""
    @State private var code = ""
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                switch telegram.authStep {
                case .waitPhoneNumber:
                    Section {
                        TextField("+86 13800138000", text: $phoneNumber)
                            .platformKeyboard(.phone)
                    } header: {
                        Text("Phone Number")
                    } footer: {
                        Text("Include your country code (e.g. +1, +86).")
                    }
                    Section {
                        Button("Send Code") {
                            telegram.submitPhoneNumber(phoneNumber)
                        }
                    }

                case .waitCode(let info):
                    Section {
                        TextField("Verification Code", text: $code)
                            .platformKeyboard(.number)
                    } header: {
                        Text("Enter Code")
                    } footer: {
                        if let info {
                            Text("Sent via: \(info)")
                        }
                    }
                    Section {
                        Button("Verify Code") {
                            telegram.submitAuthCode(code)
                        }
                    }

                case .waitPassword(let hint):
                    Section {
                        SecureField("2FA Password", text: $password)
                    } header: {
                        Text("Two-Step Verification")
                    } footer: {
                        if let hint {
                            Text("Hint: \(hint)")
                        }
                    }
                    Section {
                        Button("Unlock") {
                            telegram.submitPassword(password)
                        }
                    }

                default:
                    EmptyView()
                }

                if let banner = telegram.statusBanner {
                    Section {
                        Text(banner)
                            .foregroundStyle(.red)
                    }
                }
            }
            .platformScrollDismissesKeyboard()
            .platformKeyboardDoneToolbar()
            .navigationTitle("Sign In")
            .toolbar {
                ToolbarItem(placement: .platformTrailing) {
                    Button("API Config") {
                        CredentialsStore.clear()
                        telegram.authStep = .needsCredentials
                    }
                    .font(.caption)
                }
            }
        }
    }
}
