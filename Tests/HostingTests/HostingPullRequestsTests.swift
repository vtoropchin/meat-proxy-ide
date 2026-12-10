import Core
import Foundation
import Testing

@testable import Hosting

/// Создание PR/MR — только транспорт-заглушка (`StubTransport`), сеть не используется.
@Suite struct HostingPullRequestsTests {
    let token = HostingToken(value: "tok_SECRET", source: .githubCLI)

    private func connection(_ kind: HostingKind, host: String, port: Int? = nil, path: String) -> HostingConnection {
        HostingConnection(target: HostingTarget(kind: kind, host: host, port: port, projectPath: path), token: token)
    }

    private func body(_ request: HTTPRequest) throws -> [String: Any] {
        let data = try #require(request.body)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func gitHubDotComCreatesDraftPullRequest() async throws {
        let transport = StubTransport(status: 201, json: #"""
            {"number":7,"title":"Add login","body":"Text","draft":true,"state":"open",
             "html_url":"https://github.com/octo/app/pull/7","head":{"ref":"feature"},"base":{"ref":"main"}}
            """#)
        let draft = PullRequestDraft(sourceBranch: "feature", targetBranch: "main", title: "Add login", body: "Text", isDraft: true)
        let pr = try await HostingPullRequests(transport: transport)
            .createPullRequest(draft, on: connection(.github, host: "github.com", path: "octo/app"))
        #expect(pr == PullRequest(
            number: 7, title: "Add login", body: "Text", sourceBranch: "feature", targetBranch: "main", isDraft: true,
            state: .open, webURL: "https://github.com/octo/app/pull/7"))
        let request = try #require(transport.requests.first)
        #expect(request.method == "POST")
        #expect(request.url.absoluteString == "https://api.github.com/repos/octo/app/pulls")
        #expect(request.headers["Authorization"] == "Bearer tok_SECRET")
        let json = try body(request)
        #expect(json["head"] as? String == "feature")
        #expect(json["base"] as? String == "main")
        #expect(json["title"] as? String == "Add login")
        #expect(json["body"] as? String == "Text")
        #expect(json["draft"] as? Bool == true)
        #expect(!request.description.contains("SECRET"))
    }

    @Test func gitHubEnterpriseUsesAPIv3() async throws {
        let transport = StubTransport(status: 201, json: #"""
            {"number":1,"html_url":"https://ghe.corp/team/app/pull/1","head":{"ref":"f"},"base":{"ref":"main"}}
            """#)
        _ = try await HostingPullRequests(transport: transport).createPullRequest(
            PullRequestDraft(sourceBranch: "f", targetBranch: "main", title: "T"),
            on: connection(.github, host: "ghe.corp", path: "team/app"))
        #expect(transport.requests.first?.url.absoluteString == "https://ghe.corp/api/v3/repos/team/app/pulls")
    }

    @Test func gitLabDotComCreatesMergeRequestWithDraftPrefix() async throws {
        let transport = StubTransport(status: 201, json: #"""
            {"iid":3,"title":"Draft: Add login","description":"Text","state":"opened","draft":true,
             "source_branch":"feature","target_branch":"main","web_url":"https://gitlab.com/g/app/-/merge_requests/3"}
            """#)
        let draft = PullRequestDraft(sourceBranch: "feature", targetBranch: "main", title: "Add login", body: "Text", isDraft: true)
        let mr = try await HostingPullRequests(transport: transport)
            .createPullRequest(draft, on: connection(.gitlab, host: "gitlab.com", path: "g/app"))
        #expect(mr.number == 3)
        #expect(mr.isDraft)
        #expect(mr.state == .open)
        #expect(mr.webURL == "https://gitlab.com/g/app/-/merge_requests/3")
        let request = try #require(transport.requests.first)
        #expect(request.url.absoluteString == "https://gitlab.com/api/v4/projects/g%2Fapp/merge_requests")
        let json = try body(request)
        #expect(json["title"] as? String == "Draft: Add login")
        #expect(json["source_branch"] as? String == "feature")
        #expect(json["target_branch"] as? String == "main")
        #expect(json["description"] as? String == "Text")
        #expect(json["draft"] == nil)
    }

    @Test func selfHostedGitLabWithPortAndExistingDraftPrefix() async throws {
        let transport = StubTransport(status: 201, json: #"""
            {"iid":9,"source_branch":"f","target_branch":"dev","web_url":"https://git.corp:8443/a/b/c/-/merge_requests/9"}
            """#)
        _ = try await HostingPullRequests(transport: transport).createPullRequest(
            PullRequestDraft(sourceBranch: "f", targetBranch: "dev", title: "[Draft] Fix", isDraft: true),
            on: connection(.gitlab, host: "git.corp", port: 8443, path: "a/b/c"))
        let request = try #require(transport.requests.first)
        #expect(request.url.absoluteString == "https://git.corp:8443/api/v4/projects/a%2Fb%2Fc/merge_requests")
        #expect(try body(request)["title"] as? String == "[Draft] Fix")
    }

    @Test func defaultBranchFromBothHostings() async throws {
        let gh = StubTransport(status: 200, json: #"{"default_branch":"trunk"}"#)
        let branch = try await HostingPullRequests(transport: gh)
            .defaultBranch(on: connection(.github, host: "github.com", path: "octo/app"))
        #expect(branch == "trunk")
        #expect(gh.requests.first?.url.absoluteString == "https://api.github.com/repos/octo/app")

        let gl = StubTransport(status: 200, json: #"{"default_branch":"master"}"#)
        let glBranch = try await HostingPullRequests(transport: gl)
            .defaultBranch(on: connection(.gitlab, host: "gitlab.com", path: "g/sub/app"))
        #expect(glBranch == "master")
        #expect(gl.requests.first?.url.absoluteString == "https://gitlab.com/api/v4/projects/g%2Fsub%2Fapp")
    }

    @Test func existingPullRequestIsRejected() async {
        let transport = StubTransport(status: 422, json: #"{"message":"Validation Failed"}"#)
        await #expect(throws: HostingError.self) {
            try await HostingPullRequests(transport: transport).createPullRequest(
                PullRequestDraft(sourceBranch: "f", targetBranch: "main", title: "T"),
                on: connection(.github, host: "github.com", path: "o/r"))
        }
        do {
            _ = try await HostingPullRequests(transport: transport).createPullRequest(
                PullRequestDraft(sourceBranch: "f", targetBranch: "main", title: "T"),
                on: connection(.github, host: "github.com", path: "o/r"))
        } catch let error as HostingError {
            #expect(error.kind == .rejected)
            #expect(!error.description.contains("SECRET"))
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func gitLabConflictIsRejected() async throws {
        let transport = StubTransport(status: 409, json: #"{"message":["Another open merge request already exists"]}"#)
        do {
            _ = try await HostingPullRequests(transport: transport).createPullRequest(
                PullRequestDraft(sourceBranch: "f", targetBranch: "main", title: "T"),
                on: connection(.gitlab, host: "gitlab.com", path: "g/r"))
            Issue.record("expected failure")
        } catch let error as HostingError {
            #expect(error.kind == .rejected)
        }
    }

    @Test func mergedAndClosedStatesAreParsed() throws {
        let merged = try HostingPullRequests.gitHubPullRequest([
            "number": 1, "html_url": "u", "head": ["ref": "a"], "base": ["ref": "b"], "state": "closed",
            "merged_at": "2026-01-01T00:00:00Z",
        ])
        #expect(merged.state == .merged)
        let closed = try HostingPullRequests.gitLabMergeRequest([
            "iid": 2, "web_url": "u", "source_branch": "a", "target_branch": "b", "state": "closed",
        ])
        #expect(closed.state == .closed)
        #expect(HostingPullRequests.hasGitLabDraftPrefix("draft: x"))
        #expect(!HostingPullRequests.hasGitLabDraftPrefix("Drafting"))
    }
}
