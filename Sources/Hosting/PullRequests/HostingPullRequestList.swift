import Core
import Foundation

/// Список PR/MR и CI через API хостинга (только чтение).
/// GitHub: `GET /repos/{o}/{r}/pulls`, `…/commits/{sha}/check-runs` и `…/commits/{sha}/status`.
/// GitLab: `GET /projects/:id/merge_requests`, `…/pipelines?sha=` и `…/pipelines/:id/jobs`.
extension HostingPullRequests: PullRequestListing {
    public func openPullRequests(on connection: HostingConnection) async throws -> [PullRequestListItem] {
        let perPage = URLQueryItem(name: "per_page", value: "100")
        switch connection.target.kind {
        case .github:
            let api = github(connection)
            let response = try await api.rest(
                api.repositoryPath + "/pulls", query: [URLQueryItem(name: "state", value: "open"), perPage])
            return try Self.jsonArray(response.body).map(Self.gitHubListItem)
        case .gitlab:
            let api = gitlab(connection)
            let response = try await api.rest(
                api.projectPath + "/merge_requests", query: [URLQueryItem(name: "state", value: "opened"), perPage])
            return try Self.jsonArray(response.body).map(Self.gitLabListItem)
        }
    }

    public func ciStatus(forCommit sha: String, on connection: HostingConnection) async throws -> CIStatus {
        // В путь и параметры попадает только полный hex.
        guard let commit = ObjectID.fullHex(sha) else {
            throw HostingError(kind: .unexpectedResponse, message: "not a commit id")
        }
        switch connection.target.kind {
        case .github: return try await gitHubCI(commit.hex, api: github(connection))
        case .gitlab: return try await gitLabCI(commit.hex, api: gitlab(connection))
        }
    }

    // MARK: - GitHub

    /// Check runs (Actions и приложения) и commit statuses (внешние CI). Один из запросов
    /// не удался — показывается другой; оба — ошибка первого.
    private func gitHubCI(_ sha: String, api: GitHubAPI) async throws -> CIStatus {
        let commitPath = api.repositoryPath + "/commits/" + sha
        async let runs = Result(asyncCatching: { try await api.rest(commitPath + "/check-runs", query: [URLQueryItem(name: "per_page", value: "100")]) })
        async let statuses = Result(asyncCatching: { try await api.rest(commitPath + "/status", query: [URLQueryItem(name: "per_page", value: "100")]) })
        let (runsResult, statusesResult) = await (runs, statuses)
        if case .failure(let error) = runsResult, case .failure = statusesResult { throw error }
        var checks: [CICheck] = []
        if case .success(let response) = runsResult {
            let object = try APIRequester.jsonObject(response.body)
            checks += (object["check_runs"] as? [[String: Any]] ?? []).map(Self.gitHubCheckRun)
        }
        if case .success(let response) = statusesResult {
            let object = try APIRequester.jsonObject(response.body)
            checks += (object["statuses"] as? [[String: Any]] ?? []).map(Self.gitHubCommitStatus)
        }
        return CIStatus(checks: checks)
    }

    static func gitHubListItem(_ object: [String: Any]) throws -> PullRequestListItem {
        let pullRequest = try gitHubPullRequest(object)
        return PullRequestListItem(
            pullRequest: pullRequest,
            author: (object["user"] as? [String: Any])?["login"] as? String ?? "",
            reviewers: (object["requested_reviewers"] as? [[String: Any]] ?? []).compactMap { $0["login"] as? String },
            headSHA: (object["head"] as? [String: Any])?["sha"] as? String,
            baseSHA: (object["base"] as? [String: Any])?["sha"] as? String,
            isFromSameRepository: isSameGitHubRepository(head: object["head"], base: object["base"]))
    }

    /// `head.repo` и `base.repo` — один репозиторий. Удалённый форк (`head.repo: null`) — не тот же.
    static func isSameGitHubRepository(head: Any?, base: Any?) -> Bool {
        let name = { (side: Any?) in ((side as? [String: Any])?["repo"] as? [String: Any])?["full_name"] as? String }
        guard let base = name(base) else { return true }
        guard let head = name(head) else { return false }
        return head.lowercased() == base.lowercased()
    }

    static func gitHubCheckRun(_ object: [String: Any]) -> CICheck {
        let state: CIState =
            switch object["status"] as? String {
            case "in_progress": .running
            case "completed":
                switch object["conclusion"] as? String {
                case "success": .success
                case "cancelled": .canceled
                case "skipped", "neutral", "stale": .skipped
                default: .failure  // failure, timed_out, action_required, startup_failure
                }
            default: .pending  // queued, requested, waiting, pending
            }
        return CICheck(name: object["name"] as? String ?? "check", state: state, webURL: object["html_url"] as? String)
    }

    static func gitHubCommitStatus(_ object: [String: Any]) -> CICheck {
        let state: CIState =
            switch object["state"] as? String {
            case "success": .success
            case "failure", "error": .failure
            default: .pending
            }
        return CICheck(
            name: object["context"] as? String ?? "status", state: state, webURL: object["target_url"] as? String)
    }

    // MARK: - GitLab

    /// Последний пайплайн коммита и его jobs; jobs не прочитались — пайплайн одной проверкой.
    private func gitLabCI(_ sha: String, api: GitLabAPI) async throws -> CIStatus {
        let pipelines = try Self.jsonArray(
            try await api.rest(
                api.projectPath + "/pipelines",
                query: [URLQueryItem(name: "sha", value: sha), URLQueryItem(name: "per_page", value: "1")]
            ).body)
        guard let pipeline = pipelines.first, let id = pipeline["id"] as? Int else { return .empty }
        let webURL = pipeline["web_url"] as? String
        let jobs =
            (try? await api.rest(
                api.projectPath + "/pipelines/\(id)/jobs", query: [URLQueryItem(name: "per_page", value: "100")]
            ))
            .flatMap { try? Self.jsonArray($0.body) } ?? []
        // API отдаёт jobs новыми первыми; показываем в порядке запуска.
        let checks = jobs.reversed().map { job in
            CICheck(
                name: job["name"] as? String ?? "job", state: Self.gitLabState(job["status"] as? String),
                webURL: job["web_url"] as? String)
        }
        if checks.isEmpty {
            return CIStatus(
                checks: [CICheck(name: "Pipeline #\(id)", state: Self.gitLabState(pipeline["status"] as? String), webURL: webURL)],
                webURL: webURL)
        }
        return CIStatus(checks: checks, webURL: webURL)
    }

    static func gitLabListItem(_ object: [String: Any]) throws -> PullRequestListItem {
        let mergeRequest = try gitLabMergeRequest(object)
        return PullRequestListItem(
            pullRequest: mergeRequest,
            author: (object["author"] as? [String: Any])?["username"] as? String ?? "",
            reviewers: (object["reviewers"] as? [[String: Any]] ?? []).compactMap { $0["username"] as? String },
            headSHA: object["sha"] as? String,
            baseSHA: (object["diff_refs"] as? [String: Any])?["base_sha"] as? String,
            isFromSameRepository: (object["source_project_id"] as? Int).map { $0 == object["target_project_id"] as? Int } ?? true)
    }

    /// Статус пайплайна или job GitLab. `manual` (ждёт ручного запуска) — пропущен: сам не
    /// завершится, и частое обновление ему не нужно.
    static func gitLabState(_ status: String?) -> CIState {
        switch status {
        case "running", "canceling": .running
        case "success": .success
        case "failed": .failure
        case "canceled": .canceled
        case "skipped", "manual": .skipped
        case nil: .none
        default: .pending  // created, waiting_for_resource, preparing, waiting_for_callback, pending, scheduled
        }
    }

    static func jsonArray(_ data: Data) throws -> [[String: Any]] {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw HostingError(kind: .unexpectedResponse, message: "response is not a JSON array")
        }
        return array
    }
}

extension Result where Failure == any Error {
    /// `Result` из асинхронного вызова (для параллельных запросов).
    init(asyncCatching body: () async throws -> Success) async {
        do {
            self = .success(try await body())
        } catch {
            self = .failure(error)
        }
    }
}
