import Core
import Foundation
import Testing

@testable import Hosting

/// Список PR/MR и CI — только транспорт-заглушка (`StubTransport`), сеть не используется.
@Suite struct HostingPullRequestListTests {
    let token = HostingToken(value: "tok_SECRET", source: .githubCLI)
    let sha = String(repeating: "a", count: 40)

    private func connection(_ kind: HostingKind, host: String, path: String) -> HostingConnection {
        HostingConnection(target: HostingTarget(kind: kind, host: host, projectPath: path), token: token)
    }

    private func respond(_ routes: [String: (Int, String)]) -> StubTransport {
        StubTransport { request in
            let key = request.url.path()
            guard let (status, json) = routes[key] else { return HTTPResponse(statusCode: 404, body: Data("{}".utf8)) }
            return HTTPResponse(statusCode: status, body: Data(json.utf8))
        }
    }

    @Test func gitHubListsOpenPullRequestsWithAuthorReviewersAndCommits() async throws {
        let transport = StubTransport(status: 200, json: #"""
            [{"number":5,"title":"Fix","state":"open","draft":false,"html_url":"https://github.com/octo/app/pull/5",
              "user":{"login":"alice"},"requested_reviewers":[{"login":"bob"},{"login":"me"}],
              "head":{"ref":"fix","sha":"\#(sha)"},"base":{"ref":"main","sha":"bbbb"}}]
            """#)
        let items = try await HostingPullRequests(transport: transport)
            .openPullRequests(on: connection(.github, host: "github.com", path: "octo/app"))
        #expect(items == [
            PullRequestListItem(
                pullRequest: PullRequest(
                    number: 5, title: "Fix", sourceBranch: "fix", targetBranch: "main",
                    webURL: "https://github.com/octo/app/pull/5"),
                author: "alice", reviewers: ["bob", "me"], headSHA: sha, baseSHA: "bbbb"),
        ])
        let request = try #require(transport.requests.first)
        #expect(request.method == "GET")
        #expect(request.url.absoluteString == "https://api.github.com/repos/octo/app/pulls?state=open&per_page=100")
        #expect(!request.description.contains("SECRET"))
    }

    @Test func gitLabListsOpenedMergeRequests() async throws {
        let transport = StubTransport(status: 200, json: #"""
            [{"iid":3,"title":"Draft: X","state":"opened","draft":true,"source_branch":"x","target_branch":"main",
              "web_url":"https://gitlab.com/g/app/-/merge_requests/3","author":{"username":"carol"},
              "reviewers":[{"username":"me"}],"sha":"\#(sha)","diff_refs":{"base_sha":"cccc"}}]
            """#)
        let items = try await HostingPullRequests(transport: transport)
            .openPullRequests(on: connection(.gitlab, host: "gitlab.com", path: "g/app"))
        let item = try #require(items.first)
        #expect(item.pullRequest.number == 3)
        #expect(item.pullRequest.isDraft)
        #expect(item.author == "carol")
        #expect(item.reviewers == ["me"])
        #expect(item.headSHA == sha)
        #expect(item.baseSHA == "cccc")
        #expect(
            transport.requests.first?.url.absoluteString
                == "https://gitlab.com/api/v4/projects/g%2Fapp/merge_requests?state=opened&per_page=100")
    }

    @Test func gitHubCICombinesCheckRunsAndStatuses() async throws {
        let transport = respond([
            "/repos/octo/app/commits/\(sha)/check-runs": (200, #"""
                {"total_count":4,"check_runs":[
                 {"name":"build","status":"completed","conclusion":"success","html_url":"https://github.com/r/1"},
                 {"name":"test","status":"in_progress","conclusion":null},
                 {"name":"lint","status":"queued"},
                 {"name":"e2e","status":"completed","conclusion":"timed_out"}]}
                """#),
            "/repos/octo/app/commits/\(sha)/status": (200, #"""
                {"state":"failure","statuses":[{"context":"ci/jenkins","state":"error","target_url":"https://ci/1"}]}
                """#),
        ])
        let status = try await HostingPullRequests(transport: transport)
            .ciStatus(forCommit: sha, on: connection(.github, host: "github.com", path: "octo/app"))
        #expect(status.checks == [
            CICheck(name: "build", state: .success, webURL: "https://github.com/r/1"),
            CICheck(name: "test", state: .running),
            CICheck(name: "lint", state: .pending),
            CICheck(name: "e2e", state: .failure),
            CICheck(name: "ci/jenkins", state: .failure, webURL: "https://ci/1"),
        ])
        #expect(status.state == .failure)
    }

    @Test func gitHubCIUsesStatusesWhenCheckRunsAreForbidden() async throws {
        let transport = respond([
            "/repos/octo/app/commits/\(sha)/check-runs": (403, #"{"message":"Resource not accessible"}"#),
            "/repos/octo/app/commits/\(sha)/status": (200, #"{"statuses":[{"context":"ci","state":"success"}]}"#),
        ])
        let status = try await HostingPullRequests(transport: transport)
            .ciStatus(forCommit: sha, on: connection(.github, host: "github.com", path: "octo/app"))
        #expect(status.state == .success)
    }

    @Test func gitHubCIFailsWhenBothRequestsFail() async throws {
        let transport = StubTransport(status: 401, json: #"{"message":"Bad credentials"}"#)
        await #expect(throws: HostingError.self) {
            _ = try await HostingPullRequests(transport: transport)
                .ciStatus(forCommit: sha, on: connection(.github, host: "github.com", path: "octo/app"))
        }
    }

    @Test func gitLabCIReadsLatestPipelineJobs() async throws {
        let transport = respond([
            "/api/v4/projects/g%2Fapp/pipelines": (200, #"""
                [{"id":47,"status":"running","web_url":"https://gitlab.com/g/app/-/pipelines/47"}]
                """#),
            "/api/v4/projects/g%2Fapp/pipelines/47/jobs": (200, #"""
                [{"name":"deploy","status":"manual"},{"name":"test","status":"running","web_url":"https://gitlab.com/j/2"},
                 {"name":"build","status":"success"}]
                """#),
        ])
        let status = try await HostingPullRequests(transport: transport)
            .ciStatus(forCommit: sha, on: connection(.gitlab, host: "gitlab.com", path: "g/app"))
        #expect(status.checks.map(\.name) == ["build", "test", "deploy"])
        #expect(status.checks.map(\.state) == [.success, .running, .skipped])
        #expect(status.state == .running)
        #expect(status.webURL == "https://gitlab.com/g/app/-/pipelines/47")
        let query = try #require(transport.requests.first?.url.query())
        #expect(query == "sha=\(sha)&per_page=1")
    }

    @Test func gitLabCIWithoutPipelineIsEmptyAndWithoutJobsIsPipeline() async throws {
        let empty = respond(["/api/v4/projects/g%2Fapp/pipelines": (200, "[]")])
        let none = try await HostingPullRequests(transport: empty)
            .ciStatus(forCommit: sha, on: connection(.gitlab, host: "gitlab.com", path: "g/app"))
        #expect(none == .empty)

        let noJobs = respond(["/api/v4/projects/g%2Fapp/pipelines": (200, #"[{"id":9,"status":"failed"}]"#)])
        let pipeline = try await HostingPullRequests(transport: noJobs)
            .ciStatus(forCommit: sha, on: connection(.gitlab, host: "gitlab.com", path: "g/app"))
        #expect(pipeline.checks == [CICheck(name: "Pipeline #9", state: .failure)])
    }

    @Test func ciRejectsNonCommitIDsWithoutRequests() async throws {
        let transport = StubTransport(status: 200, json: "{}")
        await #expect(throws: HostingError.self) {
            _ = try await HostingPullRequests(transport: transport)
                .ciStatus(forCommit: "../../user", on: connection(.github, host: "github.com", path: "octo/app"))
        }
        #expect(transport.requests.isEmpty)
    }

    @Test func forkPullRequestsAreMarked() throws {
        let fork = try HostingPullRequests.gitHubListItem([
            "number": 1, "html_url": "https://github.com/o/r/pull/1",
            "head": ["ref": "main", "repo": ["full_name": "someone/r"]], "base": ["ref": "main", "repo": ["full_name": "o/r"]],
        ])
        #expect(!fork.isFromSameRepository)
        let same = try HostingPullRequests.gitHubListItem([
            "number": 2, "html_url": "https://github.com/o/r/pull/2",
            "head": ["ref": "f", "repo": ["full_name": "O/R"]], "base": ["ref": "main", "repo": ["full_name": "o/r"]],
        ])
        #expect(same.isFromSameRepository)
        let deletedFork = try HostingPullRequests.gitHubListItem([
            "number": 3, "html_url": "https://github.com/o/r/pull/3",
            "head": ["ref": "f", "repo": NSNull()], "base": ["ref": "main", "repo": ["full_name": "o/r"]],
        ])
        #expect(!deletedFork.isFromSameRepository)
        let gitLabFork = try HostingPullRequests.gitLabListItem([
            "iid": 4, "web_url": "https://gitlab.com/g/r/-/merge_requests/4", "source_branch": "main",
            "target_branch": "main", "source_project_id": 10, "target_project_id": 20,
        ])
        #expect(!gitLabFork.isFromSameRepository)
    }

    @Test func gitLabStates() {
        #expect(HostingPullRequests.gitLabState("canceled") == .canceled)
        #expect(HostingPullRequests.gitLabState("waiting_for_resource") == .pending)
        #expect(HostingPullRequests.gitLabState("canceling") == .running)
        #expect(HostingPullRequests.gitLabState(nil) == .none)
    }

    @Test func nonArrayListIsUnexpected() async throws {
        let transport = StubTransport(status: 200, json: #"{"message":"x"}"#)
        await #expect(throws: HostingError(kind: .unexpectedResponse, message: "response is not a JSON array")) {
            _ = try await HostingPullRequests(transport: transport)
                .openPullRequests(on: connection(.github, host: "github.com", path: "octo/app"))
        }
    }
}
