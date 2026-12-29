import HealthKit
import SwiftUI
import UIKit

struct AppleHealthView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View { AppleHealthDetails(service: model.healthExport) }
}

private struct AppleHealthDetails: View {
    @ObservedObject var service: HealthExportService
    @State private var turningOn = false
    @State private var removing = false

    var body: some View {
        Form {
            Section {
                Text("Freeband can write your band's steps, active calories, heart rate, HRV, blood oxygen and sleep to Apple Health.")
                switch service.access {
                case .ready:
                    Text("If Mi Fitness or another copy of Freeband also writes to Apple Health, turn it off there first, or everything is there twice.")
                case .notSigned:
                    Text("This copy of Freeband can't use Apple Health: the certificate it was signed with doesn't allow it. Everything else works as usual.")
                        .fontWeight(.semibold)
                case .demo: Text("Not available with demo data.")
                case .noHealthApp: Text("Apple Health isn't available on this device.")
                }
            }
            .fbFormRow()
            if service.access == .ready {
                export
                if service.enabled {
                    if !blocked.isEmpty { access }
                }
                if service.hasWritten || !service.runs.isEmpty { more }
            }
        }
        .fbFormStyle()
        .navigationTitle(String(localized: "Apple Health"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if service.enabled { service.refresh() } }
        // A first export of years takes minutes, and stops while the phone is locked.
        .onChange(of: service.progress != nil, initial: true) { _, running in UIApplication.shared.isIdleTimerDisabled = running }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .confirmationDialog(String(localized: "Turn on Apple Health export?"), isPresented: $turningOn, titleVisibility: .visible) {
            Button(String(localized: "Continue")) { Task { await service.enable() } }
        } message: {
            Text("Everything your band recorded so far is written once, then what each sync brings. The first time can take minutes: keep Freeband open.")
        }
        .confirmationDialog(String(localized: "Remove Freeband's entries from Apple Health?"), isPresented: $removing, titleVisibility: .visible) {
            Button(String(localized: "Remove entries"), role: .destructive) { Task { await service.removeEverything() } }
        } message: {
            Text("Only what this copy of Freeband wrote is removed, and the export is turned off. Your data in Freeband stays.")
        }
    }

    private var export: some View {
        Section {
            if service.enabled {
                if let now = service.progress {
                    ProgressView(value: Double(now.days), total: Double(max(now.totalDays, now.days, 1))) {
                        Text("Exporting: \(FBFormat.number(now.days)) of \(FBFormat.number(now.totalDays)) days, \(FBFormat.number(now.writtenCount)) entries")
                    }
                }
                if service.isWaiting {
                    Text("Waiting until Freeband is done with your data…")
                } else if service.isRunning, service.progress == nil {
                    Text("Looking for changes…")
                }
                if let problem = service.problem { Text(text(problem)) }
                Button(String(localized: "Export now")) { service.schedule(asked: true) }
                    .disabled(service.isRunning || service.otherWork != nil)
                importedDays
                Button(String(localized: "Turn off Apple Health")) { service.disable() }
            } else {
                if let problem = service.problem { Text(text(problem)) }
                importedDays
                Button(String(localized: "Turn on Apple Health")) { turningOn = true }
                    .disabled(service.otherWork != nil)
            }
        } footer: {
            Text("Leave imported days off if Mi Fitness already wrote them to Apple Health.")
        }
        .fbFormRow()
    }

    private var importedDays: some View {
        Toggle(String(localized: "Include imported days"), isOn: Binding { service.withImported } set: { service.setWithImported($0) })
            .disabled(service.otherWork != nil)
    }

    /// What Freeband may not write; nothing to show while everything is allowed.
    private var blocked: [HealthExportKind] {
        HealthExportKind.allCases.filter { kind in service.permissions[kind].map { $0 != .sharingAuthorized } ?? false }
    }

    private var access: some View {
        Section {
            ForEach(blocked, id: \.self) { kind in
                LabeledContent(name(kind), value: permission(kind))
            }
            if service.permissions.values.contains(.notDetermined) {
                Button(String(localized: "Request write access")) { Task { await service.enable() } }
            }
        } header: {
            Text("Write access")
        } footer: {
            Text("Change write access in the Health app under your profile, Apps, Freeband.")
        }
        .fbFormRow()
    }

    /// The log, the duplicate check and the removal, folded away until asked for.
    private var more: some View {
        Section {
            if let share = service.otherWork { ProgressView(value: share) }
            DisclosureGroup(String(localized: "Details")) {
                if service.hasWritten { entries }
                ForEach(service.runs.reversed(), id: \.started) { run in
                    VStack(alignment: .leading, spacing: FBSpace.xs) {
                        Text(title(run))
                        Text(details(run)).textStyle(.subhead).foregroundStyle(.textSecondary)
                    }
                }
            }
        } footer: {
            if service.hasWritten { Text("Entries stay when you turn the export off or delete data in Freeband.") }
        }
        .fbFormRow()
    }

    @ViewBuilder private var entries: some View {
        if let check = service.lastCheck {
            Text("\(FBFormat.number(check.found)) entries found, \(FBFormat.number(check.expected)) expected, \(FBFormat.number(check.twice)) there twice, \(FBFormat.number(check.others)) from an earlier installation.")
        }
        Button(String(localized: "Check for duplicates")) { Task { await service.check() } }
            .disabled(service.isRunning || service.otherWork != nil)
        Button(String(localized: "Remove Freeband's entries"), role: .destructive) { removing = true }
            .disabled(service.otherWork != nil)
    }

    private func name(_ kind: HealthExportKind) -> String {
        switch kind {
        case .steps: String(localized: "Steps")
        case .activeEnergy: String(localized: "Active calories")
        case .heartRate: String(localized: "Heart rate")
        case .restingHeartRate: String(localized: "Resting heart rate")
        case .heartRateVariability: String(localized: "Heart rate variability")
        case .oxygen: String(localized: "Blood oxygen")
        case .sleep: String(localized: "Sleep stages")
        }
    }

    private func permission(_ kind: HealthExportKind) -> String {
        switch service.permissions[kind] {
        case .sharingAuthorized: String(localized: "Allowed to write")
        case .sharingDenied: String(localized: "Write access denied")
        default: String(localized: "Not requested")
        }
    }

    private func text(_ problem: HealthExportService.Problem) -> String {
        switch problem {
        case .nothingAllowed: String(localized: "Freeband may not write anything yet. Allow it in the Health app under your profile, Apps, Freeband.")
        case .refused: String(localized: "Apple Health permission request failed.")
        case .unavailable: String(localized: "Apple Health can't be reached right now. The export goes on when you open Freeband again.")
        case .failed: String(localized: "The export stopped. What was written stays; the rest is tried again next time.")
        case .removal: String(localized: "Not everything could be removed. Try again.")
        case .check: String(localized: "iPhone didn't let Freeband read its entries back.")
        }
    }

    private func title(_ run: HealthExportRun) -> String {
        let kind = switch run.kind {
        case .first: String(localized: "First export")
        case .again: String(localized: "Repeat export")
        case .resumed: String(localized: "Continued export")
        }
        let outcome = switch run.outcome {
        case .running: String(localized: "running", comment: "State of an export to Apple Health")
        case .finished: String(localized: "finished", comment: "State of an export to Apple Health")
        case .partly: String(localized: "some of it failed", comment: "State of an export to Apple Health")
        case .stopped: String(localized: "interrupted", comment: "State of an export to Apple Health")
        case .failed: String(localized: "failed", comment: "State of an export to Apple Health")
        }
        return "\(kind): \(outcome)"
    }

    private func details(_ run: HealthExportRun) -> String {
        var parts = [run.started.formatted(date: .abbreviated, time: .shortened),
                     String(localized: "\(FBFormat.number(run.seconds, fraction: 1)) seconds"),
                     String(localized: "\(FBFormat.number(run.days)) days looked at"),
                     String(localized: "\(FBFormat.number(run.writtenCount)) written"),
                     String(localized: "\(FBFormat.number(run.removed)) removed")]
        if run.again > 0 { parts.append(String(localized: "\(FBFormat.number(run.again)) asked for again")) }
        if run.heldDays > 0 { parts.append(String(localized: "\(FBFormat.number(run.heldDays)) days wait for a file that can't be read")) }
        return parts.joined(separator: " · ")
    }
}
