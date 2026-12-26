//
//  AppVersion.swift
//  s3player-app
//

import SwiftUI

/// What this build is, read from the bundle's Info.plist: MARKETING_VERSION
/// and CURRENT_PROJECT_VERSION in project.yml.
enum AppVersion {
    /// "0.0.1 (1)" — marketing version with the build number, the format Apple
    /// uses in Settings. "unknown" only if the plist keys are missing, which
    /// would mean a broken bundle.
    static let current: String = {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        guard let build = info?["CFBundleVersion"] as? String else { return short }
        return "\(short) (\(build))"
    }()
}

/// Centered, quiet version line: the last thing on the sign-in screen and on
/// the Stations list, so the build on a device can be told without a Mac.
struct AppVersionFooter: View {
    var body: some View {
        Text("Version \(AppVersion.current)")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityLabel("App version \(AppVersion.current)")
    }
}

#Preview {
    AppVersionFooter()
}
