import SwiftUI
import AVFoundation
import MediaPlayer
import AVKit

// MARK: - Salida de audio (AudioOutputSheet) — Paridad Android v1.14

struct AudioOutputSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var theme = ThemeManager.shared
    @EnvironmentObject var player: PlayerManager
    @State private var volume: Double = Double(AVAudioSession.sharedInstance().outputVolume)
    @State private var currentRouteName: String = "Altavoz del iPhone"
    @State private var currentRouteType: String = "speaker"

    init() {}

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                // Tarjeta de dispositivo activo
                VStack(spacing: 16) {
                    HStack(spacing: 16) {
                        ZStack {
                            Circle()
                                .fill(theme.currentAccentColor.opacity(0.15))
                                .frame(width: 56, height: 56)

                            Image(systemName: iconForRoute(currentRouteType))
                                .font(.system(size: 26, weight: .semibold))
                                .foregroundColor(theme.currentAccentColor)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Salida actual")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .textCase(.uppercase)

                            Text(currentRouteName)
                                .font(.title3)
                                .fontWeight(.bold)
                                .foregroundColor(.primary)
                        }

                        Spacer()

                        Image(systemName: "checkmark.circle.fill")
                            .font(.title2)
                            .foregroundColor(theme.currentAccentColor)
                    }
                    .padding(16)
                    .liquidGlassCard(cornerRadius: 20)

                    // Botón para cambiar de salida (AirPlay / Bluetooth / Altavoces)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Cambiar dispositivo de salida")
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Text("AirPlay, Bluetooth y accesorios de audio")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        AirPlayButton()
                            .frame(width: 44, height: 44)
                    }
                    .padding(16)
                    .liquidGlassCard(cornerRadius: 20)
                }
                .padding(.horizontal, 20)

                // Control de volumen
                VStack(alignment: .leading, spacing: 12) {
                    Text("Volumen")
                        .font(.headline)
                        .padding(.horizontal, 24)

                    HStack(spacing: 16) {
                        Image(systemName: "speaker.fill")
                            .foregroundColor(.secondary)

                        Slider(value: $volume, in: 0...1) { editing in
                            if !editing {
                                player.setVolume(volume)
                            }
                        }
                        .tint(theme.currentAccentColor)
                        .onChange(of: volume) { v in
                            player.setVolume(v)
                        }

                        Image(systemName: "speaker.wave.3.fill")
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .liquidGlassCard(cornerRadius: 18)
                    .padding(.horizontal, 20)
                }

                Spacer()
            }
            .padding(.top, 20)
            .plaviaBackground()
            .navigationTitle("Salida de audio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Listo") { dismiss() }
                        .foregroundColor(theme.currentAccentColor)
                }
            }
            .onAppear {
                refreshCurrentRoute()
                volume = Double(player.volume)
            }
        }
    }

    private func refreshCurrentRoute() {
        let route = AVAudioSession.sharedInstance().currentRoute
        if let output = route.outputs.first {
            currentRouteName = output.portName
            currentRouteType = output.portType.rawValue
        }
    }

    private func iconForRoute(_ type: String) -> String {
        if type.contains("Bluetooth") || type.contains("A2DP") {
            return "headphones"
        } else if type.contains("AirPlay") {
            return "airplayaudio"
        } else if type.contains("Headphones") || type.contains("Line") {
            return "headphones"
        } else {
            return "speaker.wave.2.fill"
        }
    }
}

// MARK: - Botón AirPlay (AVRoutePickerView)
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.activeTintColor = .systemOrange
        view.tintColor = .label
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
