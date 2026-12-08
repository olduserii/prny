import SwiftUI
import UIKit

public struct PrinterDiscoverySheet: View {
    @Bindable public var printerManager: PrinterManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var manualIPInput: String = ""
    @State private var connectFeedback: String?
    @State private var showWiFiPassword: Bool = false
    @State private var isCheckingDirectIP: Bool = false
    @State private var hapticSuccessTrigger: Int = 0

    public init(printerManager: PrinterManager) {
        self.printerManager = printerManager
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                AmbientMeshBackground()

                ScrollView {
                    VStack(spacing: 18) {
                        wifiDirectSection
                        autoDiscoverySection
                        manualIPSection
                        if !printerManager.savedPrinters.isEmpty {
                            savedPrintersSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
            }
            .navigationTitle("Поиск принтера")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") {
                        printerManager.stopDiscovery()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        printerManager.startDiscovery()
                    } label: {
                        Label("Обновить", systemImage: "arrow.clockwise")
                    }
                }
            }
            .onAppear {
                if manualIPInput.isEmpty {
                    manualIPInput = printerManager.selectedPrinter?.ipAddress
                        ?? (printerManager.lastSavedIPAddress.isEmpty ? WiFiDirectService.defaultEpsonIP : printerManager.lastSavedIPAddress)
                }
                printerManager.startDiscovery()
            }
            .onDisappear {
                printerManager.stopDiscovery()
            }
            .sensoryFeedback(.success, trigger: hapticSuccessTrigger)
        }
    }

    // MARK: - Epson L3250 Wi-Fi Direct (Built-in Printer Wi-Fi)

    private var wifiDirectSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.teal.opacity(0.18))
                        .frame(width: 40, height: 40)
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.teal)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Wi-Fi Direct (Собственный Wi-Fi L3250)")
                        .font(.headline)
                    Text("Прямая работа без роутера • IP 192.168.223.1")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            // One-tap check if user is already joined to DIRECT-...-L3250 Wi-Fi
            Button {
                Task {
                    isCheckingDirectIP = true
                    let found = await printerManager.autoDetectWiFiDirectIfAvailable(forceSelect: true)
                    isCheckingDirectIP = false
                    if found {
                        hapticSuccessTrigger += 1
                        dismiss()
                    } else {
                        printerManager.wifiDirectFeedback = "Принтер на 192.168.223.1 не отвечает. Подключите iPhone к Wi-Fi сети принтера DIRECT-...-L3250 ниже."
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    if isCheckingDirectIP {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "bolt.horizontal.fill")
                    }
                    Text("Подключить 192.168.223.1 (если уже в Wi-Fi L3250)")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
            }
            .buttonStyle(.borderedProminent)
            .tint(.teal)
            .disabled(isCheckingDirectIP || printerManager.isConnectingWiFiDirect)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text("Автоподключение к Wi-Fi сети принтера")
                    .font(.subheadline.weight(.semibold))

                TextField("Имя сети (например, DIRECT-1A2B3C4D-L3250 Series)", text: $printerManager.wifiDirectSSID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                HStack(spacing: 8) {
                    Group {
                        if showWiFiPassword {
                            TextField("Пароль Wi-Fi Direct (8 символов)", text: $printerManager.wifiDirectPassword)
                        } else {
                            SecureField("Пароль Wi-Fi Direct (8 символов)", text: $printerManager.wifiDirectPassword)
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.subheadline.monospacedDigit())

                    Button {
                        showWiFiPassword.toggle()
                    } label: {
                        Image(systemName: showWiFiPassword ? "eye.slash" : "eye")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                HStack(spacing: 10) {
                    Button {
                        Task {
                            let ok = await printerManager.connectToWiFiDirect(
                                ssid: printerManager.wifiDirectSSID,
                                password: printerManager.wifiDirectPassword
                            )
                            if ok {
                                hapticSuccessTrigger += 1
                                dismiss()
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if printerManager.isConnectingWiFiDirect {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "wifi")
                            }
                            Text("Подключить Wi-Fi")
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(printerManager.wifiDirectSSID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || printerManager.isConnectingWiFiDirect)

                    Button {
                        let pass = printerManager.wifiDirectPassword.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !pass.isEmpty {
                            UIPasteboard.general.string = pass
                        }
                        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                            openURL(settingsURL)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "gear")
                            Text("Настройки")
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                }
            }

            if let feedback = printerManager.wifiDirectFeedback {
                Text(feedback)
                    .font(.caption)
                    .foregroundStyle(printerManager.wifiDirectNeedsManualSettings ? Color.orange : Color.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Text("Подсказка: удерживайте кнопку сети (i) на L3250 7 секунд, чтобы распечатать имя сети DIRECT-... и пароль. После выбора сети в Настройках просто вернитесь сюда — принтер подключится сам. Значок LTE вверху экрана при Wi-Fi Direct — это нормально.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .liquidGlassSurface(cornerRadius: 24, tint: .teal)
    }

    // MARK: - Auto Discovery (Wi-Fi Direct + Bonjour + Epson UDP 3289)

    private var autoDiscoverySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Найденные принтеры")
                        .font(.headline)
                    Text("Wi-Fi Direct • Bonjour (mDNS) • Epson UDP 3289")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if printerManager.isScanning {
                    ProgressView()
                        .controlSize(.small)
                }
            }

            if printerManager.discoveredPrinters.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "wifi.router")
                        .font(.system(size: 30))
                        .foregroundStyle(.blue)
                        .symbolEffect(.variableColor.iterative, isActive: printerManager.isScanning)
                    Text(printerManager.isScanning ? "Ищем Epson EcoTank L3250…" : "Принтеры пока не найдены")
                        .font(.subheadline.weight(.medium))
                    Text("Подключите iPhone к Wi-Fi сети принтера DIRECT-...-L3250 или к одному Wi-Fi роутеру с принтером и разрешите доступ к локальной сети.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
            } else {
                VStack(spacing: 10) {
                    ForEach(printerManager.discoveredPrinters) { device in
                        printerRow(device: device)
                    }
                }
            }
        }
        .padding(16)
        .liquidGlassSurface(cornerRadius: 24)
    }

    private func printerRow(device: PrinterDevice) -> some View {
        let isSelected = printerManager.selectedPrinter?.ipAddress == device.ipAddress

        return Button {
            printerManager.selectPrinter(device)
            hapticSuccessTrigger += 1
            dismiss()
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(device.isWiFiDirect ? Color.teal.opacity(0.18) : (device.isEpsonL3250 ? Color.blue.opacity(0.18) : Color.primary.opacity(0.07)))
                        .frame(width: 46, height: 46)
                    Image(systemName: device.isEpsonL3250 ? "printer.filled.and.paper" : "printer")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(device.isWiFiDirect ? Color.teal : (device.isEpsonL3250 ? Color.blue : Color.primary))
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(device.displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if device.isWiFiDirect {
                            Text("Direct")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.teal.opacity(0.18), in: Capsule())
                                .foregroundStyle(.teal)
                        } else if device.isEpsonL3250 {
                            Text("L3250")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.blue.opacity(0.18), in: Capsule())
                                .foregroundStyle(.blue)
                        }
                    }

                    HStack(spacing: 8) {
                        Text(device.ipAddress)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text("•")
                            .foregroundStyle(.tertiary)
                        Text(device.discoverySource.displayBadge)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.green)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isSelected ? Color.blue.opacity(0.10) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(device.isWiFiDirect ? Color.teal.opacity(0.45) : (device.isEpsonL3250 ? Color.blue.opacity(0.35) : Color.clear), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Manual IP Entry + Live Port Diagnostics

    private var manualIPSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Подключение по IP-адресу")
                    .font(.headline)
                Text("Для Wi-Fi Direct всегда используется 192.168.223.1, для роутера — IP с листа состояния L3250.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                TextField("Например, 192.168.223.1", text: $manualIPInput)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.body.monospacedDigit())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                Button {
                    Task {
                        _ = await printerManager.probeManualIP(manualIPInput)
                    }
                } label: {
                    if printerManager.isProbingManualIP {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 24, height: 20)
                    } else {
                        Text("Тест")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .buttonStyle(.bordered)
                .disabled(!PrinterManager.isValidIPv4(manualIPInput.trimmingCharacters(in: .whitespaces)) || printerManager.isProbingManualIP)
            }

            if let probe = printerManager.manualProbeResult {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        portStatusChip(label: "IPP 631", isOpen: probe.ipp631)
                        portStatusChip(label: "ESC/P-R 9100", isOpen: probe.raw9100)
                        portStatusChip(label: "Web 80", isOpen: probe.http80)
                    }

                    Text(probe.diagnosticMessage)
                        .font(.caption)
                        .foregroundStyle(probe.isPrintable ? Color.green : Color.orange)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            Button {
                Task {
                    let ok = await printerManager.connectManualIP(manualIPInput)
                    if ok {
                        hapticSuccessTrigger += 1
                        dismiss()
                    } else {
                        connectFeedback = "Принтер сохранён по IP \(manualIPInput), но порты печати сейчас недоступны."
                    }
                }
            } label: {
                HStack {
                    Image(systemName: "network")
                    Text("Подключить и сохранить IP")
                }
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!PrinterManager.isValidIPv4(manualIPInput.trimmingCharacters(in: .whitespaces)) || printerManager.isProbingManualIP)

            if let connectFeedback {
                Text(connectFeedback)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(16)
        .liquidGlassSurface(cornerRadius: 24)
    }

    private func portStatusChip(label: String, isOpen: Bool) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(isOpen ? Color.green : Color.red.opacity(0.75))
                .frame(width: 7, height: 7)
            Text(label)
                .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background((isOpen ? Color.green : Color.red).opacity(0.12), in: Capsule())
    }

    // MARK: - Saved Printers

    private var savedPrintersSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Сохранённые принтеры")
                .font(.headline)

            ForEach(printerManager.savedPrinters) { saved in
                HStack {
                    printerRow(device: saved)
                    Button(role: .destructive) {
                        printerManager.removeSavedPrinter(saved)
                    } label: {
                        Image(systemName: "trash")
                            .font(.subheadline)
                            .padding(10)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.red.opacity(0.8))
                }
            }
        }
        .padding(16)
        .liquidGlassSurface(cornerRadius: 24)
    }
}
