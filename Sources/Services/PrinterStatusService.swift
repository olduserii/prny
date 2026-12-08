import Foundation

/// Queries Epson EcoTank L3250 readiness and C/M/Y/K ink tank levels via IPP (631),
/// Epson Embedded Web Server (port 80), and TCP reachability fallback.
public actor PrinterStatusService {
    private let ippClient: IPPClient

    public init(ippClient: IPPClient = IPPClient()) {
        self.ippClient = ippClient
    }

    public func fetchStatus(for printer: PrinterDevice) async -> PrinterStatusSnapshot {
        async let ippTask = queryIPPStatus(printer: printer)
        async let ewsTask = queryEpsonEWS(printer: printer)

        let ippResult = await ippTask
        let ewsResult = await ewsTask

        // Merge best operational state & ink levels from IPP + EWS.
        if let ipp = ippResult {
            let operationalState = mapIPPState(state: ipp.printerState, reasons: ipp.stateReasons)
            let ippInks = parseIPPMarkers(names: ipp.markerNames, levels: ipp.markerLevels, colors: ipp.markerColors)
            let finalInks: [InkTankLevel]
            let isVisualOnly: Bool

            if ippInks.contains(where: { $0.level != nil }) {
                finalInks = ippInks
                isVisualOnly = false
            } else if let ewsInks = ewsResult?.inkLevels, ewsInks.contains(where: { $0.level != nil }) {
                finalInks = ewsInks
                isVisualOnly = false
            } else {
                finalInks = PrinterStatusSnapshot.defaultUnknownTanks()
                isVisualOnly = true
            }

            let sourceLabel = (ewsResult != nil && !isVisualOnly) ? "IPP + EWS" : "IPP (631)"
            let stateText = ewsResult?.statusMessage ?? operationalState.title

            return PrinterStatusSnapshot(
                state: operationalState,
                stateMessage: stateText,
                detectedModel: ipp.makeAndModel ?? ewsResult?.detectedModel,
                inkLevels: finalInks,
                source: sourceLabel,
                updatedAt: Date(),
                isVisualTankOnly: isVisualOnly
            )
        }

        if let ews = ewsResult {
            let hasLevels = ews.inkLevels.contains(where: { $0.level != nil })
            return PrinterStatusSnapshot(
                state: ews.state,
                stateMessage: ews.statusMessage,
                detectedModel: ews.detectedModel,
                inkLevels: hasLevels ? ews.inkLevels : PrinterStatusSnapshot.defaultUnknownTanks(),
                source: "Epson EWS (80)",
                updatedAt: Date(),
                isVisualTankOnly: !hasLevels
            )
        }

        // Graceful fallback: TCP port probe
        let reachability = await PrinterDiscoveryService.testReachability(ipAddress: printer.ipAddress, timeoutSeconds: 2.0)
        if reachability.isPrintable {
            return PrinterStatusSnapshot(
                state: .ready,
                stateMessage: reachability.diagnosticMessage,
                detectedModel: printer.model,
                inkLevels: PrinterStatusSnapshot.defaultUnknownTanks(),
                source: reachability.raw9100 ? "TCP 9100" : "TCP 631",
                updatedAt: Date(),
                isVisualTankOnly: true
            )
        }

        return PrinterStatusSnapshot(
            state: .offline,
            stateMessage: reachability.diagnosticMessage,
            detectedModel: printer.model,
            inkLevels: PrinterStatusSnapshot.defaultUnknownTanks(),
            source: "Нет связи",
            updatedAt: Date(),
            isVisualTankOnly: true
        )
    }

    // MARK: - IPP Query

    private func queryIPPStatus(printer: PrinterDevice) async -> IPPAttributes? {
        do {
            return try await ippClient.getPrinterAttributes(printer: printer)
        } catch {
            return nil
        }
    }

    private func mapIPPState(state: Int?, reasons: [String]) -> PrinterOperationalState {
        let joined = reasons.joined(separator: " ").lowercased()
        if joined.contains("media-empty") || joined.contains("media-needed") {
            return .paperOut
        }
        if joined.contains("media-jam") {
            return .paperJam
        }
        if joined.contains("cover-open") || joined.contains("door-open") {
            return .coverOpen
        }
        if joined.contains("sleep") || joined.contains("standby") {
            return .sleeping
        }

        switch state {
        case 3: return .ready      // idle
        case 4: return .printing   // processing
        case 5: return .paperJam   // stopped
        default: return .ready
        }
    }

    private func parseIPPMarkers(names: [String], levels: [Int], colors: [String]) -> [InkTankLevel] {
        var mapped: [InkColorType: Int] = [:]
        let count = min(levels.count, max(names.count, colors.count))

        for i in 0..<count {
            let level = levels[i]
            guard level >= 0 && level <= 100 else { continue }
            let name = i < names.count ? names[i].lowercased() : ""
            let color = i < colors.count ? colors[i].lowercased() : ""
            let combined = "\(name) \(color)"

            if combined.contains("black") || combined.contains("bk") || combined.contains("#000000") {
                mapped[.black] = level
            } else if combined.contains("cyan") || combined.contains("#00ffff") || combined.contains("#00b") {
                mapped[.cyan] = level
            } else if combined.contains("magenta") || combined.contains("#ff00ff") || combined.contains("#e60") {
                mapped[.magenta] = level
            } else if combined.contains("yellow") || combined.contains("#ffff00") {
                mapped[.yellow] = level
            }
        }

        return InkColorType.allCases.map { colorType in
            InkTankLevel(color: colorType, level: mapped[colorType])
        }
    }

    // MARK: - Epson Embedded Web Server (EWS) Lightweight Parser

    private struct EWSStatusResult: Sendable {
        let state: PrinterOperationalState
        let statusMessage: String
        let detectedModel: String?
        let inkLevels: [InkTankLevel]
    }

    private func queryEpsonEWS(printer: PrinterDevice) async -> EWSStatusResult? {
        let candidatePaths = [
            "/PRESENTATION/HTML/TOP/PRTINFO.HTML",
            "/PRESENTATION/HTML/TOP/INDEX.HTML",
            "/PRESENTATION/ADVANCED/INFO_PRTINFO/TOP"
        ]

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3.5
        config.timeoutIntervalForResource = 5.0
        config.allowsCellularAccess = false
        let tlsDelegate = LocalPrinterSessionDelegate()
        let session = URLSession(configuration: config, delegate: tlsDelegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        for path in candidatePaths {
            let candidateURLs = [
                URL(string: "http://\(printer.ipAddress):\(printer.httpPort)\(path)"),
                URL(string: "https://\(printer.ipAddress)\(path)")
            ].compactMap { $0 }

            for url in candidateURLs {
                var request = URLRequest(url: url)
                request.httpMethod = "GET"
                request.setValue("EcoPrintL3250/1.0", forHTTPHeaderField: "User-Agent")

                guard let (data, response) = try? await session.data(for: request),
                      let httpResponse = response as? HTTPURLResponse,
                      (200...299).contains(httpResponse.statusCode),
                      let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                    continue
                }

                let parsed = parseEpsonHTML(html)
                if parsed.detectedModel != nil || parsed.inkLevels.contains(where: { $0.level != nil }) || html.uppercased().contains("EPSON") {
                    return parsed
                }
            }
        }

        return nil
    }

    private func parseEpsonHTML(_ html: String) -> EWSStatusResult {
        let upper = html.uppercased()

        var detectedModel: String?
        if let modelRange = html.range(of: #"EPSON\s+[A-Z0-9\-]+(?:\s+Series)?"#, options: [.regularExpression, .caseInsensitive]) {
            detectedModel = String(html[modelRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var state: PrinterOperationalState = .ready
        var message = "Принтер готов к печати"

        if upper.contains("PAPER OUT") || upper.contains("НЕТ БУМАГИ") {
            state = .paperOut
            message = "Загрузите бумагу в задний лоток"
        } else if upper.contains("PAPER JAM") || upper.contains("ЗАМЯТИЕ") {
            state = .paperJam
            message = "Обнаружено замятие бумаги"
        } else if upper.contains("SLEEP") || upper.contains("СОН") {
            state = .sleeping
            message = "Принтер в спящем режиме (проснётся при печати)"
        } else if upper.contains("PRINTING") || upper.contains("ПЕЧАТЬ") {
            state = .printing
            message = "Выполняется печать..."
        } else if upper.contains("COVER OPEN") {
            state = .coverOpen
            message = "Закройте крышку принтера"
        }

        // Epson EWS often renders ink levels as `<img ... Ink_K.PNG ... height='42'>` (max ~50px)
        let inkLevels = extractEWSInkLevels(from: html)

        return EWSStatusResult(
            state: state,
            statusMessage: message,
            detectedModel: detectedModel,
            inkLevels: inkLevels
        )
    }

    private func extractEWSInkLevels(from html: String) -> [InkTankLevel] {
        let colorPatterns: [(InkColorType, String)] = [
            (.black, #"(?:Ink_K|BK|Black)[^>]{0,120}height\s*=\s*['"]?(\d{1,3})"#),
            (.cyan, #"(?:Ink_C|Cyan)[^>]{0,120}height\s*=\s*['"]?(\d{1,3})"#),
            (.magenta, #"(?:Ink_M|Magenta)[^>]{0,120}height\s*=\s*['"]?(\d{1,3})"#),
            (.yellow, #"(?:Ink_Y|Yellow)[^>]{0,120}height\s*=\s*['"]?(\d{1,3})"#)
        ]

        var levels: [InkTankLevel] = []
        let nsHTML = html as NSString
        let fullRange = NSRange(location: 0, length: nsHTML.length)

        for (colorType, pattern) in colorPatterns {
            var parsedPercent: Int?
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: html, options: [], range: fullRange),
               match.numberOfRanges > 1 {
                let rawStr = nsHTML.substring(with: match.range(at: 1))
                if let heightPx = Int(rawStr) {
                    // Epson EWS tank bar images typically use 0...50px scale -> convert to 0...100%
                    let normalized = heightPx <= 50 ? heightPx * 2 : min(100, heightPx)
                    parsedPercent = min(100, max(0, normalized))
                }
            }
            levels.append(InkTankLevel(color: colorType, level: parsedPercent))
        }

        return levels
    }
}
