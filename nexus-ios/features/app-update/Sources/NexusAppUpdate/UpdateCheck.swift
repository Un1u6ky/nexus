import Foundation

/// What Check for updates found. The iPhone app cannot install an .ipa itself, so it only says that a new
/// version is out and links the release page.
struct UpdateNotice: Decodable, Equatable {
    let available: Bool
    let version: String
    let notes: String
    let releaseURL: URL

    enum CodingKeys: String, CodingKey {
        case available, version, notes
        case releaseURL = "release_url"
    }
}

/// Settings › About › Check for updates. Nexus goes to the internet only from this button: nothing here runs at
/// launch or on a timer. Only github.com is asked, with a plain GET and the User-Agent "Nexus". The signed list is
/// checked by the core with the release key, so a changed GitHub release cannot show a false version.
struct UpdateCheck {
    static let kind = "ios-ipa"
    static let noNetwork = "Could not reach GitHub. Check the internet connection and try again."
    static let badList = "The update list could not be read."
    static let noList = "The newest Nexus release has no update list yet."

    /// Downloads one URL.
    let fetch: (URL) async throws -> Data
    /// The core: list, signature, current version, kind → the offer JSON. Throws the core's sentence.
    let verify: (Data, Data, String, String) throws -> Data
    let manifestURL: URL
    let signatureURL: URL

    func check(current: String) async throws -> UpdateNotice {
        let list: Data
        let signature: Data
        do {
            list = try await fetch(manifestURL)
            signature = try await fetch(signatureURL)
        } catch let failure as UpdateCheckError {
            throw failure
        } catch {
            throw UpdateCheckError(message: Self.noNetwork)
        }
        let json = try verify(list, signature, current, Self.kind)
        guard let notice = try? JSONDecoder().decode(UpdateNotice.self, from: json) else {
            throw UpdateCheckError(message: Self.badList)
        }
        return notice
    }

    static func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["User-Agent": "Nexus"]
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }

    static func download(_ session: URLSession) -> (URL) async throws -> Data {
        { url in
            let (data, response) = try await session.data(from: url)
            // GitHub answers, but the newest release carries no latest.json.
            if (response as? HTTPURLResponse)?.statusCode == 404 {
                throw UpdateCheckError(message: noList)
            }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), data.count <= 256 * 1024 else {
                throw UpdateCheckError(message: noNetwork)
            }
            return data
        }
    }
}

/// A failure as an English sentence, translated where it is shown.
struct UpdateCheckError: Error, Equatable {
    let message: String
}
