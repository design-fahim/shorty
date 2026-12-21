import AppKit
import Network
import CryptoKit
import Foundation
import Security

enum ShortyError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

// MARK: - Keychain (refresh token only; never stored in plain text)

enum Keychain {
    private static let service = "app.shorty.screenshot"
    private static let account = "google-refresh-token"

    static func save(_ value: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Google account (OAuth 2.0 + PKCE, Desktop client, loopback redirect)
// Google no longer supports custom-scheme redirects for desktop apps;
// the documented flow is http://127.0.0.1:<port> with a local listener.

final class GoogleAuth: NSObject {
    static let shared = GoogleAuth()

    // drive.file = only files this app creates. Least privilege, no access
    // to the rest of the user's Drive.
    private let scope = "openid email https://www.googleapis.com/auth/drive.file"

    private var accessToken: String?
    private var accessTokenExpiry = Date.distantPast
    private var codeVerifier = ""
    private var currentRedirectURI = ""
    private var listener: NWListener?
    private var codeContinuation: CheckedContinuation<String, Error>?

    var clientID: String {
        get {
            if let saved = UserDefaults.standard.string(forKey: "googleClientID"), !saved.isEmpty {
                return saved
            }
            return Bundle.main.object(forInfoDictionaryKey: "GoogleClientID") as? String ?? ""
        }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                       forKey: "googleClientID") }
    }

    var clientSecret: String {
        get {
            if let saved = UserDefaults.standard.string(forKey: "googleClientSecret"),
               !saved.isEmpty { return saved }
            return Bundle.main.object(forInfoDictionaryKey: "GoogleClientSecret") as? String ?? ""
        }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines),
                                       forKey: "googleClientSecret") }
    }

    var accountEmail: String? {
        get { UserDefaults.standard.string(forKey: "googleAccountEmail") }
        set { UserDefaults.standard.set(newValue, forKey: "googleAccountEmail") }
    }

    var isConnected: Bool { Keychain.read() != nil }

    @MainActor
    func signIn() async throws {
        guard !clientID.isEmpty else {
            throw ShortyError.message("আগে Settings-এ Google OAuth Client ID বসাও।")
        }
        codeVerifier = Self.randomURLSafeString(length: 64)
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(codeVerifier.utf8))))
        let state = Self.randomURLSafeString(length: 24)

        let port = try await startLoopbackListener(expectedState: state)
        currentRedirectURI = "http://127.0.0.1:\(port)/"

        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: currentRedirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        // Browser খোলার আগেই code-এর জন্য অপেক্ষা শুরু, যাতে দ্রুত allow
        // করলেও redirect miss না হয়।
        let codeTask = Task { @MainActor in
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<String, Error>) in
                codeContinuation = continuation
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 300_000_000_000)
                    self.finishWaitingForCode(.failure(
                        ShortyError.message("Google sign-in-এর জন্য ৫ মিনিট অপেক্ষা করে থামলাম। আবার try করো।")))
                }
            }
        }
        NSWorkspace.shared.open(components.url!)
        let code = try await codeTask.value
        try await exchangeCode(code)
        try await fetchAccountEmail()
    }

    /// Starts a one-shot HTTP listener on 127.0.0.1 with a random port and
    /// returns the port. The first request carrying ?code= finishes sign-in.
    private func startLoopbackListener(expectedState: String) async throws -> UInt16 {
        listener?.cancel()
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) {
                data, _, _, _ in
                guard let self else { return }
                let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let firstLine = request.split(separator: "\r\n").first.map(String.init) ?? ""
                let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let items = URLComponents(string: "http://127.0.0.1" + path)?
                    .queryItems ?? []
                let value = { (name: String) in items.first { $0.name == name }?.value }

                let html = "<html><body style=\"font-family:sans-serif;text-align:center;padding-top:60px\">"
                    + "<h2>Shorty connect হয়ে গেছে ✓</h2><p>এই tab বন্ধ করে Shorty-তে ফিরে যাও।</p></body></html>"
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
                    + "Content-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n" + html
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })

                if let code = value("code"), value("state") == expectedState {
                    self.finishWaitingForCode(.success(code))
                } else if let error = value("error") {
                    self.finishWaitingForCode(.failure(
                        ShortyError.message("Google sign-in বাতিল/ব্যর্থ: \(error)")))
                }
                // Favicon ইত্যাদি অন্য request ignore — code-এর জন্য অপেক্ষা চলবে।
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { state in
                guard !resumed else { return }
                switch state {
                case .ready:
                    resumed = true
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error):
                    resumed = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: .main)
        }
    }

    private func finishWaitingForCode(_ result: Result<String, Error>) {
        guard let continuation = codeContinuation else { return }
        codeContinuation = nil
        listener?.cancel()
        listener = nil
        continuation.resume(with: result)
    }

    func signOut() {
        Keychain.delete()
        accessToken = nil
        accountEmail = nil
        UserDefaults.standard.removeObject(forKey: "shortyDriveFolderID")
    }

    private func exchangeCode(_ code: String) async throws {
        var fields = [
            "code": code,
            "client_id": clientID,
            "redirect_uri": currentRedirectURI,
            "grant_type": "authorization_code",
            "code_verifier": codeVerifier,
        ]
        if !clientSecret.isEmpty { fields["client_secret"] = clientSecret }
        let json = try await postForm("https://oauth2.googleapis.com/token", fields: fields)
        try storeTokens(from: json)
    }

    private func storeTokens(from json: [String: Any]) throws {
        guard let token = json["access_token"] as? String else {
            throw ShortyError.message("Google token পাওয়া যায়নি। Client ID ঠিক আছে কিনা check করো।")
        }
        accessToken = token
        let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        accessTokenExpiry = Date().addingTimeInterval(expiresIn - 60)
        if let refresh = json["refresh_token"] as? String {
            Keychain.save(refresh)
        }
    }

    func validAccessToken() async throws -> String {
        if let accessToken, Date() < accessTokenExpiry { return accessToken }
        guard let refresh = Keychain.read() else {
            throw ShortyError.message("Google account connect করা নেই। Settings থেকে connect করো।")
        }
        var fields = [
            "client_id": clientID,
            "grant_type": "refresh_token",
            "refresh_token": refresh,
        ]
        if !clientSecret.isEmpty { fields["client_secret"] = clientSecret }
        let json = try await postForm("https://oauth2.googleapis.com/token", fields: fields)
        try storeTokens(from: json)
        return accessToken!
    }

    private func fetchAccountEmail() async throws {
        let token = try await validAccessToken()
        var request = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v3/userinfo")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            accountEmail = json["email"] as? String
        }
    }

    private func postForm(_ urlString: String, fields: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: urlString)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = fields
            .map { "\(Self.formEncode($0.key))=\(Self.formEncode($0.value))" }
            .joined(separator: "&").data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            let detail = (json["error_description"] as? String) ?? (json["error"] as? String) ?? "HTTP \(http.statusCode)"
            throw ShortyError.message("Google sign-in fail: \(detail)")
        }
        return json
    }

    private static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func randomURLSafeString(length: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: length)
        _ = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Google Drive as the cloud server

struct UploadedShot {
    let fileID: String
    let link: String
}

final class DriveClient {
    static let shared = DriveClient()
    private let auth = GoogleAuth.shared

    /// Uploads the PNG into a "Shorty" folder in the user's own Drive,
    /// then makes it viewable by anyone with the link.
    func upload(pngData: Data, fileName: String) async throws -> UploadedShot {
        let token = try await auth.validAccessToken()
        let folderID = try await ensureShortyFolder(token: token)

        let metadata: [String: Any] = [
            "name": fileName,
            "mimeType": "image/png",
            "parents": [folderID],
        ]
        let boundary = "shorty-\(UUID().uuidString)"
        var body = Data()
        func append(_ string: String) { body.append(Data(string.utf8)) }
        append("--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n")
        body.append(try JSONSerialization.data(withJSONObject: metadata))
        append("\r\n--\(boundary)\r\nContent-Type: image/png\r\n\r\n")
        body.append(pngData)
        append("\r\n--\(boundary)--\r\n")

        var request = URLRequest(url: URL(
            string: "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,webViewLink")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/related; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let json = try await send(request, failurePrefix: "Drive upload fail")
        guard let fileID = json["id"] as? String else {
            throw ShortyError.message("Drive upload হয়েছে কিনা বোঝা যায়নি — file ID আসেনি।")
        }

        try await makeAnyoneCanView(fileID: fileID, token: token)
        let link = (json["webViewLink"] as? String)
            ?? "https://drive.google.com/file/d/\(fileID)/view?usp=sharing"
        return UploadedShot(fileID: fileID, link: link)
    }

    private func ensureShortyFolder(token: String) async throws -> String {
        if let cached = UserDefaults.standard.string(forKey: "shortyDriveFolderID") {
            return cached
        }
        // drive.file scope only sees files this app created, so this query
        // finds our own folder if it already exists.
        let query = "name = 'Shorty' and mimeType = 'application/vnd.google-apps.folder' and trashed = false"
        var components = URLComponents(string: "https://www.googleapis.com/drive/v3/files")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "fields", value: "files(id)"),
        ]
        var listRequest = URLRequest(url: components.url!)
        listRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let listJSON = try await send(listRequest, failurePrefix: "Drive folder check fail")
        if let files = listJSON["files"] as? [[String: Any]],
           let existing = files.first?["id"] as? String {
            UserDefaults.standard.set(existing, forKey: "shortyDriveFolderID")
            return existing
        }

        var createRequest = URLRequest(url: URL(string: "https://www.googleapis.com/drive/v3/files?fields=id")!)
        createRequest.httpMethod = "POST"
        createRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        createRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        createRequest.httpBody = try JSONSerialization.data(withJSONObject: [
            "name": "Shorty",
            "mimeType": "application/vnd.google-apps.folder",
        ])
        let created = try await send(createRequest, failurePrefix: "Drive folder তৈরি fail")
        guard let folderID = created["id"] as? String else {
            throw ShortyError.message("Drive-এ Shorty folder তৈরি করা যায়নি।")
        }
        UserDefaults.standard.set(folderID, forKey: "shortyDriveFolderID")
        return folderID
    }

    private func makeAnyoneCanView(fileID: String, token: String) async throws {
        var request = URLRequest(url: URL(
            string: "https://www.googleapis.com/drive/v3/files/\(fileID)/permissions")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "role": "reader",
            "type": "anyone",
        ])
        _ = try await send(request, failurePrefix: "Link share (anyone can view) fail")
    }

    private func send(_ request: URLRequest, failurePrefix: String) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            let error = json["error"] as? [String: Any]
            let detail = (error?["message"] as? String) ?? "HTTP \(http.statusCode)"
            throw ShortyError.message("\(failurePrefix): \(detail)")
        }
        return json
    }
}
