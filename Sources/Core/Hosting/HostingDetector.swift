/// Правила определения хостинга по хосту remote — без сети и процессов.
///
/// Порядок: облачные `github.com`/`gitlab.com` → вид, заданный пользователем для хоста →
/// имя хоста со словом `gitlab`/`github` (self-hosted `gitlab.company.com`). Остальное —
/// `nil`: тогда `HostingAccountsService` спрашивает источники токенов (у glab есть токен для
/// хоста — это GitLab, у gh — GitHub Enterprise).
public enum HostingDetector {
    public static func kind(forHost host: String, settings: HostingSettings) -> HostingKind? {
        let host = host.lowercased()
        switch host {
        case "github.com", "www.github.com", "ssh.github.com": return .github
        case "gitlab.com", "www.gitlab.com", "altssh.gitlab.com": return .gitlab
        default: break
        }
        if let kind = settings.hostKinds[canonicalHost(host)] { return kind }
        let labels = host.split(separator: ".")
        if labels.contains(where: { $0.contains("gitlab") }) { return .gitlab }
        if labels.contains(where: { $0.contains("github") }) { return .github }
        return nil
    }

    /// Хост API/веба для хоста из адреса remote: служебные ssh-хосты облаков → основной хост.
    public static func canonicalHost(_ host: String) -> String {
        switch host.lowercased() {
        case "www.github.com", "ssh.github.com": "github.com"
        case "www.gitlab.com", "altssh.gitlab.com": "gitlab.com"
        default: host.lowercased()
        }
    }

    /// Цель на хостинге для адреса remote и уже известного вида. API всегда по https; порт
    /// берётся только из https-адреса.
    public static func target(for location: RemoteLocation, kind: HostingKind) -> HostingTarget {
        let host = canonicalHost(location.host)
        switch location.transport {
        case .https:
            // Облачные хостинги всегда на стандартном порту.
            let isCloud = host == "github.com" || host == "gitlab.com"
            return HostingTarget(kind: kind, host: host, port: isCloud ? nil : location.port, projectPath: location.projectPath)
        case .http, .ssh, .git:
            // API — только https: токен не уходит открытым текстом даже при http-адресе remote.
            return HostingTarget(kind: kind, host: host, projectPath: location.projectPath)
        }
    }
}
