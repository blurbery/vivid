// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import SwiftUI
#if os(iOS)
import MessageUI
#elseif os(tvOS)
import CoreImage.CIFilterBuiltins
import UIKit
#endif

/// Vivid's contact details, version and source, shared by About, Contact,
/// Diagnostics and the licences page.
enum VividAbout {
    static let email = "admin@vividapp.co"
    /// Diagnostics reports have their own address so they can be filtered,
    /// or switched off if abused, without touching the contact address.
    static let diagnosticsEmail = "diagnostics@vividapp.co"
    static let website = URL(string: "https://vividapp.co")!
    static var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        guard let build = info?["CFBundleVersion"] as? String else { return version }
        return "\(version) (\(build))"
    }
    /// The source commit this build was made from, stamped into Info.plist by
    /// scripts/xcode/stamp-source-revision.sh. Nil when the build recorded none.
    static let sourceCommit: String? = {
        guard let value = Bundle.main.infoDictionary?["VividSourceRevision"] as? String else { return nil }
        let commit = value.hasSuffix("-modified") ? String(value.dropLast("-modified".count)) : value
        return commit.count == 40 && commit.allSatisfy(\.isHexDigit) ? commit : nil
    }()
    /// True when the build had uncommitted changes, so its exact source isn't on GitHub.
    static let sourceModified = (Bundle.main.infoDictionary?["VividSourceRevision"] as? String)?.hasSuffix("-modified") == true
    /// vividapp.co/source gives a commit's source downloads, the licence and
    /// Lucid Engine's source, or points to the releases when there's no commit.
    static let sourcePage = website.appendingPathComponent("source")
    static var sourceURL: URL? {
        sourceCommit.flatMap { commit in
            var url = URLComponents(url: sourcePage, resolvingAgainstBaseURL: false)
            url?.queryItems = [URLQueryItem(name: "commit", value: commit)]
            return url?.url
        }
    }
    /// Short commit for display, such as "Source 1a2b3c4" or "Source 1a2b3c4 (modified)".
    static var sourceLabel: String? {
        sourceCommit.map { commit in
            let short = String(commit.prefix(7))
            return sourceModified ? String(localized: "Source \(short) (modified)") : String(localized: "Source \(short)")
        }
    }
    /// The first Open Source Licences section: where this build's corresponding source is.
    /// Kept in English, like the licence texts it introduces.
    static var sourceNotice: String {
        guard let commit = sourceCommit, let url = sourceURL else {
            return "This build doesn't record its source commit. The source code, build instructions and third-party notices of every Vivid release are linked from \(sourcePage.absoluteString)."
        }
        if sourceModified {
            return "This build (\(version)) was made from source commit \(commit) with local changes that haven't been published, so its exact source isn't on GitHub. The commit it started from can be downloaded at \(url.absoluteString)."
        }
        return "This build (\(version)) was made from source commit \(commit). Its complete corresponding source, including the project specs, patches, build instructions and THIRD_PARTY_NOTICES.md, can be downloaded free of charge at \(url.absoluteString)."
    }
    static func mailURL(subject: String, message: String, to recipient: String = email) -> URL? {
        var url = URLComponents()
        url.scheme = "mailto"
        url.path = recipient
        url.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: message)]
        return url.url
    }
}

struct AboutSettingsView: View {
    var body: some View {
        #if os(tvOS)
        tvBody
        #else
        phoneBody
        #endif
    }

    #if os(tvOS)
    private var tvBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: TVSettingsLayout.scaled(28)) {
                TVSettingsPageHeader(title: "About")
                    .icon(.asset("AboutInfoIcon"))
                brand
                TVSettingsGroup {
                    NavigationLink { TVOpenSourceAcknowledgementsPage() } label: {
                        TVSettingsRowLabel(title: "Open Source Licences")
                    }.buttonStyle(TVSettingsPaneRowStyle())
                    NavigationLink { ServiceAcknowledgementsView() } label: {
                        TVSettingsRowLabel(title: "Acknowledgements")
                    }.buttonStyle(TVSettingsPaneRowStyle())
                    NavigationLink { TVPrivacyPolicyPage() } label: {
                        TVSettingsRowLabel(title: "Privacy Policy")
                    }.buttonStyle(TVSettingsPaneRowStyle())
                    NavigationLink { VividContactSettingsView() } label: {
                        TVSettingsRowLabel(title: Text("Contact"), detail: Text(VividAbout.email))
                    }.buttonStyle(TVSettingsPaneRowStyle())
                }
                VividCopyrightFooter().frame(maxWidth: .infinity)
            }
            .frame(maxWidth: TVSettingsLayout.contentWidth)
            .padding(.horizontal, TVSettingsLayout.scaled(24))
            .padding(.bottom, TVSettingsLayout.scaled(24))
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: TVSettingsLayout.pageWidth)
        // The title starts at the same height as the other Settings pages'.
        .safeAreaPadding(.top, 48)
        // Beside the shared pane, which says what the About row on the
        // Settings list says.
        .tvSettingsBesidePane(page: "about", symbol: nil, asset: "AboutInfoIcon", title: Text("About"),
                              detail: Text("Version, licences and privacy."))
        .tvSettingsPageSurface()
    }
    #else
    private var phoneBody: some View {
        HomeSettingsContent(header: SettingsPageHeader(title: "About", subtitle: "Vivid for your Apple devices.",
                                                        systemImage: "info.circle", imageName: "AboutInfoIcon")) {
            HomeSettingsGroup {
                phoneBrand
            }
            HomeSettingsGroup {
                NavigationLink { OpenSourceAcknowledgementsView() } label: {
                    SettingsPanelRow(title: Text("Open Source Licences"), separatorInset: nil) { EmptyView() }
                }
                NavigationLink { ServiceAcknowledgementsView() } label: {
                    SettingsPanelRow(title: Text("Acknowledgements"), separatorInset: 16) { EmptyView() }
                }
                NavigationLink { PhoneVividPrivacyView() } label: {
                    SettingsPanelRow(title: Text("Privacy Policy"), separatorInset: 16) { EmptyView() }
                }
            }
            HomeSettingsGroup(footer: "© 2026 Vivid™") {
                NavigationLink { VividContactSettingsView() } label: {
                    SettingsPanelRow(title: Text("Contact"), separatorInset: nil) { EmptyView() }
                }
                Link(destination: VividAbout.website) {
                    SettingsPanelRow(title: Text("Website"), separatorInset: 16) { EmptyView() }
                }
            }
        }
        .buttonStyle(SettingsPanelRowStyle())
    }

    private var phoneBrand: some View {
        VStack(spacing: 3) {
            AboutMark()
            Text(verbatim: "Vivid")
                .vividFont(size: 20, weight: .semibold, relativeTo: .title3)
                .padding(.top, 12)
            Text(VividAbout.version).font(.subheadline).foregroundStyle(SettingsStagePalette.secondary)
            if let label = VividAbout.sourceLabel, let url = VividAbout.sourceURL {
                Link(destination: url) {
                    HStack(spacing: 4) {
                        Text(label)
                        Image(systemName: "arrow.up.right").font(.footnote).accessibilityHidden(true)
                    }
                    .font(.subheadline)
                    .frame(minHeight: 32)
                }
                .buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
        .padding(.top, 24)
        .padding(.bottom, 18)
    }
    #endif

    /// The brand block is shared; on Apple TV it follows the settings scale.
    private func brandMetric(_ value: CGFloat) -> CGFloat {
        #if os(tvOS)
        TVSettingsLayout.scaled(value)
        #else
        value
        #endif
    }

    private var brand: some View {
        VStack(spacing: brandMetric(12)) {
            #if !os(tvOS)
            // Apple TV shows the mark in the Settings pane beside the page.
            VividMarkView(width: brandMetric(112))
            #endif
            Text(verbatim: "Vivid").font(.system(size: brandMetric(36), weight: .semibold, design: .rounded))
            Text(VividAbout.version).foregroundStyle(.secondary)
            if let label = VividAbout.sourceLabel {
                #if os(tvOS)
                Text(label).font(.caption).foregroundStyle(.secondary)
                #else
                if let url = VividAbout.sourceURL {
                    // Borderless keeps the rest of the brand row from opening the link.
                    Link(label, destination: url).font(.footnote).foregroundStyle(.secondary)
                        .buttonStyle(.borderless)
                }
                #endif
            }
        }.frame(maxWidth: .infinity).padding(.vertical, brandMetric(20))
    }
}

/// The two silver pieces assemble once when the mark comes on show.
struct AboutMark: View {
    /// The width of the mark itself.
    var width: CGFloat = 84

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var assembled = false
    private static let hasPieces = UIImage(named: "VividMarkLeft") != nil && UIImage(named: "VividMarkRight") != nil

    // The assets include the square 443-unit canvas around the 351 × 210 mark.
    private var scale: CGFloat { width / 351 }

    var body: some View {
        ZStack {
            if reduceMotion || !Self.hasPieces {
                VividMarkView(width: 443 * scale)
            } else {
                piece("VividMarkLeft", x: -70, y: -97)
                piece("VividMarkRight", x: 66, y: -88)
            }
        }
        .offset(y: -12 * scale)
        .frame(width: width, height: 210 * scale)
        .accessibilityHidden(true)
        .onAppear { assembled = true }
    }

    private func piece(_ name: String, x: CGFloat, y: CGFloat) -> some View {
        Image(name)
            .resizable()
            .scaledToFit()
            .frame(width: 443 * scale, height: 443 * scale)
            .offset(x: assembled ? 0 : x * scale, y: assembled ? 0 : y * scale)
            .opacity(assembled ? 1 : 0)
            .animation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.9).delay(0.12), value: assembled)
    }
}

private struct VividContactSettingsView: View {
    #if os(tvOS)
    private static let mailImage: UIImage? = {
        guard let url = VividAbout.mailURL(subject: "Vivid Support", message: "") else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }()

    var body: some View {
        VStack(spacing: TVSettingsLayout.scaled(28)) {
            Text("Contact").font(.tvSettings(42, weight: .bold, design: .rounded))
            if let image = Self.mailImage {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                    .frame(width: TVSettingsLayout.scaled(300), height: TVSettingsLayout.scaled(300)).padding(TVSettingsLayout.scaled(24))
                    .background(.white, in: RoundedRectangle(cornerRadius: TVSettingsLayout.scaled(20)))
                    .accessibilityLabel("Scan to email Vivid support")
            }
            Text("Scan with your phone to open an email form.").foregroundStyle(.secondary)
            Text(VividAbout.email)
        }
        // Nothing here is a control, and Back needs something in focus.
        .focusable()
        .focusEffectDisabled()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tvSettingsPageSurface()
    }
    #else
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var subject = "Vivid Support"
    @State private var message = ""
    @State private var showsComposer = false
    @State private var mailUnavailable = false

    var body: some View {
        List {
            SettingsPageHeader(title: "Contact", subtitle: "Send a message to Vivid support.", systemImage: "envelope")
                .settingsPageHeaderRow()
            Section {
                LabeledContent("To", value: VividAbout.email)
                TextField("Subject", text: $subject)
                    .accessibilityLabel("Subject")
            }
            Section {
                TextEditor(text: $message).frame(minHeight: 180)
                    .accessibilityLabel("Message")
            } header: { PhoneSettingsSectionHeader("Message") }
                footer: { Text("Review and send your message in Mail. No logs or account details are attached.") }

            Section {
                Button("Continue in Mail", action: compose)
                    .disabled(subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .settingsListSideMargins()
        .settingsListChrome().navigationTitle("")
        .alert("Mail unavailable", isPresented: $mailUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Set up an email app, then send your message to \(VividAbout.email).")
        }
        #if os(iOS)
        .sheet(isPresented: $showsComposer) {
            VividMailComposer(subject: subject, message: message) { sent, failed in
                showsComposer = false
                if sent { dismiss() }
                if failed { mailUnavailable = true }
            }.ignoresSafeArea()
        }
        #endif
    }

    private func compose() {
        #if os(iOS)
        if MFMailComposeViewController.canSendMail() {
            showsComposer = true
            return
        }
        #endif
        guard let url = VividAbout.mailURL(subject: subject, message: message) else {
            mailUnavailable = true
            return
        }
        openURL(url) { accepted in if !accepted { mailUnavailable = true } }
    }
    #endif
}

#if os(iOS)
private struct VividMailComposer: UIViewControllerRepresentable {
    let subject: String
    let message: String
    let completion: (Bool, Bool) -> Void

    func makeUIViewController(context: Context) -> MFMailComposeViewController {
        let composer = MFMailComposeViewController()
        composer.setToRecipients([VividAbout.email])
        composer.setSubject(subject)
        composer.setMessageBody(message, isHTML: false)
        composer.mailComposeDelegate = context.coordinator
        return composer
    }
    func updateUIViewController(_ controller: MFMailComposeViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }

    final class Coordinator: NSObject, MFMailComposeViewControllerDelegate {
        let completion: (Bool, Bool) -> Void
        init(completion: @escaping (Bool, Bool) -> Void) { self.completion = completion }
        func mailComposeController(_ controller: MFMailComposeViewController,
                                   didFinishWith result: MFMailComposeResult, error: Error?) {
            completion(result == .sent, result == .failed || error != nil)
        }
    }
}
#endif
