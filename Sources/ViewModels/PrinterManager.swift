import Foundation
import Observation

@Observable
@MainActor
public final class PrinterManager {
    // MARK: - Published State

    public var discoveredPrinters: [PrinterDevice] = []
    public var savedPrinters: [PrinterDevice] = []
    public var selectedPrinter: PrinterDevice?
    public var statusSnapshot: PrinterStatusSnapshot?
    public var lastReachability: PortReachability?
    public var manualProbeResult: PortReachability?

    public var isScanning: Bool = false
    public var isCheckingStatus: Bool = false
    public var isProbingManualIP: Bool = false
    public var statusBannerMessage: String?

    public var jobHistory: [PrintJobRecord] = []
    public var activeProgress: ActivePrintProgress?

    @ObservationIgnored
    public var cancelActivePrintHandler: (@MainActor () -> Void)?

    // MARK: - Private Services & Persistence

    @ObservationIgnored
    private let discoveryService = PrinterDiscoveryService()
    @ObservationIgnored
    private let statusService = PrinterStatusService()
    @ObservationIgnored
    private var scanTask: Task<Void, Never>?

    private enum StorageKeys {
        static let selectedPrinter = "ecoprint.selectedPrinter.v1"
        static let savedPrinters = "ecoprint.savedPrinters.v1"
        static let lastPrinterIP = "ecoprint.lastPrinterIP.v1"
        static let jobHistory = "ecoprint.jobHistory.v1"
    }

    public init() {
        loadPersistedState()
    }

    public var lastSavedIPAddress: String {
        UserDefaults.standard.string(forKey: StorageKeys.lastPrinterIP) ?? ""
    }

    // MARK: - Multi-Protocol Wi-Fi Discovery

    public func startDiscovery() {
        stopDiscovery()
        isScanning = true
        statusBannerMessage = nil

        scanTask = Task { [weak self] in
            guard let self else { return }
            let stream = await discoveryService.discoverPrinters()

            for await device in stream {
                if Task.isCancelled { break }
                mergeDiscoveredDevice(device)
            }

            if !Task.isCancelled {
                isScanning = false
            }
        }
    }

    public func stopDiscovery() {
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
        Task {
            await discoveryService.stopBrowsers()
        }
    }

    // MARK: - Selection & Manual IP Connection

    public func selectPrinter(_ printer: PrinterDevice) {
        selectedPrinter = printer
        upsertSavedPrinter(printer)
        persistSelectedPrinter(printer)
        UserDefaults.standard.set(printer.ipAddress, forKey: StorageKeys.lastPrinterIP)

        Task {
            await refreshStatus()
        }
    }

    public func reconnectLastPrinter() async {
        if let selected = selectedPrinter {
            await refreshStatus()
            statusBannerMessage = statusSnapshot?.state == .offline
                ? "Принтер \(selected.ipAddress) сейчас не отвечает"
                : "Подключено к \(selected.displayTitle)"
            return
        }

        let lastIP = lastSavedIPAddress
        guard !lastIP.isEmpty else { return }
        _ = await connectManualIP(lastIP)
    }

    public func probeManualIP(_ rawIP: String) async -> PortReachability {
        let cleanedIP = rawIP.trimmingCharacters(in: .whitespacesAndNewlines)
        isProbingManualIP = true
        defer { isProbingManualIP = false }

        let result = await PrinterDiscoveryService.testReachability(ipAddress: cleanedIP, timeoutSeconds: 2.5)
        manualProbeResult = result
        return result
    }

    public func connectManualIP(_ rawIP: String) async -> Bool {
        let cleanedIP = rawIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidIPv4(cleanedIP) else {
            manualProbeResult = PortReachability(
                ipAddress: cleanedIP,
                ipp631: false,
                raw9100: false,
                http80: false
            )
            return false
        }

        let probe = await probeManualIP(cleanedIP)
        lastReachability = probe

        var candidate = PrinterDevice(
            id: cleanedIP,
            name: "Epson EcoTank L3250",
            model: "EPSON L3250 Series",
            ipAddress: cleanedIP,
            ippPort: 631,
            rawPort: 9100,
            httpPort: 80,
            ippResourcePath: "/ipp/print",
            discoverySource: .manual,
            lastSeen: Date()
        )

        if probe.isAnyPortOpen {
            let snapshot = await statusService.fetchStatus(for: candidate)
            if let detectedModel = snapshot.detectedModel, !detectedModel.isEmpty {
                candidate.model = detectedModel
                candidate.name = detectedModel
            }
            statusSnapshot = snapshot
        }

        selectedPrinter = candidate
        upsertSavedPrinter(candidate)
        persistSelectedPrinter(candidate)
        UserDefaults.standard.set(cleanedIP, forKey: StorageKeys.lastPrinterIP)
        return probe.isPrintable
    }

    // MARK: - Printer Status & Ink Levels

    public func refreshStatus() async {
        guard let printer = selectedPrinter else {
            statusSnapshot = nil
            lastReachability = nil
            return
        }

        isCheckingStatus = true
        defer { isCheckingStatus = false }

        async let reachabilityTask = PrinterDiscoveryService.testReachability(ipAddress: printer.ipAddress, timeoutSeconds: 2.0)
        async let snapshotTask = statusService.fetchStatus(for: printer)

        let (reachability, snapshot) = await (reachabilityTask, snapshotTask)
        lastReachability = reachability
        statusSnapshot = snapshot

        if let model = snapshot.detectedModel,
           !model.isEmpty,
           var current = selectedPrinter,
           current.model != model {
            current.model = model
            if current.discoverySource == .manual {
                current.name = model
            }
            selectedPrinter = current
            upsertSavedPrinter(current)
            persistSelectedPrinter(current)
        }
    }

    // MARK: - Print Queue & Job History

    public func cancelActivePrint() {
        cancelActivePrintHandler?()
    }

    public func recordJob(_ record: PrintJobRecord) {
        jobHistory.insert(record, at: 0)
        if jobHistory.count > 50 {
            jobHistory = Array(jobHistory.prefix(50))
        }
        persistHistory()
    }

    public func clearHistory() {
        jobHistory.removeAll()
        persistHistory()
    }

    public func removeSavedPrinter(_ printer: PrinterDevice) {
        savedPrinters.removeAll { $0.ipAddress == printer.ipAddress }
        if selectedPrinter?.ipAddress == printer.ipAddress {
            selectedPrinter = savedPrinters.first
            if let next = selectedPrinter {
                persistSelectedPrinter(next)
            } else {
                UserDefaults.standard.removeObject(forKey: StorageKeys.selectedPrinter)
            }
        }
        persistSavedPrinters()
    }

    // MARK: - Helpers

    public static func isValidIPv4(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard let num = Int(part), num >= 0 && num <= 255, !part.isEmpty else {
                return false
            }
        }
        return true
    }

    private func mergeDiscoveredDevice(_ device: PrinterDevice) {
        if let existingIndex = discoveredPrinters.firstIndex(where: { $0.ipAddress == device.ipAddress }) {
            var existing = discoveredPrinters[existingIndex]
            existing.lastSeen = Date()
            // Prefer Epson L3250 model names or richer TXT metadata over generic hostnames.
            if device.isEpsonL3250 && !existing.isEpsonL3250 {
                existing.name = device.name
                existing.model = device.model
            } else if device.model.count > existing.model.count {
                existing.model = device.model
            }
            if device.discoverySource == .bonjour && existing.discoverySource == .epsonUDP {
                existing.ippResourcePath = device.ippResourcePath
                existing.ippPort = device.ippPort
            }
            discoveredPrinters[existingIndex] = existing
        } else {
            discoveredPrinters.append(device)
        }

        // Smart sort: Epson L3250 pinned to top -> other Epson -> others alphabetically.
        discoveredPrinters.sort { lhs, rhs in
            if lhs.isEpsonL3250 != rhs.isEpsonL3250 {
                return lhs.isEpsonL3250
            }
            if lhs.isEpson != rhs.isEpson {
                return lhs.isEpson
            }
            return lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle) == .orderedAscending
        }
    }

    private func upsertSavedPrinter(_ printer: PrinterDevice) {
        if let idx = savedPrinters.firstIndex(where: { $0.ipAddress == printer.ipAddress }) {
            savedPrinters[idx] = printer
        } else {
            savedPrinters.insert(printer, at: 0)
        }
        persistSavedPrinters()
    }

    private func loadPersistedState() {
        let decoder = JSONDecoder()
        if let data = UserDefaults.standard.data(forKey: StorageKeys.selectedPrinter),
           let decoded = try? decoder.decode(PrinterDevice.self, from: data) {
            selectedPrinter = decoded
        }
        if let data = UserDefaults.standard.data(forKey: StorageKeys.savedPrinters),
           let decoded = try? decoder.decode([PrinterDevice].self, from: data) {
            savedPrinters = decoded
        }
        if let data = UserDefaults.standard.data(forKey: StorageKeys.jobHistory),
           let decoded = try? decoder.decode([PrintJobRecord].self, from: data) {
            jobHistory = decoded
        }
    }

    private func persistSelectedPrinter(_ printer: PrinterDevice) {
        if let data = try? JSONEncoder().encode(printer) {
            UserDefaults.standard.set(data, forKey: StorageKeys.selectedPrinter)
        }
    }

    private func persistSavedPrinters() {
        if let data = try? JSONEncoder().encode(savedPrinters) {
            UserDefaults.standard.set(data, forKey: StorageKeys.savedPrinters)
        }
    }

    private func persistHistory() {
        if let data = try? JSONEncoder().encode(jobHistory) {
            UserDefaults.standard.set(data, forKey: StorageKeys.jobHistory)
        }
    }
}
