//
//  ClockModel.swift
//  SecondClock
//
//  Created by Anatoly Fedorov on 27/08/2025.
//

import Foundation
import SwiftUI
import Combine

final class ClockModel: ObservableObject {
    // MARK: - Cached date formatters (снимает нагрузку ICU при каждом тике)
    private struct FormatterKey: Hashable {
        let tzID: String
        let use24h: Bool
        let showSeconds: Bool
    }

    private var formatterCache: [FormatterKey: DateFormatter] = [:]

    private func makeFormatter(for key: FormatterKey) -> DateFormatter {
        let df = DateFormatter()
        df.calendar = .autoupdatingCurrent
        df.locale   = .autoupdatingCurrent
        df.timeZone = TimeZone(identifier: key.tzID)
        if key.use24h {
            df.dateFormat = key.showSeconds ? "HH:mm:ss" : "HH:mm"
        } else {
            df.dateFormat = key.showSeconds ? "h:mm:ss a" : "h:mm a"
        }
        return df
    }

    private func formatter(for tzID: String) -> DateFormatter {
        let key = FormatterKey(tzID: tzID, use24h: use24Hour, showSeconds: showSeconds)
        if let cached = formatterCache[key] { return cached }
        let fresh = makeFormatter(for: key)
        formatterCache[key] = fresh
        return fresh
    }

    private func invalidateFormatterCache() {
        formatterCache.removeAll()
    }
    // Хранимые настройки. Дефолты здесь делаем пустыми, чтобы не навязывать "Москву"
    @AppStorage("tzID") var timeZoneID: String = "" { didSet { promotePrimary(timeZoneID) } }
    @AppStorage("showSeconds") var showSeconds: Bool = false {
        didSet { invalidateFormatterCache(); objectWillChange.send() }
    }
    @AppStorage("use24h") var use24Hour: Bool = true {
        didSet { invalidateFormatterCache(); objectWillChange.send() }
    }

    @AppStorage("selectedTZs") private var selectedTZsRaw: String = ""   // список через запятую
    @AppStorage("customLabelsRaw") private var customLabelsRaw: String = "{}"
    private var notificationTokens: [NSObjectProtocol] = []

    // Инициализация: на первом запуске подставляем системный часовой пояс пользователя.
    // Плюс миграция со старых дефолтов, где была "Europe/Moscow".
    init() {
        let defaults = UserDefaults.standard
        let currentID = TimeZone.current.identifier
        let legacyDefaultTZ = "Europe/Moscow"

        let hasTZ = defaults.object(forKey: "tzID") != nil
        let hasSelected = defaults.object(forKey: "selectedTZs") != nil

        switch (hasTZ, hasSelected) {
        case (false, false):
            // Самый первый запуск — ставим системный пояс
            self.timeZoneID = currentID
            self.selectedTimeZoneIDs = [currentID]

        default:
            // Ключи есть. Проверим, не висят ли "наследованные" дефолты старой версии.
            let firstSelected = self.selectedTimeZoneIDs.first
            let looksLikeLegacy = (self.timeZoneID.isEmpty && firstSelected == nil)
                || (self.timeZoneID == legacyDefaultTZ && firstSelected == legacyDefaultTZ)

            if looksLikeLegacy {
                self.timeZoneID = currentID
                self.selectedTimeZoneIDs = [currentID]
            } else {
                // Ничего не трогаем — у пользователя уже свои настройки
            }
        }
        // customLabelsRaw оставляем как есть (пустой JSON)
        // Refresh cached formatters if locale or system timezone changes
        let tokenLocale = NotificationCenter.default.addObserver(forName: NSLocale.currentLocaleDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.invalidateFormatterCache()
            self?.objectWillChange.send()
        }
        notificationTokens.append(tokenLocale)
        let tokenTZ = NotificationCenter.default.addObserver(forName: NSNotification.Name.NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.invalidateFormatterCache()
            self?.objectWillChange.send()
        }
        notificationTokens.append(tokenTZ)
    }

    // Пользовательские ярлыки для зон
    private var customLabels: [String: String] {
        get {
            if let data = customLabelsRaw.data(using: .utf8),
               let decoded = try? JSONDecoder().decode([String:String].self, from: data) {
                return decoded
            }
            return [:]
        }
        set {
            if let data = try? JSONEncoder().encode(newValue),
               let str = String(data: data, encoding: .utf8) {
                customLabelsRaw = str
            }
            objectWillChange.send()
        }
    }

    var selectedTimeZoneIDs: [String] {
        get {
            selectedTZsRaw.split(separator: ",").map { String($0) }.filter { !$0.isEmpty }
        }
        set {
            var seen = Set<String>()
            let dedup = newValue.filter { id in
                if seen.contains(id) { return false }
                seen.insert(id)
                return true
            }
            selectedTZsRaw = dedup.joined(separator: ",")
            objectWillChange.send()
        }
    }

    // Популярные зоны (ID)
    static let commonTimeZones: [String] = [
        "Europe/London",
        "America/New_York",
        "Europe/Berlin",
        "Asia/Dubai",
        "Asia/Shanghai", // Beijing
        "Asia/Kolkata",  // Delhi
        "Asia/Bangkok",
        "Asia/Tokyo",
        "Australia/Sydney",
        "Europe/Moscow"
    ]

    // Коды (языконезависимые) для некоторых зон
    static let codes: [String: String] = [
        "Europe/London": "LDN",
        "America/New_York": "NYC",
        "Europe/Berlin": "BER",
        "Asia/Dubai": "DXB",
        "Asia/Shanghai": "BJS",
        "Asia/Kolkata": "DEL",
        "Asia/Bangkok": "BKK",
        "Asia/Tokyo": "TYO",
        "Australia/Sydney": "SYD",
        "Europe/Moscow": "MSK"
    ]

    // Emoji flags per time zone (for UI hints)
    static let flags: [String: String] = [
        "Europe/London": "🇬🇧",
        "America/New_York": "🇺🇸",
        "Europe/Berlin": "🇩🇪",
        "Asia/Dubai": "🇦🇪",
        "Asia/Bangkok": "🇹🇭",
        "Asia/Tokyo": "🇯🇵",
        "Australia/Sydney": "🇦🇺",
        "Europe/Moscow": "🇷🇺",
        "Asia/Shanghai": "🇨🇳",
        "Asia/Kolkata": "🇮🇳"
    ]

    static func flag(for id: String) -> String? { flags[id] }

    // Локализованное имя зоны по её ID. Если перевода нет — используем «город из ID».
    static func localizedTZName(for id: String) -> String {
        let cityFallback = id.components(separatedBy: "/").last?
            .replacingOccurrences(of: "_", with: " ") ?? id
        let key = "tz.\(id.replacingOccurrences(of: "/", with: "_")).name"
        return NSLocalizedString(key, tableName: nil, bundle: .main, value: cityFallback, comment: "")
    }

    static func displayName(for id: String) -> String {
        let name = localizedTZName(for: id)
        return "\(name) — \(id)"
    }

    private var primaryTimeZoneID: String {
        selectedTimeZoneIDs.first ?? timeZoneID
    }

    private func promotePrimary(_ id: String) {
        guard !id.isEmpty else { return }
        var arr = selectedTimeZoneIDs
        if let idx = arr.firstIndex(of: id) {
            if idx != 0 { arr.remove(at: idx); arr.insert(id, at: 0) }
        } else {
            arr.insert(id, at: 0)
        }
        selectedTimeZoneIDs = arr
        objectWillChange.send()
    }

    var timeZone: TimeZone {
        TimeZone(identifier: primaryTimeZoneID)
        ?? TimeZone(identifier: timeZoneID)
        ?? .current
    }

    var fullDisplayName: String {
        ClockModel.localizedTZName(for: primaryTimeZoneID)
    }

    var code: String {
        if let code = ClockModel.codes[primaryTimeZoneID] { return code }
        let city = primaryTimeZoneID.components(separatedBy: "/").last ?? "???"
        return String(city.prefix(3)).uppercased()
    }

    func formattedTime(for date: Date) -> String {
        return formatter(for: primaryTimeZoneID).string(from: date)
    }
    func formattedTime(for date: Date, tzID: String) -> String {
        formatter(for: tzID).string(from: date)
    }

    /// Snapshot for menu list: [(id, name, code, time)] in the order of selection
    func zonesSnapshot(for date: Date) -> [(id: String, name: String, code: String, time: String)] {
        selectedTimeZoneIDs.map { id in
            let baseName = ClockModel.localizedTZName(for: id)
            let withFlag = (ClockModel.flag(for: id) ?? "") + (ClockModel.flag(for: id) == nil ? "" : " ") + baseName
            let name = customLabels[id] ?? withFlag
            let code = ClockModel.codes[id] ?? String((id.components(separatedBy: "/").last ?? "???").prefix(3)).uppercased()
            let time = formattedTime(for: date, tzID: id)
            return (id, name, code, time)
        }
    }

    // Mutating helpers
    func addZone(_ id: String) {
        var arr = selectedTimeZoneIDs
        if !arr.contains(id) { arr.append(id) }
        selectedTimeZoneIDs = arr
    }

    func removeZone(_ id: String) {
        selectedTimeZoneIDs = selectedTimeZoneIDs.filter { $0 != id }
    }

    func moveZone(from sourceIndex: Int, to destinationIndex: Int) {
        var arr = selectedTimeZoneIDs
        guard sourceIndex != destinationIndex, arr.indices.contains(sourceIndex) else { return }
        let item = arr.remove(at: sourceIndex)
        let safeDest = max(0, min(destinationIndex, arr.count))
        arr.insert(item, at: safeDest)
        selectedTimeZoneIDs = arr
    }

    func menuBarText(for date: Date) -> String {
        return "\(code) \(formattedTime(for: date, tzID: primaryTimeZoneID))"
    }

    func setCustomLabel(for id: String, label: String) {
        var dict = customLabels
        dict[id] = label
        customLabels = dict
    }

    func removeCustomLabel(for id: String) {
        var dict = customLabels
        dict.removeValue(forKey: id)
        customLabels = dict
    }

    func isDaylight(tzID: String, at date: Date) -> Bool {
        guard let tz = TimeZone(identifier: tzID) else { return true }
        var cal = Calendar.current
        cal.timeZone = tz
        let hour = cal.component(.hour, from: date)
        return hour >= 6 && hour < 18
    }
    
    deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }
}
