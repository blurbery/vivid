#!/usr/bin/env python3
"""Run the production progress-refresh method with an instrumented player boundary."""
from pathlib import Path
import argparse
import re
import subprocess
import tempfile

import swift_module_cache

root = Path(__file__).resolve().parents[2]
parser = argparse.ArgumentParser()
parser.add_argument('--source-ref', help='Run against an unchanged Git revision')
args = parser.parse_args()


def source(path):
    if args.source_ref:
        return subprocess.check_output(['git', 'show', f'{args.source_ref}:{path}'], cwd=root, text=True)
    return (root / path).read_text()


def declaration(text, marker):
    start = text.index(marker)
    brace = text.index('{', start)
    depth, end = 1, brace + 1
    while depth:
        depth += (text[end] == '{') - (text[end] == '}')
        end += 1
    return text[start:end]


def player_view_model_source():
    # PlayerViewModel is split across PlayerViewModel.swift and its
    # PlayerViewModel+*.swift extensions; older revisions have only the first.
    folder = 'iosApp/iosApp/Screens/Player/'
    if args.source_ref:
        listing = subprocess.check_output(['git', 'ls-tree', '--name-only', args.source_ref, folder],
                                          cwd=root, text=True).split()
    else:
        listing = [folder + p.name for p in (root / folder).glob('PlayerViewModel+*.swift')]
    paths = [folder + 'PlayerViewModel.swift']
    paths += sorted(p for p in listing if Path(p).name.startswith('PlayerViewModel+'))
    return '\n'.join(source(p) for p in paths)


def func_marker(text, name):
    # Members moved into extensions are internal, so accept either access level.
    match = re.search(r'(?:private )?func ' + re.escape(name) + r'(?![A-Za-z0-9_])', text)
    return match.group(0) if match else 'private func ' + name


view_model = player_view_model_source()
method_name = ('updateProtocolV3AuthenticationAfterProgress' if
               'updateProtocolV3AuthenticationAfterProgress' in view_model else
               'attemptProtocolV3AuthenticationReloadAfterProgress')
method = declaration(view_model, func_marker(view_model, method_name))
policy = source('iosApp/iosApp/Screens/Player/VividLoadSpec.swift')
policy_methods = '\n'.join(declaration(policy, marker) for marker in [
    'static func shouldReload(',
    ('static func shouldUpdateHeadersAfterProgress(' if 'shouldUpdateHeadersAfterProgress' in policy
     else 'static func shouldReloadAfterProgress('),
    'private static func authorizationHeader('
])

# A plan on Silo's direct path is refreshed through its gateway, so the
# headers are swapped on the URL the reader already has open. Revisions from
# before direct connections don't pass one, so they skip these checks.
direct_gateway_checks = r'''
        let direct = Harness()
        direct.vividPlaybackController.supportsUpdates = true
        direct.activePreparedProtocolV3?.directGateway = 7
        await direct.progress()
        check(direct.directGateways == [7], "A direct plan refreshes headers through its gateway")
        check(direct.vividPlaybackController.updateCalls == 1 && direct.reloadCalls == 0, "A direct plan updates in place too")
        check(capable.directGateways.allSatisfy { $0 == nil }, "A regular plan never names a gateway")
''' if 'directGateway' in method else ''

swift = r'''
import Foundation
enum PlaybackProgressReportResult { case success, missingSession, transientFailure, deferred }
enum VividAuthenticationRecoveryPolicy {
''' + policy_methods + r'''
}
struct StreamRequest { var headers = ["Authorization": "Bearer new"]; let url = URL(string: "https://example.invalid/media")! }
struct Options { var httpHeaders = ["Authorization": "Bearer old"] }
struct Spec { var planID = "plan"; var sessionID = "session"; var options = Options() }
struct Stream { var headers: [String: String] = [:] }
struct Plan { var nativeApiMajor = 2; var planId = "plan"; var stream = Stream() }
struct Prepared {
    var plan = Plan(); var serverFeatures: Set<String> = []; var negotiatedAuthorizedMediaOrigins = false
    var directGateway: Int? = nil
}
enum PlaybackProtocolV3 { static let headerAuthenticatedMediaFeature = "header-media" }
struct Logger { func info(_ message: String) {} }
@MainActor final class Controller {
    var activeLoadEpoch: Int? = 1
    var activeSpec: Spec? = Spec()
    var supportsUpdates = false
    var updateCalls = 0
    var position = 123.5
    var paused = false
    var selectedAudio = 2
    var selectedSubtitle = 3
    func updateSourceHeaders(_ headers: [String: String], for epoch: Int,
                             expectedHeaders: [String: String], sourceURL: URL) -> Bool {
        updateCalls += 1
        guard supportsUpdates else { return false }
        activeSpec?.options.httpHeaders = headers
        return true
    }
}
@MainActor final class Bridge {
    var hasSession = true
    func committedProtocolV3Session(planId: String, sessionId: String) async -> Int? { hasSession ? 1 : nil }
}
@MainActor final class Harness {
    static let logger = Logger()
    var protocolV3ReplanTask: Int?
    var activePreparedProtocolV3: Prepared? = Prepared()
    var activePlaybackSessionId: String? = "session"
    var currentTime = 123.5
    var leftPaused = false
    func isLeftPaused(at position: Double) -> Bool { leftPaused }
    var committedProtocolV3LoadEpoch: Int? = 1
    let vividPlaybackController = Controller()
    let sessionBridge = Bridge()
    var request: StreamRequest? = StreamRequest()
    var onResolve: (() -> Void)?
    var reloadCalls = 0
    var directGateways: [Int?] = []
    func makeStreamRequest(session: Int, additionalHeaders: [String: String],
                           requiresHeaderAuthenticatedMedia: Bool, allowsAuthorizedMediaOrigins: Bool,
                           nativeApiMajor: Int, directGateway: Int? = nil) async -> StreamRequest? {
        directGateways.append(directGateway)
        onResolve?()
        return request
    }
    func beginProtocolV3SameRouteReload(fallbackClassification: String, fallbackMessage: String,
                                       refreshedStreamRequest: StreamRequest? = nil) -> Bool {
        reloadCalls += 1
        vividPlaybackController.activeLoadEpoch = 2
        return true
    }
''' + method + r'''
    func progress(_ result: PlaybackProgressReportResult = .success) async {
        await METHOD(result)
    }
}
@main struct Checks {
    @MainActor static func main() async {
        var count = 0
        func check(_ condition: Bool, _ message: String) {
            guard condition else { print("FAIL: \(message)"); exit(1) }
            count += 1
        }
        for paused in [false, true] {
            let h = Harness()
            h.vividPlaybackController.paused = paused
            await h.progress()
            await h.progress()
            check(h.reloadCalls == 0, "Token rotation must not reload a healthy stream")
            check(h.vividPlaybackController.activeLoadEpoch == 1, "Preserve loaded player")
            check(h.vividPlaybackController.position == 123.5, "Preserve playback position")
            check(h.vividPlaybackController.paused == paused, "Preserve play/pause intent")
            check(h.vividPlaybackController.selectedAudio == 2 && h.vividPlaybackController.selectedSubtitle == 3, "Preserve tracks")
            check(h.vividPlaybackController.activeSpec?.options.httpHeaders["Authorization"] == "Bearer old", "Do not claim unsupported headers were installed")
        }
        let capable = Harness()
        capable.vividPlaybackController.supportsUpdates = true
        await capable.progress()
        await capable.progress()
        check(capable.vividPlaybackController.updateCalls == 1, "Update capable readers once")
        check(capable.reloadCalls == 0, "In-place update must not reload")
DIRECT_GATEWAY_CHECKS
        for result in [PlaybackProgressReportResult.missingSession, .transientFailure, .deferred] {
            let h = Harness(); await h.progress(result)
            check(h.vividPlaybackController.updateCalls == 0 && h.reloadCalls == 0, "Failed/deferred progress must not touch player")
        }
        let paused = Harness()
        paused.vividPlaybackController.supportsUpdates = true
        paused.leftPaused = true
        await paused.progress(.deferred)
        check(paused.vividPlaybackController.updateCalls == 1, "A title left paused still takes the new sign-in")
        for mutation in 0..<7 {
            let h = Harness()
            switch mutation {
            case 0: h.request?.headers = ["Authorization": "Bearer old"]
            case 1: h.request?.headers = [:]
            case 2: h.request = nil
            case 3: h.protocolV3ReplanTask = 1
            case 4: h.sessionBridge.hasSession = false
            case 5: h.activePreparedProtocolV3?.plan.nativeApiMajor = 1
            default: h.activePlaybackSessionId = "different-session"
            }
            await h.progress()
            check(h.vividPlaybackController.updateCalls == 0 && h.reloadCalls == 0, "Ignore unchanged/unavailable/stale context")
        }
        for mutation in 0..<3 {
            let h = Harness()
            h.onResolve = {
                switch mutation {
                case 0: h.activePlaybackSessionId = "replacement-session"
                case 1: h.vividPlaybackController.activeLoadEpoch = 9
                default: h.vividPlaybackController.activeSpec?.options.httpHeaders = ["Authorization": "Bearer newer"]
                }
            }
            await h.progress()
            check(h.vividPlaybackController.updateCalls == 0 && h.reloadCalls == 0, "Reject stale asynchronous completion")
            h.onResolve = nil
        }
        check(VividAuthenticationRecoveryPolicy.shouldReload(failedHeaders: ["Authorization": "Bearer old"], refreshedHeaders: ["authorization": "Bearer new"]), "Actual authentication failure retains changed-token recovery")
        check(!VividAuthenticationRecoveryPolicy.shouldReload(failedHeaders: ["Authorization": "Bearer old"], refreshedHeaders: [:]), "Never recover with missing credentials")
        print("\(count) production auth-refresh checks passed")
    }
}
'''.replace('METHOD(result)', method_name + '(result)').replace('DIRECT_GATEWAY_CHECKS', direct_gateway_checks)

with tempfile.TemporaryDirectory(prefix='vivid-auth-', dir=root.parent) as temp:
    folder = Path(temp)
    path = folder / 'checks.swift'
    path.write_text(swift)
    binary = folder / 'checks'
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', *swift_module_cache.flags(folder),
                    str(path), '-o', str(binary)], check=True, timeout=90)
    subprocess.run([str(binary)], check=True, timeout=15)
