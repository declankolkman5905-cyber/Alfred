import Foundation

struct JarvisError: LocalizedError {
    var message: String
    var next = false
    var gone = false
    /// Set only when the AI service itself failed, as words that follow its name: another service may then be asked.
    /// Never set for the network or the spending limit.
    var why: String?
    /// No AI can be asked at all: no internet, no key, or a spending limit. OfflineBrain then does what it can.
    var out = false
    /// When resting models are why: the sentence saying when one is likely to work again.
    var back: String?
    /// One of the service's models is resting after a limit, whatever the last one tried said.
    var limit = false
    /// The spending limit leaves no room for this call. A service that costs no more may still be asked.
    var overLimit = false
    /// The service refused the request for its size.
    var tooLong = false
    var errorDescription: String? { message }
}

func urlEncode(_ s: String) -> String {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
}

enum Net {
    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    static func get(_ urlString: String, headers: [String: String] = [:], timeout: TimeInterval = 20) async throws -> (Int, String) {
        guard let url = URL(string: urlString) else { throw JarvisError(message: "Bad link: \(urlString)") }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
    }

    static func postJSON(_ urlString: String, headers: [String: String], body: [String: Any], timeout: TimeInterval = 60) async throws -> (Int, Data) {
        guard let url = URL(string: urlString) else { throw JarvisError(message: "Bad link: \(urlString)") }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        } catch let e as URLError where e.code == .timedOut {
            throw JarvisError(message: "The service took too long to answer. Please try again.", next: true, why: tooSlow)
        } catch {
            throw JarvisError(message: "I can't reach the internet right now.", out: true)
        }
    }
    static let tooSlow = "took too long"

    /// Sends a prepared request and returns the status and raw bytes (cloud voice audio).
    static func send(_ req: URLRequest) async throws -> (Int, Data) {
        let (data, resp) = try await URLSession.shared.data(for: req)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    static func json(_ s: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
    }
}

enum RX {
    static func all(_ pattern: String, _ s: String, options: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { i -> String in
                let r = m.range(at: i)
                return r.location == NSNotFound ? "" : ns.substring(with: r)
            }
        }
    }
    static func first(_ pattern: String, _ s: String) -> [String]? { all(pattern, s).first }
    static func replace(_ pattern: String, _ s: String, with t: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: t)
    }
}

enum HTML {
    static func decode(_ s: String) -> String {
        var out = s
        let named: [(String, String)] = [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", " "),
                                         ("&mdash;", "—"), ("&ndash;", "–"), ("&hellip;", "…"), ("&rsquo;", "’"), ("&lsquo;", "‘"),
                                         ("&rdquo;", "”"), ("&ldquo;", "“"), ("&amp;", "&")]
        for (k, v) in named { out = out.replacingOccurrences(of: k, with: v) }
        for m in RX.all("&#(x?[0-9a-fA-F]+);", out) {
            let body = m[1]
            let n = body.lowercased().hasPrefix("x") ? Int(body.dropFirst(), radix: 16) : Int(body)
            if let n = n, n > 0, let sc = Unicode.Scalar(n) { out = out.replacingOccurrences(of: m[0], with: String(Character(sc))) }
        }
        return out
    }
    static func strip(_ s: String) -> String {
        decode(RX.replace("<[^>]+>", s, with: " "))
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func realLink(_ href: String) -> String {
        var h = decode(href)
        if let u = RX.first("[?&]uddg=([^&]+)", h)?[1], let d = u.removingPercentEncoding { h = d }
        if h.hasPrefix("//") { h = "https:" + h }
        return h
    }
}

enum Web {
    /// Free web search (DuckDuckGo), with Wikipedia as a fallback.
    static func search(_ q: String) async -> String {
        let query = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return "Empty query." }
        var results: [(title: String, url: String, snippet: String)] = []
        if let r = try? await Net.get("https://html.duckduckgo.com/html/?q=" + urlEncode(query), headers: ["Accept-Language": "en-US,en;q=0.9"], timeout: 15), r.0 == 200 {
            let links = RX.all("<a[^>]*class=\"[^\"]*result__a[^\"]*\"[^>]*href=\"([^\"]+)\"[^>]*>(.*?)</a>", r.1)
            let snips = RX.all("class=\"[^\"]*result__snippet[^\"]*\"[^>]*>(.*?)</(?:a|div|td)>", r.1)
            for (i, l) in links.enumerated() where results.count < 6 {
                let url = HTML.realLink(l[1])
                if !url.hasPrefix("http") || url.contains("duckduckgo.com/y.js") { continue }
                results.append((HTML.strip(l[2]), url, i < snips.count ? HTML.strip(snips[i][1]) : ""))
            }
        }
        if results.isEmpty, let r = try? await Net.get("https://lite.duckduckgo.com/lite/?q=" + urlEncode(query), timeout: 15), r.0 == 200 {
            let links = RX.all("<a[^>]+href=\"([^\"]+)\"[^>]*class=['\"]result-link['\"][^>]*>(.*?)</a>", r.1)
            let snips = RX.all("class=['\"]result-snippet['\"][^>]*>(.*?)</td>", r.1)
            for (i, l) in links.prefix(6).enumerated() {
                results.append((HTML.strip(l[2]), HTML.realLink(l[1]), i < snips.count ? HTML.strip(snips[i][1]) : ""))
            }
        }
        if !results.isEmpty {
            return results.enumerated().map { "\($0.offset + 1). \($0.element.title)\n\($0.element.snippet)\n\($0.element.url)" }.joined(separator: "\n\n")
        }
        let w = await wikipedia(query)
        return w.isEmpty ? "Search failed (the search site may be blocking requests). Try get_news, or read_webpage on a site you know." : "Web search unavailable; Wikipedia says: " + w
    }

    static func wikipedia(_ q: String) async -> String {
        let h = ["User-Agent": "JarvisApp/1.0 (personal assistant)"]
        guard let r = try? await Net.get("https://en.wikipedia.org/w/api.php?action=query&list=search&srlimit=1&format=json&srsearch=" + urlEncode(q), headers: h, timeout: 10),
              let j = Net.json(r.1), let query = j["query"] as? [String: Any],
              let hit = (query["search"] as? [[String: Any]])?.first, let title = hit["title"] as? String else { return "" }
        let slug = title.replacingOccurrences(of: " ", with: "_")
        var extract = HTML.strip(hit["snippet"] as? String ?? "")
        if let s = try? await Net.get("https://en.wikipedia.org/api/rest_v1/page/summary/" + urlEncode(slug), headers: h, timeout: 10),
           let sj = Net.json(s.1), let e = sj["extract"] as? String { extract = e }
        return "\(title): \(extract.prefix(1200)) (https://en.wikipedia.org/wiki/\(urlEncode(slug)))"
    }

    /// Headlines from Google News (no key needed).
    static func news(_ topic: String) async -> String {
        let region = Locale.current.region?.identifier ?? "US"
        let lang = Locale.current.language.languageCode?.identifier ?? "en"
        let qs = "hl=\(lang)-\(region)&gl=\(region)&ceid=\(region):\(lang)"
        let t = topic.trimmingCharacters(in: .whitespaces)
        let url = t.isEmpty ? "https://news.google.com/rss?\(qs)" : "https://news.google.com/rss/search?q=\(urlEncode(t))&\(qs)"
        guard let r = try? await Net.get(url, timeout: 15), r.0 == 200 else { return "The news service is unavailable right now." }
        let items = RX.all("<item>(.*?)</item>", r.1).prefix(8).map { m -> String in
            func tag(_ name: String) -> String {
                HTML.decode((RX.first("<\(name)[^>]*>(.*?)</\(name)>", m[1])?[1] ?? "").replacingOccurrences(of: "<![CDATA[", with: "").replacingOccurrences(of: "]]>", with: ""))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return "- \(tag("title"))"
        }
        return items.isEmpty ? "No headlines found." : (t.isEmpty ? "Top headlines:\n" : "Headlines about \(t):\n") + items.joined(separator: "\n")
    }

    static func readPage(_ link: String) async -> String {
        let u = link.trimmingCharacters(in: .whitespaces)
        guard u.lowercased().hasPrefix("http") else { return "Only web links can be read." }
        guard let r = try? await Net.get(u, headers: ["Accept": "text/html,text/plain;q=0.9,*/*;q=0.8"], timeout: 20) else { return "Couldn't load that page." }
        if r.0 >= 400 { return "That page returned error \(r.0)." }
        let title = HTML.strip(RX.first("<title[^>]*>(.*?)</title>", r.1)?[1] ?? "")
        var body = RX.replace("<(script|style|noscript|svg|nav|footer|header|aside|form)\\b.*?</\\1>", r.1, with: " ")
        body = RX.replace("<br\\s*/?>|</(p|div|li|h\\d|tr|section|article)>", body, with: "\n")
        body = HTML.decode(RX.replace("<[^>]+>", body, with: " "))
            .replacingOccurrences(of: "[ \\t\\r]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\n\\s*\\n+", with: "\n", options: .regularExpression)
        return "Title: \(title)\nURL: \(u)\n\n\(ContextBudget.cut(body.trimmingCharacters(in: .whitespacesAndNewlines), characters: 7000))"
    }

    static let wmo: [Int: String] = [0: "clear", 1: "mostly clear", 2: "partly cloudy", 3: "overcast", 45: "fog", 48: "freezing fog",
        51: "light drizzle", 53: "drizzle", 55: "heavy drizzle", 61: "light rain", 63: "rain", 65: "heavy rain", 66: "freezing rain",
        67: "freezing rain", 71: "light snow", 73: "snow", 75: "heavy snow", 77: "snow grains", 80: "showers", 81: "showers",
        82: "heavy showers", 85: "snow showers", 86: "heavy snow showers", 95: "thunderstorms", 96: "thunderstorms with hail", 99: "severe thunderstorms"]

    /// Weather from Open-Meteo (no key). Pass a place name, or coordinates for "here".
    static func weather(place: String, here: (lat: Double, lon: Double, label: String)?, imperial: Bool) async -> String {
        var lat = 0.0, lon = 0.0, label = ""
        let p = place.trimmingCharacters(in: .whitespaces)
        if !p.isEmpty {
            guard let r = try? await Net.get("https://geocoding-api.open-meteo.com/v1/search?count=1&language=en&format=json&name=" + urlEncode(p)),
                  let j = Net.json(r.1), let g = (j["results"] as? [[String: Any]])?.first,
                  let la = g["latitude"] as? Double, let lo = g["longitude"] as? Double else { return "I couldn't find a place called \"\(p)\"." }
            lat = la; lon = lo
            label = [g["name"] as? String, g["admin1"] as? String, g["country_code"] as? String].compactMap { $0 }.joined(separator: ", ")
        } else if let h = here {
            lat = h.lat; lon = h.lon; label = h.label.isEmpty ? "your location" : h.label
        } else {
            return "Location is unavailable and no home city is set. Ask the user which city."
        }
        let units = imperial ? "&temperature_unit=fahrenheit&wind_speed_unit=mph" : ""
        let url = "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&current=temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,wind_speed_10m&daily=weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max&forecast_days=4&timezone=auto" + units
        guard let r = try? await Net.get(url), let j = Net.json(r.1), let c = j["current"] as? [String: Any] else { return "The weather service didn't respond." }
        let T = imperial ? "°F" : "°C"
        func num(_ v: Any?) -> Double { (v as? Double) ?? Double(v as? Int ?? 0) }
        var out = "Weather for \(label): \(Int(num(c["temperature_2m"]).rounded()))\(T) (feels \(Int(num(c["apparent_temperature"]).rounded()))\(T)), \(wmo[Int(num(c["weather_code"]))] ?? "unknown"), wind \(Int(num(c["wind_speed_10m"]).rounded())) \(imperial ? "mph" : "km/h"), humidity \(Int(num(c["relative_humidity_2m"])))%."
        if let d = j["daily"] as? [String: Any], let days = d["time"] as? [String] {
            let codes = d["weather_code"] as? [Any] ?? [], hi = d["temperature_2m_max"] as? [Any] ?? [], lo = d["temperature_2m_min"] as? [Any] ?? []
            let rain = d["precipitation_probability_max"] as? [Any] ?? []
            for (i, day) in days.enumerated() where i < codes.count && i < hi.count && i < lo.count {
                let name = i == 0 ? "Today" : i == 1 ? "Tomorrow" : day
                out += "\n\(name): \(wmo[Int(num(codes[i]))] ?? "?"), high \(Int(num(hi[i]).rounded()))\(T), low \(Int(num(lo[i]).rounded()))\(T)" + (i < rain.count ? ", rain chance \(Int(num(rain[i])))%" : "") + "."
            }
        }
        return out
    }
}
