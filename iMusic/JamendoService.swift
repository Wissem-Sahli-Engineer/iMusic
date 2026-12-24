import Foundation

enum JamendoService {
    // client_id for the "nono's App" Jamendo application (https://dev.jamendo.com)
    static let clientID = "3d593249"

    static func search(query: String) async throws -> [Track] {
        var components = URLComponents(string: "https://api.jamendo.com/v3.0/tracks/")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "limit", value: "10"),
            URLQueryItem(name: "search", value: query),
        ]
        guard let url = components?.url else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        let response = try JSONDecoder().decode(JamendoResponse.self, from: data)
        return response.results.map(\.track)
    }
}
