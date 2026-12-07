import SwiftUI

struct CredentialsSetupView: View {
    @EnvironmentObject var telegram: TelegramService

    @State private var apiIdText = ""
    @State private var apiHash = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("API ID (e.g. 12345678)", text: $apiIdText)
                        .platformKeyboard(.number)
                    TextField("API Hash", text: $apiHash)
                        .platformNoAutoCap()
                        .autocorrectionDisabled()
                } header: {
                    Text("Telegram API Credentials")
                } footer: {
                    Text("Get your own api_id and api_hash from my.telegram.org. Stored locally on device.")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button("Save & Connect") {
                        guard let apiId = Int(apiIdText.trimmingCharacters(in: .whitespacesAndNewlines)),
                              apiId > 0 else {
                            errorMessage = "Please enter a valid numeric API ID."
                            return
                        }
                        let trimmedHash = apiHash.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmedHash.isEmpty else {
                            errorMessage = "Please enter your API Hash."
                            return
                        }
                        errorMessage = nil
                        telegram.saveCredentialsAndStart(APICredentials(apiId: apiId, apiHash: trimmedHash))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .platformScrollDismissesKeyboard()
            .platformKeyboardDoneToolbar()
            .navigationTitle("TG4Us Setup")
        }
    }
}
