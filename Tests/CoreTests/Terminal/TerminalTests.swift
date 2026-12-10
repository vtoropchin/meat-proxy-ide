import Core
import Testing

@Suite struct TerminalTabsTests {
    @Test func firstTabIsLocalAndSelected() {
        var tabs = TerminalTabs()
        let id = tabs.open()
        #expect(tabs.tabs.map(\.title) == ["Local"])
        #expect(tabs.selectedID == id)
    }

    @Test func nextTabsAreNumberedAndSelected() {
        var tabs = TerminalTabs()
        tabs.open()
        tabs.open()
        let third = tabs.open()
        #expect(tabs.tabs.map(\.title) == ["Local", "Local (2)", "Local (3)"])
        #expect(tabs.selectedID == third)
    }

    @Test func titleReusesSmallestFreeNumber() {
        var tabs = TerminalTabs()
        tabs.open()
        let second = tabs.open()
        tabs.open()
        tabs.close(second)
        tabs.open()
        #expect(tabs.tabs.map(\.title) == ["Local", "Local (3)", "Local (2)"])
    }

    @Test func idsAreUniqueEvenAfterClose() {
        var tabs = TerminalTabs()
        let first = tabs.open()
        tabs.close(first)
        let second = tabs.open()
        #expect(first != second)
    }

    @Test func closingSelectedTabSelectsRightNeighbourThenLeft() {
        var tabs = TerminalTabs()
        let a = tabs.open()
        let b = tabs.open()
        let c = tabs.open()
        tabs.select(b)
        tabs.close(b)
        #expect(tabs.selectedID == c)
        tabs.close(c)
        #expect(tabs.selectedID == a)
        tabs.close(a)
        #expect(tabs.selectedID == nil)
        #expect(tabs.isEmpty)
    }

    @Test func closingUnselectedTabKeepsSelection() {
        var tabs = TerminalTabs()
        let a = tabs.open()
        let b = tabs.open()
        tabs.close(a)
        #expect(tabs.selectedID == b)
        #expect(tabs.tabs.map(\.id) == [b])
    }

    @Test func unknownIDsAreIgnored() {
        var tabs = TerminalTabs()
        let a = tabs.open()
        tabs.close(a)
        tabs.select(a)
        tabs.close(a)
        #expect(tabs.selectedID == nil)
        #expect(tabs.isEmpty)
    }
}

@Suite struct TerminalLaunchTests {
    private let project = ProjectLocation(path: "/Users/me/src/app")

    @Test func startsUsersShellAsLoginShellInProjectRoot() {
        let launch = TerminalLaunch.loginShell(
            in: project, environment: ["SHELL": "/bin/bash", "PATH": "/usr/bin"], accountShell: "/opt/homebrew/bin/fish")
        #expect(launch.executable == "/opt/homebrew/bin/fish")
        #expect(launch.argv0 == "-fish")
        #expect(launch.arguments.isEmpty)
        #expect(launch.currentDirectory == "/Users/me/src/app")
    }

    @Test func fallsBackToShellVariableThenZsh() {
        let fromVariable = TerminalLaunch.loginShell(in: project, environment: ["SHELL": "/bin/bash"], accountShell: nil)
        #expect(fromVariable.executable == "/bin/bash")
        #expect(fromVariable.argv0 == "-bash")

        let fallback = TerminalLaunch.loginShell(in: project, environment: ["SHELL": "bash"], accountShell: "")
        #expect(fallback.executable == "/bin/zsh")
        #expect(fallback.argv0 == "-zsh")
    }

    @Test func keepsUserEnvironmentAndAdvertisesColorTerminal() {
        let launch = TerminalLaunch.loginShell(
            in: project,
            environment: ["PATH": "/usr/bin:/bin", "HOME": "/Users/me", "LANG": "ru_RU.UTF-8", "TERM": "dumb"],
            accountShell: "/bin/zsh")
        #expect(launch.environment["PATH"] == "/usr/bin:/bin")
        #expect(launch.environment["HOME"] == "/Users/me")
        #expect(launch.environment["LANG"] == "ru_RU.UTF-8")
        #expect(launch.environment["TERM"] == "xterm-256color")
        #expect(launch.environment["COLORTERM"] == "truecolor")
        #expect(launch.environment["TERM_PROGRAM"] == "MeatProxyIDE")
        #expect(launch.environment["PWD"] == "/Users/me/src/app")
        #expect(launch.environment["SHELL"] == "/bin/zsh")
    }

    @Test func setsUTF8LocaleOnlyWhenNoneIsGiven() {
        let bare = TerminalLaunch.loginShell(in: project, environment: [:], accountShell: "/bin/zsh")
        #expect(bare.environment["LANG"] == "en_US.UTF-8")

        let russian = TerminalLaunch.loginShell(
            in: project, environment: [:], accountShell: "/bin/zsh", fallbackLocale: "ru_RU.UTF-8")
        #expect(russian.environment["LANG"] == "ru_RU.UTF-8")

        let withCtype = TerminalLaunch.loginShell(in: project, environment: ["LC_CTYPE": "UTF-8"], accountShell: "/bin/zsh")
        #expect(withCtype.environment["LANG"] == nil)
    }

    @Test func dropsVariablesOfTheHostTerminalSession() {
        let launch = TerminalLaunch.loginShell(
            in: project,
            environment: [
                "TERM_SESSION_ID": "w0t0p0", "TERM_PROGRAM_VERSION": "455", "ITERM_SESSION_ID": "x",
                "OLDPWD": "/tmp", "SHLVL": "2", "_": "/usr/bin/open",
            ],
            accountShell: "/bin/zsh")
        for key in ["TERM_SESSION_ID", "TERM_PROGRAM_VERSION", "ITERM_SESSION_ID", "OLDPWD", "SHLVL", "_"] {
            #expect(launch.environment[key] == nil, "\(key) should be dropped")
        }
    }

    @Test func environmentListIsSortedKeyValuePairs() {
        let launch = TerminalLaunch.loginShell(in: project, environment: ["B": "2", "A": "1"], accountShell: "/bin/zsh")
        let list = launch.environmentList
        #expect(list.contains("A=1"))
        #expect(list == list.sorted())
    }
}
