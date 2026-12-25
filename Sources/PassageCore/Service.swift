import Foundation

/// A group of addresses that belong together and move between the server and direct as one.
public struct Service: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    /// Where it goes unless the user moves it.
    public let viaServer: Bool
    /// Categories in geosite.dat, which stay current through list updates.
    let lists: [String]
    /// Xray domain rules that apply even when the lists are missing.
    let domains: [String]
    let ips: [String]

    init(_ id: String, _ name: String, viaServer: Bool = false, lists: [String] = [], domains: [String], ips: [String] = []) {
        self.id = id
        self.name = name
        self.viaServer = viaServer
        self.lists = lists
        self.domains = domains
        self.ips = ips
    }

    /// The first match wins, so Google comes before the journals, which include Google Scholar.
    public static let all: [Service] = [
        // Often the largest downloads on a Mac used for development. Before Google, which owns some of these.
        Service("downloads", "Developer downloads", viaServer: true,
                domains: ["pypi.org", "pythonhosted.org", "anaconda.org", "anaconda.com", "npmjs.org", "npmjs.com", "yarnpkg.com", "nodejs.org",
                          "docker.io", "docker.com", "ghcr.io", "pkg-containers.githubusercontent.com", "quay.io", "brew.sh", "crates.io",
                          "static.rust-lang.org", "rubygems.org", "proxy.golang.org", "sum.golang.org", "dl.google.com",
                          "maven.org", "repo.maven.apache.org", "plugins.gradle.org", "services.gradle.org", "cdn.cocoapods.org"].map { "domain:" + $0 }),
        // Country lists name some Google domains as direct, although pages that need them also need the rest of Google.
        Service("google", "Google", viaServer: true, lists: ["google"],
                domains: ["domain:google.com", "domain:googleapis.com", "domain:gstatic.com", "domain:googleusercontent.com", "domain:youtube.com"]),
        Service("apple", "Apple", lists: ["apple"],
                domains: ["domain:apple.com", "domain:icloud.com", "domain:icloud-content.com", "domain:me.com", "domain:mzstatic.com",
                          "domain:cdn-apple.com", "domain:aaplimg.com", "domain:apple-cloudkit.com"],
                ips: ["17.0.0.0/8", "2403:300::/32", "2620:149::/32"]),
        // Not the "microsoft" list: it also covers GitHub and Bing.
        Service("microsoft", "Microsoft",
                domains: ["microsoft.com", "s-microsoft.com", "microsoftonline.com", "windows.com", "windowsupdate.com", "office.com",
                          "office.net", "office365.com", "outlook.com", "visualstudio.com", "msecnd.net",
                          "officecdn-microsoft-com.akamaized.net"].map { "domain:" + $0 }),
        // Only the sound files, which are most of the traffic. Signing in, search and pictures follow everything else.
        Service("spotify-audio", "Spotify audio",
                domains: [#"regexp:^(audio|heads)[a-z0-9-]*\.(p?scdn\.co|spotifycdn\.com)$"#,
                          #"regexp:^(audio|heads)[a-z0-9-]*-spotify-com\.akamaized\.net$"#]),
        // Not the "steam" list: it also covers the community pages, which some countries block.
        Service("games", "Steam and game downloads", lists: ["category-game-platforms-download", "blizzard"],
                domains: ["steampowered.com", "steamcontent.com", "steamstatic.com", "steamusercontent.com", "steamgames.com",
                          "steam-chat.com", "steamcdn-a.akamaihd.net"].map { "domain:" + $0 }),
        // Payment and subscription checks look at where you connect from.
        Service("paypal", "PayPal", lists: ["paypal"], domains: ["domain:paypal.com", "domain:paypalobjects.com"]),
        Service("journals", "Academic journals", lists: ["category-scholar-!cn"],
                domains: ["domain:ieee.org", "domain:sciencedirect.com", "domain:springer.com", "domain:nature.com", "domain:wiley.com"]),
        Service("trackers", "Private trackers", lists: ["category-pt"], domains: ["domain:m-team.cc", "domain:hdsky.me"]),
    ]

    /// Part of Google, and goes where Google goes, but counted by itself.
    static let youtube = Service("youtube", "YouTube", viaServer: true, lists: ["youtube"],
                                 domains: ["domain:youtube.com", "domain:googlevideo.com", "domain:ytimg.com", "domain:youtu.be"])

    /// Only named so their traffic can be shown. They go wherever everything else goes.
    static let counted: [Service] = [
        Service("spotify", "Spotify", viaServer: true, lists: ["spotify"], domains: ["domain:spotify.com", "domain:scdn.co", "domain:spotifycdn.com"]),
        Service("netflix", "Netflix", viaServer: true, lists: ["netflix"], domains: ["domain:netflix.com", "domain:nflxvideo.net"]),
        Service("twitch", "Twitch", viaServer: true, lists: ["twitch"], domains: ["domain:twitch.tv", "domain:ttvnw.net"]),
        Service("tiktok", "TikTok", viaServer: true, lists: ["tiktok"], domains: ["domain:tiktok.com", "domain:tiktokcdn.com"]),
        Service("meta", "Instagram, Facebook and WhatsApp", viaServer: true, lists: ["facebook", "instagram", "whatsapp"],
                domains: ["domain:facebook.com", "domain:fbcdn.net", "domain:instagram.com", "domain:cdninstagram.com", "domain:whatsapp.net", "domain:whatsapp.com"]),
        Service("x", "X", viaServer: true, lists: ["twitter"], domains: ["domain:x.com", "domain:twitter.com", "domain:twimg.com"]),
        Service("telegram", "Telegram", viaServer: true, lists: ["telegram"], domains: ["domain:telegram.org", "domain:t.me"],
                ips: ["91.108.0.0/16", "149.154.160.0/20", "2001:b28:f23d::/48", "2001:b28:f23f::/48", "2001:67c:4e8::/48"]),
        Service("discord", "Discord", viaServer: true, lists: ["discord"], domains: ["domain:discord.com", "domain:discord.gg", "domain:discordapp.com", "domain:discordapp.net"]),
        Service("claude", "Claude", viaServer: true, lists: ["anthropic"],
                domains: ["domain:claude.ai", "domain:claude.com", "domain:anthropic.com", "domain:claudeusercontent.com"]),
        Service("chatgpt", "ChatGPT and OpenAI", viaServer: true, lists: ["openai"],
                domains: ["domain:openai.com", "domain:chatgpt.com", "domain:oaistatic.com", "domain:oaiusercontent.com"]),
        // Not "ai": totals saved under that name include Claude and ChatGPT.
        Service("ai-other", "Other AI assistants", viaServer: true, lists: ["category-ai-!cn"],
                domains: ["domain:perplexity.ai", "domain:cursor.com", "domain:cursor.sh", "domain:grok.com", "domain:mistral.ai"]),
        Service("github", "GitHub", viaServer: true, lists: ["github"], domains: ["domain:github.com", "domain:githubusercontent.com"]),
    ]

    /// The sound files and the rest of Spotify add up to one figure.
    var countedAs: String { id == "spotify-audio" ? "spotify" : id }

    /// What a site the user added belongs to, so it is still counted by name.
    static func counting(_ domain: String) -> String? {
        ([youtube] + all + counted).first { s in
            s.domains.contains { $0.hasPrefix("domain:") && (domain == $0.dropFirst(7) || domain.hasSuffix("." + $0.dropFirst(7))) }
        }?.countedAs
    }

    static let home = "home"
    static func country(_ region: String) -> String { "country-" + region.lowercased() }

    /// The name for a figure in the traffic ledger. Empty means nothing more specific is known.
    public static func title(_ counted: String) -> String {
        if counted.isEmpty { return "Everything else" }
        if counted == home { return "Home network" }
        if counted == "ai" { return "AI assistants (earlier)" }
        if counted.hasPrefix("country-") {
            let code = counted.dropFirst(8).uppercased()
            return "Sites in \(Locale.current.localizedString(forRegionCode: code) ?? code)"
        }
        return ([youtube] + Self.counted + all).first { $0.id == counted }?.name ?? counted
    }
}
