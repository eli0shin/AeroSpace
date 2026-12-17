@testable import AppBundle
import Common
import Foundation
import Testing

private func v(_ text: String) -> ReleaseVersion { ReleaseVersion(text).orDie() }

private func release(_ tag: String, assets: [String]) -> Data {
    let json: [String: Any] = ["tag_name": tag, "assets": assets.map { ["name": $0] }]
    return try! JSONSerialization.data(withJSONObject: json)
}

private actor FakeSource: UpdateSource {
    var latestAnswer: Result<LatestRelease, UpdateFailure>
    var stagedVersion: ReleaseVersion?
    var stageFails: Bool = false
    var swapFails: Bool = false
    private(set) var stagedCalls: [ReleaseVersion] = []
    private(set) var swapped: [ReleaseVersion] = []

    init(latest: Result<LatestRelease, UpdateFailure>, staged: ReleaseVersion? = nil) {
        latestAnswer = latest
        stagedVersion = staged
    }

    func set(latest: Result<LatestRelease, UpdateFailure>) { latestAnswer = latest }
    func set(stageFails: Bool) { self.stageFails = stageFails }
    func set(swapFails: Bool) { self.swapFails = swapFails }

    func latest() async -> Result<LatestRelease, UpdateFailure> { latestAnswer }
    func staged() async -> ReleaseVersion? { stagedVersion }
    func stage(_ version: ReleaseVersion) async -> Result<Void, UpdateFailure> {
        stagedCalls.append(version)
        if stageFails { return .failure(UpdateFailure("the download broke")) }
        stagedVersion = version
        return .success(())
    }
    func swap(_ version: ReleaseVersion) async -> Result<[String], UpdateFailure> {
        if swapFails { return .failure(UpdateFailure("the swap broke")) }
        swapped.append(version)
        return .success(["Removed the older copy at /Applications/AeroSpace.app."])
    }
    nonisolated func relaunchAfterExit() throws {}
}

private func latest(_ version: String, ready: Bool = true) -> Result<LatestRelease, UpdateFailure> {
    .success(LatestRelease(version: v(version), ready: ready))
}

private let offline: Result<LatestRelease, UpdateFailure> = .failure(UpdateFailure("no network", offline: true))

@MainActor
@Suite(.serializedGlobally)
struct UpdatesTest {
    @Test func versionsCompareByNumberAndAPrereleaseComesFirst() {
        #expect(v("1.0.10") > v("1.0.9"))
        #expect(v("2.0.0") > v("1.99.99"))
        #expect(v("v1.0.4") == v("1.0.4"))
        #expect(v("1.2.0") > v("1.2.0-rc.1"))
        #expect(v("1.2.0-rc.2") > v("1.2.0-rc.1"))
        #expect(v("1.2.0-rc.1") > v("1.1.9"))
        #expect(v("1.2.0-rc.1").description == "1.2.0-rc.1")
        #expect(v("0.0.0-SNAPSHOT").pre == "SNAPSHOT")
        for bad in ["", "v", "1.0", "1.0.4.5", "1.0.x", "1..0", "1.0.4-", "-1.0.0", "+1.0.0", "1.0.+4"] {
            #expect(ReleaseVersion(bad) == nil, "\(bad)")
        }
    }

    @Test func aReleaseIsReadyOnceItsDownloadAndChecksumAreUp() {
        let both = ["aerospace-1.2.3-macos.dmg", "aerospace-1.2.3-macos.dmg.sha256"]
        #expect(LatestRelease.parse(release("v1.2.3", assets: both)) == .success(LatestRelease(version: v("1.2.3"), ready: true)))
        #expect(LatestRelease.parse(release("v1.2.3", assets: [both[0]])) == .success(LatestRelease(version: v("1.2.3"), ready: false)))
        #expect(LatestRelease.parse(release("v1.2.3", assets: [])) == .success(LatestRelease(version: v("1.2.3"), ready: false)))
        #expect(LatestRelease.parse(release("v0.22.2-Beta", assets: both)).isSuccess)
        #expect(LatestRelease.parse(release("nightly", assets: both)) == .failure(UpdateFailure("the release's tag 'nightly' isn't a version")))
        #expect(LatestRelease.parse(Data("{}".utf8)) == .failure(UpdateFailure("GitHub's answer has no tag_name")))
        #expect(LatestRelease.parse(Data("<html>".utf8)) == .failure(UpdateFailure("GitHub's answer isn't a release")))
    }

    @Test func aRestartToUpdateInstallsTheLatestReleaseOrWhatIsDownloadedAlready() {
        let current = v("1.0.0")
        #expect(updatePlan(current: current, latest: latest("1.0.0"), ready: nil) == .upToDate)
        #expect(updatePlan(current: current, latest: latest("1.0.1"), ready: nil) == .download(v("1.0.1")))
        #expect(updatePlan(current: current, latest: latest("1.0.1"), ready: v("1.0.1")) == .install(v("1.0.1"), note: nil))
        #expect(updatePlan(current: current, latest: latest("1.0.2"), ready: v("1.0.1")) == .download(v("1.0.2")))
        #expect(updatePlan(current: current, latest: latest("1.0.2", ready: false), ready: v("1.0.1")) ==
            .install(v("1.0.1"), note: "AeroSpace 1.0.2 is out, but its download isn't up yet; installing the 1.0.1 downloaded already."))
        #expect(updatePlan(current: current, latest: latest("1.0.2", ready: false), ready: nil) ==
            .fail("AeroSpace 1.0.2 is out, but its download isn't up yet (its build takes a few minutes); try again then"))
        #expect(updatePlan(current: current, latest: offline, ready: v("1.0.1")) ==
            .install(v("1.0.1"), note: "Can't check for updates (no network); installing the 1.0.1 downloaded already."))
        #expect(updatePlan(current: current, latest: offline, ready: nil) == .fail("no network"))
        // A download that isn't newer than what runs is never installed
        #expect(updatePlan(current: current, latest: offline, ready: v("1.0.0")) == .fail("no network"))
    }

    @Test func aCheckIsDueHourlyAfterWakingAndAtEveryLookWithoutNetwork() {
        func elapsed(_ continuous: Int, _ suspending: Int) -> UpdateElapsed {
            UpdateElapsed(continuous: .seconds(continuous), suspending: .seconds(suspending))
        }
        let hour: Duration = .seconds(3600)
        #expect(!updateCheckDue(every: hour, sinceCheck: elapsed(1800, 1800), sinceLook: elapsed(30, 30), offline: false))
        #expect(updateCheckDue(every: hour, sinceCheck: elapsed(3600, 3600), sinceLook: elapsed(30, 30), offline: false))
        #expect(updateCheckDue(every: hour, sinceCheck: elapsed(30, 30), sinceLook: elapsed(30, 30), offline: true))
        // Asleep for 20 minutes since the last look: due, though the hour isn't up
        #expect(updateCheckDue(every: hour, sinceCheck: elapsed(1300, 100), sinceLook: elapsed(1230, 30), offline: false))
        // A look that came a little late isn't a sleep
        #expect(!updateCheckDue(every: hour, sinceCheck: elapsed(100, 99), sinceLook: elapsed(31, 30), offline: false))
    }

    @Test func aBackgroundCheckDownloadsANewerReleaseAndSaysItIsReady() async {
        let source = FakeSource(latest: latest("1.0.1"))
        let updates = Updates(source: source, whyNot: "", current: v("1.0.0"))
        #expect(await updates.checkInBackground(source, v("1.0.0")) == false)
        #expect(await source.stagedCalls == [v("1.0.1")])
        #expect(updates.notice == UpdateNotice(text: "AeroSpace 1.0.1 is ready", canRestart: true))
        #expect(TrayMenuModel.shared.updateNotice == updates.notice)

        // The same release isn't downloaded twice
        _ = await updates.checkInBackground(source, v("1.0.0"))
        #expect(await source.stagedCalls == [v("1.0.1")])
        TrayMenuModel.shared.updateNotice = nil
    }

    @Test func aBackgroundCheckWithoutNetworkSaysNothingAndAsksToTryAgainSoon() async {
        let source = FakeSource(latest: offline)
        let updates = Updates(source: source, whyNot: "", current: v("1.0.0"))
        #expect(await updates.checkInBackground(source, v("1.0.0")) == true)
        #expect(updates.notice == nil)

        await source.set(latest: .failure(UpdateFailure("GitHub answered 500")))
        #expect(await updates.checkInBackground(source, v("1.0.0")) == false)
        #expect(updates.notice == nil)
    }

    @Test func aBackgroundCheckLeavesAnOlderOrUnfinishedReleaseAlone() async {
        let source = FakeSource(latest: latest("1.0.0"))
        let updates = Updates(source: source, whyNot: "", current: v("1.0.0"))
        _ = await updates.checkInBackground(source, v("1.0.0"))
        await source.set(latest: latest("1.0.1", ready: false))
        _ = await updates.checkInBackground(source, v("1.0.0"))
        #expect(await source.stagedCalls == [])
        #expect(updates.notice == nil)
    }

    @Test func aRestartToUpdateDownloadsTheLatestAndSwapsItIn() async {
        let source = FakeSource(latest: latest("1.0.1"))
        let updates = Updates(source: source, whyNot: "", current: v("1.0.0"))
        _ = await updates.checkInBackground(source, v("1.0.0"))
        await source.set(latest: latest("1.0.2"))
        let outcome = await updates.prepareRestart()
        #expect(outcome == .restart(v("1.0.2"), said: ["Removed the older copy at /Applications/AeroSpace.app."]))
        #expect(await source.stagedCalls == [v("1.0.1"), v("1.0.2")])
        #expect(await source.swapped == [v("1.0.2")])
        #expect(updates.notice == UpdateNotice(text: "Restarting on AeroSpace 1.0.2…", canRestart: false))
        // A second request while restarting does nothing
        #expect(await updates.prepareRestart() == .failed("AeroSpace is restarting on 1.0.2 already"))
        TrayMenuModel.shared.updateNotice = nil
    }

    @Test func aRestartToUpdateFallsBackToTheDownloadWhenItCantCheckOrDownload() async {
        let source = FakeSource(latest: latest("1.0.1"))
        let updates = Updates(source: source, whyNot: "", current: v("1.0.0"))
        _ = await updates.checkInBackground(source, v("1.0.0"))
        await source.set(latest: offline)
        #expect(await updates.prepareRestart() == .restart(v("1.0.1"), said: [
            "Can't check for updates (no network); installing the 1.0.1 downloaded already.",
            "Removed the older copy at /Applications/AeroSpace.app.",
        ]))

        let source2 = FakeSource(latest: latest("1.0.1"))
        let updates2 = Updates(source: source2, whyNot: "", current: v("1.0.0"))
        _ = await updates2.checkInBackground(source2, v("1.0.0"))
        await source2.set(latest: latest("1.0.2"))
        await source2.set(stageFails: true)
        #expect(await updates2.prepareRestart() == .restart(v("1.0.1"), said: [
            "Can't download AeroSpace 1.0.2 (the download broke); installing the 1.0.1 downloaded already.",
            "Removed the older copy at /Applications/AeroSpace.app.",
        ]))
        TrayMenuModel.shared.updateNotice = nil
    }

    @Test func aRestartToUpdateSaysWhatWentWrong() async {
        let upToDate = FakeSource(latest: latest("1.0.0"))
        #expect(await Updates(source: upToDate, whyNot: "", current: v("1.0.0")).prepareRestart() == .upToDate("AeroSpace 1.0.0 is up to date."))

        let noNetwork = FakeSource(latest: offline)
        let updates = Updates(source: noNetwork, whyNot: "", current: v("1.0.0"))
        #expect(await updates.prepareRestart() == .failed("no network"))
        #expect(updates.notice == UpdateNotice(text: "Can't update: no network", canRestart: false))

        let broken = FakeSource(latest: latest("1.0.1"))
        await broken.set(swapFails: true)
        let updates2 = Updates(source: broken, whyNot: "", current: v("1.0.0"))
        #expect(await updates2.prepareRestart() == .failed("can't install AeroSpace 1.0.1: the swap broke"))
        #expect(updates2.notice == UpdateNotice(text: "Can't update: can't install AeroSpace 1.0.1: the swap broke", canRestart: false))

        #expect(await Updates(source: nil, whyNot: "a debug build doesn't update itself", current: nil).prepareRestart() ==
            .failed("a debug build doesn't update itself"))
        TrayMenuModel.shared.updateNotice = nil
    }

    @Test func theDecisionLogSaysWhatEachCheckFoundAndRecordsNoNetworkOnce() async {
        decisionLogEntriesForTests.withLock { $0 = [] }
        let source = FakeSource(latest: offline)
        let updates = Updates(source: source, whyNot: "", current: v("1.0.0"))
        _ = await updates.checkInBackground(source, v("1.0.0"))
        _ = await updates.checkInBackground(source, v("1.0.0"))
        await source.set(latest: latest("1.0.1"))
        _ = await updates.checkInBackground(source, v("1.0.0"))
        _ = await updates.prepareRestart()
        let steps = decisionLogEntriesForTests.withLock { $0 }.filter { $0.kind == "update" }
        #expect(steps.map { $0["step"]?.stringOrNil } == ["check-failed", "checked", "downloaded", "restart-to-update", "installed"])
        #expect(steps[0]["offline"] == .bool(true))
        #expect(steps[1]["latest"] == "1.0.1")
        #expect(steps[1]["decision"] == "download")
        #expect(steps[3]["plan"] == "install the 1.0.1 downloaded already")
        #expect(steps[4]["notes"] == .array(["Removed the older copy at /Applications/AeroSpace.app."]))
        TrayMenuModel.shared.updateNotice = nil
    }

    @Test func aCheckThatWorksClearsAnEarlierFailure() async {
        let source = FakeSource(latest: offline)
        let updates = Updates(source: source, whyNot: "", current: v("1.0.0"))
        #expect(await updates.prepareRestart() == .failed("no network"))
        #expect(updates.notice == UpdateNotice(text: "Can't update: no network", canRestart: false))
        await source.set(latest: latest("1.0.0"))
        _ = await updates.checkInBackground(source, v("1.0.0"))
        #expect(updates.notice == nil)
        TrayMenuModel.shared.updateNotice = nil
    }

    @Test func theUpdateCommandParses() {
        testParseSingleCommandSucc("update", UpdateCmdArgs(rawArgs: []))
        #expect(parseCommand("update now").errorOrNil != nil)
    }

    @Test func aDebugBuildNeverUpdates() async {
        switch InstalledRelease.running() {
            case .failure(let failure): #expect(failure.why == "a debug build doesn't update itself")
            case .success: Issue.record("a debug build is an installed release")
        }
        #expect(await Updates.shared.prepareRestart() == .failed("a debug build doesn't update itself"))
    }
}
