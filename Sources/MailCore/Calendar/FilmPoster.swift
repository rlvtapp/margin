import Foundation

/// A film's poster for a cinema ticket whose mail has none (Pathé's often has it, not always):
/// asked of Wikipedia, which needs no key. Only the film's title is sent, and only for a ticket
/// card. The answer is used only when Wikipedia says the page is a film's and its title is the
/// ticket's, so a concert or a museum ticket finds nothing.
public enum FilmPoster {
    /// The title as a cinema writes it, without how it's shown: "Avengers: Doomsday OV (IMAX
    /// 3D)" is "Avengers: Doomsday".
    public static func filmTitle(_ title: String) -> String {
        var title = title
        let showing = #"(?i)\s*[\(\[]?\b(OV|OmU|OmdU|NL|ENG|Dutch|Nederlands gesproken|NL gesproken|2D|3D|4DX|IMAX|Dolby(?: Cinema| Atmos)?|ScreenX|Laser|Premiere|Preview|Sneak)\b[\)\]]?\s*$"#
        while let range = title.range(of: showing, options: .regularExpression) { title.removeSubrange(range) }
        return title.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–·|")))
    }

    /// The search Wikipedia is asked: the title and "film", the pages' pictures and descriptions.
    public static func request(for title: String) -> URL? {
        var parts = URLComponents(string: "https://en.wikipedia.org/w/api.php")
        parts?.queryItems = [
            .init(name: "action", value: "query"), .init(name: "format", value: "json"), .init(name: "formatversion", value: "2"),
            .init(name: "generator", value: "search"), .init(name: "gsrsearch", value: "\(filmTitle(title)) film"),
            .init(name: "gsrlimit", value: "5"), .init(name: "prop", value: "pageimages|description"),
            .init(name: "piprop", value: "thumbnail"), .init(name: "pithumbsize", value: "500"),
            // A film's poster is a non-free picture: left out unless asked for.
            .init(name: "pilicense", value: "any"),
        ]
        return parts?.url
    }

    /// The poster in Wikipedia's answer: the best-ranked page that's a film's ("2026 American
    /// superhero film") with the ticket's title ("Avengers: Doomsday", or "… (film)"), and a
    /// picture.
    public static func poster(in data: Data, for title: String) -> URL? {
        struct Answer: Decodable {
            struct Query: Decodable { var pages: [Page]? }
            struct Page: Decodable {
                struct Thumbnail: Decodable { var source: String }
                var title: String
                var index: Int?
                var description: String?
                var thumbnail: Thumbnail?
            }
            var query: Query?
        }
        guard let pages = (try? JSONDecoder().decode(Answer.self, from: data))?.query?.pages else { return nil }
        let wanted = LiveCard.normalized(filmTitle(title))
        guard !wanted.isEmpty else { return nil }
        return pages.sorted { ($0.index ?? .max) < ($1.index ?? .max) }.lazy.compactMap { page -> URL? in
            let name = page.title.replacingOccurrences(of: #"\s*\((?:\d{4} )?film\)$"#, with: "", options: [.regularExpression, .caseInsensitive])
            guard LiveCard.normalized(name) == wanted, page.description?.range(of: "film", options: .caseInsensitive) != nil,
                  let source = page.thumbnail?.source, let url = URL(string: source), url.scheme == "https" else { return nil }
            return url
        }.first
    }

    /// Asks Wikipedia; nil when it doesn't answer or knows no such film.
    public static func lookUp(_ title: String, session: URLSession = .shared) async -> URL? {
        guard let url = request(for: title) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Margin (mail app)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return poster(in: data, for: title)
    }
}
