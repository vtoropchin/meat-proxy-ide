import Core
import Foundation

/// PR/MR через API хостинга: GitHub REST (`/repos/{owner}/{repo}/pulls`), GitLab REST v4
/// (`/projects/:id/merge_requests`). Реализует порты Core; токен приходит в `HostingConnection`
/// каждого вызова и не хранится.
public struct HostingPullRequests: HostedRepositoryReading, PullRequestCreating {
    private let transport: any HTTPTransport

    public init(transport: any HTTPTransport) {
        self.transport = transport
    }

    public func defaultBranch(on connection: HostingConnection) async throws -> String {
        let response: HTTPResponse
        switch connection.target.kind {
        case .github:
            let api = github(connection)
            response = try await api.rest(api.repositoryPath)
        case .gitlab:
            let api = gitlab(connection)
            response = try await api.rest(api.projectPath)
        }
        let object = try APIRequester.jsonObject(response.body)
        guard let branch = object["default_branch"] as? String, !branch.isEmpty else {
            throw HostingError(kind: .unexpectedResponse, message: "project without default_branch")
        }
        return branch
    }

    public func createPullRequest(_ draft: PullRequestDraft, on connection: HostingConnection) async throws
        -> PullRequest
    {
        switch connection.target.kind {
        case .github:
            let api = github(connection)
            let body: [String: Any] = [
                "title": draft.title, "head": draft.sourceBranch, "base": draft.targetBranch,
                "body": draft.body, "draft": draft.isDraft,
            ]
            let response = try await api.rest(
                api.repositoryPath + "/pulls", method: "POST", json: try JSONSerialization.data(withJSONObject: body))
            return try Self.gitHubPullRequest(APIRequester.jsonObject(response.body))
        case .gitlab:
            let api = gitlab(connection)
            // API создания MR не принимает `draft`: черновик — префикс заголовка.
            let title = draft.isDraft && !Self.hasGitLabDraftPrefix(draft.title) ? "Draft: \(draft.title)" : draft.title
            let body: [String: Any] = [
                "title": title, "source_branch": draft.sourceBranch, "target_branch": draft.targetBranch,
                "description": draft.body,
            ]
            let response = try await api.rest(
                api.projectPath + "/merge_requests", method: "POST",
                json: try JSONSerialization.data(withJSONObject: body))
            return try Self.gitLabMergeRequest(APIRequester.jsonObject(response.body))
        }
    }

    // MARK: - Разбор ответов (общий со списком PR/MR)

    static func gitHubPullRequest(_ object: [String: Any]) throws -> PullRequest {
        guard let number = object["number"] as? Int, let url = object["html_url"] as? String,
            let head = (object["head"] as? [String: Any])?["ref"] as? String,
            let base = (object["base"] as? [String: Any])?["ref"] as? String
        else { throw HostingError(kind: .unexpectedResponse, message: "pull request without number, url or refs") }
        let state: PullRequest.State =
            object["merged_at"] is String ? .merged : (object["state"] as? String) == "closed" ? .closed : .open
        return PullRequest(
            number: number, title: object["title"] as? String ?? "", body: object["body"] as? String ?? "",
            sourceBranch: head, targetBranch: base, isDraft: object["draft"] as? Bool ?? false, state: state,
            webURL: url)
    }

    static func gitLabMergeRequest(_ object: [String: Any]) throws -> PullRequest {
        guard let number = object["iid"] as? Int, let url = object["web_url"] as? String,
            let source = object["source_branch"] as? String, let target = object["target_branch"] as? String
        else { throw HostingError(kind: .unexpectedResponse, message: "merge request without iid, url or branches") }
        let state: PullRequest.State =
            switch object["state"] as? String {
            case "merged": .merged
            case "closed", "locked": .closed
            default: .open
            }
        let isDraft = object["draft"] as? Bool ?? object["work_in_progress"] as? Bool ?? false
        return PullRequest(
            number: number, title: object["title"] as? String ?? "", body: object["description"] as? String ?? "",
            sourceBranch: source, targetBranch: target, isDraft: isDraft, state: state, webURL: url)
    }

    /// Префиксы черновика GitLab: `Draft:`, `[Draft]`, `(Draft)` (без учёта регистра).
    static func hasGitLabDraftPrefix(_ title: String) -> Bool {
        let lower = title.lowercased()
        return ["draft:", "[draft]", "(draft)"].contains { lower.hasPrefix($0) }
    }

    private func github(_ connection: HostingConnection) -> GitHubAPI {
        GitHubAPI(target: connection.target, token: connection.token, transport: transport)
    }

    private func gitlab(_ connection: HostingConnection) -> GitLabAPI {
        GitLabAPI(target: connection.target, token: connection.token, transport: transport)
    }
}
