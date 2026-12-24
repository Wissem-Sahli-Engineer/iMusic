import Foundation

enum JamendoService {
    // client_id for the "nono's App" Jamendo application (https://dev.jamendo.com)
    static let clientID = "3d593249"

    static func search(query: String) async throws -> [JamendoTrack] {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        guard let url = URL(string:
            "https://api.jamendo.com/v3.0/tracks/?client_id=\(clientID)&format=json&limit=10&search=\(encoded)"
        ) else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        let response = try JSONDecoder().decode(JamendoResponse.self, from: data)
        return response.results
    }
}
