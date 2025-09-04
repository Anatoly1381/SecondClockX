//
//  SecondClockApp.swift
//  SecondClock
//
//  Created by Anatoly Fedorov on 27/08/2025.
//

import SwiftUI
import AppKit
import Combine
import ServiceManagement

@main
struct SecondClockApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var ticker: DispatchSourceTimer?
    private var settingsCancellable: AnyCancellable?
    private let clock = ClockModel()
    private var loginItemMenu: NSMenuItem!

    // Store initial width constraint for menu sizing
    private var initialWidthConstraint: NSLayoutConstraint?

    // Храним ссылки, чтобы обновлять оформление при смене системной темы
    private var menu: NSMenu!
    private var hostingView: NSHostingView<MenuContentView>!
    private var appearanceObservation: NSKeyValueObservation?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        updateTitle(date: Date())

        let menu = NSMenu()
        self.menu = menu
        menu.autoenablesItems = false

        let hosting = NSHostingView(rootView: MenuContentView(clock: clock))
        self.hostingView = hosting
        hosting.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hosting)

        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            hosting.widthAnchor.constraint(greaterThanOrEqualToConstant: 360),
            hosting.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
        ])

        // Ensure correct initial layout size for the menu view before first presentation.
        hosting.setContentHuggingPriority(.required, for: .horizontal)
        hosting.setContentCompressionResistancePriority(.required, for: .horizontal)
        hosting.setContentHuggingPriority(.defaultHigh, for: .vertical)
        hosting.setContentCompressionResistancePriority(.defaultHigh, for: .vertical)

        container.layoutSubtreeIfNeeded()
        hosting.layoutSubtreeIfNeeded()

        // Measure and clamp width to our min/max so NSMenu picks the proper size on first show.
        let measured = hosting.fittingSize.width
        let minW: CGFloat = 360
        let maxW: CGFloat = 460
        let targetWidth = max(minW, min(maxW, measured.isFinite && measured > 1 ? measured : maxW))

        // Lock the width explicitly for the first presentation to avoid left-edge shift.
        let w = hosting.widthAnchor.constraint(equalToConstant: targetWidth)
        w.priority = .required
        w.isActive = true
        self.initialWidthConstraint = w

        // Propagate the size to container so menu uses it immediately.
        hosting.setFrameSize(NSSize(width: targetWidth, height: hosting.fittingSize.height))
        container.setFrameSize(NSSize(width: targetWidth, height: hosting.fittingSize.height))

        // Hint the menu about the minimum width to prevent it from shrinking below our content.
        menu.minimumWidth = max(menu.minimumWidth, targetWidth)

        let contentItem = NSMenuItem()
        contentItem.view = container
        menu.addItem(contentItem)

        let loginTitle = String(localized: "menu.loginItem")
        loginItemMenu = NSMenuItem(title: loginTitle, action: #selector(toggleLoginItem), keyEquivalent: "")
        loginItemMenu.target = self
        loginItemMenu.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItemMenu)

        menu.addItem(NSMenuItem.separator())
        let quitTitle = String(localized: "menu.quit")
        let quitItem = NSMenuItem(title: quitTitle, action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        settingsCancellable = clock.objectWillChange.sink { [weak self] in
            guard let self else { return }
            self.updateTitle(date: Date())
            self.scheduleTicker()
        }

        statusItem.menu = menu

        refreshLoginItemState()

        // Таймер обновления времени
        scheduleTicker()

        // Следуем системной теме автоматически (включая «Автоматически» день/ночь).
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] _, _ in
            self?.applySystemAppearance()
        }
    }

    /// Schedules or reschedules the menu bar ticker depending on whether seconds are shown.
    private func scheduleTicker() {
        // Cancel previous timer if any
        ticker?.cancel()
        ticker = nil

        let showSeconds = clock.showSeconds
        let timer = DispatchSource.makeTimerSource(queue: .main)
        let now = Date()
        let calendar = Calendar.current

        let nextFire: Date
        let interval: TimeInterval
        let leeway: DispatchTimeInterval

        if showSeconds {
            // Align to next whole second
            let nextWholeSecond = ceil(now.timeIntervalSince1970)
            nextFire = Date(timeIntervalSince1970: nextWholeSecond)
            interval = 1
            leeway = .milliseconds(150)
        } else {
            // Align to next minute boundary
            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
            let base = calendar.date(from: comps)!
            let next = base.addingTimeInterval(60)
            nextFire = next
            interval = 60
            leeway = .seconds(1)
        }

        let start = DispatchTime.now() + nextFire.timeIntervalSinceNow
        timer.schedule(deadline: start, repeating: interval, leeway: leeway)
        timer.setEventHandler { [weak self] in
            self?.updateTitle(date: Date())
        }
        timer.resume()
        self.ticker = timer
    }

    private func applySystemAppearance() {
        let appearance = NSApp.effectiveAppearance
        menu.appearance = appearance
        hostingView.appearance = appearance
        hostingView.needsDisplay = true
    }

    @objc private func quit() { NSApp.terminate(nil) }

    private func updateTitle(date: Date) {
        let snap = clock.zonesSnapshot(for: date)
        if snap.isEmpty {
            // Single primary zone only (fallback to model's formatted text)
            statusItem.button?.title = clock.menuBarText(for: date)
        } else {
            // Show icon for the primary zone only
            let primary = snap[0]
            let icon = clock.isDaylight(tzID: primary.id, at: date) ? "☀️" : "🌙"

            var parts: [String] = []
            parts.append("\(icon) \(primary.code) \(primary.time)")
            for item in snap.dropFirst().prefix(3) {
                parts.append("\(item.code) \(item.time)")
            }
            statusItem.button?.title = parts.joined(separator: " | ")
        }
        statusItem.button?.appearsDisabled = false
    }

    private func refreshLoginItemState() {
        loginItemMenu.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
    }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            refreshLoginItemState()
            updateTitle(date: Date())
        } catch {
            let alert = NSAlert()
            alert.messageText = String(localized: "alert.loginItemChangeFailed.title")
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.runModal()
        }
    }
    deinit {
        ticker?.cancel()
        settingsCancellable?.cancel()
        appearanceObservation?.invalidate()
    }
}

// MARK: - SwiftUI меню-контент

struct MenuContentView: View {
    @ObservedObject var clock: ClockModel
    @State private var editingID: String? = nil
    @State private var tempLabel: String = ""
    @AppStorage("useEmojiIcons") private var useEmojiIcons: Bool = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: clock.showSeconds ? 1 : 60)) { context in
            VStack(alignment: .leading, spacing: 8) {
                HeaderSection(clock: clock, now: context.date)

                Divider()

                PinnedZonesSection(
                    clock: clock,
                    now: context.date,
                    editingID: $editingID,
                    tempLabel: $tempLabel,
                    commitEdit: commitEdit(for:),
                    useEmojiIcons: useEmojiIcons
                )

                Divider()

                AddZoneSection(clock: clock)

                Divider()

                TogglesFooterSection(clock: clock)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
            .frame(minWidth: 360, maxWidth: 460)
        }
    }

    private func commitEdit(for id: String) {
        let trimmed = tempLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            clock.removeCustomLabel(for: id)
        } else {
            clock.setCustomLabel(for: id, label: trimmed)
        }
        editingID = nil
    }
}

// MARK: - Header

private struct HeaderSection: View {
    let clock: ClockModel
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(String(localized: "title.nowIn"))
                    .font(.headline)
                Text(clock.fullDisplayName)
                    .font(.headline)
            }

            Text(clock.formattedTime(for: now))
                .font(.system(.title3, design: .rounded))
                .monospacedDigit()
        }
    }
}

// MARK: - Pinned zones

private struct PinnedZonesSection: View {
    @ObservedObject var clock: ClockModel
    let now: Date

    @Binding var editingID: String?
    @Binding var tempLabel: String
    let commitEdit: (String) -> Void
    let useEmojiIcons: Bool

    private let codeWidth: CGFloat = 42
    private let nameWidth: CGFloat = 120
    private let rightInset: CGFloat = 68 + 24 + 60   // ширина правого блока (время + иконка + кнопки)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "section.pinnedZones"))
                .font(.subheadline)
                .foregroundStyle(.secondary)

            let snapshot = clock.zonesSnapshot(for: now)
            if snapshot.isEmpty {
                Text(String(localized: "state.noSelectedZones"))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(snapshot.enumerated()), id: \.offset) { index, item in
                    ZoneRowView(
                        index: index,
                        id: item.id,
                        code: item.code,
                        name: item.name,
                        time: item.time,
                        isDaylight: clock.isDaylight(tzID: item.id, at: now),
                        codeWidth: codeWidth,
                        nameWidth: nameWidth,
                        rightInset: rightInset,
                        editingID: $editingID,
                        tempLabel: $tempLabel,
                        onCommitEdit: { commitEdit(item.id) },
                        onMoveUp: { if index > 0 { clock.moveZone(from: index, to: index - 1) } },
                        onMoveDown: { clock.moveZone(from: index, to: index + 1) },
                        onRemove: {
                            if editingID == item.id { editingID = nil }
                            clock.removeZone(item.id)
                        },
                        useEmojiIcons: useEmojiIcons
                    )
                }
            }
        }
    }
}

private struct ZoneRowView: View {
    let index: Int
    let id: String
    let code: String
    let name: String
    let time: String
    let isDaylight: Bool

    let codeWidth: CGFloat
    let nameWidth: CGFloat
    let rightInset: CGFloat

    @Binding var editingID: String?
    @Binding var tempLabel: String

    let onCommitEdit: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onRemove: () -> Void
    let useEmojiIcons: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            if useEmojiIcons {
                Text("⭐️")
                    .frame(width: 24, alignment: .center)
                    .padding(.trailing, 6)
            } else {
                Image(systemName: "star.fill")
                    .foregroundStyle(
                        LinearGradient(
                            gradient: Gradient(stops: [
                                .init(color: Color(red: 1.00, green: 0.88, blue: 0.25), location: 0.00),
                                .init(color: Color(red: 1.00, green: 0.70, blue: 0.10), location: 0.45),
                                .init(color: Color(red: 1.00, green: 0.55, blue: 0.00), location: 1.00)
                            ]),
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 24, alignment: .center)
                    .padding(.trailing, 6)
            }

            Text(code)
                .monospaced()
                .frame(width: codeWidth, alignment: .leading)

            Group {
                if editingID == id {
                    TextField(String(localized: "placeholder.label"), text: $tempLabel)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: nameWidth, alignment: .leading)
                        .onExitCommand { editingID = nil }
                        .onDisappear {
                            if editingID == id {
                                onCommitEdit()
                            }
                        }
                        .onSubmit { onCommitEdit() }
                        .introspectTextField { textField in
                            textField.becomeFirstResponder()
                            textField.currentEditor()?.selectAll(nil)
                        }
                } else {
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: nameWidth, alignment: .leading)
                        .onTapGesture(count: 2) {
                            editingID = id
                            tempLabel = name
                        }
                        .foregroundStyle(.primary)
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 0) {
                Text(time)
                    .font(.system(.body, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(width: 68, alignment: .trailing)

                if useEmojiIcons {
                    Text(isDaylight ? "☀️" : "🌙")
                        .frame(width: 24, alignment: .center)
                        .font(.system(size: 13))
                } else {
                    Image(systemName: isDaylight ? "sun.max.fill" : "moon.stars.fill")
                        .frame(width: 24, alignment: .center)
                }

                HStack(spacing: 4) {
                    Button(action: onMoveUp) {
                        if useEmojiIcons { Text("⬆️").font(.system(size: 12)) } else { Image(systemName: "chevron.up") }
                    }
                    .help(String(localized: "action.up"))

                    Button(action: onMoveDown) {
                        if useEmojiIcons { Text("⬇️").font(.system(size: 12)) } else { Image(systemName: "chevron.down") }
                    }
                    .help(String(localized: "action.down"))

                    Button(role: .destructive, action: onRemove) {
                        if useEmojiIcons { Text("🗑️").font(.system(size: 12)) } else { Image(systemName: "trash") }
                    }
                    .help(String(localized: "action.remove"))
                }
                .buttonStyle(.plain)
                .frame(width: 60, alignment: .trailing)
            }
            .frame(width: rightInset, alignment: .trailing)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Add zone section

private struct AddZoneSection: View {
    @ObservedObject var clock: ClockModel

    private let codeWidth: CGFloat = 42
    private let nameWidth: CGFloat = 120
    private let rightInset: CGFloat = 68 + 24 + 60

    private let pillSide: CGFloat = 4
    private let flagWidth: CGFloat = 16
    private let flagSpacing: CGFloat = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(String(localized: "section.addZone"))
                .font(.subheadline)
                .foregroundStyle(.secondary)

            let leftInset: CGFloat = 24 + 6
            let rightInsetForPills: CGFloat = rightInset

            let available = ClockModel.commonTimeZones.filter { !clock.selectedTimeZoneIDs.contains($0) }
            if available.isEmpty {
                Text(String(localized: "state.allPopularAdded"))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(available.prefix(12)), id: \.self) { tz in
                    AddZonePill(
                        tzID: tz,
                        codeWidth: codeWidth,
                        nameWidth: nameWidth,
                        leftInset: leftInset,
                        rightInsetForPills: rightInsetForPills,
                        flagWidth: flagWidth,
                        flagSpacing: flagSpacing
                    ) {
                        clock.addZone(tz)
                    }
                }
            }
        }
    }
}

private struct AddZonePill: View {
    let tzID: String
    let codeWidth: CGFloat
    let nameWidth: CGFloat
    let leftInset: CGFloat
    let rightInsetForPills: CGFloat
    let flagWidth: CGFloat
    let flagSpacing: CGFloat
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            let name = ClockModel.localizedTZName(for: tzID)
            let code = ClockModel.codes[tzID] ?? String((tzID.components(separatedBy: "/").last ?? "???").prefix(3)).uppercased()

            HStack(spacing: 0) {
                Color.clear
                    .frame(width: leftInset)

                ZStack(alignment: .leading) {
                    Text(code)
                        .monospaced()
                        .frame(width: codeWidth, alignment: .leading)
                    if let flag = flagEmoji(for: tzID) {
                        Text(flag)
                            .font(.system(size: 13))
                            .frame(width: flagWidth, alignment: .leading)
                            .offset(x: -(flagWidth + flagSpacing))
                    }
                }

                Text(name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: nameWidth, alignment: .leading)

                Color.clear
                    .frame(width: rightInsetForPills)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 0)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.quaternary)
        )
    }

    // Use same pill side as in parent (4) to keep symmetry
    private var pillSideLocal: CGFloat { 4 }
}

// MARK: - Toggles & footer

private struct TogglesFooterSection: View {
    @ObservedObject var clock: ClockModel
    @AppStorage("useEmojiIcons") private var useEmojiIcons: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(String(localized: "toggle.24h"), isOn: $clock.use24Hour)
            Toggle(String(localized: "toggle.seconds"), isOn: $clock.showSeconds)
            Toggle("Emoji icons", isOn: $useEmojiIcons)

            let primaryText = String(
                format: String(localized: "label.primaryZoneFormat"),
                ClockModel.displayName(for: clock.selectedTimeZoneIDs.first ?? clock.timeZoneID)
            )
            Text(primaryText)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Вспомогательное: флаги для популярных зон

private func flagEmoji(for tzID: String) -> String? {
    switch tzID {
    case "Asia/Tokyo": return "🇯🇵"
    case "Europe/London": return "🇬🇧"
    case "America/New_York": return "🇺🇸"
    case "Europe/Berlin": return "🇩🇪"
    case "Asia/Dubai": return "🇦🇪"
    case "Australia/Sydney": return "🇦🇺"
    case "Europe/Moscow": return "🇷🇺"
    case "Asia/Bangkok": return "🇹🇭"
    case "Asia/Shanghai": return "🇨🇳"   // Beijing/Shanghai
    case "Asia/Kolkata":  return "🇮🇳"   // Delhi/Kolkata
    default:
        return nil
    }
}

// Для .introspectTextField (если нет SwiftUI-Introspect, реализуйте или уберите вызов)

extension View {
    /// Позволяет получить NSTextField для работы с фокусом внутри TextField.
    func introspectTextField(customize: @escaping (NSTextField) -> Void) -> some View {
        self.background(IntrospectTextFieldView(customize: customize))
    }
}

fileprivate struct IntrospectTextFieldView: NSViewRepresentable {
    var customize: (NSTextField) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let textField = view.superview?.subviews.first(where: { $0 is NSTextField }) as? NSTextField {
                customize(textField)
            }
        }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
