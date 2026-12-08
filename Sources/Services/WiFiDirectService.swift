import Foundation
import NetworkExtension

public enum WiFiDirectConnectResult: Sendable {
    case connected
    case alreadyAssociated
    case userDenied
    case missingEntitlement(String)
    case failed(String)
}

/// Manages direct iOS Wi-Fi association to Epson EcoTank L3250's built-in Wi-Fi Direct AP
/// (`DIRECT-XXXXXXXX-L3250 Series`, gateway IP `192.168.223.1`).
///
/// Works natively via `NEHotspotConfigurationManager` when signed with the Hotspot Configuration
/// entitlement, and falls back gracefully with a clear diagnostic when sideloaded via a free Apple ID.
public enum WiFiDirectService {
    /// Standard fixed IPv4 address of Epson EcoTank L3250 in Wi-Fi Direct (Simple AP) mode.
    public static let defaultEpsonIP = "192.168.223.1"

    /// Attempts to join the Epson L3250 Wi-Fi Direct network programmatically.
    public static func connect(
        ssid: String,
        passphrase: String,
        usePrefixMatch: Bool = false
    ) async -> WiFiDirectConnectResult {
        let trimmedSSID = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPass = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedSSID.isEmpty else {
            return .failed("Введите имя Wi-Fi сети принтера (например, DIRECT-XXXXXXXX-L3250 Series).")
        }

        if !trimmedPass.isEmpty && trimmedPass.count < 8 {
            return .failed("Пароль Wi-Fi Direct должен содержать не менее 8 символов.")
        }

        let configuration: NEHotspotConfiguration
        if usePrefixMatch {
            if trimmedPass.isEmpty {
                configuration = NEHotspotConfiguration(ssidPrefix: trimmedSSID)
            } else {
                configuration = NEHotspotConfiguration(ssidPrefix: trimmedSSID, passphrase: trimmedPass, isWEP: false)
            }
        } else {
            if trimmedPass.isEmpty {
                configuration = NEHotspotConfiguration(ssid: trimmedSSID)
            } else {
                configuration = NEHotspotConfiguration(ssid: trimmedSSID, passphrase: trimmedPass, isWEP: false)
            }
        }
        configuration.joinOnce = false

        return await withCheckedContinuation { continuation in
            let box = OneShotContinuation<WiFiDirectConnectResult>(continuation)
            NEHotspotConfigurationManager.shared.apply(configuration) { error in
                guard let error else {
                    box.resume(returning: .connected)
                    return
                }

                let nsError = error as NSError
                if nsError.domain == NEHotspotConfigurationErrorDomain,
                   let code = NEHotspotConfigurationError.Code(rawValue: nsError.code) {
                    switch code {
                    case .alreadyAssociated:
                        box.resume(returning: .alreadyAssociated)
                    case .userDenied:
                        box.resume(returning: .userDenied)
                    case .invalidWPAPassphrase:
                        box.resume(returning: .failed("Неверный формат пароля WPA2. Проверьте 8-значный пароль на листе состояния L3250."))
                    case .invalidSSID, .invalidSSIDPrefix:
                        box.resume(returning: .failed("Некорректное имя Wi-Fi сети. Проверьте название DIRECT-...-L3250 Series."))
                    case .internal, .unknown:
                        box.resume(returning: .missingEntitlement(
                            "Для автопереключения Wi-Fi из приложения требуется платный сертификат разработчика Apple. Пароль скопирован — откройте «Настройки → Wi-Fi» и выберите сеть принтера."
                        ))
                    default:
                        box.resume(returning: .failed(nsError.localizedDescription))
                    }
                    return
                }

                let desc = nsError.localizedDescription.lowercased()
                if desc.contains("entitlement") || desc.contains("internal") || nsError.code == 8 {
                    box.resume(returning: .missingEntitlement(
                        "Для автопереключения Wi-Fi из приложения требуется платный сертификат разработчика Apple. Пароль скопирован — откройте «Настройки → Wi-Fi» и выберите сеть принтера."
                    ))
                } else {
                    box.resume(returning: .failed(nsError.localizedDescription))
                }
            }
        }
    }

    /// Removes a previously applied temporary Wi-Fi Direct configuration so iOS can return to the home router.
    public static func disconnect(ssid: String) {
        let trimmed = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: trimmed)
    }
}
