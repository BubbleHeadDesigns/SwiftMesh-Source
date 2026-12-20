import SwiftUI
import MeshCore

struct AirtimeView: View {
    let radio: SelfInfo?
    @State private var bytes = 20
    @State private var preamble = 8
    @State private var bandwidth = 125.0
    @State private var sf = 7
    @State private var rate = 5
    @State private var packets = 1
    @State private var photoKB = 10
    @State private var voiceSeconds = 5

    private var estimate: LoRaAirtime? {
        LoRaAirtime(bytes: bytes, bandwidthKHz: bandwidth, sf: sf, codingRate: rate, preamble: preamble)
    }

    var body: some View {
        Form {
            if let estimate {
                Section("Estimated Airtime") {
                    LabeledContent("One packet", value: duration(estimate.milliseconds))
                    LabeledContent("One symbol", value: duration(estimate.symbolMilliseconds))
                    LabeledContent("Payload symbols", value: String(estimate.payloadSymbols))
                    LabeledContent("Low data rate optimization") {
                        Text(estimate.lowDataRateOptimization ? "On" : "Off")
                    }
                    Stepper("Packets per hour: \(packets)", value: $packets, in: 1...3600)
                    let utilization = estimate.hourlyShare(packets: packets)
                    LabeledContent("Total airtime per hour", value: seconds(estimate, packets: packets))
                    LabeledContent("Share of one hour", value: utilization.formatted(.percent.precision(.fractionLength(0...5))))
                    if utilization > 1 { Text("These packets would take more than one hour.").foregroundStyle(Color.accessibleError) }
                }
            }
            Section {
                Stepper("Payload bytes: \(bytes)", value: $bytes, in: 1...255)
                Picker("Bandwidth (kHz)", selection: $bandwidth) {
                    ForEach(RadioSettingsValidator.standardBandwidthsKHz, id: \.self) { value in
                        Text(value.formatted()).tag(value)
                    }
                }
                Picker("Spreading factor", selection: $sf) {
                    ForEach(7...12, id: \.self) { Text("SF\($0)").tag($0) }
                }
                Picker("Coding rate", selection: $rate) {
                    ForEach(5...8, id: \.self) { Text("4/\($0)").tag($0) }
                }
                Stepper("Preamble symbols: \(preamble)", value: $preamble, in: 6...256)
                if let radio {
                    Button("Use Radio Settings") {
                        bandwidth = matchingBandwidth(radio) ?? bandwidth
                        sf = Int(radio.radioSpreadingFactor)
                        rate = Int(radio.radioCodingRate)
                    }
                    .disabled(matchingBandwidth(radio) == nil || !(7...12).contains(radio.radioSpreadingFactor)
                              || !(5...8).contains(radio.radioCodingRate))
                }
            } footer: {
                Text("Use the full LoRa payload including MeshCore overhead. Assumes SF7–12, an explicit header and CRC. Add retries and relays to the packet count. Values here do not change the radio.")
            }
            Section {
                Stepper("Photo: \(photoKB) kB", value: $photoKB, in: 1...60)
                mediaEstimate(MediaAirtime.photo(bytes: photoKB * 1000))
                Stepper("Voice example: \(voiceSeconds) s", value: $voiceSeconds, in: 1...60)
                mediaEstimate(MediaAirtime.voice1200(seconds: voiceSeconds))
            } header: {
                Text("Media Airtime")
            } footer: {
                Text("Minimum airtime using the radio settings above. Includes SwiftMesh photo framing or example Codec2 audio at 1,200 bps. Excludes mesh overhead, requests, retries and relays. Voice is an estimate only.")
            }
            Section("Compare Presets") {
                ForEach(RadioRegionPreset.all) { preset in
                    if let result = LoRaAirtime(bytes: bytes, bandwidthKHz: preset.bandwidthKHz,
                                               sf: preset.spreadingFactor, codingRate: preset.codingRate, preamble: preamble) {
                        LabeledContent(preset.name) {
                            VStack(alignment: .trailing) {
                                Text(duration(result.milliseconds))
                                Text("\(seconds(result, packets: packets)) per hour")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Airtime Calculator")
    }

    @ViewBuilder
    private func mediaEstimate(_ plan: MediaAirtime?) -> some View {
        if let plan, let seconds = plan.seconds(bandwidthKHz: bandwidth, sf: sf, codingRate: rate, preamble: preamble) {
            LabeledContent("Packets", value: plan.packets.formatted())
            LabeledContent("Minimum airtime", value: seconds.formatted(.number.precision(.fractionLength(2))) + " s")
        }
    }

    private func matchingBandwidth(_ info: SelfInfo) -> Double? {
        RadioSettingsValidator.standardBandwidthsKHz.first { abs($0 - info.radioBandwidth) < 0.05 }
    }

    private func seconds(_ estimate: LoRaAirtime, packets: Int) -> String {
        let total = estimate.milliseconds * Double(packets) / 1000
        return total.formatted(.number.precision(.fractionLength(0...3))) + " s"
    }

    private func duration(_ milliseconds: Double) -> String {
        milliseconds.formatted(.number.precision(.fractionLength(0...3))) + " ms"
    }
}
