import Foundation

enum ZadeService {
    // Replace with the real Zade API base URL
    static let baseURL = "https://zade-music-api-dun.vercel.app"

    static func search(query: String) async throws -> [ZadeSong] {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        guard let url = URL(string: "\(baseURL)/api/search?q=\(encoded)&limit=10") else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        let response = try JSONDecoder().decode(ZadeResponse.self, from: data)
        return response.data
    }
}
