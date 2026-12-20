import SwiftUI

struct LinkBudgetView: View {
    let radioPower: Int?
    @State private var power = 14
    @State private var txGain = 0
    @State private var rxGain = 0
    @State private var equipmentLoss = 0
    @State private var pathLoss = 120
    @State private var sensitivity = -130
    @State private var reserve = 10

    var body: some View {
        Form {
            if let result = LinkBudget(txDBm: Double(power), txGainDBi: Double(txGain),
                                       rxGainDBi: Double(rxGain), equipmentLossDB: Double(equipmentLoss),
                                       pathLossDB: Double(pathLoss), sensitivityDBm: Double(sensitivity),
                                       reserveDB: Double(reserve)) {
                Section {
                    LabeledContent("Received power", value: "\(Int(result.receivedDBm)) dBm")
                    LabeledContent("Link margin", value: "\(Int(result.marginDB)) dB")
                    LabeledContent("Path loss allowed with reserve", value: "\(Int(result.allowablePathLossDB)) dB")
                    if result.remainingDB >= 0 {
                        Label("\(Int(result.remainingDB)) dB above the required margin", systemImage: "checkmark.circle")
                    } else {
                        Label("\(Int(-result.remainingDB)) dB short of the required margin", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(Color.accessibleError)
                    }
                } header: {
                    Text("One-way estimate")
                } footer: {
                    Text("These example values are editable. Margin is received power minus receiver sensitivity. The reserve allows for fading. This estimate cannot predict coverage or delivery.")
                }
            }
            Section {
                Stepper("TX power: \(power) dBm", value: $power, in: -30...60)
                if let radioPower, (-30...60).contains(radioPower) {
                    Button("Use Radio Power (\(radioPower) dBm)") { power = radioPower }
                }
                Stepper("TX antenna gain: \(txGain) dBi", value: $txGain, in: -30...60)
                Stepper("RX antenna gain: \(rxGain) dBi", value: $rxGain, in: -30...60)
                Stepper("Cable and connector loss: \(equipmentLoss) dB", value: $equipmentLoss, in: 0...60)
            } header: {
                Text("Equipment")
            } footer: {
                Text("Include losses at both ends. Changes stay in this calculator.")
            }
            Section {
                Stepper("Path loss: \(pathLoss) dB", value: $pathLoss, in: 0...250)
                Stepper("Receiver sensitivity: \(sensitivity) dBm", value: $sensitivity, in: -160...0)
                Stepper("Required reserve: \(reserve) dB", value: $reserve, in: 0...60)
            } header: {
                Text("Path and receiver")
            } footer: {
                Text("Enter the estimated propagation loss and the receiver’s specified sensitivity for the selected radio mode. The noise floor alone cannot tell you the sensitivity.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Link Budget")
    }
}
