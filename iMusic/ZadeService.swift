import Foundation

enum ZadeService {
    static let baseURL = "https://zade-music-api-dun.vercel.app"

    static func search(query: String, limit: Int = 25) async throws -> [Track] {
        var components = URLComponents(string: "\(baseURL)/api/search")
        components?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        guard let url = components?.url else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        let response = try JSONDecoder().decode(ZadeResponse.self, from: data)
        return response.data.map(\.track).uniqued()
    }
}
